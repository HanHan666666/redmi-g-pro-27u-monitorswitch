import Foundation

// MARK: - MTK 寄存器通道（背光等真正生效的硬件写入）

enum Mtk {
    static let cacheDir = "/data/data/mitv.service/cache"
    static let jarPath = cacheDir + "/MtkDirectTool.jar"

    /// 部署内嵌的 MtkDirectTool.jar（Mimonitor_Toolbox，MIT）：
    /// 先 push 到 /sdcard，再借 TvService 系统权限复制进 mitv.service 私有目录
    static func deployJar() -> Bool {
        guard let local = Bundle.main.url(forResource: "MtkDirectTool", withExtension: "jar")?.path,
              Adb.push(local, "/sdcard/MtkDirectTool.jar") else { return false }
        Adb.tvServiceRun(["cp", "/sdcard/MtkDirectTool.jar", jarPath])
        return true
    }

    /// 寄存器直写背光（真正让屏幕变化的一步）
    @discardableResult
    static func setBacklight(_ value: Int) -> String? {
        Adb.tvServiceRun([
            "CLASSPATH=\(jarPath)", "/system/bin/app_process", cacheDir,
            "MtkDirectTool", "set", "g_disp__disp_back_light", "\(value)", "3",
        ])
    }

    /// 经 logcat 读寄存器当前值（输出约定：RESULT: GET key = value）
    static func readBacklight() -> Int? {
        _ = Adb.shell("logcat -c")
        Adb.tvServiceRun([
            "CLASSPATH=\(jarPath)", "/system/bin/app_process", cacheDir,
            "MtkDirectTool", "get", "g_disp__disp_back_light",
        ])
        Thread.sleep(forTimeInterval: 1.0)
        let log = Adb.shell("logcat -d | grep 'GET g_disp__disp_back_light' | tail -1") ?? ""
        guard let range = log.range(of: "= ") else { return nil }
        return Int(log[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// 刷新画质管线，让寄存器改动立即生效
    static func refreshPQ() {
        _ = Adb.shell("am broadcast -a com.xiaomi.mitv.action.PIC_MODE_CHANGED --ei picmode 7")
    }
}

// MARK: - 音量直写通道（与小爱同学同一条 AudioManager 路径，瞬时一步到位）

enum VolDirect {
    static let jarPath = Mtk.cacheDir + "/VolDirectTool.jar"

    /// 部署自研直写工具：同样走 push + TvService cp
    static func deployJar() -> Bool {
        guard let local = Bundle.main.url(forResource: "VolDirectTool", withExtension: "jar")?.path,
              Adb.push(local, "/sdcard/VolDirectTool.jar") else { return false }
        Adb.tvServiceRun(["cp", "/sdcard/VolDirectTool.jar", jarPath])
        return true
    }

    /// 直写音量（STREAM_MUSIC）；返回 nil 表示 adb 层失败
    @discardableResult
    static func set(_ value: Int) -> String? {
        Adb.tvServiceRun([
            "CLASSPATH=\(jarPath)", "/system/bin/app_process", Mtk.cacheDir,
            "VolDirectTool", "set", "3", "\(value)",
        ])
    }
}

// MARK: - 设备音量解析与回退步进

enum DeviceVolume {
    /// 解析 "[V] volume is 18 in range [0..100]"
    static func parse(_ output: String) -> (value: Int, max: Int)? {
        let regex = try? NSRegularExpression(pattern: "volume is (\\d+) in range \\[0\\.\\.(\\d+)\\]")
        guard
            let match = regex?.firstMatch(in: output, range: NSRange(output.startIndex..., in: output)),
            let valueRange = Range(match.range(at: 1), in: output),
            let maxRange = Range(match.range(at: 2), in: output)
        else { return nil }
        return (Int(output[valueRange]) ?? 0, Int(output[maxRange]) ?? 100)
    }

    static func query() -> (value: Int, max: Int)? {
        guard let output = Adb.shell("cmd media_session volume --stream 3 --get") else { return nil }
        return parse(output)
    }

    /// 回退通道：一次 adb shell 连发 |step| 个音量 keyevent（24=VOLUME_UP, 25=VOLUME_DOWN）
    static func stepByKeyEvent(_ step: Int) {
        guard step != 0 else { return }
        let keycode = step > 0 ? "24" : "25"
        let repeats = Array(repeating: keycode, count: min(abs(step), 200)).joined(separator: " ")
        _ = Adb.exec(["shell", "input keyevent \(repeats)"], timeout: 15)
    }
}
