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
    var maxDebounceWait: TimeInterval = 0.20
    var verifyWaitStep: TimeInterval = 0.05
    var verifyWaitSteps: Int = 9
    var fallbackSettleWait: TimeInterval = 0.40

    static let `default` = VolumeSyncTiming()
}

/// 音量单通道尾次合并写入器：
/// - 高频连按/长按期间不堆积慢速 ADB 队列，只保留并追赶最新目标值；
/// - 持续按键最长等待 maxDebounceWait 即启动下发，保证听觉实时跟手；
/// - 中间态自动跳过 0.45s 校验与回退，停手后再校验实际值并按需走 keyevent 兜底。
final class VolumeSyncQueue {
    private let backend: VolumeSyncBackend
    private let timing: VolumeSyncTiming
    private let workerQueue: DispatchQueue
    private let callbackQueue: DispatchQueue

    private let lock = NSLock()
    private var pendingTarget: Int?
    private var workerRunning = false

    // 以下字段仅在 callbackQueue（生产环境为主线程）读写
    private var flushWorkItem: DispatchWorkItem?
    private var firstQueuedAt: Date?

    /// 每次写入落稳时在 callbackQueue 回调：
    /// - correctedValue 为 nil 表示直写与目标一致；
    /// - 非 nil 表示经回退步进后读回了设备真实音量，由调用方按需同步 UI。
    var onSettled: ((_ correctedValue: Int?) -> Void)?

    init(
        backend: VolumeSyncBackend = .live,
        timing: VolumeSyncTiming = .default,
        workerQueue: DispatchQueue = DispatchQueue(label: "monitorswitch.volume.worker", qos: .userInitiated),
        callbackQueue: DispatchQueue = .main
    ) {
        self.backend = backend
        self.timing = timing
        self.workerQueue = workerQueue
        self.callbackQueue = callbackQueue
    }

    var hasPendingTarget: Bool {
        withLock { pendingTarget != nil }
    }

    /// 调用方（callbackQueue）用来判断是否有待发射/执行中的音量写入
    var isBusy: Bool {
        if flushWorkItem != nil { return true }
        return withLock { workerRunning || pendingTarget != nil }
    }

    /// 在 callbackQueue 上调用：写入新目标音量（滑块松手传 debounce=0，按键传 debounce=0.09）
    func enqueue(target: Int, debounce: TimeInterval) {
        let alreadyRunning: Bool = withLock {
            pendingTarget = target
            return workerRunning
        }

        if alreadyRunning {
            flushWorkItem?.cancel()
            flushWorkItem = nil
            firstQueuedAt = nil
            return
        }

        flushWorkItem?.cancel()
        flushWorkItem = nil

        if debounce <= 0 {
            firstQueuedAt = nil
            startWorkerIfNeeded()
            return
        }

        let now = Date()
        if firstQueuedAt == nil {
            firstQueuedAt = now
        }
        let elapsed = now.timeIntervalSince(firstQueuedAt ?? now)
        let delay = max(0, min(debounce, timing.maxDebounceWait - elapsed))
        if delay <= 0.005 {
            firstQueuedAt = nil
            startWorkerIfNeeded()
            return
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.flushWorkItem = nil
            self.firstQueuedAt = nil
            self.startWorkerIfNeeded()
        }
        flushWorkItem = work
        callbackQueue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func startWorkerIfNeeded() {
        let shouldStart: Bool = withLock {
            guard !workerRunning, pendingTarget != nil else { return false }
            workerRunning = true
            return true
        }
        guard shouldStart else { return }

        workerQueue.async { [weak self] in
            self?.runWorkerLoop()
        }
    }

    private func runWorkerLoop() {
        while true {
            let target: Int? = withLock {
                let next = pendingTarget
                pendingTarget = nil
                if next == nil {
                    workerRunning = false
                }
                return next
            }
            guard let target else { break }

            // ① 首选：VolDirectTool 直写（system 身份 + AudioManager，与小爱同路，瞬时）
            backend.setDirect(target)

            // 连按/长按期间已有更新目标时立即跳过校验等待，直接追最新值
            if hasPendingTarget { continue }

            // ② 分段等待音频管线落稳，新目标随时可打断
            var interrupted = false
            for _ in 0..<timing.verifyWaitSteps {
                backend.sleep(timing.verifyWaitStep)
                if hasPendingTarget {
                    interrupted = true
                    break
                }
            }
            if interrupted { continue }

            // ③ 校验直写结果
            guard let actual = backend.queryVolume() else { continue }
            if actual.value == target {
                notifySettled(correctedValue: nil)
                continue
            }
            if hasPendingTarget { continue }

            // ④ 回退：keyevent 步进（固件限制 ~70ms/步）
            let step = target - actual.value
            guard step != 0 else { continue }
            backend.stepByKeyEvent(step)
            if hasPendingTarget { continue }
            if timing.fallbackSettleWait > 0 {
                backend.sleep(timing.fallbackSettleWait)
            }
            if hasPendingTarget { continue }

            if let verified = backend.queryVolume() {
                notifySettled(correctedValue: verified.value)
            }
        }
    }

    private func notifySettled(correctedValue: Int?) {
        callbackQueue.async { [weak self] in
            guard let self else { return }
            guard !self.hasPendingTarget && self.flushWorkItem == nil else { return }
            self.onSettled?(correctedValue)
        }
    }
}
