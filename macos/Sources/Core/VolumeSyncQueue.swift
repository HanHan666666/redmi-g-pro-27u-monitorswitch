import Foundation

struct VolumeSyncBackend {
    var setDirect: (Int) -> Void
    var queryVolume: () -> (value: Int, max: Int)?
    var stepByKeyEvent: (Int) -> Void
    var sleep: (TimeInterval) -> Void

    static let live = VolumeSyncBackend(
        setDirect: { _ = VolDirect.set($0) },
        queryVolume: { DeviceVolume.query() },
        stepByKeyEvent: { DeviceVolume.stepByKeyEvent($0) },
        sleep: { Thread.sleep(forTimeInterval: $0) }
    )
}

struct VolumeSyncTiming {
    /// 每次直写后最多校验几轮（app_process 启动异步生效可能需要 0.5–1.2s，避免过早触发 keyevent 回退导致音量二次叠加）
    var verifyAttempts: Int = 3
    var verifyWaitStep: TimeInterval = 0.05
    var verifyWaitStepsPerAttempt: Int = 10 // 每轮 0.5s，共最多 1.5s
    var fallbackSettleWait: TimeInterval = 0.40

    static let `default` = VolumeSyncTiming()
}

/// 音量单通道停手缓冲直写器：
/// - 连续按键期间只重置缓冲定时器，不向设备下发中间值（避免并发拉起多个 app_process）；
/// - 停手超过缓冲时间后，一步到位直写最终目标音量；
/// - 直写后分多轮校验（可随时被新按键打断），只有确认直写彻底未生效时才走 keyevent 回退。
final class VolumeSyncQueue {
    private let backend: VolumeSyncBackend
    private let writeVerified: ((Int, @escaping (Int?) -> Void) -> Void)?
    private let timing: VolumeSyncTiming
    private let workerQueue: DispatchQueue
    private let callbackQueue: DispatchQueue

    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var committedTarget: (value: Int, generation: UInt64)?
    private var workerRunning = false

    // 仅在 callbackQueue（生产环境为主线程）读写
    private var flushWorkItem: DispatchWorkItem?

    /// 每次写入落稳时在 callbackQueue 回调：
    /// - correctedValue 为 nil 表示直写与目标一致；
    /// - 非 nil 表示经回退步进后读回了设备真实音量，由调用方按需同步 UI。
    var onSettled: ((_ correctedValue: Int?) -> Void)?
    var onDispatch: ((_ target: Int) -> Void)?
    var onFallback: ((_ target: Int, _ actual: Int) -> Void)?

    init(
        backend: VolumeSyncBackend = .live,
        writeVerified: ((Int, @escaping (Int?) -> Void) -> Void)? = nil,
        timing: VolumeSyncTiming = .default,
        workerQueue: DispatchQueue = DispatchQueue(label: "monitorswitch.volume.worker", qos: .userInitiated),
        callbackQueue: DispatchQueue = .main
    ) {
        self.backend = backend
        self.writeVerified = writeVerified
        self.timing = timing
        self.workerQueue = workerQueue
        self.callbackQueue = callbackQueue
    }

    /// 调用方（callbackQueue）用来判断是否有待发射/执行中的音量写入
    var isBusy: Bool {
        if flushWorkItem != nil { return true }
        return withLock { workerRunning || committedTarget != nil }
    }

    /// 在 callbackQueue 上调用：
    /// - 滑块松手传 debounce=0（立即下发）
    /// - 物理按键传 debounce=0.35（纯停手缓冲：每次新按键重置计时，停手后一步到位下发最终值）
    func enqueue(target: Int, debounce: TimeInterval) {
        let gen: UInt64 = withLock {
            generation &+= 1
            // 清掉尚未执行的旧提交目标，确保只等当前新目标落稳后再下发
            committedTarget = nil
            return generation
        }

        flushWorkItem?.cancel()
        flushWorkItem = nil

        if debounce <= 0 {
            commit(target: target, generation: gen)
            return
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.flushWorkItem = nil
            self.commit(target: target, generation: gen)
        }
        flushWorkItem = work
        callbackQueue.asyncAfter(deadline: .now() + debounce, execute: work)
    }

    func cancel() {
        flushWorkItem?.cancel()
        flushWorkItem = nil
        withLock {
            generation &+= 1
            committedTarget = nil
        }
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func isSuperseded(_ expectedGeneration: UInt64) -> Bool {
        withLock { generation != expectedGeneration }
    }

    private func commit(target: Int, generation expectedGeneration: UInt64) {
        let shouldStart: Bool = withLock {
            guard self.generation == expectedGeneration else { return false }
            committedTarget = (target, expectedGeneration)
            guard !workerRunning else { return false }
            workerRunning = true
            return true
        }
        guard shouldStart else { return }

        if let writeVerified {
            runVerifiedWrite(writeVerified)
        } else {
            workerQueue.async { [weak self] in
                self?.runWorkerLoop()
            }
        }
    }

    private func takeNextJob() -> (value: Int, generation: UInt64)? {
        withLock {
            let next = committedTarget
            committedTarget = nil
            if next == nil { workerRunning = false }
            return next
        }
    }

    private func runVerifiedWrite(_ write: @escaping (Int, @escaping (Int?) -> Void) -> Void) {
        guard let job = takeNextJob() else { return }
        onDispatch?(job.value)
        write(job.value) { [weak self] actual in
            guard let self else { return }
            if let actual {
                self.notifySettled(correctedValue: actual, expectedGeneration: job.generation)
            }
            self.runVerifiedWrite(write)
        }
    }

    private func sleepInterruptibly(steps: Int, stepDuration: TimeInterval, expectedGeneration: UInt64) -> Bool {
        guard steps > 0, stepDuration > 0 else { return isSuperseded(expectedGeneration) }
        for _ in 0..<steps {
            backend.sleep(stepDuration)
            if isSuperseded(expectedGeneration) {
                return true
            }
        }
        return false
    }

    private func runWorkerLoop() {
        while let job = takeNextJob() {
            if isSuperseded(job.generation) { continue }

            // ① 首选：VolDirectTool 一步到位直写（system 身份 + AudioManager）
            onDispatch?(job.value)
            backend.setDirect(job.value)
            if isSuperseded(job.generation) { continue }

            // ② 分轮校验：给设备端 app_process 留足生效时间，避免尚未生效时误触发 keyevent 造成叠加跳变
            var matched = false
            var lastActual: Int?
            let attempts = max(timing.verifyAttempts, 1)
            for _ in 0..<attempts {
                if sleepInterruptibly(
                    steps: timing.verifyWaitStepsPerAttempt,
                    stepDuration: timing.verifyWaitStep,
                    expectedGeneration: job.generation
                ) {
                    break
                }
                guard let actual = backend.queryVolume() else { continue }
                lastActual = actual.value
                if actual.value == job.value {
                    matched = true
                    break
                }
                if isSuperseded(job.generation) { break }
            }

            if isSuperseded(job.generation) { continue }
            if matched {
                notifySettled(correctedValue: nil, expectedGeneration: job.generation)
                continue
            }

            // ③ 确认直写未生效时再回退 keyevent 步进
            guard let actualValue = lastActual else { continue }
            let step = job.value - actualValue
            guard step != 0 else {
                notifySettled(correctedValue: nil, expectedGeneration: job.generation)
                continue
            }

            onFallback?(job.value, actualValue)
            backend.stepByKeyEvent(step)
            if isSuperseded(job.generation) { continue }

            if timing.fallbackSettleWait > 0 {
                let settleSteps = max(1, Int((timing.fallbackSettleWait / max(timing.verifyWaitStep, 0.005)).rounded()))
                if sleepInterruptibly(
                    steps: settleSteps,
                    stepDuration: timing.fallbackSettleWait / Double(settleSteps),
                    expectedGeneration: job.generation
                ) {
                    continue
                }
            }

            if let verified = backend.queryVolume() {
                notifySettled(correctedValue: verified.value, expectedGeneration: job.generation)
            }
        }
    }

    private func notifySettled(correctedValue: Int?, expectedGeneration: UInt64) {
        callbackQueue.async { [weak self] in
            guard let self else { return }
            guard !self.isSuperseded(expectedGeneration) && self.flushWorkItem == nil else { return }
            self.onSettled?(correctedValue)
        }
    }
}
