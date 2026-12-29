import Cocoa
import CryptoKit

/// 内置日志查看器：查看应用日志 / 连接日志，并导出诊断包
final class LogViewerController: NSWindowController, NSSearchFieldDelegate, NSWindowDelegate {

    private let textView = NSTextView()
    private let sourcePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let statusLabel = NSTextField(labelWithString: "")
    private let searchField = NSSearchField()
    private let autoRefreshButton = NSButton(checkboxWithTitle: "自动刷新", target: nil, action: nil)
    private var refreshTimer: Timer?
    private let serverId: String?
    /// 供上层判断已打开的日志窗口对应哪台服务器
    var boundServerId: String? { serverId }

    init(serverId: String?) {
        self.serverId = serverId
        let rect = NSRect(x: 0, y: 0, width: 780, height: 540)
        let win = NSWindow(contentRect: rect,
                           styleMask: [.titled, .closable, .resizable],
                           backing: .buffered, defer: false)
        win.title = "日志"
        win.minSize = NSSize(width: 520, height: 320)
        win.center()
        super.init(window: win)
        win.delegate = self
        buildUI()
        reload()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 关窗时停掉自动刷新，避免定时器继续跑
    func windowWillClose(_ notification: Notification) {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    // MARK: - UI

    private func buildUI() {
        guard let cv = window?.contentView else { return }

        sourcePopup.addItems(withTitles: ["应用日志", "连接日志"])
        sourcePopup.target = self
        sourcePopup.action = #selector(sourceChanged)

        let reveal = NSButton(title: "在 Finder 中显示", target: self, action: #selector(revealInFinder))
        let refresh = NSButton(title: "刷新", target: self, action: #selector(reload))
        let export = NSButton(title: "导出诊断包…", target: self, action: #selector(exportBundle))
        export.bezelColor = NSColor(srgbRed: 0.91, green: 0.33, blue: 0.13, alpha: 1)
        export.contentTintColor = .white

        // 搜索：排障时按关键字（ERRCONNECT、服务器名等）过滤，不用肉眼翻几千行
        searchField.placeholderString = "过滤关键字"
        searchField.delegate = self
        searchField.controlSize = .small
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.widthAnchor.constraint(equalToConstant: 180).isActive = true

        autoRefreshButton.title = "自动刷新"
        autoRefreshButton.setButtonType(.switch)
        autoRefreshButton.target = self
        autoRefreshButton.action = #selector(toggleAutoRefresh)
        autoRefreshButton.controlSize = .small

        let bar = NSStackView(views: [sourcePopup, searchField, NSView(),
                                      autoRefreshButton, reveal, refresh, export])
        bar.orientation = .horizontal
        bar.spacing = 8
        bar.translatesAutoresizingMaskIntoConstraints = false

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        textView.isEditable = false
        textView.isRichText = false
        textView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        scroll.documentView = textView

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        cv.addSubview(bar)
        cv.addSubview(scroll)
        cv.addSubview(statusLabel)

        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: cv.topAnchor, constant: 12),
            bar.leadingAnchor.constraint(equalTo: cv.leadingAnchor, constant: 12),
            bar.trailingAnchor.constraint(equalTo: cv.trailingAnchor, constant: -12),

            scroll.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: cv.leadingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: cv.trailingAnchor, constant: -12),
            scroll.bottomAnchor.constraint(equalTo: statusLabel.topAnchor, constant: -6),

            statusLabel.leadingAnchor.constraint(equalTo: cv.leadingAnchor, constant: 12),
            statusLabel.trailingAnchor.constraint(equalTo: cv.trailingAnchor, constant: -12),
            statusLabel.bottomAnchor.constraint(equalTo: cv.bottomAnchor, constant: -8),
        ])
    }

    // MARK: - 动作

    @objc private func sourceChanged() {
        reload()
    }

    @objc private func reload() {
        let raw: String
        if sourcePopup.indexOfSelectedItem == 0 {
            raw = Logger.shared.readTail()
        } else {
            raw = ConnectionManager.shared.readFreeRDPLog(serverId: serverId)
        }

        let keyword = searchField.stringValue.trimmingCharacters(in: .whitespaces)
        var shown = raw
        var matched = 0
        if !keyword.isEmpty, !raw.isEmpty {
            let hits = raw.split(separator: "\n", omittingEmptySubsequences: false)
                .filter { $0.localizedCaseInsensitiveContains(keyword) }
            matched = hits.count
            shown = hits.joined(separator: "\n")
        }

        if raw.isEmpty {
            textView.string = sourcePopup.indexOfSelectedItem == 0
                ? "（暂无日志）"
                : "（这台服务器还没有连接日志）"
        } else if !keyword.isEmpty, shown.isEmpty {
            textView.string = "（没有包含「\(keyword)」的行）"
        } else {
            textView.string = shown
        }
        textView.scrollToEndOfDocument(nil)
        var status = "\(shown.count) 字符"
        if !keyword.isEmpty { status += " · 匹配 \(matched) 行" }
        status += " · \(Self.timeFormatter.string(from: Date())) 更新"
        statusLabel.stringValue = status
    }

    func controlTextDidChange(_ obj: Notification) {
        reload()
    }

    @objc private func toggleAutoRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        guard autoRefreshButton.state == .on else { return }
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.reload()
        }
    }

    @objc private func revealInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([
            Logger.shared.logFileURL,
            ConnectionManager.shared.freerdpLogURL,
        ])
    }

    @objc private func exportBundle() {
        let panel = NSSavePanel()
        panel.title = "导出诊断包"
        panel.nameFieldStringValue = "ubuntu-rdp-diagnostic.zip"
        panel.allowedContentTypes = [.zip]
        guard panel.runModal() == .OK, let url = panel.url else { return }

        if let error = Diagnostics.export(to: url) {
            let a = NSAlert()
            a.messageText = "导出失败"
            a.informativeText = error
            a.alertStyle = .warning
            a.runModal()
        } else {
            statusLabel.stringValue = "已导出：\(url.path)"
        }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}

// MARK: - 诊断包

/// 把日志、脱敏后的配置和系统信息打包成 zip，便于排障
enum Diagnostics {

    /// 返回 nil 表示成功，否则返回错误描述
    static func export(to url: URL) -> String? {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("ubuntu-rdp-diag-\(UUID().uuidString)")
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            return "无法创建临时目录：\(error.localizedDescription)"
        }
        defer { try? fm.removeItem(at: dir) }

        // 1. 应用日志
        copy(Logger.shared.logFileURL, to: dir, as: "app.log")
        // 2. 连接日志与运行脚本（最近若干份）
        let logs = (try? fm.contentsOfDirectory(at: Logger.logDirectory,
                                                includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let recent = logs
            .filter { $0.lastPathComponent.hasPrefix("freerdp_") || $0.lastPathComponent.hasPrefix("runner_") }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                return da > db
            }
            .prefix(10)
        for item in recent {
            copy(item, to: dir, as: item.lastPathComponent)
        }
        // 3. 脱敏后的配置
        writeSanitizedConfig(to: dir)
        // 4. 系统与版本信息
        writeSystemInfo(to: dir)

        // 5. 打包
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-r", "-q", url.path, "."]
        zip.currentDirectoryURL = dir
        do {
            try zip.run()
            zip.waitUntilExit()
        } catch {
            return "打包失败：\(error.localizedDescription)"
        }
        return zip.terminationStatus == 0 ? nil : "打包失败（zip 退出码 \(zip.terminationStatus)）"
    }

    private static func copy(_ from: URL, to dir: URL, as name: String) {
        let dst = dir.appendingPathComponent(name)
        try? FileManager.default.copyItem(at: from, to: dst)
    }

    private static func writeSanitizedConfig(to dir: URL) {
        guard let config = try? ConfigStore.shared.load() else { return }
        var sanitized = config
        sanitized.servers = config.servers.map { s in
            var copy = s
            copy.password = ""   // 密码绝不出现在诊断包里
            return copy
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        if let data = try? encoder.encode(sanitized) {
            try? data.write(to: dir.appendingPathComponent("servers.sanitized.json"))
        }
    }

    private static func writeSystemInfo(to dir: URL) {
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let info = Bundle.main.infoDictionary
        let app = (info?["CFBundleShortVersionString"] as? String) ?? "unknown"
        let buildTime = (info?["BuildTime"] as? String) ?? "unknown"
        let text = """
        OS: \(os)
        App: \(app)
        Build: \(buildTime)  MD5: \(executableMD5())
        FreeRDP: \(ConnectionManager.shared.freerdpPath)
        FreeRDP 版本: \(freerdpVersion())
        Arch: \(ProcessInfo.processInfo.machineHardwareName)
        Time: \(Date())
        """
        try? text.write(to: dir.appendingPathComponent("system.txt"), atomically: true, encoding: .utf8)
    }

    /// 现算自身可执行文件的 MD5：签名会改动二进制，构建时预生成的 MD5 与实际不符，
    /// 只有对安装后的文件现算才和 `md5` 命令结果一致，排障时才能确认"跑的是哪个包"
    private static func executableMD5() -> String {
        guard let url = Bundle.main.executableURL,
              let data = try? Data(contentsOf: url) else { return "unknown" }
        return Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// 取 FreeRDP 客户端版本（排障时用来区分是不是打包版本的问题）
    private static func freerdpVersion() -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ConnectionManager.shared.freerdpPath)
        p.arguments = ["--version"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do {
            try p.run()
            p.waitUntilExit()
        } catch {
            return "无法执行：\(error.localizedDescription)"
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let out = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return out.isEmpty ? "（无输出）" : out
    }
}

extension ProcessInfo {
    /// 简单取机型标识（arm64/x86_64 级别，够排障用）
    var machineHardwareName: String {
        var info = utsname()
        uname(&info)
        let machine = withUnsafeBytes(of: &info.machine) { buf -> String in
            let bytes = buf.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
        return machine
    }
}
