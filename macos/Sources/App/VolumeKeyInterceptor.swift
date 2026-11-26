import AppKit
import ApplicationServices

/// 全局系统音量键拦截器（基于 CGEventTap，需辅助功能权限）。
/// 事件分类与修饰键策略完全委托给纯状态机 VolumeKeyPolicy，便于单测覆盖。
final class VolumeKeyInterceptor {
    // IOKit hidsystem 稳定常量，避免直接依赖 C 宏导入差异
    private static let nxSysDefinedType: UInt32 = 14
    private static let nxSubtypeAuxControlButtons: Int16 = 8
    private static let keyStateDown: Int32 = 0x0A
    private static let keyStateUp: Int32 = 0x0B
    // 包含设备无关 Option 与左右物理 Option 位，透传系统音量时一并剥离避免误开声音设置
    private static let optionStripMask = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x00000020 | 0x00000040)

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var policy = VolumeKeyPolicy()

    var shouldCapture: () -> Bool = { false }
    var onAction: (VolumeKeyAction) -> Void = { _ in }

    var isRunning: Bool { eventTap != nil }

    static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        if prompt {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }
        return AXIsProcessTrusted()
    }

    @discardableResult
    func start() -> Bool {
        if eventTap != nil { return true }
        guard Self.isAccessibilityTrusted(prompt: false) else { return false }

        let mask = CGEventMask(1) << Self.nxSysDefinedType
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let interceptor = Unmanaged<VolumeKeyInterceptor>.fromOpaque(userInfo).takeUnretainedValue()
            return interceptor.handleEvent(type: type, event: event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        runLoopSource = source
        return true
    }

    func stop() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        policy.reset()
    }

    deinit {
        stop()
    }

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard type.rawValue == Self.nxSysDefinedType,
              let nsEvent = NSEvent(cgEvent: event),
              nsEvent.type == .systemDefined,
              nsEvent.subtype.rawValue == Self.nxSubtypeAuxControlButtons else {
            return Unmanaged.passUnretained(event)
        }

        let keyEvent = Self.decodeEvent(nsEvent: nsEvent, flags: event.flags)
        switch policy.decide(event: keyEvent, shouldCapture: shouldCapture()) {
        case .passThrough:
            return Unmanaged.passUnretained(event)

        case .passThroughStrippingOption:
            var flags = event.flags
            flags.subtract(Self.optionStripMask)
            event.flags = flags
            return Unmanaged.passUnretained(event)

        case .consume(let action):
            if let action {
                onAction(action)
            }
            return nil
        }
    }

    private static func decodeEvent(nsEvent: NSEvent, flags: CGEventFlags) -> VolumeKeyEvent {
        let data1 = UInt32(bitPattern: Int32(truncatingIfNeeded: nsEvent.data1))
        let keyCode = Int32((data1 & 0xFFFF0000) >> 16)
        let keyFlags = data1 & 0x0000FFFF
        let rawState = Int32((keyFlags & 0xFF00) >> 8)
        let isRepeat = (keyFlags & 0x1) != 0

        let state: VolumeKeyState
        if rawState == keyStateDown {
            state = .down
        } else if rawState == keyStateUp {
            state = .up
        } else {
            state = .other
        }

        // 仅提取用户主动按下的修饰键，忽略 Fn / CapsLock 等状态位
        var modifiers: VolumeKeyModifiers = []
        if flags.contains(.maskAlternate) { modifiers.insert(.option) }
        if flags.contains(.maskShift) { modifiers.insert(.shift) }
        if flags.contains(.maskCommand) { modifiers.insert(.command) }
        if flags.contains(.maskControl) { modifiers.insert(.control) }

        return VolumeKeyEvent(
            keyCode: keyCode,
            state: state,
            isRepeat: isRepeat,
            modifiers: modifiers
        )
    }
}
