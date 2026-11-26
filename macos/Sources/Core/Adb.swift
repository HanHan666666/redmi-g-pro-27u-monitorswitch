import Foundation

/// 管道数据收集器：readabilityHandler 多线程回调安全累积
private final class PipeCollector {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        lock.unlock()
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return String(data: data, encoding: .utf8) ?? ""
    }
}

final class Adb {
    private static var cachedBinary: String?

    static func binary() -> String? {
        if let cached = cachedBinary { return cached }
        let candidates = [
            "/opt/homebrew/bin/adb",
            "/usr/local/bin/adb",
            NSHomeDirectory() + "/Library/Android/sdk/platform-tools/adb",
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            cachedBinary = path
            return path
        }
        let which = run("/bin/zsh", ["-lc", "command -v adb"])
        if which.code == 0,
           !which.out.isEmpty,
           FileManager.default.isExecutableFile(atPath: which.out) {
            cachedBinary = which.out
            return which.out
        }
        return nil
    }

    /// 所有设备 I/O 串行执行：长指令（音量连发可达数秒）不会与轮询/其他写入交错
    private static let ioQueue = DispatchQueue(label: "monitorswitch.adb.io", qos: .userInitiated)

    private static func run(_ path: String, _ args: [String], timeout: TimeInterval = 3) -> (code: Int32, out: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        // 后台持续排空两个管道：子进程写满 64KB 缓冲会阻塞在 write 上导致永久死锁
        let out = PipeCollector()
        let err = PipeCollector()
        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            out.append(chunk)
            if chunk.isEmpty { handle.readabilityHandler = nil }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            err.append(chunk)
            if chunk.isEmpty { handle.readabilityHandler = nil }
        }

        do {
            try process.run()
        } catch {
            return (-1, "")
        }
        // 超时强杀：adb 碰上网络抖动可能无限挂起，绝不能拖死调用线程
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            process.terminate()
            Thread.sleep(forTimeInterval: 0.3)
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            return (-1, "")
        }
        Thread.sleep(forTimeInterval: 0.05) // 留时间给 handler 刷完残余数据
        let text = out.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return (process.terminationStatus, text)
    }

    /// adb -s <addr> ...；未配置地址或找不到 adb 返回 nil
    static func exec(_ args: [String], timeout: TimeInterval = 3) -> (code: Int32, out: String)? {
        guard let bin = binary(), let address = Config.deviceAddress else { return nil }
        var result: (code: Int32, out: String)?
        ioQueue.sync { result = run(bin, ["-s", address] + args, timeout: timeout) }
        return result
    }

    static func connect() -> Bool {
        guard let bin = binary(), let address = Config.deviceAddress else { return false }
        var ok = false
        ioQueue.sync {
            _ = run(bin, ["connect", address])
            ok = run(bin, ["-s", address, "get-state"]).out == "device"
        }
        return ok
    }

    static func shell(_ command: String, timeout: TimeInterval = 3) -> String? {
        exec(["shell", command], timeout: timeout)?.out
    }

    static func push(_ localPath: String, _ remotePath: String) -> Bool {
        guard let bin = binary(), let address = Config.deviceAddress else { return false }
        var code: Int32 = -1
        ioQueue.sync { code = run(bin, ["-s", address, "push", localPath, remotePath], timeout: 10).code }
        return code == 0
    }

    /// 借 TvService（系统权限）执行命令。parts 中的空格以字面量 ${IFS} 编码，
    /// 由设备端 sh -c eval 展开——这是 TvService runSystemCommand 的调用约定
    /// （提取自 Mimonitor_Toolbox adb.py，勿改成真实空格，会静默失败）。
    @discardableResult
    static func tvServiceRun(_ parts: [String]) -> String? {
        let encoded = parts.map { "\\${IFS}\($0)" }.joined()
        return shell("service call TvService 3 s16 \"sh -c eval\(encoded)\"")
    }
}
