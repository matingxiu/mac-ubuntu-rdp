import Cocoa
import ApplicationServices
import UserNotifications

/// 应用名称
let appName = "Ubuntu RDP"

// 应用入口（main.swift 顶层代码即为入口）
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)

// 崩溃兜底：把未捕获异常直接追加到 app.log（此时 Logger 的串行队列可能已不可用，改用同步写）
NSSetUncaughtExceptionHandler { exception in
    let head = "\n[CRASH] \(exception.name.rawValue): \(exception.reason ?? "-")\n"
    let stack = exception.callStackSymbols.joined(separator: "\n") + "\n"
    let path = Logger.logDirectory.appendingPathComponent("app.log").path
    if let data = (head + stack).data(using: .utf8),
       let fh = FileHandle(forWritingAtPath: path) {
        fh.seekToEndOfFile()
        fh.write(data)
        try? fh.close()
    }
}

// Swift 的数组越界、fatalError 等是"信号"（SIGTRAP/SIGILL/SIGABRT），不会走上面的异常处理器，
// 这里补一层：写一行标记后恢复默认处理并重新抛出，行为与系统崩溃保持一致。
for sig in [SIGTRAP, SIGILL, SIGABRT, SIGFPE, SIGSEGV, SIGBUS] {
    signal(sig, crashSignalHandler)
}

// 无头自检：不启动界面，跑配置解析/转义/日志读取等纯逻辑检查，给回归用
if CommandLine.arguments.contains("--selftest") {
    exit(runSelfTest())
}

app.run()

/// 致命信号处理：只做最小写入（此时 malloc/主线程都可能不可用），随后恢复默认处理并重新抛出
private func crashSignalHandler(_ sig: Int32) {
    let path = Logger.logDirectory.appendingPathComponent("app.log").path
    let fd = open(path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
    if fd >= 0 {
        let msg = "\n[CRASH] 收到致命信号 \(sig)（SIGTRAP/SIGABRT 等，多为运行时 trap），详见系统崩溃报告\n"
        _ = msg.withCString { ptr in write(fd, ptr, strlen(ptr)) }
        close(fd)
    }
    signal(sig, SIG_DFL)
    raise(sig)
}

/// 应用代理
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private var windowController: MainWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Logger.shared.info("启动 \(appName)")
        if let bt = Bundle.main.infoDictionary?["BuildTime"] as? String {
            Logger.shared.info("构建时间：\(bt)")
        }

        // 多开会各自整份重写 servers.json，互相覆盖（甚至丢密码），启动时只保留一个实例
        if activateExistingInstanceAndExit() { return }

        setupMenu()
        Notifier.prepare()

        // 检查 FreeRDP 是否安装
        if !ConnectionManager.shared.freerdpInstalled {
            showFreeRDPMissingAlert()
        }

        windowController = MainWindowController()
        windowController?.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)

        promptAccessibilityIfNeeded()
    }

    /// 已有同 bundle id 的实例在跑：把它激活到前台，自己退出
    private func activateExistingInstanceAndExit() -> Bool {
        guard let bundleId = Bundle.main.bundleIdentifier else { return false }
        let myPid = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
            .filter { $0.processIdentifier != myPid }
        guard let other = others.first else { return false }
        Logger.shared.warn("检测到已运行实例（PID=\(other.processIdentifier)），激活后退出")
        other.activate(options: [.activateAllWindows])
        NSApp.terminate(nil)
        return true
    }

    /// 首次运行引导：没有辅助功能权限时，远程窗口抢不到前台。
    /// 系统弹窗会把本 App 登记进「隐私与安全性 → 辅助功能」，比只写一行状态栏更容易被发现。
    private func promptAccessibilityIfNeeded() {
        guard !ConnectionManager.accessibilityTrusted else { return }
        let d = UserDefaults.standard
        guard !d.bool(forKey: "axPromptShown") else { return }
        d.set(true, forKey: "axPromptShown")
        Logger.shared.warn("未授予辅助功能权限，弹出系统引导（连接后远程窗口需要它才能自动到前台）")
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    // MARK: - 菜单栏

    private func setupMenu() {
        let mainMenu = NSMenu()

        // App 菜单
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关于 \(appName)",
                        action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
                        keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        let permItem = appMenu.addItem(withTitle: "权限设置…",
                                       action: #selector(AppDelegate.openPermissionSettings),
                                       keyEquivalent: "")
        permItem.target = self
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "隐藏 \(appName)",
                        action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "隐藏其他",
                                          action: #selector(NSApplication.hideOtherApplications(_:)),
                                          keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "显示全部",
                        action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "退出 \(appName)",
                        action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        // 文件菜单
        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "文件")
        fileMenu.addItem(withTitle: "新建服务器", action: #selector(MainWindowController.newServerAction), keyEquivalent: "n")
        fileMenu.addItem(NSMenuItem.separator())
        fileMenu.addItem(withTitle: "导入配置…", action: #selector(MainWindowController.importConfig), keyEquivalent: "i")
        let exportItem = fileMenu.addItem(withTitle: "导出配置…", action: #selector(MainWindowController.exportConfig), keyEquivalent: "e")
        exportItem.keyEquivalentModifierMask = [.command, .shift]
        fileMenu.addItem(NSMenuItem.separator())
        fileMenu.addItem(withTitle: "关闭窗口",
                        action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu
        mainMenu.addItem(fileItem)

        // 服务器菜单
        let serverItem = NSMenuItem()
        let serverMenu = NSMenu(title: "服务器")
        serverMenu.addItem(withTitle: "快速连接…", action: #selector(MainWindowController.quickConnectAction), keyEquivalent: "k")
        serverMenu.addItem(NSMenuItem.separator())
        serverMenu.addItem(withTitle: "连接", action: #selector(MainWindowController.connectAction), keyEquivalent: "\r")
        serverMenu.addItem(withTitle: "断开连接", action: #selector(MainWindowController.disconnectAction), keyEquivalent: "d")
        serverMenu.addItem(withTitle: "测试连接", action: #selector(MainWindowController.testAction), keyEquivalent: "t")
        serverMenu.addItem(NSMenuItem.separator())
        serverMenu.addItem(withTitle: "编辑服务器", action: #selector(MainWindowController.editAction), keyEquivalent: "e")
        // ⌘⌫：必须带修饰键，否则在搜索框里按退格会误触发删除
        let deleteItem = serverMenu.addItem(withTitle: "删除", action: #selector(MainWindowController.deleteAction), keyEquivalent: "\u{8}")
        deleteItem.keyEquivalentModifierMask = [.command]
        serverMenu.addItem(NSMenuItem.separator())

        // 排序方式
        let sortItem = NSMenuItem(title: "排序方式", action: nil, keyEquivalent: "")
        let sortMenu = NSMenu(title: "排序方式")
        sortMenu.addItem(withTitle: "默认顺序（可拖动排序）",
                         action: #selector(MainWindowController.sortByManual), keyEquivalent: "")
        sortMenu.addItem(withTitle: "按名称",
                         action: #selector(MainWindowController.sortByName), keyEquivalent: "")
        sortItem.submenu = sortMenu
        serverMenu.addItem(sortItem)

        serverMenu.addItem(withTitle: "查看日志…", action: #selector(MainWindowController.viewLogAction), keyEquivalent: "l")
        serverItem.submenu = serverMenu
        mainMenu.addItem(serverItem)

        // 编辑菜单（提供标准复制粘贴支持）
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        // 窗口菜单（含活跃连接列表，动态更新）
        let winItem = NSMenuItem()
        let winMenu = NSMenu(title: "窗口")
        winMenu.addItem(withTitle: "最小化",
                        action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        winMenu.addItem(withTitle: "缩放",
                        action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        winMenu.addItem(NSMenuItem.separator())
        winItem.submenu = winMenu
        mainMenu.addItem(winItem)

        NSApp.mainMenu = mainMenu
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // 有远程会话时不退出：关掉主窗口只关界面，会话继续跑；没有会话才按 macOS 习惯退出
        ConnectionManager.shared.activeConnections.isEmpty
    }

    /// 关掉主窗口后再点 Dock 图标，重新显示主窗口
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            windowController?.showWindow(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        // 先把防抖中的窗口位置/选中项落盘，再关连接与日志
        windowController?.flushPendingSaves()
        Logger.shared.info("退出应用")
        ConnectionManager.shared.terminateAll()
        Logger.shared.close()
    }

    // MARK: - Dock 菜单（右击 Dock 图标显示活跃连接，可切换窗口）

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let servers = ConnectionManager.shared.activeServers
        if servers.isEmpty {
            menu.addItem(withTitle: "无活跃连接", action: nil, keyEquivalent: "")
        } else {
            for s in servers {
                let item = menu.addItem(withTitle: s.name,
                                        action: #selector(dockMenuItemClicked(_:)),
                                        keyEquivalent: "")
                item.target = self
                item.representedObject = s.id
                item.state = .on  // 标记为已连接
            }
        }
        return menu
    }

    @objc private func dockMenuItemClicked(_ sender: NSMenuItem) {
        guard let serverId = sender.representedObject as? String else { return }
        ConnectionManager.shared.activateWindow(serverId: serverId)
    }

    // MARK: - 菜单动作转发
    //
    // 连接成功后主窗口会自动收起（orderOut），此时窗口不在响应链里，
    // 菜单项（target=nil）找不到实现者，表现就是「⌘D / 断开连接」点了没反应。
    // AppDelegate 位于响应链末端，这里补同名方法转发，保证没有可见窗口时菜单依然可用。

    @objc func newServerAction() { windowController?.newServerAction() }
    @objc func connectAction() { windowController?.connectAction() }
    @objc func disconnectAction() { windowController?.disconnectAction() }
    @objc func editAction() { windowController?.editAction() }
    @objc func deleteAction() { windowController?.deleteAction() }
    @objc func testAction() { windowController?.testAction() }
    @objc func quickConnectAction() { windowController?.quickConnectAction() }
    @objc func sortByManual() { windowController?.sortByManual() }
    @objc func sortByName() { windowController?.sortByName() }
    @objc func viewLogAction() { windowController?.viewLogAction() }
    @objc func importConfig() { windowController?.importConfig() }
    @objc func exportConfig() { windowController?.exportConfig() }

    // MARK: - 通知点击

    /// 点通知横幅 / 「重新连接」按钮：激活对应远程窗口，或按需重连
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        if let serverId = info["serverId"] as? String {
            DispatchQueue.main.async {
                if response.actionIdentifier == Notifier.reconnectAction {
                    self.windowController?.reconnect(serverId: serverId)
                } else {
                    ConnectionManager.shared.activateWindow(serverId: serverId)
                }
            }
        }
        completionHandler()
    }

    /// App 在前台时也把横幅弹出来（默认前台不显示，掉线提示会被吞掉）
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    /// 权限状态与跳转入口：辅助功能/通知被拒后，用户不必去翻系统设置逐级找
    @objc func openPermissionSettings() {
        let ax = ConnectionManager.accessibilityTrusted
        let notify = Notifier.isAuthorizedForUI
        let a = NSAlert()
        a.messageText = "权限设置"
        a.informativeText = """
        辅助功能：\(ax ? "已授权" : "未授权 —— 连接后远程窗口无法自动切到前台")
        系统通知：\(notify ? "已授权" : "未授权 —— 掉线时只有状态栏提示")

        在系统设置里勾选「Ubuntu RDP」即可生效；通知状态每次发送前都会重新读取，无需重启。
        """
        a.alertStyle = .informational
        a.addButton(withTitle: "打开辅助功能设置")
        a.addButton(withTitle: "打开通知设置")
        a.addButton(withTitle: "关闭")
        switch a.runModal() {
        case .alertFirstButtonReturn:
            openSettingsPane("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        case .alertSecondButtonReturn:
            openSettingsPane("x-apple.systempreferences:com.apple.Notifications-Settings.extension")
        default:
            break
        }
    }

    private func openSettingsPane(_ urlString: String) {
        guard let url = URL(string: urlString) else { return }
        NSWorkspace.shared.open(url)
    }

    private func showFreeRDPMissingAlert() {
        let a = NSAlert()
        a.messageText = "未检测到 FreeRDP"
        a.informativeText = "DMG 安装包应已内置 FreeRDP，如缺失请重新下载安装。\n\n自行构建时需运行：\nbrew install freerdp"
        a.alertStyle = .warning
        a.addButton(withTitle: "我知道了")
        a.runModal()
    }
}

// MARK: - 系统通知

/// 系统通知封装：未授权时静默降级，不影响连接主流程
enum Notifier {
    private static var authorized = false
    private static let lock = NSLock()

    private static var isAuthorized: Bool {
        lock.lock(); defer { lock.unlock() }
        return authorized
    }

    /// 供「权限设置」面板显示当前通知授权状态
    static var isAuthorizedForUI: Bool { isAuthorized }

    private static func setAuthorized(_ value: Bool) {
        lock.lock(); defer { lock.unlock() }
        authorized = value
    }

    /// 启动时申请一次权限（用户拒绝后不再打扰），并同步一次系统里的真实授权状态：
    /// 用户事后在"系统设置 → 通知"里改过，不需要重启 App 才能发通知
    static func prepare() {
        let center = UNUserNotificationCenter.current()
        // 让 AppDelegate 接管点击回调（点横幅激活对应远程窗口）
        center.delegate = NSApp.delegate as? UNUserNotificationCenterDelegate
        Notifier.registerCategories(center)
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            setAuthorized(granted)
            Logger.shared.info("系统通知授权：\(granted)")
        }
        center.getNotificationSettings { settings in
            let ok = settings.authorizationStatus == .authorized
                || settings.authorizationStatus == .provisional
            setAuthorized(ok)
            if !ok {
                Logger.shared.warn("系统通知未授权：掉线/失败只在状态栏提示，可在 系统设置 → 通知 → Ubuntu RDP 打开")
            }
        }
    }

    static func post(title: String, body: String, serverId: String? = nil,
                     offerReconnect: Bool = false) {
        guard isAuthorized else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if let serverId = serverId {
            content.userInfo = ["serverId": serverId]
        }
        if offerReconnect {
            content.categoryIdentifier = reconnectCategory
        }
        let request = UNNotificationRequest(identifier: UUID().uuidString,
                                           content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - 「重新连接」动作
    //
    // 掉线后不再自动重连（关窗与服务端断开退出码相同，无法区分），
    // 但至少让用户在通知上点一下就能恢复，而不用回到主窗口再点「连接」。

    static let reconnectAction = "RECONNECT_ACTION"
    static let reconnectCategory = "RECONNECT_CATEGORY"

    static func registerCategories(_ center: UNUserNotificationCenter) {
        let action = UNNotificationAction(identifier: reconnectAction,
                                          title: "重新连接",
                                          options: [.foreground])
        let category = UNNotificationCategory(identifier: reconnectCategory,
                                              actions: [action],
                                              intentIdentifiers: [],
                                              options: [])
        center.setNotificationCategories([category])
    }
}

// MARK: - 无头自检（--selftest）
//
// GUI 回归容易被"实例没退干净/跑的是旧二进制"误导（本轮已踩过），
// 于是把能纯逻辑验证的部分抽出来：配置解析、主机校验、脚本转义、日志读取、构建信息。
// 用法："/Applications/Ubuntu RDP.app/Contents/MacOS/Ubuntu-RDP" --selftest

private func runSelfTest() -> Int32 {
    var failures = 0
    func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        print("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : "  → \(detail)")")
        if !ok { failures += 1 }
    }

    // 1. 配置容错：缺字段不应导致整份解析失败
    let sparse = #"{"servers":[{"name":"残缺","host":"10.0.0.1"}]}"#
    if let cfg = try? JSONDecoder().decode(AppConfig.self, from: Data(sparse.utf8)) {
        let s = cfg.servers[0]
        check("配置缺字段仍可解析", s.port == 3389 && s.user.isEmpty && s.width == 1920,
              "port=\(s.port) size=\(s.width)x\(s.height)")
    } else {
        check("配置缺字段仍可解析", false, "解析失败")
    }

    // 1b. 整份配置缺 servers 字段时也不应解析失败（与 Server 的容错保持一致）
    let noServers = #"{"lastSelectedId":null}"#
    if let cfg = try? JSONDecoder().decode(AppConfig.self, from: Data(noServers.utf8)) {
        check("配置缺 servers 仍可解析", cfg.servers.isEmpty)
    } else {
        check("配置缺 servers 仍可解析", false, "解析失败")
    }

    // 1c. 重复 id 去重（导入手工编辑过的配置时会出现）
    let dupA = Server(name: "A", host: "1.1.1.1", user: "u", password: "")
    var dupB = dupA
    dupB.name = "B"
    let deduped = ConfigStore.deduplicated([dupA, dupB])
    check("重复 id 去重", deduped.count == 1 && deduped[0].name == "A",
          "\(deduped.count) 条")

    // 2. 主机地址校验
    check("合法主机通过", Server.isValidHost("10.0.10.68") && Server.isValidHost("server.local"))
    check("非法主机被拒",
          !Server.isValidHost("10.0.0.1;touch /tmp/x") && !Server.isValidHost("a b") && !Server.isValidHost(""))

    // 3. runner 脚本转义
    let quoted = ConnectionManager.shellQuoted("a'$(id)")
    check("标题单引号转义", quoted.hasPrefix("'") && quoted.hasSuffix("'") && quoted.contains("'\\''"), quoted)
    let evilHost = Server(name: "x", host: "10.0.0.1;id", user: "u", password: "").shellSafeHost
    check("主机过滤特殊字符", evilHost == "10.0.0.1id", evilHost)

    // 4. 日志尾部截取
    let tmp = NSTemporaryDirectory() + "selftest-log.txt"
    FileManager.default.createFile(atPath: tmp, contents: nil)
    if let fh = FileHandle(forWritingAtPath: tmp) {
        for i in 0..<4000 {
            try? fh.write(contentsOf: Data((String(repeating: "x", count: 100) + "\(i)\n").utf8))
        }
        try? fh.close()
    }
    let tail = Logger.tail(tmp, maxBytes: 100_000)
    check("日志尾部截取", tail.hasPrefix("…（文件共") && tail.count < 200_000, "\(tail.count) 字符")
    try? FileManager.default.removeItem(atPath: tmp)

    // 5. 坏字节日志仍可读（本轮日志窗口空白的根因）
    let bad = NSTemporaryDirectory() + "selftest-bad.txt"
    var data = Data("正常一行\n".utf8)
    data.append(contentsOf: [0x85, 0x8D])
    try? data.write(to: URL(fileURLWithPath: bad))
    let lossy = Logger.lossyText(bad)
    check("坏字节日志可读", lossy.contains("正常一行") && lossy.contains("\u{FFFD}"), "\(lossy.count) 字符")
    try? FileManager.default.removeItem(atPath: bad)

    // 6. 会话建立标记识别（退出判定用）
    let okMark = NSTemporaryDirectory() + "selftest-session-ok.log"
    let badMark = NSTemporaryDirectory() + "selftest-session-fail.log"
    try? Data("[INFO][com.freerdp.gdi] - [gdi_init_ex]: Local framebuffer\n".utf8)
        .write(to: URL(fileURLWithPath: okMark))
    try? Data("The connection failed.\n".utf8).write(to: URL(fileURLWithPath: badMark))
    check("会话标记识别",
          ConnectionManager.logShowsSessionStarted(okMark) && !ConnectionManager.logShowsSessionStarted(badMark))
    try? FileManager.default.removeItem(atPath: okMark)
    try? FileManager.default.removeItem(atPath: badMark)

    // 6b. 失败原因诊断能容忍坏字节（坏字节不能让提示退化成"没有产生日志"）
    let badLog = NSTemporaryDirectory() + "selftest-bad-failure.log"
    var badData = Data("ERRCONNECT_CONNECT_FAILED: connection failed\n".utf8)
    badData.append(contentsOf: [0x85, 0x8D])
    try? badData.write(to: URL(fileURLWithPath: badLog))
    let reason = ConnectionManager.diagnoseFailure(logPath: badLog)
    check("失败原因容忍坏字节", reason.contains("网络连接失败"), reason)
    try? FileManager.default.removeItem(atPath: badLog)

    // 7. 构建信息
    let buildTime = Bundle.main.infoDictionary?["BuildTime"] as? String ?? ""
    check("构建时间已写入", !buildTime.isEmpty, buildTime)

    print(failures == 0 ? "自检通过（12 项检查）" : "自检失败：\(failures) 项")
    return failures == 0 ? 0 : 1
}
