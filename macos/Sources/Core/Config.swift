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

enum Config {
    private static let key = "MonitorSwitch.deviceAddress"
    private static let captureVolumeKeysKey = "MonitorSwitch.captureVolumeKeys"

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
