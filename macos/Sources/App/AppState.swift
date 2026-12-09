import SwiftUI
import AppKit
import os

@MainActor
final class AppState: ObservableObject {
    @Published var online = false
    @Published var adbMissing = false
    @Published var configured = false
    @Published var currentSource: Int?
    @Published var volume: Double = 0
    @Published var volumeMax: Double = 100
    @Published var isMuted = false
    @Published var backlight: Double = 0
    @Published private(set) var connectionMode = Config.connectionMode
    @Published private var bluetoothStatus = BleClient.Status.stopped
    @Published private var bluetoothError: String?

    @Published var captureVolumeKeys: Bool {
        didSet {
            guard captureVolumeKeys != oldValue else { return }
            Config.captureVolumeKeys = captureVolumeKeys
            applyVolumeKeyCaptureSetting(promptIfNeeded: captureVolumeKeys)
        }
    }
    @Published var accessibilityGranted = false
    @Published var volumeTapActive = false

    private var lastKnownBacklight = -1
    private var backlightHoldUntil = Date.distantPast
    private(set) var isDraggingBacklight = false
    private var jarReady = false

    private var lastKnownVolume = -1 // -1 = 尚未从设备读到
    private var volumeHoldUntil = Date.distantPast
    private(set) var isDraggingVolume = false

    private let volumeQueue = VolumeSyncQueue()
    private let ble = BleClient()
    private var bleVolumeQueue: VolumeSyncQueue?
    private var confirmedBleVolume: Int?
    private var confirmedBleMuted = false
    private var connectionVersion = 0
    private var volumeAccelerator = VolumeStepAccelerator()
    private let volumeKeyInterceptor = VolumeKeyInterceptor()
    private var permissionPollTimer: Timer?
    private var refreshTimer: Timer?
    private var activeObserver: NSObjectProtocol?

    private let volumeLog = Logger(subsystem: "com.wuhan.monitorswitch", category: "volume")

    init() {
        self.captureVolumeKeys = Config.captureVolumeKeys
        self.accessibilityGranted = VolumeKeyInterceptor.isAccessibilityTrusted(prompt: false)

        volumeQueue.onDispatch = { [volumeLog] target in
            volumeLog.info("下发目标音量 → \(target, privacy: .public)")
        }
        volumeQueue.onFallback = { [volumeLog] target, actual in
            volumeLog.info("直写未生效（当前 \(actual, privacy: .public)），回退 keyevent → \(target, privacy: .public)")
        }
        volumeQueue.onSettled = { [weak self] correctedValue in
            MainActor.assumeIsolated {
                guard let self, self.connectionMode == .adb, !self.isDraggingVolume else { return }
                if let correctedValue {
                    self.lastKnownVolume = correctedValue
                    self.volume = Double(correctedValue)
                }
                self.volumeHoldUntil = max(self.volumeHoldUntil, Date().addingTimeInterval(1.5))
            }
        }

        volumeKeyInterceptor.shouldCapture = { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return false }
                return self.captureVolumeKeys && self.online
                    && (self.connectionMode == .adb || self.lastKnownVolume >= 0)
            }
        }
        volumeKeyInterceptor.onAction = { [weak self] action in
            MainActor.assumeIsolated {
                self?.handleVolumeKeyAction(action)
            }
        }
        applyVolumeKeyCaptureSetting(promptIfNeeded: false)

        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshVolumeKeyCapture()
            }
        }

        ble.onStatus = { [weak self] status in
            MainActor.assumeIsolated { self?.updateBluetoothStatus(status) }
        }
        ble.onRememberPeripheral = { Config.blePeripheralUUID = $0 }
        ble.onState = { [weak self] response in
            MainActor.assumeIsolated { self?.applyBleState(response) }
        }
        startConnection()
        if connectionMode == .adb && Config.deviceAddress == nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                self?.openSettings()
            }
        }
    }

    var currentSourceName: String {
        SourceItem.all.first(where: { $0.id == currentSource })?.name ?? "未知"
    }

    private var isVolumeBusy: Bool {
        isDraggingVolume || (connectionMode == .adb ? volumeQueue.isBusy : bleVolumeQueue?.isBusy == true)
    }

    var bluetoothDetail: String {
        bluetoothError ?? bluetoothStatus.label
    }

    private func startConnection() {
        connectionVersion += 1
        online = false
        currentSource = nil
        adbMissing = false
        jarReady = false
        volumeQueue.cancel()
        resetBleVolume()
        volumeAccelerator.reset()
        refreshTimer?.invalidate()
        refreshTimer = nil
        lastKnownVolume = -1
        lastKnownBacklight = -1
        isDraggingVolume = false
        isDraggingBacklight = false
        volumeHoldUntil = .distantPast
        backlightHoldUntil = .distantPast
        volume = 0
        volumeMax = 100
        backlight = 0
        isMuted = false

        if connectionMode == .bluetooth {
            configured = true
            ble.start(token: Config.bleToken, preferredID: Config.blePeripheralUUID)
        } else {
            ble.stop()
            configured = Config.deviceAddress != nil
            refresh()
            refreshTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refresh(fromTimer: true) }
            }
        }
    }

    private func updateBluetoothStatus(_ status: BleClient.Status) {
        bluetoothStatus = status
        bluetoothError = nil
        guard connectionMode == .bluetooth else { return }
        online = status == .ready
        if online {
            let queue = VolumeSyncQueue(writeVerified: { [weak self] target, done in
                MainActor.assumeIsolated {
                    guard let self, self.online, self.connectionMode == .bluetooth else {
                        done(nil)
                        return
                    }
                    self.sendBle(.volume(target)) { [weak self] reply in
                        guard let self else { done(nil); return }
                        self.recordBleAudio(reply)
                        done(self.confirmedBleVolume)
                    }
                }
            })
            queue.onSettled = { [weak self, weak queue] correctedValue in
                MainActor.assumeIsolated {
                    guard let self, let queue, self.bleVolumeQueue === queue,
                          !self.isDraggingVolume, let correctedValue else { return }
                    self.lastKnownVolume = correctedValue
                    self.volume = Double(correctedValue)
                    self.isMuted = self.confirmedBleMuted
                }
            }
            bleVolumeQueue = queue
            refreshBleState()
        } else {
            resetBleVolume()
            lastKnownVolume = -1
            lastKnownBacklight = -1
            currentSource = nil
            volumeAccelerator.reset()
        }
    }

    private func resetBleVolume() {
        bleVolumeQueue?.cancel()
        bleVolumeQueue = nil
        confirmedBleVolume = nil
        confirmedBleMuted = false
    }

    private func sendBle(_ command: BleProtocol.Command, completion: @escaping (BleProtocol.Response?) -> Void) {
        ble.send(command) { [weak self] response in
            MainActor.assumeIsolated {
                if let self, self.connectionMode == .bluetooth, self.online {
                    switch response?.err {
                    case "unsupported": self.bluetoothError = "显示器不支持此蓝牙操作"
                    case "not_applied": self.bluetoothError = "显示器未应用 \(command.name.rawValue)"
                    case nil: self.bluetoothError = response == nil ? "蓝牙指令未完成" : nil
                    default: self.bluetoothError = "蓝牙指令失败（\(command.name.rawValue)）"
                    }
                }
                completion(response)
            }
        }
    }

    private func refreshBleState(after commandError: String? = nil) {
        sendBle(.state) { [weak self] response in
            if let response, response.ok {
                self?.applyBleState(response)
                self?.bluetoothError = commandError
            }
        }
    }

    private func recordBleAudio(_ response: BleProtocol.Response?) {
        if let actual = response?.volume { confirmedBleVolume = actual }
        if let muted = response?.muted { confirmedBleMuted = muted }
    }

    private func applyBleState(_ response: BleProtocol.Response) {
        currentSource = response.source
        if let value = response.backlight, !isDraggingBacklight {
            lastKnownBacklight = value
            backlight = Double(value)
        } else if lastKnownBacklight < 0 && !isDraggingBacklight {
            backlight = 0
        }
        recordBleAudio(response)
        if let value = response.volumeMax { volumeMax = Double(value) }
        if !isVolumeBusy, let value = confirmedBleVolume {
            lastKnownVolume = value
            volume = Double(value)
            isMuted = confirmedBleMuted
        }
    }

    // MARK: 轮询与切源

    func refresh(fromTimer: Bool = false) {
        if connectionMode == .bluetooth {
            guard !fromTimer else { return }
            if online { refreshBleState() } else { startConnection() }
            return
        }
        // 正在进行高频按键调音时跳过定时轮询，避免 10s 轮询占用串行 ADB 队列
        if fromTimer && isVolumeBusy { return }
        let needDeployJar = !jarReady
        let version = connectionVersion

        DispatchQueue.global(qos: .utility).async { [weak self] in
            let hasAddress = Config.deviceAddress != nil
            let adbFound = Adb.binary() != nil // 首次会探测 adb 路径，不能放主线程
            guard hasAddress, adbFound else {
                Task { @MainActor [weak self] in
                    guard let self, self.connectionVersion == version else { return }
                    self.configured = hasAddress
                    self.adbMissing = !adbFound
                    self.online = false
                    self.currentSource = nil
                }
                return
            }

            let online = Adb.connect() // 内部含 get-state 校验，未连上会自动重连
            var source: Int?
            var polledVolume: (value: Int, max: Int)?
            var polledBacklight: Int?
            var deployed = false
            if online {
                source = Int(Adb.shell("settings get global mitv.tvplayer.hdmi.last.source") ?? "")
                polledVolume = DeviceVolume.query()
                polledBacklight = Int(Adb.shell("settings get global picture_backlight") ?? "")
                // 首次连上：部署寄存器/音量直写工具并读一次真实背光校准
                if needDeployJar {
                    deployed = true
                    _ = Mtk.deployJar()
                    _ = VolDirect.deployJar()
                    if let real = Mtk.readBacklight() {
                        polledBacklight = real
                    }
                }
            }

            Task { @MainActor [weak self] in
                guard let self, self.connectionVersion == version else { return }
                self.configured = hasAddress
                self.adbMissing = !adbFound
                self.online = online
                self.currentSource = source
                if deployed {
                    self.jarReady = true
                }
                if let polledBacklight, Date() >= self.backlightHoldUntil {
                    self.backlight = Double(polledBacklight)
                    self.lastKnownBacklight = polledBacklight
                }
                guard let polledVolume else { return }
                self.volumeMax = Double(polledVolume.max)
                // 拖动、按键下发期间及发送后短时间内不回写轮询值，避免滑块被设备端的旧值拉回
                if !self.isVolumeBusy && Date() >= self.volumeHoldUntil {
                    if self.isMuted && polledVolume.value > 0 && polledVolume.value != self.lastKnownVolume {
                        self.isMuted = false
                    }
                    self.volume = Double(polledVolume.value)
                    self.lastKnownVolume = polledVolume.value
                }
            }
        }
    }

    func switchSource(_ id: Int) {
        if connectionMode == .bluetooth {
            guard online else { return }
            sendBle(.source(id)) { [weak self] response in
                guard let self, self.online, response != nil else { return }
                let sourceError = self.bluetoothError
                self.refreshBleState(after: sourceError)
            }
            return
        }
        let version = connectionVersion
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard Adb.connect() else {
                Task { @MainActor [weak self] in
                    guard let self, self.connectionVersion == version else { return }
                    self.online = false
                }
                return
            }
            // 与 Toolbox 相同的顺序：先停播放器再拉起目标源，避免停在原 Activity 上
            _ = Adb.shell("am force-stop com.xiaomi.mitv.tvplayer")
            _ = Adb.shell("am start -a com.xiaomi.mitv.tvplayer.EXTSRC_PLAY "
                + "-n com.xiaomi.mitv.tvplayer/.ExternalSourceActivity "
                + "--ei input \(id) -f 0x10000000")
            Thread.sleep(forTimeInterval: 1.0) // 等系统把 last.source 写完
            let raw = Adb.shell("settings get global mitv.tvplayer.hdmi.last.source") ?? ""
            let updatedSource = Int(raw) ?? id
            Task { @MainActor [weak self] in
                guard let self, self.connectionVersion == version else { return }
                self.currentSource = updatedSource
            }
        }
    }

    // MARK: 音量键接管与权限状态

    func refreshVolumeKeyCapture() {
        applyVolumeKeyCaptureSetting(promptIfNeeded: false)
    }

    func openAccessibilitySettings() {
        _ = VolumeKeyInterceptor.isAccessibilityTrusted(prompt: true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        startPermissionPollingIfNeeded()
    }

    private func applyVolumeKeyCaptureSetting(promptIfNeeded: Bool) {
        accessibilityGranted = VolumeKeyInterceptor.isAccessibilityTrusted(prompt: false)
        guard captureVolumeKeys else {
            volumeKeyInterceptor.stop()
            volumeTapActive = false
            stopPermissionPolling()
            volumeAccelerator.reset()
            return
        }

        if !accessibilityGranted && promptIfNeeded {
            accessibilityGranted = VolumeKeyInterceptor.isAccessibilityTrusted(prompt: true)
        }

        if accessibilityGranted {
            volumeTapActive = volumeKeyInterceptor.start()
        } else {
            volumeKeyInterceptor.stop()
            volumeTapActive = false
        }

        if volumeTapActive {
            stopPermissionPolling()
        } else {
            startPermissionPollingIfNeeded()
        }
    }

    private func startPermissionPollingIfNeeded() {
        guard captureVolumeKeys && !volumeTapActive, permissionPollTimer == nil else { return }
        permissionPollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                guard self.captureVolumeKeys && !self.volumeTapActive else {
                    self.stopPermissionPolling()
                    return
                }
                let granted = VolumeKeyInterceptor.isAccessibilityTrusted(prompt: false)
                self.accessibilityGranted = granted
                if granted && self.volumeKeyInterceptor.start() {
                    self.volumeTapActive = true
                    self.stopPermissionPolling()
                }
            }
        }
    }

    private func stopPermissionPolling() {
        permissionPollTimer?.invalidate()
        permissionPollTimer = nil
    }

    private func handleVolumeKeyAction(_ action: VolumeKeyAction) {
        switch action {
        case .volumeUp(let isRepeat):
            adjustVolumeByKey(direction: 1, isRepeat: isRepeat)
        case .volumeDown(let isRepeat):
            adjustVolumeByKey(direction: -1, isRepeat: isRepeat)
        case .mute:
            volumeAccelerator.reset()
            toggleMute(showHUD: true)
        }
    }

    private func adjustVolumeByKey(direction: Int, isRepeat: Bool) {
        guard let step = volumeAccelerator.nextStep(direction: direction, isRepeat: isRepeat) else {
            return
        }

        let maxVol = max(Int(volumeMax), 1)
        // 刚连上尚未读回音量时退化为发原始 keyevent 并刷新同步
        guard lastKnownVolume >= 0 else {
            guard connectionMode == .adb else { return }
            let keycode = direction > 0 ? "24" : "25"
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                _ = Adb.shell("input keyevent \(keycode)")
                Task { @MainActor [weak self] in self?.refresh() }
            }
            return
        }

        let current = lastKnownVolume
        let target = min(max(current + direction * step, 0), maxVol)
        let wasMuted = isMuted
        if target > 0 || (wasMuted && direction > 0) {
            isMuted = false
        }
        lastKnownVolume = target
        volume = Double(target)
        volumeHoldUntil = Date().addingTimeInterval(2.0)

        VolumeHUDController.shared.show(volume: target, maxVolume: maxVol, isMuted: isMuted)

        guard target != current || (wasMuted && !isMuted) else { return }
        let sign = direction > 0 ? "+" : "-"
        volumeLog.info("按键音量 \(current, privacy: .public) → \(target, privacy: .public) (\(sign, privacy: .public)\(step, privacy: .public))")
        // 纯停手缓冲：连按/长按期间只更新悬浮窗目标值，停手 350ms 后一步到位直写最终音量
        enqueueVolume(target, debounce: 0.35)
    }

    // MARK: 音量滑块与静音

    /// 拖动开始：挂起轮询回写，滑块自由拖动
    func beginVolumeDrag() {
        isDraggingVolume = true
        volumeHoldUntil = .distantFuture
    }

    /// 松手时一次性设置到目标值（走同一条单通道直写管线，立即下发）
    func setVolume(_ target: Int) {
        isDraggingVolume = false
        volumeHoldUntil = Date().addingTimeInterval(2.0)
        guard lastKnownVolume >= 0 else { return }
        let current = lastKnownVolume
        let predicted = min(max(target, 0), max(Int(volumeMax), 1))
        let wasMuted = isMuted
        guard predicted != current || wasMuted else { return }
        if predicted > 0 { isMuted = false }
        let sign = predicted >= current ? "+" : "-"
        lastKnownVolume = predicted
        volume = Double(predicted)
        volumeLog.info("音量 \(current, privacy: .public) → \(predicted, privacy: .public) (\(sign, privacy: .public)\(abs(predicted - current), privacy: .public))")
        enqueueVolume(predicted, debounce: 0)
    }

    private func enqueueVolume(_ target: Int, debounce: TimeInterval) {
        let queue = connectionMode == .adb ? volumeQueue : bleVolumeQueue
        queue?.enqueue(target: target, debounce: debounce)
    }

    func toggleMute(showHUD: Bool = false) {
        guard connectionMode == .adb || online else { return }
        isMuted.toggle()
        volumeHoldUntil = Date().addingTimeInterval(1.5)
        if showHUD {
            let displayVolume = lastKnownVolume >= 0 ? lastKnownVolume : Int(volume.rounded())
            VolumeHUDController.shared.show(
                volume: displayVolume,
                maxVolume: max(Int(volumeMax), 1),
                isMuted: isMuted
            )
        }
        if connectionMode == .bluetooth {
            sendBle(.mute) { [weak self] reply in
                guard let self, self.online else { return }
                self.recordBleAudio(reply)
                self.isMuted = self.confirmedBleMuted
                if !self.isVolumeBusy, let actual = self.confirmedBleVolume {
                    self.lastKnownVolume = actual
                    self.volume = Double(actual)
                }
                if showHUD {
                    VolumeHUDController.shared.show(
                        volume: Int(self.volume.rounded()),
                        maxVolume: max(Int(self.volumeMax), 1),
                        isMuted: self.isMuted
                    )
                }
            }
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let command = "input keyevent KEYCODE_VOLUME_MUTE"
            if Adb.exec(["shell", command])?.code != 0, Adb.connect() {
                _ = Adb.shell(command)
            }
        }
    }

    // MARK: 背光（寄存器直写，一步到位；与 Mimonitor_Toolbox 同款三步：寄存器→广播→记账）

    func beginBacklightDrag() {
        isDraggingBacklight = true
        backlightHoldUntil = .distantFuture
    }

    func setBacklight(_ target: Int) {
        isDraggingBacklight = false
        backlightHoldUntil = Date().addingTimeInterval(1.5)
        let predicted = min(max(target, 1), 100) // 工具箱下限是 1：0 可能黑屏
        if connectionMode == .bluetooth {
            guard online else { return }
            backlight = Double(predicted)
            sendBle(.backlight(predicted)) { [weak self] reply in
                guard let self, self.online, !self.isDraggingBacklight else { return }
                if let value = reply?.backlight { self.lastKnownBacklight = value }
                self.backlight = Double(max(1, self.lastKnownBacklight))
            }
            return
        }
        guard lastKnownBacklight >= 0, target != lastKnownBacklight else { return }
        lastKnownBacklight = predicted
        backlight = Double(predicted)
        DispatchQueue.global(qos: .userInitiated).async {
            Mtk.setBacklight(predicted) // ① 寄存器直写，真正生效
            Mtk.refreshPQ() // ② 画质管线刷新
            _ = Adb.shell("settings put global picture_backlight \(predicted)") // ③ 记账
            _ = Adb.shell("settings put global xiaomi_picture_backlight \(predicted)")
        }
    }

    func openSettings() {
        refreshVolumeKeyCapture()
        SettingsPanelController.shared.show(state: self)
    }

    func saveConnection(mode: ConnectionMode, address: String, token: String) {
        switch mode {
        case .adb:
            guard let normalized = Config.normalize(address) else { return }
            Config.deviceAddress = normalized
        case .bluetooth:
            guard (try? BleProtocol.Command.auth(token).encode()) != nil else { return }
            Config.bleToken = token
        }
        Config.connectionMode = mode
        connectionMode = mode
        startConnection()
    }
}
