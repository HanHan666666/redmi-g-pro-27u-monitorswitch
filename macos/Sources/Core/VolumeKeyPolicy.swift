import Foundation

enum VolumeKeyStatus: Equatable {
    case off, needsAccess, unavailable, active

    static func resolve(enabled: Bool, hasAccess: @autoclosure () -> Bool, start: () -> Bool) -> Self {
        guard enabled else { return .off }
        guard hasAccess() else { return .needsAccess }
        return start() ? .active : .unavailable
    }
}

enum VolumeKeyAction: Equatable {
    case volumeUp(isRepeat: Bool)
    case volumeDown(isRepeat: Bool)
    case mute
}

struct VolumeKeyModifiers: OptionSet, Equatable {
    let rawValue: UInt8

    static let option = VolumeKeyModifiers(rawValue: 1 << 0)
    static let shift = VolumeKeyModifiers(rawValue: 1 << 1)
    static let command = VolumeKeyModifiers(rawValue: 1 << 2)
    static let control = VolumeKeyModifiers(rawValue: 1 << 3)
}

enum VolumeKeyState: Equatable {
    case down
    case up
    case other
}

struct VolumeKeyEvent: Equatable {
    static let keySoundUp: Int32 = 0
    static let keySoundDown: Int32 = 1
    static let keyMute: Int32 = 7

    let keyCode: Int32
    let state: VolumeKeyState
    let isRepeat: Bool
    let modifiers: VolumeKeyModifiers

    var isSupportedVolumeKey: Bool {
        keyCode == Self.keySoundUp || keyCode == Self.keySoundDown || keyCode == Self.keyMute
    }
}

enum VolumeKeyDecision: Equatable {
    case passThrough
    case passThroughStrippingOption
    case consume(VolumeKeyAction?)
}

/// 音量键拦截纯状态机：决定每个媒体键事件应放行、剥离 Option 后放行给系统，还是消费并派发动作。
/// 内部配对追踪 keyDown / keyUp，避免按键中途切换在线状态或松开 Option 时泄漏悬空的 keyUp。
struct VolumeKeyPolicy {
    private var consumedKeys = Set<Int32>()
    private var optionPassedKeys = Set<Int32>()

    mutating func decide(event: VolumeKeyEvent, shouldCapture: Bool) -> VolumeKeyDecision {
        guard event.isSupportedVolumeKey else { return .passThrough }

        switch event.state {
        case .up:
            if consumedKeys.remove(event.keyCode) != nil {
                return .consume(nil)
            }
            if optionPassedKeys.remove(event.keyCode) != nil {
                return .passThroughStrippingOption
            }
            return .passThrough

        case .other:
            return .passThrough

        case .down:
            // 显示器离线或开关关闭时直接放行给系统
            guard shouldCapture else {
                consumedKeys.remove(event.keyCode)
                optionPassedKeys.remove(event.keyCode)
                return .passThrough
            }

            // 按住 ⌥ Option 临时调节系统音量：剥离 Option 标志再放行，避免系统打开「声音设置」
            if event.modifiers == .option {
                consumedKeys.remove(event.keyCode)
                optionPassedKeys.insert(event.keyCode)
                return .passThroughStrippingOption
            }

            // ⇧⌥ 放行给系统原生 1/4 格微调；⌘/⌃ 组合键不劫持
            if event.modifiers.contains(.option)
                || event.modifiers.contains(.command)
                || event.modifiers.contains(.control) {
                consumedKeys.remove(event.keyCode)
                optionPassedKeys.remove(event.keyCode)
                return .passThrough
            }

            // 命中并吞掉事件，交由 MonitorSwitch 处理
            optionPassedKeys.remove(event.keyCode)
            consumedKeys.insert(event.keyCode)

            switch event.keyCode {
            case VolumeKeyEvent.keySoundUp:
                return .consume(.volumeUp(isRepeat: event.isRepeat))
            case VolumeKeyEvent.keySoundDown:
                return .consume(.volumeDown(isRepeat: event.isRepeat))
            case VolumeKeyEvent.keyMute:
                return .consume(event.isRepeat ? nil : .mute)
            default:
                return .passThrough
            }
        }
    }

    mutating func reset() {
        consumedKeys.removeAll()
        optionPassedKeys.removeAll()
    }
}
