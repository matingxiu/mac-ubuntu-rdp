import Foundation

/// 配置读写错误
enum ConfigError: LocalizedError {
    case parseError(String)
    case writeError(String)
    case readError(String)

    var errorDescription: String? {
        switch self {
        case .parseError(let m): return "配置解析失败：\(m)"
        case .writeError(let m): return "配置写入失败：\(m)"
        case .readError(let m): return "配置读取失败：\(m)"
        }
    }
}

/// 配置存储：负责 JSON 读写、旧格式迁移、导入导出
final class ConfigStore {
    static let shared = ConfigStore()

    private let configDir: String
    private let configPath: String
    private let legacyPath: String
    /// 配置读写的串行队列：进程内多处"读-改-写"（保存服务器、回写指纹、记忆选中项）
    /// 如果同时发生，后写的会覆盖前者，所以统一串到这条队列上
    private let queue = DispatchQueue(label: "com.mtx.ubuntu-rdp.config")

    private init() {
        let home = NSHomeDirectory()
        configDir = (home as NSString).appendingPathComponent(".config/ubuntu-rdp")
        configPath = (configDir as NSString).appendingPathComponent("servers.json")
        legacyPath = (configDir as NSString).appendingPathComponent("config")
    }

    var configURL: URL { URL(fileURLWithPath: configPath) }
    var configDirURL: URL { URL(fileURLWithPath: configDir) }

    private func ensureDir() {
        try? FileManager.default.createDirectory(at: configDirURL, withIntermediateDirectories: true)
        // 配置里有明文密码，目录只允许本人访问
        chmod(configDir, 0o700)
    }

    // MARK: - 读写

    /// 加载配置（自动迁移旧格式）
    func load() throws -> AppConfig {
        try queue.sync { try loadUnlocked() }
    }

    private func loadUnlocked() throws -> AppConfig {
        ensureDir()
        guard FileManager.default.fileExists(atPath: configPath) else {
            if FileManager.default.fileExists(atPath: legacyPath) {
                Logger.shared.info("检测到旧配置，开始迁移")
                return try migrateFromLegacy()
            }
            let empty = AppConfig.empty
            try writeUnlocked(empty)
            return empty
        }

        do {
            let data = try Data(contentsOf: configURL)
            let config = try JSONDecoder().decode(AppConfig.self, from: data)

            Logger.shared.debug("加载配置成功，共 \(config.servers.count) 个服务器")
            return config
        } catch {
            Logger.shared.error("配置解析失败：\(error)")
            throw ConfigError.parseError(error.localizedDescription)
        }
    }

    /// 保存配置：密码随配置一起落盘（目录 0700、文件 0600，仅本人可读）
    func write(_ config: AppConfig) throws {
        try queue.sync { try writeUnlocked(config) }
    }

    private func writeUnlocked(_ config: AppConfig) throws {
        ensureDir()
        let toPersist = config

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        do {
            let data = try encoder.encode(toPersist)
            // 覆盖前留一份上一次的配置：误导入/逻辑性覆盖时还能捞回来
            backupExistingConfig()
            try data.write(to: configURL, options: .atomic)
            // 文件仍可能被误读，权限统一收紧
            chmod(configPath, 0o600)
        } catch {
            throw ConfigError.writeError(error.localizedDescription)
        }
    }

    /// 保留最近一次成功写入的配置（servers.json.bak，权限同样 0600）
    private func backupExistingConfig() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: configPath) else { return }
        let backup = configPath + ".bak"
        try? fm.removeItem(atPath: backup)
        do {
            try fm.copyItem(atPath: configPath, toPath: backup)
            chmod(backup, 0o600)
        } catch {
            Logger.shared.warn("配置备份失败：\(error.localizedDescription)")
        }
    }

    /// 原子更新单个服务器（整个"读-改-写"在队列内完成）
    func update(server: Server) throws -> AppConfig {
        try queue.sync {
            var config = try loadUnlocked()
            if let idx = config.servers.firstIndex(where: { $0.id == server.id }) {
                config.servers[idx] = server
            } else {
                config.servers.append(server)
            }
            try writeUnlocked(config)
            return config
        }
    }

    /// 删除服务器
    func delete(id: UUID) throws -> AppConfig {
        try queue.sync {
            var config = try loadUnlocked()
            config.servers.removeAll { $0.id == id }
            if config.lastSelectedId == id { config.lastSelectedId = nil }
            try writeUnlocked(config)
            return config
        }
    }

    // MARK: - 导入导出

    func export(to url: URL) throws {
        try queue.sync {
            let config = try loadUnlocked()
            // 导出不含密码，避免把凭据随配置文件外发
            var sanitized = config
            sanitized.servers = config.servers.map { s in
                var copy = s
                copy.password = ""
                return copy
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
            let data = try encoder.encode(sanitized)
            try data.write(to: url, options: .atomic)
            chmod(url.path, 0o600)
        }
    }

    func importConfig(from url: URL) throws -> AppConfig {
        try queue.sync {
            let data = try Data(contentsOf: url)
            var config = try JSONDecoder().decode(AppConfig.self, from: data)
            config.servers = Self.deduplicated(config.servers)
            // lastSelectedId 可能指向被去重掉的条目
            if let id = config.lastSelectedId, !config.servers.contains(where: { $0.id == id }) {
                config.lastSelectedId = nil
            }
            try writeUnlocked(config)
            return config
        }
    }

    /// 按 id 去重（保留第一次出现的条目）：手工编辑/多次合并的文件里可能出现重复 id，
    /// 不去重会表现为侧边栏两行完全相同、编辑其中一行却改不动另一行
    static func deduplicated(_ servers: [Server]) -> [Server] {
        var seen = Set<UUID>()
        return servers.filter { seen.insert($0.id).inserted }
    }

    /// 合并导入：按 (host, port, user) 去重，并跳过 id 已存在的条目（避免 id 重复），
    /// 保留现有条目，只追加文件里没有的
    @discardableResult
    func merge(_ incoming: AppConfig) throws -> AppConfig {
        var added = 0
        let result = try queue.sync { () -> AppConfig in
            var config = try loadUnlocked()
            var keys = Set(config.servers.map { "\($0.host)|\($0.port)|\($0.user)" })
            var ids = Set(config.servers.map { $0.id })
            for s in incoming.servers where !keys.contains("\(s.host)|\(s.port)|\(s.user)") && !ids.contains(s.id) {
                config.servers.append(s)
                keys.insert("\(s.host)|\(s.port)|\(s.user)")
                ids.insert(s.id)
                added += 1
            }
            try writeUnlocked(config)
            return config
        }
        Logger.shared.info("合并导入完成：新增 \(added) 个，当前共 \(result.servers.count) 个")
        return result
    }

    /// 按给定 id 顺序重排（拖动排序后调用）
    func reorder(ids: [UUID]) throws -> AppConfig {
        try queue.sync {
            var config = try loadUnlocked()
            // 用 reduce 建索引：历史数据里万一有重复 id，也不会像 uniqueKeysWithValues 那样直接崩溃
            let map = config.servers.reduce(into: [UUID: Server]()) { $0[$1.id] = $1 }
            var ordered = ids.compactMap { map[$0] }
            // 兜底：把不在 ids 里的条目补在后面，避免丢数据
            let known = Set(ids)
            ordered.append(contentsOf: config.servers.filter { !known.contains($0.id) })
            config.servers = ordered
            try writeUnlocked(config)
            return config
        }
    }

    // MARK: - 旧格式迁移

    private func migrateFromLegacy() throws -> AppConfig {
        let content = (try? String(contentsOfFile: legacyPath, encoding: .utf8)) ?? ""
        func extract(_ key: String) -> String? {
            // 逐行匹配（原来是正则 ^KEY=.* 不带 anchorsMatchLines，只有第一行能命中，
            // USER/PASS 会静默落成默认值；现在迁移后要删旧文件，那等于丢凭据）
            let prefix = "\(key)="
            guard let line = content.split(separator: "\n", omittingEmptySubsequences: false)
                .map({ $0.trimmingCharacters(in: .whitespaces) })
                .first(where: { $0.hasPrefix(prefix) }) else { return nil }
            var value = String(line.dropFirst(prefix.count))
            if value.hasPrefix("'") { value.removeFirst() }
            if value.hasSuffix("'") { value.removeLast() }
            return value.isEmpty ? nil : value
        }

        let serverStr = extract("SERVER") ?? "192.168.1.100:3389"
        let parts = serverStr.split(separator: ":")
        let host = String(parts.first ?? "")
        let port = parts.count > 1 ? (Int(parts[1]) ?? 3389) : 3389

        let server = Server(
            name: "Ubuntu 主机",
            host: host,
            port: port,
            user: extract("USER") ?? "username",
            password: extract("PASS") ?? "",
            width: Int(extract("WIDTH") ?? "1920") ?? 1920,
            height: Int(extract("HEIGHT") ?? "1080") ?? 1080,
            windowMode: extract("WINDOW_MODE") ?? "smart"
        )
        let config = AppConfig(servers: [server], lastSelectedId: server.id)
        // 这里已在 queue.sync 内（loadUnlocked → migrateFromLegacy），必须用 Unlocked 版本，否则自锁
        try writeUnlocked(config)
        // 旧文件里是明文密码，迁移成功后就删掉，避免长期残留一份凭据副本
        try? FileManager.default.removeItem(atPath: legacyPath)
        Logger.shared.info("迁移完成：\(server.name) @ \(server.address)")
        return config
    }
}
