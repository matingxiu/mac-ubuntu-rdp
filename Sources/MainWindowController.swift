import Cocoa

/// 主窗口控制器：Finder 风格双栏布局（侧边栏 + 详情面板）
final class MainWindowController: NSWindowController, NSWindowDelegate,
                                  NSSearchFieldDelegate, NSToolbarDelegate,
                                  NSMenuItemValidation {

    private let splitViewController = NSSplitViewController()
    private let sidebarVC = SidebarViewController()
    private let detailVC = DetailViewController()

    private var servers: [Server] = []
    private let statusLabel = NSTextField(labelWithString: "")
    private var connectingIndicator: NSProgressIndicator?

    private let searchItem = NSSearchField()
    private var currentSelectionId: UUID?
    private var lastPersistedSelectionId: UUID?
    /// 列表排序方式：默认（手动/添加顺序）或按名称
    private enum SortMode: String {
        case manual
        case name
    }
    private var sortMode: SortMode = SortMode(
        rawValue: UserDefaults.standard.string(forKey: "sortMode") ?? ""
    ) ?? .manual {
        didSet {
            UserDefaults.standard.set(sortMode.rawValue, forKey: "sortMode")
            applyFilter()
        }
    }
    private var logViewer: LogViewerController?

    // MARK: - 初始化

    init() {
        let rect = NSRect(x: 0, y: 0, width: 780, height: 480)
        let win = NSWindow(contentRect: rect,
                          styleMask: [.titled, .closable, .miniaturizable, .resizable,
                                      .fullSizeContentView, .unifiedTitleAndToolbar],
                          backing: .buffered, defer: false)
        win.title = "Ubuntu RDP"
        win.titlebarAppearsTransparent = true
        win.minSize = NSSize(width: 600, height: 360)
        win.center()
        super.init(window: win)
        win.delegate = self

        setupSplitView()
        setupToolbar()
        setupSidebarCallbacks()
        reload()
        Logger.shared.info("列表排序方式：\(sortMode == .name ? "按名称" : "默认顺序")")
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - 窗口大小/位置持久化

    /// 是否已恢复保存的 frame
    private var hasRestoredFrame = false
    /// 是否正在恢复（恢复期间触发的 resize/move 不保存）
    private var isRestoring = false
    private var savedFrame: NSRect?
    private var restoreAttempts = 0
    private let maxRestoreAttempts = 10

    /// 窗口首次成为 key 后恢复保存的 frame。
    /// NSSplitViewController 在 showWindow 后会执行初始 layout，可能覆盖 setFrame，
    /// 所以需要在下一 runloop 反复应用，直到 frame 与保存值一致（即 layout 稳定）。
    func windowDidBecomeKey(_ notification: Notification) {
        guard !hasRestoredFrame else { return }
        hasRestoredFrame = true
        beginRestore()
    }

    private func beginRestore() {
        if let saved = UserDefaults.standard.string(forKey: "mainWindowFrame") {
            savedFrame = NSRectFromString(saved)
            isRestoring = true
            restoreAttempts = 0
            DispatchQueue.main.async { [weak self] in
                self?.applySavedFrame()
            }
        }
    }

    private func applySavedFrame() {
        guard isRestoring, let frame = savedFrame, let win = window else { return }
        guard restoreAttempts < maxRestoreAttempts else {
            isRestoring = false
            return
        }
        restoreAttempts += 1
        if win.frame != frame {
            win.setFrame(frame, display: true)
            DispatchQueue.main.async { [weak self] in
                self?.applySavedFrame()
            }
        } else {
            isRestoring = false
        }
    }

    func windowDidMove(_ notification: Notification) {
        if hasRestoredFrame && !isRestoring { saveFrameDebounced() }
    }

    func windowDidResize(_ notification: Notification) {
        if hasRestoredFrame && !isRestoring { saveFrameDebounced() }
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        if !isRestoring { saveFrame() }
    }

    private func saveFrame() {
        guard let w = window else { return }
        UserDefaults.standard.set(NSStringFromRect(w.frame), forKey: "mainWindowFrame")
    }

    /// 拖动/缩放期间每帧都会触发 move/resize，直接写 UserDefaults 会写上百次，这里合并成一次
    private var frameSaveWorkItem: DispatchWorkItem?
    private func saveFrameDebounced() {
        frameSaveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveFrame() }
        frameSaveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    // MARK: - 双栏布局

    private func setupSplitView() {
        // 左侧 sidebar（自动获得 vibrancy 外观）
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarVC)
        sidebarItem.minimumThickness = 220
        sidebarItem.maximumThickness = 320
        sidebarItem.canCollapse = false

        // 右侧详情
        let detailItem = NSSplitViewItem(viewController: detailVC)
        detailItem.minimumThickness = 360

        splitViewController.splitViewItems = [sidebarItem, detailItem]
        splitViewController.splitView.dividerStyle = .thin
        splitViewController.splitView.autosaveName = "main.split"

        // 底部状态栏（覆盖整个窗口底部）
        let indicator = makeIndicator()
        connectingIndicator = indicator
        let container = StatusbarContainerController(contentViewController: splitViewController,
                                                       statusLabel: statusLabel,
                                                       indicator: indicator)
        window?.contentViewController = container
    }

    private func makeIndicator() -> NSProgressIndicator {
        let i = NSProgressIndicator()
        i.style = .spinning
        i.controlSize = .small
        i.isDisplayedWhenStopped = false
        return i
    }

    // MARK: - 工具栏

    private func setupToolbar() {
        let toolbar = NSToolbar(identifier: "main.toolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window?.toolbar = toolbar

        searchItem.placeholderString = "搜索服务器"
        searchItem.delegate = self
        searchItem.controlSize = .small
        // 边输入边过滤：NSSearchField 默认只在回车时发 action，这里改成即时发送，
        // 目标/动作与 delegate 双保险（不同 macOS 版本下 delegate 回调时机不一致）
        searchItem.target = self
        searchItem.action = #selector(searchFieldChanged)
        searchItem.sendsSearchStringImmediately = true
        searchItem.sendsWholeSearchString = false
    }

    @objc private func searchFieldChanged() {
        applyFilter()
    }

    private func setupSidebarCallbacks() {
        sidebarVC.onSelect = { [weak self] server in
            self?.currentSelectionId = server?.id
            self?.detailVC.server = server
            self?.detailVC.isConnected = server.map { ConnectionManager.shared.isConnected($0.id.uuidString) } ?? false
            self?.rememberSelection(server?.id)
        }
        sidebarVC.onAdd = { [weak self] in self?.addServer() }
        sidebarVC.onEdit = { [weak self] s in
            self?.sidebarVC.select(id: s.id)
            self?.detailVC.server = s
            self?.editServer(s)
        }
        sidebarVC.onDelete = { [weak self] s in self?.deleteServer(s) }
        sidebarVC.onConnect = { [weak self] s in self?.connect(to: s) }
        sidebarVC.onDisconnect = { [weak self] s in self?.disconnect(s) }
        sidebarVC.onTest = { [weak self] s in self?.testConnection(to: s) }
        sidebarVC.onReorder = { [weak self] ids in self?.persistOrder(ids) }

        detailVC.onConnect = { [weak self] s in self?.connect(to: s) }
        detailVC.onDisconnect = { [weak self] s in self?.disconnect(s) }
        detailVC.onTest = { [weak self] s in self?.testConnection(to: s) }
        detailVC.onEdit = { [weak self] s in self?.editServer(s) }

        // 活跃连接变化时更新状态栏、列表状态点和窗口菜单
        ConnectionManager.shared.onConnectionsChanged = { [weak self] in
            guard let self = self else { return }
            self.refreshConnectionState()
            // 连接全部结束后把主窗口带回来，避免用户"找不到界面"
            if ConnectionManager.shared.activeConnections.isEmpty,
               let win = self.window, !win.isVisible {
                self.showWindow(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
        // 连接确实建立后再收起主窗口：失败时窗口留在前面，方便看错误提示
        // 没有辅助功能权限时无法把远程窗口拉到前台，收起主窗口会让用户看不到任何界面，因此保持显示
        ConnectionManager.shared.onConnectionEstablished = { [weak self] server in
            guard let self = self else { return }
            if ConnectionManager.shared.isAccessibilityTrustedForFrontSwitch {
                self.window?.orderOut(nil)
            } else {
                self.statusLabel.stringValue = "已连接：\(server.name)（未授予辅助功能权限，远程窗口可能不在最前）"
            }
        }
        wireConnectionEvents()
    }

    /// 连接失败 / 会话结束的提示（不自动重连，掉线只提示，由用户手动点「连接」）
    private func wireConnectionEvents() {
        ConnectionManager.shared.onConnectionFailed = { [weak self] server, reason in
            self?.statusLabel.stringValue = "\(server.name) 连接失败：\(reason)"
            Notifier.post(title: "\(server.name) 连接失败", body: reason,
                          serverId: server.id.uuidString)
            self?.showConnectionFailure(server: server, reason: reason)
        }
        ConnectionManager.shared.onSessionDropped = { [weak self] server, reason in
            self?.statusLabel.stringValue = "\(server.name) 已断开：\(reason)"
            self?.updateStatusIfIdle(delay: 6)
            Notifier.post(title: "\(server.name) 连接已断开",
                          body: "\(reason)。需要时点「连接」重新连接。",
                          serverId: server.id.uuidString,
                          offerReconnect: true)
        }
        // 会话迟迟没建立（例如服务端会话被占用）时给出可见状态，避免用户对着黑窗干等
        ConnectionManager.shared.onSessionTimeout = { [weak self] server in
            self?.statusLabel.stringValue = "\(server.name) 尚未建立会话（可能服务端会话被占用），可断开后重试"
            Notifier.post(title: "\(server.name) 尚未建立会话",
                          body: "连接已发起但桌面还没出现，通常是服务端已有会话未释放。",
                          serverId: server.id.uuidString)
        }
    }

    /// 没有活跃连接时把状态栏恢复成"共 N 个服务器"（延迟一点，先让用户看到断开原因）
    private func updateStatusIfIdle(delay: TimeInterval = 0) {
        let apply: () -> Void = { [weak self] in
            guard let self = self, ConnectionManager.shared.activeServers.isEmpty else { return }
            self.updateStatus()
        }
        if delay > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: apply)
        } else {
            apply()
        }
    }

    /// 统一刷新"连接状态"相关的 UI（列表状态点、详情页按钮、状态栏、窗口菜单）
    private func refreshConnectionState() {
        let connectedIds = Set(ConnectionManager.shared.activeConnections.keys)
        sidebarVC.connectedIds = connectedIds
        detailVC.isConnected = currentSelectionId.map { connectedIds.contains($0.uuidString) } ?? false
        updateStatus()
        updateWindowMenu()
    }

    // MARK: - 数据

    func reload() {
        do {
            let config = try ConfigStore.shared.load()
            servers = config.servers
            lastPersistedSelectionId = config.lastSelectedId
            applyFilter()
            sidebarVC.select(id: config.lastSelectedId ?? servers.first?.id)
            refreshConnectionState()
        } catch {
            showError("加载配置失败", error.localizedDescription)
        }
    }

    /// 按搜索词 + 排序方式刷新侧边栏
    private func applyFilter() {
        // 列表重载会丢掉选中行：记住当前选中的服务器，刷新后按 id 选回来，
        // 否则在搜索框里打字时详情面板会跳到别的服务器
        let keepId = sidebarVC.selectedServer?.id ?? currentSelectionId
        let q = searchItem.stringValue.lowercased()
        var list = servers
        if !q.isEmpty {
            list = list.filter {
                $0.name.lowercased().contains(q) ||
                $0.address.lowercased().contains(q) ||
                $0.user.lowercased().contains(q)
            }
        }
        if sortMode == .name {
            list.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        // 拖动排序只在"无搜索 + 默认顺序"下可用，否则拖完会和显示顺序打架
        sidebarVC.allowsReorder = (sortMode == .manual && q.isEmpty)
        sidebarVC.servers = list
        if let keepId = keepId, list.contains(where: { $0.id == keepId }) {
            sidebarVC.select(id: keepId)
        }
        updateStatus()
    }

    /// 拖动排序后落库
    private func persistOrder(_ ids: [UUID]) {
        do {
            let config = try ConfigStore.shared.reorder(ids: ids)
            servers = config.servers
            applyFilter()
            Logger.shared.info("已保存新的服务器顺序（共 \(ids.count) 项）")
        } catch {
            showError("保存排序失败", error.localizedDescription)
        }
    }

    private func rememberSelection(_ id: UUID?) {
        guard let id = id, id != lastPersistedSelectionId else { return }
        lastPersistedSelectionId = id
        pendingSelectionToPersist = id
        // 上下键连续选服务器会触发很多次，合并成一次落盘（整份 JSON 重写，含所有密码）
        selectionSaveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, let target = self.pendingSelectionToPersist else { return }
            self.pendingSelectionToPersist = nil
            if var c = try? ConfigStore.shared.load() {
                c.lastSelectedId = target
                try? ConfigStore.shared.write(c)
            }
        }
        selectionSaveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }
    private var selectionSaveWorkItem: DispatchWorkItem?
    private var pendingSelectionToPersist: UUID?

    /// 退出/隐藏前把防抖里的待写项立刻落盘，避免"刚选完就 ⌘Q"丢失最后一次变更
    func flushPendingSaves() {
        if frameSaveWorkItem != nil { frameSaveWorkItem?.cancel(); frameSaveWorkItem = nil }
        saveFrame()
        if let target = pendingSelectionToPersist {
            pendingSelectionToPersist = nil
            selectionSaveWorkItem?.cancel()
            selectionSaveWorkItem = nil
            if var c = try? ConfigStore.shared.load() {
                c.lastSelectedId = target
                try? ConfigStore.shared.write(c)
            }
        }
    }

    private func updateStatus() {
        let active = ConnectionManager.shared.activeServers
        if active.isEmpty {
            statusLabel.stringValue = "共 \(servers.count) 个服务器"
        } else {
            let names = active.map { $0.name }.joined(separator: "、")
            statusLabel.stringValue = "活跃连接 (\(active.count))：\(names)"
        }
    }

    /// 更新菜单栏「窗口」菜单，显示活跃连接
    func updateWindowMenu() {
        guard let mainMenu = NSApp.mainMenu else { return }
        // 找到「窗口」菜单
        guard let winItem = mainMenu.items.first(where: { $0.submenu?.title == "窗口" }),
              let winMenu = winItem.submenu else { return }

        // 只清除上一次动态添加的连接项：用 tag 标记，避免依赖“菜单里固定有几项”这种脆弱假设
        let connectionItemTag = 9001
        for item in winMenu.items.filter({ $0.tag == connectionItemTag }) {
            winMenu.removeItem(item)
        }

        let active = ConnectionManager.shared.activeServers
        if active.isEmpty { return }

        for s in active {
            let item = winMenu.addItem(withTitle: s.name,
                                       action: #selector(windowMenuItemClicked(_:)),
                                       keyEquivalent: "")
            item.target = self
            item.representedObject = s.id
            item.state = .on
            item.tag = connectionItemTag
        }
    }

    @objc private func windowMenuItemClicked(_ sender: NSMenuItem) {
        guard let serverId = sender.representedObject as? String else { return }
        ConnectionManager.shared.activateWindow(serverId: serverId)
    }

    // MARK: - 连接

    private func connect(to s: Server) {
        statusLabel.stringValue = "正在连接 \(s.name)…"
        connectingIndicator?.startAnimation(nil)
        switch ConnectionManager.shared.connect(to: s) {
        case .success:
            statusLabel.stringValue = "已启动连接：\(s.name)"
        case .failure(let err):
            if case .certificateChanged(let trusted, let current) = err {
                showCertificateChanged(server: s, trusted: trusted, current: current)
            } else {
                showConnectionFailure(server: s, reason: err.localizedDescription)
            }
            updateStatus()
        }
        connectingIndicator?.stopAnimation(nil)
        rememberSelection(s.id)
    }

    /// 连接失败提示：认证类给「编辑服务器」，其他给「重试」，省掉回主窗口再找入口的几步
    private func showConnectionFailure(server: Server, reason: String) {
        let authKeywords = ["用户名或密码错误", "认证失败", "拒绝凭据", "LOGON_FAILURE"]
        let isAuth = authKeywords.contains { reason.contains($0) }

        let a = NSAlert()
        a.messageText = "连接失败"
        a.informativeText = "\(server.name)\n\n\(reason)"
        a.alertStyle = .warning
        a.addButton(withTitle: isAuth ? "编辑服务器" : "重试")
        a.addButton(withTitle: "查看日志")
        a.addButton(withTitle: "好")

        let handler: (NSApplication.ModalResponse) -> Void = { [weak self] resp in
            switch resp {
            case .alertFirstButtonReturn:
                if isAuth {
                    self?.editServer(server)
                } else {
                    self?.connect(to: server)
                }
            case .alertSecondButtonReturn:
                // 失败原因通常还要看 FreeRDP 日志，直接带到该服务器的连接日志，省掉回主窗口再找的步骤
                self?.openLogViewer(serverId: server.id.uuidString)
            default:
                break
            }
        }
        if let win = window, win.isVisible {
            a.beginSheetModal(for: win, completionHandler: handler)
        } else {
            handler(a.runModal())
        }
    }

    /// 证书指纹变化：给出"清除指纹并重试"，否则用户只能手改配置文件
    private func showCertificateChanged(server: Server, trusted: String, current: String) {
        let a = NSAlert()
        a.messageText = "服务器证书已变化"
        a.informativeText = """
        \(server.name)

        已信任：\(trusted)
        当前证书：\(current)

        确认服务器确实重装或轮换过证书后，可清除本地指纹（含 FreeRDP 固定的证书）并重试。
        """
        a.alertStyle = .critical
        a.addButton(withTitle: "清除指纹并重试")
        a.addButton(withTitle: "取消")

        let handler: (NSApplication.ModalResponse) -> Void = { [weak self] resp in
            guard resp == .alertFirstButtonReturn else { return }
            var updated = server
            updated.trustedFingerprint = nil
            _ = try? ConfigStore.shared.update(server: updated)
            ConnectionManager.clearPinnedHostKey(host: server.host, port: server.port)
            Logger.shared.warn("已按用户操作清除证书指纹：\(server.name)")
            // 内存里的 servers 还带着旧指纹，必须重新加载，
            // 否则下次从列表连接又会拿旧指纹比对、反复弹这个窗
            self?.reload()
            self?.connect(to: updated)
        }
        if let win = window, win.isVisible {
            a.beginSheetModal(for: win, completionHandler: handler)
        } else {
            handler(a.runModal())
        }
    }

    private func disconnect(_ s: Server) {
        guard ConnectionManager.shared.isConnected(s.id.uuidString) else {
            statusLabel.stringValue = "\(s.name) 未在连接中"
            return
        }
        Logger.shared.info("请求断开：\(s.name)")
        statusLabel.stringValue = "正在断开 \(s.name)…"
        ConnectionManager.shared.disconnect(serverId: s.id.uuidString)
    }

    private func testConnection(to s: Server) {
        statusLabel.stringValue = "测试连接 \(s.name)…"
        connectingIndicator?.startAnimation(nil)
        ConnectionManager.shared.testConnection(to: s) { [weak self] result in
            DispatchQueue.main.async {
                self?.connectingIndicator?.stopAnimation(nil)
                switch result {
                case .success: self?.statusLabel.stringValue = "\(s.name) 可达 ✓"
                case .failure(let err):
                    self?.showError("测试失败", err.localizedDescription)
                    self?.updateStatus()
                }
            }
        }
    }

    // MARK: - 增删改

    private func addServer() {
        let form = ServerFormController(server: nil)
        form.onComplete = { [weak self] newServer in
            // stopModal 已在 ServerFormController 内调用
            guard let s = newServer else { return }
            do {
                _ = try ConfigStore.shared.update(server: s)
                self?.reload()
            } catch {
                self?.showError("保存失败", error.localizedDescription)
            }
        }
        guard let formWindow = form.window else { return }
        form.showWindow(nil)
        NSApp.runModal(for: formWindow)
    }

    private func editServer(_ server: Server) {
        let form = ServerFormController(server: server)
        form.onComplete = { [weak self] updated in
            guard let u = updated else { return }
            do {
                _ = try ConfigStore.shared.update(server: u)
                self?.reload()
            } catch {
                self?.showError("保存失败", error.localizedDescription)
            }
        }
        guard let formWindow = form.window else { return }
        form.showWindow(nil)
        NSApp.runModal(for: formWindow)
    }

    private func deleteServer(_ s: Server) {
        let a = NSAlert()
        a.messageText = "删除服务器"
        a.informativeText = "确定要删除「\(s.name)」吗？"
        a.alertStyle = .warning
        a.addButton(withTitle: "删除")
        a.addButton(withTitle: "取消")
        // 记住删除前位置，删除后选中相邻项
        let oldIndex = servers.firstIndex(where: { $0.id == s.id }) ?? 0
        let handler: (NSApplication.ModalResponse) -> Void = { [weak self] resp in
            guard resp == .alertFirstButtonReturn else { return }
            do {
                _ = try ConfigStore.shared.delete(id: s.id)
                self?.reload()
                self?.selectAdjacent(oldIndex: oldIndex)
            } catch {
                self?.showError("删除失败", error.localizedDescription)
            }
        }
        // 连接成功后主窗口会被收起，sheet 挂在不可见窗口上会让"删除"看起来没反应，
        // 因此窗口不可见时退回独立弹窗（与 showError 保持一致）
        if let win = window, win.isVisible {
            a.beginSheetModal(for: win, completionHandler: handler)
        } else {
            handler(a.runModal())
        }
    }

    /// 删除后选中相邻项（同位置或最后一项）
    private func selectAdjacent(oldIndex: Int) {
        let list = sidebarVC.servers
        guard !list.isEmpty else { return }
        let idx = min(oldIndex, list.count - 1)
        sidebarVC.select(id: list[idx].id)
    }

    // MARK: - 菜单/快捷键 action（无参，供菜单 responder chain 调用）

    @objc func newServerAction() { addServer() }
    /// 当前应该操作的服务器：优先列表选中项，其次详情页当前项（刷新后选中行可能丢失）
    private var targetServer: Server? { sidebarVC.selectedServer ?? detailVC.server }
    @objc func connectAction() { if let s = targetServer { connect(to: s) } }
    @objc func disconnectAction() { if let s = targetServer { disconnect(s) } }
    @objc func editAction() { if let s = targetServer { editServer(s) } }
    @objc func deleteAction() { if let s = targetServer { deleteServer(s) } }
    @objc func testAction() { if let s = targetServer { testConnection(to: s) } }
    @objc func quickConnectAction() { quickConnect() }
    @objc func sortByManual() { sortMode = .manual }
    @objc func sortByName() { sortMode = .name }
    @objc func viewLogAction() { openLogViewer() }

    /// 通知里点「重新连接」时调用：按 serverId 找回服务器再发起连接
    func reconnect(serverId: String) {
        guard let config = try? ConfigStore.shared.load(),
              let server = config.servers.first(where: { $0.id.uuidString == serverId }) else {
            Logger.shared.warn("重连失败：找不到服务器 \(serverId)")
            return
        }
        connect(to: server)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(sortByManual):
            menuItem.state = sortMode == .manual ? .on : .off
        case #selector(sortByName):
            menuItem.state = sortMode == .name ? .on : .off
        default:
            break
        }
        return true
    }

    /// 内置日志查看器（可导出诊断包）；serverId 为空时跟随当前选中的服务器
    @objc private func openLogViewer(serverId: String? = nil) {
        let target = serverId ?? targetServer?.id.uuidString
        if let v = logViewer, let w = v.window, w.isVisible, v.boundServerId == target {
            w.makeKeyAndOrderFront(nil)
            return
        }
        logViewer?.window?.close()
        let v = LogViewerController(serverId: target)
        logViewer = v
        v.showWindow(nil)
        v.window?.makeKeyAndOrderFront(nil)
    }

    /// 快速连接：输入 主机:端口 + 用户名/密码 直接连，可选择是否保存
    private func quickConnect() {
        let hostField = NSTextField(string: "")
        hostField.placeholderString = "10.0.10.68:3389"
        let userField = NSTextField(string: "")
        userField.placeholderString = "用户名"
        let passField = NSSecureTextField(string: "")
        passField.placeholderString = "密码"
        for f in [hostField, userField, passField] {
            f.translatesAutoresizingMaskIntoConstraints = false
            f.widthAnchor.constraint(equalToConstant: 260).isActive = true
            f.heightAnchor.constraint(equalToConstant: 24).isActive = true
        }
        let stack = NSStackView(views: [hostField, userField, passField])
        stack.orientation = .vertical
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 0, bottom: 0, right: 0)
        stack.frame = NSRect(x: 0, y: 0, width: 280, height: 100)

        let a = NSAlert()
        a.messageText = "快速连接"
        a.informativeText = "格式：主机:端口（端口可省略，默认 3389）"
        a.accessoryView = stack
        a.addButton(withTitle: "连接")
        a.addButton(withTitle: "连接并保存")
        a.addButton(withTitle: "取消")
        let resp = a.runModal()
        guard resp == .alertFirstButtonReturn || resp == .alertSecondButtonReturn else { return }

        let raw = hostField.stringValue.trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty else { showError("快速连接", "请输入主机地址"); return }
        let parts = raw.split(separator: ":")
        let host = String(parts.first ?? "")
        let port = parts.count > 1 ? (Int(parts[1]) ?? 3389) : 3389
        guard Server.isValidHost(host) else {
            showError("快速连接", "主机地址只能包含字母、数字、点和连字符（例如 10.0.0.1 或 server.local）")
            return
        }
        guard (1...65535).contains(port) else {
            showError("快速连接", "端口必须在 1 ~ 65535 之间")
            return
        }
        let user = userField.stringValue.trimmingCharacters(in: .whitespaces)
        guard !user.isEmpty else { showError("快速连接", "请输入用户名"); return }

        // 同一台机器（host+port+user）已存在时复用那条记录，避免每存一次就多一条同名条目
        var server = servers.first {
            $0.host.lowercased() == host.lowercased() && $0.port == port && $0.user == user
        } ?? Server(name: raw, host: host, port: port,
                    user: user, password: passField.stringValue)
        server.password = passField.stringValue
        if resp == .alertSecondButtonReturn {
            _ = try? ConfigStore.shared.update(server: server)
            reload()
            sidebarVC.select(id: server.id)
        }
        connect(to: server)
    }

    // MARK: - 导入导出 / 日志

    @objc func exportConfig() {
        let panel = NSSavePanel()
        panel.title = "导出配置"
        panel.nameFieldStringValue = "ubuntu-rdp-servers.json"
        panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url {
            do { try ConfigStore.shared.export(to: url) }
            catch { showError("导出失败", error.localizedDescription) }
        }
    }

    @objc func importConfig() {
        let panel = NSOpenPanel()
        panel.title = "导入配置"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            let incoming = try JSONDecoder().decode(AppConfig.self, from: data)
            // 导入默认会清空现有列表，必须先让用户确认是合并还是替换
            let a = NSAlert()
            a.messageText = "导入配置"
            a.informativeText = """
            文件里共 \(incoming.servers.count) 个服务器，当前已有 \(servers.count) 个。

            合并：保留现有条目，只追加文件里多出来的（按地址+端口+用户名去重）
            替换：清空现有列表，完全使用文件内容
            """
            a.alertStyle = .warning
            a.addButton(withTitle: "合并")
            a.addButton(withTitle: "替换")
            a.addButton(withTitle: "取消")
            switch a.runModal() {
            case .alertFirstButtonReturn:
                _ = try ConfigStore.shared.merge(incoming)
                reload()
                warnMissingPasswords(after: "合并")
            case .alertSecondButtonReturn:
                _ = try ConfigStore.shared.importConfig(from: url)
                reload()
                warnMissingPasswords(after: "导入")
            default:
                Logger.shared.info("导入已取消")
            }
        } catch {
            showError("导入失败", error.localizedDescription)
        }
    }

    /// 导入/合并后提示哪些服务器缺密码：导出文件本就不含密码，不提示的话用户只会看到"用户名或密码错误"
    private func warnMissingPasswords(after action: String) {
        let missing = servers.filter { $0.password.isEmpty }
        guard !missing.isEmpty else { return }
        let names = missing.prefix(5).map { $0.name }.joined(separator: "、")
        let more = missing.count > 5 ? "等 \(missing.count) 台" : ""
        statusLabel.stringValue = "\(action)完成，\(missing.count) 台服务器缺少密码"
        showError("\(action)完成，需要补密码",
                  "\(missing.count) 台服务器没有密码（导出文件不含密码）：\(names)\(more)\n\n请在「编辑服务器」里补全密码后再连接，否则会提示「用户名或密码错误」。")
    }

    // MARK: - 搜索

    func controlTextDidChange(_ obj: Notification) {
        applyFilter()
    }

    // MARK: - 错误

    private func showError(_ title: String, _ msg: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = msg
        a.alertStyle = .warning
        a.addButton(withTitle: "好")
        // 窗口可能已关闭（例如连接回调晚到），此时退回独立弹窗，避免强解包崩溃
        if let win = window, win.isVisible {
            a.beginSheetModal(for: win, completionHandler: nil)
        } else {
            a.runModal()
        }
    }
}

// MARK: - 状态栏容器

private final class StatusbarContainerController: NSViewController {
    private let content: NSViewController
    private let statusLabel: NSTextField
    private let indicator: NSProgressIndicator

    init(contentViewController: NSViewController, statusLabel: NSTextField, indicator: NSProgressIndicator) {
        self.content = contentViewController
        self.statusLabel = statusLabel
        self.indicator = indicator
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = NSView()
        addChild(content)
        content.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content.view)

        let bar = NSView()
        bar.wantsLayer = true
        bar.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.15).cgColor
        bar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar)

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(statusLabel)

        indicator.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(indicator)

        NSLayoutConstraint.activate([
            content.view.topAnchor.constraint(equalTo: view.topAnchor),
            content.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            content.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            content.view.bottomAnchor.constraint(equalTo: bar.topAnchor),

            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            bar.heightAnchor.constraint(equalToConstant: 24),

            statusLabel.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 12),
            statusLabel.centerYAnchor.constraint(equalTo: bar.centerYAnchor),

            indicator.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -12),
            indicator.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
        ])
    }

    var progressIndicator: NSProgressIndicator { indicator }
}

// MARK: - 工具栏项

extension MainWindowController {
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        return [.importConfig, .exportConfig, .flexibleSpace, .search, .logs]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        return toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar,
                 itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id.rawValue {
        case "import":
            let item = NSToolbarItem(itemIdentifier: .importConfig)
            item.label = "导入"; item.paletteLabel = "导入配置"
            item.image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: nil)
            item.action = #selector(importConfig); item.target = self
            return item
        case "export":
            let item = NSToolbarItem(itemIdentifier: .exportConfig)
            item.label = "导出"; item.paletteLabel = "导出配置"
            item.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
            item.action = #selector(exportConfig); item.target = self
            return item
        case "logs":
            let item = NSToolbarItem(itemIdentifier: .logs)
            item.label = "日志"; item.paletteLabel = "查看日志"
            item.image = NSImage(systemSymbolName: "doc.text.magnifyingglass", accessibilityDescription: nil)
            item.action = #selector(viewLogAction); item.target = self
            return item
        case "search":
            let item = NSSearchToolbarItem(itemIdentifier: .search)
            item.searchField = searchItem
            return item
        default: return nil
        }
    }
}

extension NSToolbarItem.Identifier {
    static let importConfig = NSToolbarItem.Identifier("import")
    static let exportConfig = NSToolbarItem.Identifier("export")
    static let logs         = NSToolbarItem.Identifier("logs")
    static let search       = NSToolbarItem.Identifier("search")
}
