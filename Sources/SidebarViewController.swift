import Cocoa

/// 侧边栏：服务器列表（Finder 风格，带图标）
final class SidebarViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {

    private let tableView = NSTableView()
    private let addButton = NSButton()
    private let emptyLabel = NSTextField(labelWithString: "")

    var servers: [Server] = [] {
        didSet {
            tableView.reloadData()
            updateEmptyState()
        }
    }
    /// 已连接的服务器 id 集合：用于在列表行上显示状态点
    var connectedIds: Set<String> = [] {
        didSet {
            guard connectedIds != oldValue else { return }
            // reloadData 会丢掉选中行，这里显式保留，否则"断开/连接"等按选中项操作的动作会拿不到服务器
            let keep = tableView.selectedRow
            tableView.reloadData()
            if keep >= 0, keep < servers.count {
                tableView.selectRowIndexes(IndexSet(integer: keep), byExtendingSelection: false)
            }
        }
    }
    var selectedServer: Server? {
        let row = tableView.selectedRow
        guard row >= 0, row < servers.count else { return nil }
        return servers[row]
    }
    var onSelect: ((Server?) -> Void)?
    var onAdd: (() -> Void)?
    var onEdit: ((Server) -> Void)?
    var onDelete: ((Server) -> Void)?
    var onConnect: ((Server) -> Void)?
    var onDisconnect: ((Server) -> Void)?
    var onTest: ((Server) -> Void)?
    /// 拖动排序后的新顺序（只传 id，顺序由上层落库）
    var onReorder: (([UUID]) -> Void)?
    /// 是否允许拖动排序：有搜索过滤或按名称排序时关闭
    var allowsReorder: Bool = true {
        didSet {
            guard allowsReorder != oldValue else { return }
            tableView.registerForDraggedTypes(allowsReorder ? [.string] : [])
        }
    }

    override func loadView() {
        view = NSView()
        buildUI()
    }

    private func buildUI() {
        tableView.style = .inset
        tableView.dataSource = self
        tableView.delegate = self
        tableView.allowsMultipleSelection = false
        tableView.rowSizeStyle = .default
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.backgroundColor = .clear
        tableView.target = self
        tableView.doubleAction = #selector(rowDoubleClicked)

        let col = NSTableColumn(identifier: .init("server"))
        tableView.addTableColumn(col)

        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)

        // 底部添加按钮
        addButton.title = "添加服务器"
        addButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        addButton.imagePosition = .imageLeading
        addButton.bezelStyle = .rounded
        addButton.controlSize = .regular
        addButton.translatesAutoresizingMaskIntoConstraints = false
        addButton.target = self
        addButton.action = #selector(addClicked)
        view.addSubview(addButton)

        // 空状态提示
        emptyLabel.stringValue = "没有服务器\n点击下方添加"
        emptyLabel.alignment = .center
        emptyLabel.font = .systemFont(ofSize: 13)
        emptyLabel.textColor = .tertiaryLabelColor
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: addButton.topAnchor, constant: -8),

            addButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            addButton.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),

            emptyLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -20),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 16),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16),
        ])

        updateEmptyState()
        setupContextMenu()
        tableView.registerForDraggedTypes([.string])
        tableView.draggingDestinationFeedbackStyle = .gap
    }

    private func updateEmptyState() {
        emptyLabel.isHidden = !servers.isEmpty
    }

    // MARK: - 右键菜单

    private func setupContextMenu() {
        let menu = NSMenu()
        menu.addItem(withTitle: "连接", action: #selector(menuConnect), keyEquivalent: "").target = self
        menu.addItem(withTitle: "断开连接", action: #selector(menuDisconnect), keyEquivalent: "").target = self
        menu.addItem(withTitle: "测试连接", action: #selector(menuTest), keyEquivalent: "").target = self
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "编辑", action: #selector(menuEdit), keyEquivalent: "").target = self
        menu.addItem(withTitle: "删除", action: #selector(menuDelete), keyEquivalent: "").target = self
        tableView.menu = menu
    }

    private func actionForRow(_ block: (Server) -> Void) {
        let row = tableView.clickedRow
        guard row >= 0, row < servers.count else { return }
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        block(servers[row])
    }

    @objc private func menuConnect() { actionForRow { onConnect?($0) } }
    @objc private func menuDisconnect() { actionForRow { onDisconnect?($0) } }
    @objc private func menuTest() { actionForRow { onTest?($0) } }
    @objc private func menuEdit() { actionForRow { onEdit?($0) } }
    @objc private func menuDelete() { actionForRow { onDelete?($0) } }

    func select(id: UUID?) {
        guard let id = id, let idx = servers.firstIndex(where: { $0.id == id }) else {
            tableView.deselectAll(nil)
            return
        }
        tableView.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
        tableView.scrollRowToVisible(idx)
    }

    // MARK: - NSTableViewDataSource

    func numberOfRows(in tableView: NSTableView) -> Int { servers.count }

    // MARK: - NSTableViewDelegate

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < servers.count else { return nil }
        let s = servers[row]

        let id = NSUserInterfaceItemIdentifier("ServerCell")
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? ServerCell
            ?? ServerCell()
        cell.identifier = id

        // 新 cell 首次创建时构建子视图（复用时跳过，只更新内容）
        if cell.imageView == nil {
            let iv = NSImageView()
            iv.imageScaling = .scaleProportionallyDown
            iv.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(iv)
            cell.imageView = iv

            let tf = NSTextField(labelWithString: "")
            tf.isBordered = false
            tf.drawsBackground = false
            tf.isEditable = false
            tf.lineBreakMode = .byTruncatingTail
            tf.font = .systemFont(ofSize: 13, weight: .medium)
            tf.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(tf)
            cell.textField = tf

            NSLayoutConstraint.activate([
                iv.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                iv.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                iv.widthAnchor.constraint(equalToConstant: 22),
                iv.heightAnchor.constraint(equalToConstant: 22),

                tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 6),
                tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                // 右侧留出状态点的位置
                tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -24),
            ])
        }

        // 更新内容
        let connected = connectedIds.contains(s.id.uuidString)
        cell.imageView?.image = NSImage(systemSymbolName: "desktopcomputer",
                                       accessibilityDescription: "服务器")
        cell.imageView?.symbolConfiguration = .init(pointSize: 16, weight: .regular)
        cell.imageView?.contentTintColor = connected ? .controlAccentColor : .secondaryLabelColor
        cell.textField?.stringValue = s.name
        cell.textField?.textColor = .labelColor
        cell.statusDot.isHidden = !connected

        return cell
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { 36 }

    func tableViewSelectionDidChange(_ notification: Notification) {
        onSelect?(selectedServer)
    }

    // MARK: - 拖动排序

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard allowsReorder, row >= 0, row < servers.count else { return nil }
        let item = NSPasteboardItem()
        item.setString(servers[row].id.uuidString, forType: .string)
        return item
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo,
                   proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        guard allowsReorder else { return [] }
        // 只做"插入到行之间"，不支持拖到行上覆盖
        if dropOperation == .on {
            tableView.setDropRow(row, dropOperation: .above)
        }
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo,
                   row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard allowsReorder,
              let raw = info.draggingPasteboard.string(forType: .string),
              let id = UUID(uuidString: raw),
              let from = servers.firstIndex(where: { $0.id == id }) else { return false }

        var to = row
        if to > from { to -= 1 }
        guard to != from else { return false }

        var list = servers
        let moved = list.remove(at: from)
        list.insert(moved, at: min(to, list.count))
        servers = list
        if let idx = list.firstIndex(where: { $0.id == id }) {
            tableView.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
        }
        onReorder?(list.map { $0.id })
        return true
    }

    // 右键菜单
    func tableView(_ tableView: NSTableView, rowActionsForRow row: Int,
                   edge: NSTableView.RowActionEdge) -> [NSTableViewRowAction] {
        guard edge == .trailing, row < servers.count else { return [] }
        let edit = NSTableViewRowAction(style: .regular, title: "编辑") { [weak self] _, r in
            tableView.selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false)
            guard let self = self, r < self.servers.count else { return }
            self.onEdit?(self.servers[r])
        }
        edit.backgroundColor = .systemBlue
        let del = NSTableViewRowAction(style: .destructive, title: "删除") { [weak self] _, r in
            tableView.selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false)
            guard let self = self, r < self.servers.count else { return }
            self.onDelete?(self.servers[r])
        }
        return [del, edit]
    }

    // MARK: - 动作

    @objc private func addClicked() { onAdd?() }

    @objc private func rowDoubleClicked() {
        if let s = selectedServer { onConnect?(s) }
    }
}

/// 侧边栏行：名称右侧带一个"已连接"状态点
private final class ServerCell: NSTableCellView {
    let statusDot = NSView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        statusDot.wantsLayer = true
        statusDot.layer?.cornerRadius = 4
        statusDot.layer?.backgroundColor = NSColor.systemGreen.cgColor
        statusDot.translatesAutoresizingMaskIntoConstraints = false
        statusDot.isHidden = true
        addSubview(statusDot)
        NSLayoutConstraint.activate([
            statusDot.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            statusDot.centerYAnchor.constraint(equalTo: centerYAnchor),
            statusDot.widthAnchor.constraint(equalToConstant: 8),
            statusDot.heightAnchor.constraint(equalToConstant: 8),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}
