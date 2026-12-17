import Foundation

// 零依赖 macOS Core 单元测试（兼容仅装 CommandLineTools 的环境，无需 Xcode/XCTest）
setbuf(stdout, nil)

private var totalTests = 0
private var failedTests = 0

private func runTest(_ name: String, _ body: () throws -> Void) {
    totalTests += 1
    do {
        try body()
        print("  ✓ \(name)")
    } catch {
        failedTests += 1
        fputs("  ✗ \(name): \(error)\n", stderr)
    }
}

private struct AssertionFailure: Error, CustomStringConvertible {
    let description: String
}

private func expect(_ condition: Bool, _ message: String) throws {
    if !condition {
        throw AssertionFailure(description: message)
    }
}

private func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "") throws {
    if actual != expected {
        let prefix = message.isEmpty ? "" : "\(message): "
        throw AssertionFailure(description: "\(prefix)expected \(expected), got \(actual)")
    }
}

runTest("音量键关闭时不查询权限，未授权时不创建拦截器，启动成功才显示已启用") {
    var checks = 0, starts = 0
    func check() -> Bool { checks += 1; return false }
    func start() -> Bool { starts += 1; return starts == 2 }
    try expectEqual(VolumeKeyStatus.resolve(enabled: false, hasAccess: check(), start: start), .off)
    try expectEqual(checks, 0)
    try expectEqual(VolumeKeyStatus.resolve(enabled: true, hasAccess: check(), start: start), .needsAccess)
    try expectEqual(starts, 0)
    try expectEqual(VolumeKeyStatus.resolve(enabled: true, hasAccess: true, start: start), .unavailable)
    try expectEqual(VolumeKeyStatus.resolve(enabled: true, hasAccess: true, start: start), .active)
}

// MARK: - 1. Config.normalize

print("Config:")
runTest("补齐默认 5555 端口并清理空白") {
    try expectEqual(Config.normalize(" 192.168.1.100 \n"), "192.168.1.100:5555")
    try expectEqual(Config.normalize("10.0.0.8:5556"), "10.0.0.8:5556")
}

runTest("拒绝空串和不含点号的无效地址") {
    try expectEqual(Config.normalize(""), nil)
    try expectEqual(Config.normalize("   "), nil)
    try expectEqual(Config.normalize("localhost"), nil)
}

// MARK: - 2. DeviceVolume.parse

print("DeviceVolume:")
runTest("解析标准 media_session 输出") {
    let parsed = DeviceVolume.parse("[V] volume is 18 in range [0..100]")
    try expect(parsed != nil, "should parse standard output")
    try expectEqual(parsed?.value, 18)
    try expectEqual(parsed?.max, 100)
}

runTest("解析边界值与拒绝非法文本") {
    let zero = DeviceVolume.parse("volume is 0 in range [0..15]")
    try expectEqual(zero?.value, 0)
    try expectEqual(zero?.max, 15)
    try expect(DeviceVolume.parse("error: no device") == nil, "should return nil for invalid output")
}

// MARK: - 3. VolumeStepAccelerator

print("VolumeStepAccelerator:")
runTest("慢按保持 ±1 精调") {
    var acc = VolumeStepAccelerator()
    let steps = [1.0, 1.5, 2.0, 2.6].compactMap { acc.nextStep(direction: 1, isRepeat: false, now: $0) }
    try expectEqual(steps, [1, 1, 1, 1])
}

runTest("较快连按平滑升档 1 → 2 → 5") {
    var acc = VolumeStepAccelerator()
    let steps = [1.0, 1.25, 1.50, 1.75, 2.00, 2.25].compactMap { acc.nextStep(direction: 1, isRepeat: false, now: $0) }
    try expectEqual(steps, [1, 2, 2, 2, 5, 5])
}

runTest("极快连按更快升至 5") {
    var acc = VolumeStepAccelerator()
    let steps = [1.0, 1.14, 1.28, 1.42].compactMap { acc.nextStep(direction: 1, isRepeat: false, now: $0) }
    try expectEqual(steps, [1, 2, 5, 5])
}

runTest("反向按键立即回落 ±1") {
    var acc = VolumeStepAccelerator()
    _ = acc.nextStep(direction: 1, isRepeat: false, now: 1.00)
    _ = acc.nextStep(direction: 1, isRepeat: false, now: 1.14)
    try expectEqual(acc.nextStep(direction: 1, isRepeat: false, now: 1.28), 5)
    try expectEqual(acc.nextStep(direction: -1, isRepeat: false, now: 1.40), 1)
}

runTest("长按 repeat 节流并从 ±2 升档至 ±5") {
    var acc = VolumeStepAccelerator()
    var steps: [Int] = []
    if let first = acc.nextStep(direction: 1, isRepeat: false, now: 10.0) {
        steps.append(first)
    }
    for i in 0..<15 {
        let t = 10.5 + Double(i) * 0.033
        if let step = acc.nextStep(direction: 1, isRepeat: true, now: t) {
            steps.append(step)
        }
    }
    try expectEqual(steps, [1, 2, 2, 5, 5, 5])
}

// MARK: - 4. VolumeKeyPolicy

print("VolumeKeyPolicy:")
runTest("离线或关闭开关时直接放行给系统") {
    var policy = VolumeKeyPolicy()
    let down = VolumeKeyEvent(keyCode: VolumeKeyEvent.keySoundUp, state: .down, isRepeat: false, modifiers: [])
    let up = VolumeKeyEvent(keyCode: VolumeKeyEvent.keySoundUp, state: .up, isRepeat: false, modifiers: [])
    try expectEqual(policy.decide(event: down, shouldCapture: false), .passThrough)
    try expectEqual(policy.decide(event: up, shouldCapture: false), .passThrough)
}

runTest("在线时成对消费音量与静音键，且静音忽略 repeat") {
    var policy = VolumeKeyPolicy()
    let upDown = VolumeKeyEvent(keyCode: VolumeKeyEvent.keySoundUp, state: .down, isRepeat: false, modifiers: [])
    let upUp = VolumeKeyEvent(keyCode: VolumeKeyEvent.keySoundUp, state: .up, isRepeat: false, modifiers: [])
    try expectEqual(policy.decide(event: upDown, shouldCapture: true), .consume(.volumeUp(isRepeat: false)))
    try expectEqual(policy.decide(event: upUp, shouldCapture: true), .consume(nil))

    let muteDown = VolumeKeyEvent(keyCode: VolumeKeyEvent.keyMute, state: .down, isRepeat: false, modifiers: [])
    let muteRepeat = VolumeKeyEvent(keyCode: VolumeKeyEvent.keyMute, state: .down, isRepeat: true, modifiers: [])
    let muteUp = VolumeKeyEvent(keyCode: VolumeKeyEvent.keyMute, state: .up, isRepeat: false, modifiers: [])
    try expectEqual(policy.decide(event: muteDown, shouldCapture: true), .consume(.mute))
    try expectEqual(policy.decide(event: muteRepeat, shouldCapture: true), .consume(nil))
    try expectEqual(policy.decide(event: muteUp, shouldCapture: true), .consume(nil))
}

runTest("按住 Option 剥离标志透传系统音量，松开 Option 后 keyUp 仍配对剥离") {
    var policy = VolumeKeyPolicy()
    let down = VolumeKeyEvent(keyCode: VolumeKeyEvent.keySoundDown, state: .down, isRepeat: false, modifiers: [.option])
    let upWithoutOption = VolumeKeyEvent(keyCode: VolumeKeyEvent.keySoundDown, state: .up, isRepeat: false, modifiers: [])
    try expectEqual(policy.decide(event: down, shouldCapture: true), .passThroughStrippingOption)
    try expectEqual(policy.decide(event: upWithoutOption, shouldCapture: true), .passThroughStrippingOption)
}

runTest("Shift+Option、Command、Control 组合键原样放行") {
    var policy = VolumeKeyPolicy()
    for mods: VolumeKeyModifiers in [[.shift, .option], [.command], [.control]] {
        let down = VolumeKeyEvent(keyCode: VolumeKeyEvent.keySoundUp, state: .down, isRepeat: false, modifiers: mods)
        try expectEqual(policy.decide(event: down, shouldCapture: true), .passThrough)
    }
}

runTest("按键途中设备掉线，仍正确吞掉匹配的 keyUp 避免泄漏") {
    var policy = VolumeKeyPolicy()
    let down = VolumeKeyEvent(keyCode: VolumeKeyEvent.keySoundUp, state: .down, isRepeat: false, modifiers: [])
    let up = VolumeKeyEvent(keyCode: VolumeKeyEvent.keySoundUp, state: .up, isRepeat: false, modifiers: [])
    try expectEqual(policy.decide(event: down, shouldCapture: true), .consume(.volumeUp(isRepeat: false)))
    try expectEqual(policy.decide(event: up, shouldCapture: false), .consume(nil))
}

runTest("非音量媒体键原样放行") {
    var policy = VolumeKeyPolicy()
    let brightnessUp = VolumeKeyEvent(keyCode: 2, state: .down, isRepeat: false, modifiers: [])
    try expectEqual(policy.decide(event: brightnessUp, shouldCapture: true), .passThrough)
}

// MARK: - 5. VolumeSyncQueue

print("VolumeSyncQueue:")
runTest("纯停手防抖：持续连按期间不发中间值，停手后一步到位直写最终目标") {
    let lock = NSLock()
    var directWrites: [Int] = []
    var queryCount = 0
    let settled = DispatchSemaphore(value: 0)
    var settledValue: Int? = -999

    let backend = VolumeSyncBackend(
        setDirect: { target in
            lock.lock(); directWrites.append(target); lock.unlock()
        },
        queryVolume: {
            lock.lock()
            queryCount += 1
            let latest = directWrites.last ?? 0
            lock.unlock()
            return (latest, 100)
        },
        stepByKeyEvent: { _ in },
        sleep: { Thread.sleep(forTimeInterval: $0) }
    )
    let timing = VolumeSyncTiming(verifyAttempts: 3, verifyWaitStep: 0.002, verifyWaitStepsPerAttempt: 3, fallbackSettleWait: 0.005)
    let cbQueue = DispatchQueue(label: "test.cb.coalesce")
    let queue = VolumeSyncQueue(backend: backend, timing: timing, workerQueue: DispatchQueue(label: "test.worker.coalesce"), callbackQueue: cbQueue)
    queue.onSettled = { corrected in
        settledValue = corrected
        settled.signal()
    }

    // 模拟 5 次持续连按（每次间隔 20ms，远小于 150ms 防抖窗口），期间应一次都不发
    for value in [9, 11, 13, 15, 20] {
        cbQueue.sync { queue.enqueue(target: value, debounce: 0.15) }
        Thread.sleep(forTimeInterval: 0.02)
    }
    lock.lock()
    let midBurstWrites = directWrites
    lock.unlock()
    try expectEqual(midBurstWrites, [], "should not send intermediate values while still tapping")

    try expect(settled.wait(timeout: .now() + 1.5) == .success, "should settle after stop")
    lock.lock()
    let writes = directWrites
    let queries = queryCount
    lock.unlock()
    try expectEqual(writes, [20], "should send exactly one direct write to final target 20")
    try expectEqual(queries, 1)
    try expectEqual(settledValue, nil)
}

runTest("慢直写回归：app_process 延迟生效时不误触发 keyevent 导致音量二次叠加") {
    let lock = NSLock()
    var deviceVol = 3
    var pendingDirectTarget: Int?
    var queryCount = 0
    var keySteps: [Int] = []
    let settled = DispatchSemaphore(value: 0)
    var settledValue: Int? = -999

    let backend = VolumeSyncBackend(
        setDirect: { target in
            lock.lock(); pendingDirectTarget = target; lock.unlock()
        },
        queryVolume: {
            lock.lock(); defer { lock.unlock() }
            queryCount += 1
            // 确定性模拟设备端 app_process 异步延迟：第 1 次校验时尚未落地（仍为旧值 3），第 2 次校验时已生效
            if queryCount >= 2, let landed = pendingDirectTarget {
                deviceVol = landed
                pendingDirectTarget = nil
            }
            return (deviceVol, 100)
        },
        stepByKeyEvent: { step in
            lock.lock()
            keySteps.append(step)
            deviceVol += step
            lock.unlock()
        },
        sleep: { _ in }
    )
    let timing = VolumeSyncTiming(verifyAttempts: 3, verifyWaitStep: 0.001, verifyWaitStepsPerAttempt: 2, fallbackSettleWait: 0.001)
    let cbQueue = DispatchQueue(label: "test.cb.slowdirect")
    let queue = VolumeSyncQueue(backend: backend, timing: timing, workerQueue: DispatchQueue(label: "test.worker.slowdirect"), callbackQueue: cbQueue)
    queue.onSettled = { corrected in
        settledValue = corrected
        settled.signal()
    }

    cbQueue.sync { queue.enqueue(target: 15, debounce: 0) }
    try expect(settled.wait(timeout: .now() + 1.0) == .success, "should settle after slow VolDirect lands")
    lock.lock()
    let finalVol = deviceVol
    let steps = keySteps
    let queries = queryCount
    lock.unlock()
    try expectEqual(steps, [], "must NOT trigger keyevent fallback while VolDirect is still landing")
    try expectEqual(finalVol, 15, "monitor volume must stay at exact target 15")
    try expectEqual(queries, 2, "should verify twice before matching target")
    try expectEqual(settledValue, nil)
}

runTest("执行中再按键：打断旧校验等待并等待新一轮停手缓冲后只发最终值") {
    let lock = NSLock()
    var directWrites: [Int] = []
    var keySteps: [Int] = []
    let firstStarted = DispatchSemaphore(value: 0)
    let allowFirstFinish = DispatchSemaphore(value: 0)
    let settled = DispatchSemaphore(value: 0)

    let backend = VolumeSyncBackend(
        setDirect: { target in
            lock.lock()
            let isFirst = directWrites.isEmpty
            directWrites.append(target)
            lock.unlock()
            if isFirst {
                firstStarted.signal()
                _ = allowFirstFinish.wait(timeout: .now() + 1.0)
            }
        },
        queryVolume: {
            lock.lock(); defer { lock.unlock() }
            return (directWrites.last ?? 0, 100)
        },
        stepByKeyEvent: { step in
            lock.lock(); keySteps.append(step); lock.unlock()
        },
        sleep: { Thread.sleep(forTimeInterval: $0) }
    )
    let timing = VolumeSyncTiming(verifyAttempts: 3, verifyWaitStep: 0.002, verifyWaitStepsPerAttempt: 3, fallbackSettleWait: 0.005)
    let cbQueue = DispatchQueue(label: "test.cb.inflight")
    let queue = VolumeSyncQueue(backend: backend, timing: timing, workerQueue: DispatchQueue(label: "test.worker.inflight"), callbackQueue: cbQueue)
    queue.onSettled = { _ in settled.signal() }

    cbQueue.sync { queue.enqueue(target: 20, debounce: 0) }
    try expect(firstStarted.wait(timeout: .now() + 1.0) == .success, "first write should start")

    // 第一笔执行期间继续连按 3 次，应只等新一轮停手缓冲结束后发最终 45
    cbQueue.sync {
        queue.enqueue(target: 25, debounce: 0.05)
        queue.enqueue(target: 35, debounce: 0.05)
        queue.enqueue(target: 45, debounce: 0.05)
    }
    allowFirstFinish.signal()

    try expect(settled.wait(timeout: .now() + 1.0) == .success, "should settle after chasing latest")
    lock.lock()
    let writes = directWrites
    let steps = keySteps
    lock.unlock()
    try expectEqual(writes, [20, 45], "should skip intermediate values 25 and 35")
    try expectEqual(steps, [], "should not trigger fallback for superseded write")
}

runTest("多轮校验后直写仍未生效时自动走 keyevent 回退并回传真实校准值") {
    let lock = NSLock()
    var deviceVol = 10
    var keySteps: [Int] = []
    let settled = DispatchSemaphore(value: 0)
    var settledValue: Int?

    let backend = VolumeSyncBackend(
        setDirect: { _ in
            // 模拟 VolDirect 彻底未生效，deviceVol 保持不变
        },
        queryVolume: {
            lock.lock(); defer { lock.unlock() }
            return (deviceVol, 100)
        },
        stepByKeyEvent: { step in
            lock.lock()
            keySteps.append(step)
            deviceVol += step - 1 // 模拟设备端实际少步进 1 格，检验回传校准值
            lock.unlock()
        },
        sleep: { Thread.sleep(forTimeInterval: $0) }
    )
    let timing = VolumeSyncTiming(verifyAttempts: 2, verifyWaitStep: 0.002, verifyWaitStepsPerAttempt: 2, fallbackSettleWait: 0.005)
    let cbQueue = DispatchQueue(label: "test.cb.fallback")
    let queue = VolumeSyncQueue(backend: backend, timing: timing, workerQueue: DispatchQueue(label: "test.worker.fallback"), callbackQueue: cbQueue)
    queue.onSettled = { corrected in
        settledValue = corrected
        settled.signal()
    }

    cbQueue.sync { queue.enqueue(target: 18, debounce: 0) }
    try expect(settled.wait(timeout: .now() + 1.0) == .success, "fallback should settle")
    try expectEqual(keySteps, [8], "fallback should send delta +8")
    try expectEqual(settledValue, 17, "should report actual verified volume back to state")
}

print("BleProtocol:")
runTest("编码蓝牙命令，以单个换行符收尾") {
    let commands: [(BleProtocol.Command, String)] = [
        (.auth("令牌 ' \""), "AUTH 令牌 ' \"\n"),
        (.state, "STATE\n"), (.source(29), "SOURCE 29\n"), (.volume(0), "VOLUME 0\n"),
        (.mute, "MUTE\n"), (.backlight(100), "BACKLIGHT 100\n"), (.ping, "PING\n"),
        (.wake, "WAKE\n"),
    ]
    for (command, expected) in commands {
        try expectEqual(try command.encode(), Data(expected.utf8))
    }
}

runTest("拒绝多行 Token、无效输入和长度达到 120 字节的命令") {
    let maximumToken = "令" + String(repeating: "x", count: 110)
    try expectEqual(try BleProtocol.Command.auth(maximumToken).encode().count, 119)
    for command in [BleProtocol.Command.auth(maximumToken + "x"), .auth(""), .auth("bad\nSTATE"),
                    .auth("bad\r"), .source(25), .volume(101), .backlight(0)] {
        try expect((try? command.encode()) == nil, "invalid command should be rejected")
    }
}

runTest("通知拆包支持 UTF-8 跨包、连续多行和未完成行") {
    var buffer = BleProtocol.LineBuffer()
    let first = Data(#"{"ok":false,"cmd":"AUTH","err":"令牌"}"#.utf8)
    let second = Data(#"{"ok":true,"cmd":"PING"}"#.utf8)
    let split = first.firstIndex(where: { $0 >= 128 })! + 1
    try expectEqual(try buffer.append(first.prefix(split)), [])
    try expectEqual(try buffer.append(first.suffix(from: split) + Data([10]) + second + Data([10, 123])),
                    [first, second])
    try expectEqual(try buffer.append(Data([125, 10])), [Data("{}".utf8)])
    try expect((try? buffer.append(Data(repeating: 65, count: 513))) == nil, "oversized line")
    try expectEqual(try buffer.append(second + Data([10])), [second])
}

runTest("解析完整状态与鉴权失败，拒绝不合协议的应答") {
    let state = try BleProtocol.Response.decode(Data(
        #"{"ok":true,"cmd":"STATE","source":29,"volume":24,"volumeMax":100,"muted":false,"backlight":65}"#.utf8
    ))
    try expectEqual(state.cmd, .state)
    try expectEqual(state.source, 29)
    try expectEqual(state.volume, 24)
    try expectEqual(state.volumeMax, 100)
    try expectEqual(state.muted, false)
    try expectEqual(state.backlight, 65)
    try expectEqual(state.canWake, nil)
    let wakeCapable = try BleProtocol.Response.decode(Data(#"{"ok":true,"cmd":"STATE","canWake":true}"#.utf8))
    try expectEqual(wakeCapable.canWake, true)
    let woke = try BleProtocol.Response.decode(Data(#"{"ok":true,"cmd":"WAKE"}"#.utf8))
    try expectEqual(woke.cmd, .wake)
    let denied = try BleProtocol.Response.decode(Data(#"{"ok":false,"cmd":"AUTH","err":"unauthorized"}"#.utf8))
    try expectEqual(denied.ok, false)
    try expectEqual(denied.err, "unauthorized")
    for malformed in [#"{"ok":true,"cmd":"SHELL"}"#, #"{"ok":false,"cmd":"AUTH"}"#,
                      #"{"ok":true,"cmd":"STATE","volume":101}"#, #"[1,2,3]"#] {
        try expect((try? BleProtocol.Response.decode(Data(malformed.utf8))) == nil, "invalid response")
    }
}

runTest("蓝牙音量队列使用指令应答校准，取消时丢弃尚未发送的值") {
    let callbacks = DispatchQueue(label: "test.cb.ble-volume")
    let settled = DispatchSemaphore(value: 0)
    var writes: [Int] = []
    var reply: ((Int?) -> Void)?
    var corrected: Int?
    let queue = VolumeSyncQueue(writeVerified: { target, done in
        writes.append(target)
        reply = done
    }, callbackQueue: callbacks)
    queue.onSettled = { value in
        corrected = value
        settled.signal()
    }
    try callbacks.sync {
        queue.enqueue(target: 20, debounce: 0)
        queue.enqueue(target: 23, debounce: 0)
        queue.enqueue(target: 26, debounce: 0)
        try expectEqual(writes, [20])
        reply?(20)
        try expectEqual(writes, [20, 26])
        reply?(25)
    }
    try expect(settled.wait(timeout: .now() + 1) == .success, "latest write should settle")
    try callbacks.sync {
        try expectEqual(corrected, 25)
        queue.enqueue(target: 27, debounce: 0.01)
        queue.cancel()
        try expect(!queue.isBusy, "cancel should clear pending writes")
    }
}

print("")
if failedTests == 0 {
    print("✅ 全部 \(totalTests) 项 macOS 核心测试通过")
    exit(0)
} else {
    fputs("❌ \(failedTests)/\(totalTests) 项测试失败\n", stderr)
    exit(1)
}
