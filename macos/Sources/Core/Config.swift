import Foundation

struct SourceItem: Identifiable, Equatable {
    let id: Int
    let name: String

    static let all: [SourceItem] = [
        SourceItem(id: 29, name: "DP"),
        SourceItem(id: 23, name: "HDMI 1"),
        SourceItem(id: 24, name: "HDMI 2"),
        SourceItem(id: 30, name: "USB-C"),
    ]
}

// MARK: - 配置（全部存 UserDefaults）

enum ConnectionMode: String {
    case bluetooth
    case adb
}

enum Config {
    static let defaultBleToken = "MonitorSwitchBLE"

    private static let key = "MonitorSwitch.deviceAddress"
    private static let captureVolumeKeysKey = "MonitorSwitch.captureVolumeKeys"
    private static let connectionModeKey = "MonitorSwitch.connectionMode"
    private static let bleTokenKey = "MonitorSwitch.bleToken"
    private static let blePeripheralKey = "MonitorSwitch.blePeripheralUUID"

    static var connectionMode: ConnectionMode {
        get {
            if let value = UserDefaults.standard.string(forKey: connectionModeKey),
               let mode = ConnectionMode(rawValue: value) {
                return mode
            }
            return deviceAddress == nil ? .bluetooth : .adb
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: connectionModeKey) }
    }

    static var bleToken: String {
        get { UserDefaults.standard.string(forKey: bleTokenKey) ?? defaultBleToken }
        set { UserDefaults.standard.set(newValue, forKey: bleTokenKey) }
    }

    static var blePeripheralUUID: UUID? {
        get { UserDefaults.standard.string(forKey: blePeripheralKey).flatMap(UUID.init(uuidString:)) }
        set { UserDefaults.standard.set(newValue?.uuidString, forKey: blePeripheralKey) }
    }

    static var deviceAddress: String? {
        get { UserDefaults.standard.string(forKey: key) }
        set {
            if let newValue {
                UserDefaults.standard.set(newValue, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
    }

    static var captureVolumeKeys: Bool {
        get { UserDefaults.standard.bool(forKey: captureVolumeKeysKey) }
        set { UserDefaults.standard.set(newValue, forKey: captureVolumeKeysKey) }
    }

    /// 允许输入裸 IP，自动补 :5555
    static func normalize(_ raw: String) -> String? {
        let addr = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !addr.isEmpty, addr.contains(".") else { return nil }
        return addr.contains(":") ? addr : addr + ":5555"
    }
}
