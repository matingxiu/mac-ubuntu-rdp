import Foundation

/// 日志级别
enum LogLevel: String {
    case debug = "DEBUG"
    case info = "INFO"
    case warn = "WARN"
    case error = "ERROR"
}

/// 线程安全的文件日志器
final class Logger {
    static let shared = Logger()

    static let logDirectory: URL = {
        let home = NSHomeDirectory()
        let dir = (home as NSString).appendingPathComponent("Library/Logs/ubuntu-rdp")
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return URL(fileURLWithPath: dir)
    }()

    private let logFile: String
    private let queue = DispatchQueue(label: "com.mtx.ubuntu-rdp.logger")
    private let dateFormatter: ISO8601DateFormatter
    private var fileHandle: FileHandle?
    /// 当前日志文件已写入的字节数：用于运行期间实时判断是否需要轮转
    private var currentSize: UInt64 = 0

    private init() {
        logFile = (Logger.logDirectory.appendingPathComponent("app.log")).path
        dateFormatter = ISO8601DateFormatter()
        // 带本地时区偏移（如 2026-12-28T21:23:00+08:00）：UTC 时间对不上系统崩溃报告和用户口述，
        // 保留 ISO 格式是为了还能按字符串排序
        dateFormatter.formatOptions = [.withInternetDateTime]
        dateFormatter.timeZone = TimeZone.current
        openHandle()
    }

    var logFileURL: URL { URL(fileURLWithPath: logFile) }

    /// app.log 上限 2MB，超出后轮转为 app.log.1（只保留一份历史）
    private let maxLogSize: UInt64 = 2 * 1024 * 1024

    /// 打开（或重新打开）文件句柄，定位到末尾
    private func openHandle() {
        rotateIfNeeded()
        if !FileManager.default.fileExists(atPath: logFile) {
            FileManager.default.createFile(atPath: logFile, contents: nil)
        }
        fileHandle = try? FileHandle(forWritingTo: URL(fileURLWithPath: logFile))
        fileHandle?.seekToEndOfFile()
        currentSize = Self.fileSize(logFile)
    }

    private static func fileSize(_ path: String) -> UInt64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attrs[.size] as? UInt64 else { return 0 }
        return size
    }

    private func rotateIfNeeded() {
        guard Self.fileSize(logFile) > maxLogSize else { return }
        let backup = logFile + ".1"
        try? FileManager.default.removeItem(atPath: backup)
        try? FileManager.default.moveItem(atPath: logFile, toPath: backup)
    }

    /// 运行期间轮转（必须在 queue 内调用）：关句柄 → 移动 → 重新打开
    private func rotateNow() {
        try? fileHandle?.synchronize()
        try? fileHandle?.close()
        fileHandle = nil
        let backup = logFile + ".1"
        try? FileManager.default.removeItem(atPath: backup)
        try? FileManager.default.moveItem(atPath: logFile, toPath: backup)
        currentSize = 0
        openHandle()
    }

    func log(_ level: LogLevel, _ message: String, file: String = #file, line: Int = #line) {
        let fileName = (file as NSString).lastPathComponent
        let lineNo = line
        // 时间格式化必须在串行队列内做：DateFormatter 类不是线程安全的，
        // 而 log() 会被连接回调等多线程同时调用
        queue.async { [weak self] in
            guard let self = self else { return }
            let ts = self.dateFormatter.string(from: Date())
            let text = "[\(ts)] [\(level.rawValue)] [\(fileName):\(lineNo)] \(message)\n"
            guard let data = text.data(using: .utf8) else { return }
            // 若句柄失效（文件被删/轮转），重新打开
            if self.fileHandle == nil {
                self.openHandle()
            }
            // 运行期间也要轮转：只靠启动时检查的话，长期运行会把 app.log 写到无限大
            if self.currentSize + UInt64(data.count) > self.maxLogSize {
                self.rotateNow()
            }
            self.fileHandle?.write(data)
            self.currentSize += UInt64(data.count)
        }
        #if DEBUG
        Swift.print("[\(level.rawValue)] \(message)")
        #endif
    }

    func debug(_ m: String, file: String = #file, line: Int = #line) { log(.debug, m, file: file, line: line) }
    func info(_ m: String, file: String = #file, line: Int = #line) { log(.info, m, file: file, line: line) }
    func warn(_ m: String, file: String = #file, line: Int = #line) { log(.warn, m, file: file, line: line) }
    func error(_ m: String, file: String = #file, line: Int = #line) { log(.error, m, file: file, line: line) }

    /// 只读文件尾部（默认 200KB）：日志涨到 2MB 后整份读 + 整份塞进 NSTextView 会明显卡主线程
    func readTail(maxBytes: Int = 200_000) -> String {
        Self.tail(logFile, maxBytes: maxBytes)
    }

    /// 读取任意日志文件尾部，超大时加一行说明，避免用户以为日志"丢了"
    static func tail(_ path: String, maxBytes: Int = 200_000) -> String {
        let size = fileSize(path)
        guard size > UInt64(maxBytes), let fh = FileHandle(forReadingAtPath: path) else {
            return lossyText(path)
        }
        defer { try? fh.close() }
        try? fh.seek(toOffset: size - UInt64(maxBytes))
        let data = fh.readDataToEndOfFile()
        let text = String(decoding: data, as: UTF8.self)
        return "…（文件共 \(size / 1024) KB，仅显示最后 \(maxBytes / 1024) KB）\n" + text
    }

    /// 容错读取：日志里只要有一个坏字节（进程被强杀、多个写入方交错等）都会让
    /// `String(contentsOfFile:encoding:.utf8)` 整体失败，表现为"日志窗口一片空白"。
    /// 这里按字节解码、坏字节替换成占位符，保证其余内容照常可读。
    static func lossyText(_ path: String) -> String {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return "" }
        let text = String(decoding: data, as: UTF8.self)   // 非法序列会被替换为 U+FFFD，不会抛错
        if text.contains("\u{FFFD}") {
            return "…（日志含无法解码的字节，已用 � 占位；不影响其余内容阅读）\n" + text
        }
        return text
    }

    /// 关闭日志文件句柄（App 退出时调用）
    func close() {
        queue.sync {
            try? fileHandle?.synchronize()
            try? fileHandle?.close()
            fileHandle = nil
        }
    }
}
