import Foundation
import AppKit
import ApplicationServices
import CryptoKit
import Darwin

/// 连接错误
enum ConnectionError: LocalizedError {
    case invalidConfig
    case scriptWriteFailed(String)
    case launchFailed(String)
    case unreachable
    case testFailed(String)
    case certificateChanged(String, String)

    var errorDescription: String? {
        switch self {
        case .invalidConfig: return "服务器配置无效（检查名称、地址、用户名、端口）"
        case .scriptWriteFailed(let m): return "无法写入运行脚本：\(m)"
        case .launchFailed(let m): return "启动 FreeRDP 失败：\(m)"
        case .unreachable: return "无法连接到服务器（端口不可达）"
        case .testFailed(let m): return "测试连接失败：\(m)"
        case .certificateChanged(let trusted, let current):
            return """
            服务器证书指纹已变化，连接已阻止（可能是中间人攻击或服务器重装）。

            已信任：\(trusted)
            当前证书：\(current)

            确认服务器确实变更过，可在弹窗里点「清除指纹并重试」。
            """
        }
    }
}

/// 活跃连接信息
struct ActiveConnection {
    let server: Server
    let process: Process
    let logPath: String
    /// 本次连接启动时间：用于区分"没连上就退出"和"连上后中途掉线"
    let startedAt: Date
    /// 连接期间周期采样窗口尺寸：用户直接关远程窗口（不点「断开」）时也能记住最后大小
    var sampler: Timer?
}

/// FreeRDP 连接管理器（支持多连接并行）
final class ConnectionManager {
    static let shared = ConnectionManager()

    private let baseDir: URL
    /// 活跃连接：serverId → 连接信息
    private(set) var activeConnections: [String: ActiveConnection] = [:]
    /// 最近一次启动连接的日志路径（Dictionary 无序，不能靠 suffix 取“最后一个”）
    private var lastLogPath: String?
    /// 用户主动断开的连接 id：用于区分"用户断开"和"异常掉线"，避免误提示
    private var intentionallyClosed: Set<String> = []

    /// 活跃连接变化时的回调（主线程）
    var onConnectionsChanged: (() -> Void)?
    /// 首次连接失败（含失败原因），用于弹窗提示
    var onConnectionFailed: ((Server, String) -> Void)?
    /// 会话建立后结束（含原因）
    var onSessionDropped: ((Server, String) -> Void)?
    /// 连接发起后迟迟没建立会话（例如服务端会话被占用），用于给用户可见提示
    var onSessionTimeout: ((Server) -> Void)?
    /// 连接确已建立（窗口已出现），用于隐藏主窗口等体验动作
    var onConnectionEstablished: ((Server) -> Void)?

    private init() {
        baseDir = Logger.logDirectory
        cleanOldArtifacts()
    }

    /// 清理 7 天前的连接日志与 runner 脚本，避免目录无限膨胀
    private func cleanOldArtifacts() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: baseDir,
                                                     includingPropertiesForKeys: [.contentModificationDateKey]) else {
            return
        }
        let cutoff = Date().addingTimeInterval(-7 * 24 * 3600)
        for url in items {
            let name = url.lastPathComponent
            guard name.hasPrefix("freerdp_") || name.hasPrefix("runner_") else { continue }
            if activeConnections.values.contains(where: { $0.logPath == url.path }) { continue }
            guard let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate else { continue }
            if date < cutoff {
                try? fm.removeItem(at: url)
            }
        }
    }

    // MARK: - 缓存的 FreeRDP 路径

    private static let cachedFreerdpPath: String = {
        let wrapperPath = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Resources/FreeRDP.app/Contents/MacOS/sdl-freerdp").path
        if FileManager.default.isExecutableFile(atPath: wrapperPath) {
            return wrapperPath
        }
        let candidates = [
            "/opt/homebrew/bin/sdl-freerdp",
            "/usr/local/bin/sdl-freerdp",
            "/opt/homebrew/bin/xfreerdp",
            "/usr/local/bin/xfreerdp"
        ]
        for p in candidates where FileManager.default.isExecutableFile(atPath: p) {
            return p
        }
        return "/opt/homebrew/bin/sdl-freerdp"
    }()

    var freerdpPath: String { Self.cachedFreerdpPath }

    var freerdpInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: freerdpPath)
    }

    var isFreeRDPBundled: Bool {
        freerdpPath.contains(Bundle.main.bundlePath)
    }

    private var opensslModulesPath: String {
        URL(fileURLWithPath: freerdpPath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Frameworks")
            .appendingPathComponent("ossl-modules")
            .path
    }

    // MARK: - 多连接管理

    /// 当前活跃的服务器列表（用于 Dock 菜单和窗口菜单）
    var activeServers: [Server] {
        activeConnections.values.map { $0.server }.sorted { $0.name < $1.name }
    }

    /// 指定服务器是否已连接
    func isConnected(_ serverId: String) -> Bool {
        activeConnections[serverId]?.process.isRunning ?? false
    }

    // MARK: - 连接

    /// 启动 RDP 连接（支持同时打开多个）
    @discardableResult
    func connect(to server: Server) -> Result<Void, ConnectionError> {
        Logger.shared.info("开始连接：\(server.name) @ \(server.address)")

        guard server.isValid else {
            Logger.shared.error("配置无效")
            return .failure(.invalidConfig)
        }

        guard freerdpInstalled else {
            Logger.shared.error("FreeRDP 未安装：\(freerdpPath)")
            return .failure(.launchFailed("FreeRDP 未安装，请运行：brew install freerdp"))
        }

        // TOFU 校验：已记录过指纹时，与 FreeRDP 已固定的 host key 比对，不一致直接拦下
        if let trusted = server.trustedFingerprint, !trusted.isEmpty,
           let current = Self.certificateFingerprint(host: server.host, port: server.port),
           current != trusted {
            Logger.shared.error("证书指纹不一致：已信任=\(trusted)，当前=\(current)")
            return .failure(.certificateChanged(trusted, current))
        }

        // 如果该服务器已连接，直接激活窗口
        let serverId = server.id.uuidString
        if let existing = activeConnections[serverId], existing.process.isRunning {
            Logger.shared.info("\(server.name) 已连接，激活窗口")
            activateWindow(serverId: serverId)
            return .success(())
        }

        // 每个连接使用独立的脚本/日志文件（以 serverId 区分）
        // 凭据不再落盘：通过子进程环境变量传入，脚本里只引用 ${RDP_USER}/${RDP_PASS}
        let runnerPath = baseDir.appendingPathComponent("runner_\(serverId).sh").path
        let logPath = baseDir.appendingPathComponent("freerdp_\(serverId).log").path

        // 上一轮可能刚被用户断开、进程还在退出：清掉"主动断开"标记，
        // 否则这一轮真掉线时会被误当成主动断开而静默
        intentionallyClosed.remove(serverId)
        // 旧连接登记可能还没被退出回调清掉：先停掉它的尺寸采样定时器，
        // 否则旧 timer 会一直挂在 RunLoop 上（每 5 秒空转）直到 App 退出
        activeConnections[serverId]?.sampler?.invalidate()

        let script = buildRunnerScript(for: server)
        do {
            try script.write(toFile: runnerPath, atomically: true, encoding: .utf8)
            chmod(runnerPath, 0o600)
        } catch {
            return .failure(.scriptWriteFailed(error.localizedDescription))
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-l", runnerPath]
        process.qualityOfService = .userInteractive

        // 凭据通过环境变量传给子进程：不落盘、也不受密码里的引号/特殊字符影响
        var env = ProcessInfo.processInfo.environment
        env["RDP_USER"] = server.user
        env["RDP_PASS"] = server.password
        process.environment = env

        // 同名日志先删除再创建，避免上一轮会话的尾部内容残留在文件里
        try? FileManager.default.removeItem(atPath: logPath)
        FileManager.default.createFile(atPath: logPath, contents: nil)
        if let fh = try? FileHandle(forWritingTo: URL(fileURLWithPath: logPath)) {
            process.standardOutput = fh
            process.standardError = fh
        }

        let serverName = server.name
        let startDate = Date()
        let conn = ActiveConnection(server: server, process: process, logPath: logPath, startedAt: startDate)
        process.terminationHandler = { [weak self] proc in
            let uptime = Date().timeIntervalSince(startDate)
            let status = proc.terminationStatus
            let cleanExit = (proc.terminationReason == .exit) && (status == 0)
            Logger.shared.info("FreeRDP 进程退出：\(serverName)，PID=\(proc.processIdentifier)，运行 \(Int(uptime)) 秒，退出码 \(status)，reason=\(proc.terminationReason.rawValue)")
            DispatchQueue.main.async {
                self?.handleProcessExit(serverId: serverId, server: server,
                                        process: proc,
                                        logPath: logPath, uptime: uptime,
                                        cleanExit: cleanExit, exitStatus: status)
            }
        }

        // 先登记再启动：若进程启动后瞬间退出，terminationHandler 可能在登记之前就把条目删掉，留下幽灵记录
        activeConnections[serverId] = conn
        lastLogPath = logPath

        do {
            try process.run()
            onConnectionsChanged?()
            Logger.shared.info("FreeRDP 已启动：\(server.name)，PID=\(process.processIdentifier)，⌃⌘交换=\(server.swapCtrlCmd ? "开" : "关")")

            // 关于"启动时闪一个铺满屏幕的黑窗口"：
            // 根因是 FreeRDP 的 SDL 客户端用"像素尺寸当逻辑点"建窗（Retina 上等于 2 倍大），
            // 随后 resizeToScale() 再除以像素密度缩回正常大小，于是先出现一个接近全屏的黑窗。
            // 已通过补丁 patches/freerdp-3.30.0-sdl-hidpi-window-size.patch 从根上修复。
            //
            // 注：不要再用 NSRunningApplication.hide() 去遮这个窗口——该进程由 bash 拉起、
            // 未经 LaunchServices 注册，NSRunningApplication(pid) 返回 nil，hide() 恒为 false，
            // 属于空操作（实测确认）。
            let pid = process.processIdentifier
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                self?.confirmWindowAppeared(serverId: serverId, pid: pid, attempt: 0)
            }

            return .success(())
        } catch {
            activeConnections.removeValue(forKey: serverId)
            return .failure(.launchFailed(error.localizedDescription))
        }
    }

    /// 确认会话是否真的建立（每秒重试一次，最多约 15 秒）。
    /// 判定依据是 FreeRDP 日志：成功握手后才会出现 `gdi_init_ex`（帧缓冲初始化）与动态通道加载；
    /// 只看"运行时长"或"窗口出现"都不行——SDL 在认证前就会建窗，慢失败（如地址不可达要 10 秒）
    /// 会被误判成已连上，从而把"连接失败"提示成"会话已结束"。
    private func confirmWindowAppeared(serverId: String, pid: pid_t, attempt: Int) {
        guard let conn = activeConnections[serverId], conn.process.isRunning else { return }

        // 这里只负责"界面动作"：窗口出现就认为可以收起主窗口、记尺寸、激活前台。
        // 不用日志标记判断——FreeRDP 写日志带 4KB 缓冲，会话期间这些行往往还没落盘，
        // 用它做判据会把"连上了"误判成"没连上"。是否需要报错，等进程退出时再判定。
        let rect = WindowMetrics.mainWindowRect(pid: pid)

        if let rect = rect {
            startSizeSampling(serverId: serverId, pid: pid)
            if let app = NSRunningApplication(processIdentifier: pid) {
                app.activate(options: [.activateAllWindows])
                Logger.shared.info("已激活 FreeRDP 窗口（连接就绪）")
            }
            // 记住这次的远程窗口尺寸，下次连接沿用（换大屏时会被屏幕尺寸限制）
            Self.rememberWindowSize(rect, for: serverId)
            onConnectionEstablished?(conn.server)
            // 首次连接成功：把 FreeRDP 已固定的 host key 指纹落库，供后续连接比对
            if conn.server.trustedFingerprint == nil,
               let fp = Self.certificateFingerprint(host: conn.server.host, port: conn.server.port) {
                var updated = conn.server
                updated.trustedFingerprint = fp
                if (try? ConfigStore.shared.update(server: updated)) != nil {
                    Logger.shared.info("已记录证书指纹：\(fp)")
                } else {
                    Logger.shared.warn("证书指纹记录失败：\(fp)")
                }
            }
            return
        }

        guard attempt < 15 else {
            Logger.shared.warn("15 秒内未出现远程窗口（\(conn.server.name)）")
            onSessionTimeout?(conn.server)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.confirmWindowAppeared(serverId: serverId, pid: pid, attempt: attempt + 1)
        }
    }

    /// 断开指定连接（3 秒内没退出就强制结束）
    func disconnect(serverId: String) {
        guard let conn = activeConnections[serverId] else { return }

        // 进程已经自己退出：只清理登记，不要写"主动断开"标记。
        // 否则这个 id 会一直留在集合里，下次该服务器真掉线时被误判成主动断开而静默。
        guard conn.process.isRunning else {
            activeConnections.removeValue(forKey: serverId)
            onConnectionsChanged?()
            return
        }

        // 标记为主动断开：进程退出时不再触发"异常掉线"提示
        intentionallyClosed.insert(serverId)

        Logger.shared.info("断开连接：\(conn.server.name)")
        let pid = conn.process.processIdentifier
        // 断开前记下用户调整后的窗口尺寸，下次连接沿用
        if let rect = WindowMetrics.mainWindowRect(pid: pid) {
            Self.rememberWindowSize(rect, for: serverId)
        }
        stopSizeSampling(serverId: serverId)
        conn.process.terminate()

        // 网络卡住时 FreeRDP 可能忽略 SIGTERM，兜底强杀
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            guard let self = self,
                  let still = self.activeConnections[serverId],
                  still.process.isRunning else { return }
            Logger.shared.warn("\(still.server.name) 3 秒内未退出，强制结束 PID=\(pid)")
            kill(pid, SIGKILL)
        }
    }

    /// 终止所有 FreeRDP 进程（App 退出时调用）
    func terminateAll() {
        let pids: [pid_t] = activeConnections.values
            .filter { $0.process.isRunning }
            .map { $0.process.processIdentifier }
        for (id, conn) in activeConnections {
            intentionallyClosed.insert(id)
            conn.sampler?.invalidate()
            if conn.process.isRunning {
                Logger.shared.info("终止 FreeRDP：\(conn.server.name)，PID=\(conn.process.processIdentifier)")
                conn.process.terminate()
            }
            activeConnections.removeValue(forKey: id)
        }
        // 退出时 FreeRDP 可能忽略 SIGTERM：等 1.5 秒还在的直接 SIGKILL，避免残留进程占着服务端会话
        guard !pids.isEmpty else { return }
        let deadline = Date().addingTimeInterval(1.5)
        while Date() < deadline {
            if pids.allSatisfy({ kill($0, 0) != 0 }) { return }
            usleep(100_000)
        }
        for pid in pids where kill(pid, 0) == 0 {
            Logger.shared.warn("退出时 FreeRDP 未响应 SIGTERM，强制结束 PID=\(pid)")
            kill(pid, SIGKILL)
        }
    }

    // MARK: - 退出后的判定：连接失败 / 会话结束

    /// 进程退出后的统一处理（主线程）
    ///
    /// 只做"提示"，不做自动重连：FreeRDP 在"用户关窗"和"服务端/网络断开"时返回的退出码都是 131，
    /// 客户端无法区分，自动重连必然在用户主动关窗时误触发。
    private func handleProcessExit(serverId: String, server: Server, process: Process,
                                   logPath: String,
                                   uptime: TimeInterval, cleanExit: Bool, exitStatus: Int32) {
        // 只处理"当前登记的这条连接"的退出：用户可能在上一条还在退出时又点了连接，
        // 此时字典里已经是新进程，旧回调若照旧 removeValue 会把新连接删掉（状态栏/断开按钮全乱）
        guard let current = activeConnections[serverId], current.process === process else {
            Logger.shared.info("忽略过期进程退出回调：\(server.name)，PID=\(process.processIdentifier)")
            return
        }
        stopSizeSampling(serverId: serverId)
        let intentional = intentionallyClosed.remove(serverId) != nil
        activeConnections.removeValue(forKey: serverId)
        onConnectionsChanged?()

        if intentional {
            Logger.shared.info("\(server.name) 已主动断开")
            return
        }

        if cleanExit {
            Logger.shared.info("\(server.name) 进程正常退出")
            return
        }

        let reason = Self.diagnoseFailure(logPath: logPath)
        // 是否"根本没连上"：两条独立证据，任一成立即视为"连上过"——
        //   1) 日志里有会话初始化标记（退出后缓冲一定已落盘，所以这里读是可信的）；
        //   2) 退出码 131（FreeRDP 正常退出路径，用户关窗/服务端断开都是它）且运行超过 3 秒。
        // 慢失败（地址不可达）退出码是 141/134，不会命中；黑窗阶段就关掉（<3 秒）仍旧按失败处理。
        let sessionWasUp = Self.logShowsSessionStarted(logPath) || (exitStatus == 131 && uptime >= 3)
        let failedToConnect = !sessionWasUp

        if failedToConnect {
            Logger.shared.error("\(server.name) 连接失败：\(reason)")
            onConnectionFailed?(server, reason)
        } else {
            let dropReason = Self.isWeakReason(reason)
                ? "会话已结束（可能是关闭窗口、网络中断或对端结束）"
                : reason
            Logger.shared.warn("\(server.name) 会话已结束：\(dropReason)")
            onSessionDropped?(server, dropReason)
        }
    }

    /// 兜底类原因（日志里没有明确错误），给"会话掉线"换成中性文案
    static func isWeakReason(_ reason: String) -> Bool {
        reason.hasPrefix("日志最后一条") || reason == "未知原因" || reason == "进程已退出，但没有产生日志"
    }

    /// 日志里是否出现过"会话已初始化"的标记（只有成功握手后才会出现）
    static func logShowsSessionStarted(_ path: String) -> Bool {
        let text = Logger.lossyText(path)
        return text.contains("gdi_init_ex") || text.contains("dvcman_load_addin")
    }

    /// 从 FreeRDP 日志尾部提取失败原因（中文）
    static func diagnoseFailure(logPath: String) -> String {
        // 用容错解码：日志里只要有一个坏字节，严格 UTF-8 读取会整体失败，
        // 提示就会变成"没有产生日志"，把真正的报错掩盖掉
        let text = Logger.lossyText(logPath)
        guard !text.isEmpty else {
            return "进程已退出，但没有产生日志"
        }
        let lines = text.split(separator: "\n").map(String.init)
        let tail = lines.suffix(200).joined(separator: "\n")

        // 顺序敏感：越具体的规则越靠前
        let rules: [(String, String)] = [
            ("Could not find user in SAM database", "服务端找不到该用户（服务端缓存的凭据可能已过期）"),
            ("STATUS_LOGON_FAILURE", "用户名或密码错误"),
            ("LOGON_FAILURE", "用户名或密码错误"),
            ("SEC_E_NO_CREDENTIALS", "服务端拒绝凭据（用户名或密码错误）"),
            ("authentication failure", "认证失败（用户名或密码错误）"),
            ("ERRINFO_RPC_INITIATED_DISCONNECT", "服务端在另一个会话里主动断开了本连接（可能是被顶掉）"),
            ("ERRINFO_LOGOFF_BY_USER", "服务端用户已注销，会话结束"),
            ("ERRCONNECT_SECURITY_NEGO_CONNECT_FAILED", "加密协商失败（服务端安全设置不兼容）"),
            ("does not match the expected host key", "服务器证书与本地记录不一致（可能重装或中间人）"),
            ("BIO_do_handshake failed", "TLS 握手失败（证书或加密算法不兼容）"),
            ("SSL routines", "TLS 握手失败（证书或加密算法不兼容）"),
            ("ERRCONNECT_CONNECT_FAILED", "网络连接失败（地址解析失败或端口不可达）"),
            ("Couldn't get socket ip address", "网络连接失败（地址解析失败）"),
            ("ERRCONNECT_CONNECT_TRANSPORT_FAILED", "网络连接失败（端口不可达或被拒绝）"),
            ("Connection refused", "端口被拒绝（服务未启动或端口不对）"),
            ("ConnectLayer", "网络连接失败（端口不可达或超时）"),
            ("The connection failed", "连接失败（详见日志）"),
            ("BIO_read retries exceeded", "连接被服务端关闭"),
            ("Network disconnect", "连接被服务端断开"),
            ("Timeout", "连接超时（网络不通或服务端无响应）"),
            ("timeout", "连接超时（网络不通或服务端无响应）"),
        ]
        for (keyword, desc) in rules where tail.contains(keyword) {
            return desc
        }
        if let last = lines.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            return "日志最后一条：\(last.suffix(160))"
        }
        return "未知原因"
    }

    /// 是否已拿到"辅助功能"授权：把 FreeRDP 窗口带到前台依赖 System Events 脚本，
    /// 没有该授权时切前台会静默失败，此时不应把主窗口收起，否则用户看不到任何界面
    static var accessibilityTrusted: Bool { AXIsProcessTrusted() }

    /// 供 UI 判断"能否把远程窗口带到前台"（语义化别名，避免调用方直接依赖 AX API）
    var isAccessibilityTrustedForFrontSwitch: Bool { Self.accessibilityTrusted }

    /// 激活指定连接的 FreeRDP 窗口（带到前台）
    func activateWindow(serverId: String) {
        guard let conn = activeConnections[serverId], conn.process.isRunning else { return }
        let pid = conn.process.processIdentifier
        // 用 NSRunningApplication 激活后台进程
        if let app = NSRunningApplication(processIdentifier: pid) {
            app.activate(options: [.activateAllWindows])
        }
        // 双保险：用 AppleScript 强制设为前台（需要辅助功能权限，未授权时跳过并记日志）
        guard Self.accessibilityTrusted else {
            Logger.shared.warn("未授予辅助功能权限，跳过窗口前台切换（远程窗口可能不在最前）")
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            task.arguments = ["-e", "tell application \"System Events\" to set frontmost of (first process whose unix id is \(pid)) to true"]
            try? task.run()
            task.waitUntilExit()
        }
    }

    /// 读取指定连接的 FreeRDP 日志（无参数时取最后一个）
    /// 指定了 serverId 但该服务器当前没有会话时，回退读它上一次留下的日志文件——
    /// 掉线/连接失败正是最需要看日志的时刻，不能因为"现在没连着"就显示空白
    func readFreeRDPLog(serverId: String? = nil) -> String {
        let path: String
        if let sid = serverId {
            if let conn = activeConnections[sid] {
                path = conn.logPath
            } else {
                let fallback = baseDir.appendingPathComponent("freerdp_\(sid).log").path
                guard FileManager.default.fileExists(atPath: fallback) else { return "" }
                path = fallback
            }
        } else if let last = lastLogPath {
            path = last
        } else {
            return ""
        }
        return Logger.tail(path)
    }

    /// 最近一次连接的日志 URL（兼容旧接口）
    var freerdpLogURL: URL {
        if let last = lastLogPath {
            return URL(fileURLWithPath: last)
        }
        return baseDir.appendingPathComponent("freerdp.log")
    }

    // MARK: - ⌃⌘ 键位交换

    private static let kbdRemapArg = "/kbd:remap:29=347,remap:347=29,remap:285=348,remap:348=285"

    // MARK: - 证书指纹（TOFU）

    /// FreeRDP 会把首次信任的 host key 固定到 ~/.config/freerdp/server/<host>_<port>.pem
    private static func hostKeyPEMPath(host: String, port: Int) -> String {
        let dir = (NSHomeDirectory() as NSString).appendingPathComponent(".config/freerdp/server")
        return (dir as NSString).appendingPathComponent("\(host)_\(port).pem")
    }

    /// 清除 FreeRDP 已固定的 host key（"清除指纹并重试"时调用，否则 FreeRDP 还会拿旧证书比对）
    static func clearPinnedHostKey(host: String, port: Int) {
        let path = hostKeyPEMPath(host: host, port: port)
        try? FileManager.default.removeItem(atPath: path)
        Logger.shared.warn("已清除 FreeRDP 固定的服务器证书：\(path)")
    }

    /// 读取已固定证书的 SHA-256 指纹，格式与 FreeRDP 自身输出一致（小写十六进制、冒号分隔）
    static func certificateFingerprint(host: String, port: Int) -> String? {
        let path = hostKeyPEMPath(host: host, port: port)
        guard let text = try? String(contentsOfFile: path, encoding: .utf8),
              let begin = text.range(of: "-----BEGIN CERTIFICATE-----"),
              let end = text.range(of: "-----END CERTIFICATE-----") else { return nil }
        let base64Body = text[begin.upperBound..<end.lowerBound]
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .joined()
        guard let der = Data(base64Encoded: base64Body) else { return nil }
        return SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined(separator: ":")
    }

    // MARK: - 测试连接

    func testConnection(to server: Server,
                        completion: @escaping (Result<Void, ConnectionError>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = ["-c", "nc -z -w 3 \(server.shellSafeHost) \(server.port) 2>&1 && echo OK || echo FAIL"]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe

            do {
                try process.run()
                process.waitUntilExit()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let output = String(data: data, encoding: .utf8) ?? ""
                if output.contains("OK") {
                    Logger.shared.info("测试连接成功：\(server.address)")
                    completion(.success(()))
                } else {
                    completion(.failure(.unreachable))
                }
            } catch {
                completion(.failure(.testFailed(error.localizedDescription)))
            }
        }
    }

    // MARK: - 构建脚本

    private func buildRunnerScript(for s: Server) -> String {
        // 窗口模式参数（只支持 smart/fixed；旧 fullscreen/both 配置自动按 smart 处理）：
        //   smart：+dynamic-resolution 窗口调整时远程分辨率自适应（清晰，非拉伸缩放）
        //     想要真全屏：连接后手动点 sdl-freerdp 窗口的绿色全屏按钮（效果稳定）
        //   fixed：固定 /size；勾选“智能缩放”时额外加 /smart-sizing，画面按窗口大小缩放
        var opts = ""
        switch s.windowMode {
        case "fixed": opts = s.smartSizing ? "/smart-sizing" : ""
        default: opts = "+dynamic-resolution"  // smart 及旧 fullscreen/both
        }

        // 证书校验：FreeRDP 的 /cert:tofu 会把 host key 固定到本地 pem，指纹再由 App 在连接前比对。
        // 注意不能用 "/cert:tofu:fingerprint:xxx" 这种组合写法——FreeRDP 3.30 会直接判定参数非法（-1002），连接根本起不来。
        let certArg = "/cert:tofu"

        let kbdArg = s.swapCtrlCmd ? Self.kbdRemapArg : ""
        let (w, h) = effectiveResolution(for: s)

        // 编解码：默认位图（无损，画质最好）；h264 走 GFX AVC444，省带宽（服务端需 VAAPI 支持）
        let codecArgs = s.quality == "h264" ? "+gfx /gfx:AVC444 -rfx -nsc" : "-gfx -rfx -nsc -jpeg"
        // 音频：默认开启输出重定向；关闭时明确告诉服务端不协商音频
        // 开启时显式写 /sound，方便从 runner 脚本和日志确认音频通道确实被请求
        let audioArg = s.audioEnabled ? "/sound" : "/audio-mode:none"

        let opensslLine = isFreeRDPBundled
            ? "export OPENSSL_MODULES=\"\(opensslModulesPath)\""
            : "# OPENSSL_MODULES: brew 模式无需设置"

        let sdlBgLine = "export SDL_MAC_BACKGROUND_APP=1  # 后台运行，FreeRDP 不单独占 Dock 图标"

        // 脚本里只有 host 和窗口标题来自用户输入，必须清洗：
        // host 只保留 IP/域名合法字符（`shellSafeHost`）；标题先去换行，再整体包成 bash 单引号字面量。
        // 注意不能只用双引号——双引号内的 $(...) 和 `...` 仍会被 bash 展开（实测能执行命令）。
        let safeHost = s.shellSafeHost
        let safeTitle = Self.shellQuoted(
            s.name.replacingOccurrences(of: "\n", with: " ")
                  .replacingOccurrences(of: "\r", with: " ")
        )

        return """
#!/bin/bash
# 由 Ubuntu RDP 客户端自动生成
# 服务器：\(safeTitle) @ \(safeHost):\(s.port)
# ⌃⌘交换：\(s.swapCtrlCmd ? "开（RDP 协议层）" : "关")
# 分辨率：\(w)x\(h)\(s.autoFitScreen ? "（自动适配屏幕）" : "（固定）")
# 凭据通过子进程环境变量 RDP_USER / RDP_PASS 传入，不写入本脚本、不落盘
\(opensslLine)
\(sdlBgLine)
exec "\(freerdpPath)" \\
    /v:\(safeHost):\(s.port) \\
    /u:"${RDP_USER}" \\
    /p:"${RDP_PASS}" \\
    /sec:nla \\
    \(codecArgs) \\
    /bpp:24 \\
    /size:\(w)x\(h) \\
    \(opts) \\
    \(certArg) \\
    \(kbdArg) \\
    \(audioArg) \\
    /t:\(safeTitle) \\
    +clipboard \\
    -wallpaper -themes
"""
    }

    /// 包成 bash 单引号字面量：内部 `$`、反引号、反斜杠都不再展开（单引号自身用 '\'' 转义）
    static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// 会话分辨率（单位：像素，FreeRDP 的 /size 参数按像素理解）
    /// 注意：窗口坐标/CGWindowList 拿到的是"点"，Retina 屏上 1 点 = 2 像素，
    /// 混用会让远程窗口只有一半大小，所以这里统一先折算成像素再比较、再传参。
    private func effectiveResolution(for s: Server) -> (Int, Int) {
        // 用当前窗口所在屏幕，而不是 NSScreen.main（多显示器时会取错屏）
        guard let screen = (NSApp.keyWindow?.screen ?? NSScreen.main) else {
            return (s.width, s.height)
        }
        let vf = screen.visibleFrame
        let scale = screen.backingScaleFactor
        let maxW = max(640, Int(vf.width * scale))
        let maxH = max(480, Int(vf.height * scale))

        // 自动适配模式下优先沿用上次这个服务器的远程窗口尺寸（不会超过当前屏幕）
        if s.autoFitScreen,
           let remembered = Self.rememberedWindowSize(for: s.id.uuidString),
           remembered.0 <= maxW, remembered.1 <= maxH {
            return remembered
        }

        guard s.autoFitScreen else { return (s.width, s.height) }
        return (maxW, maxH)
    }

    // MARK: - 远程窗口尺寸记忆

    /// 每 5 秒采样一次远程窗口尺寸（尺寸变化才落库），定时器随连接结束失效
    private func startSizeSampling(serverId: String, pid: pid_t) {
        activeConnections[serverId]?.sampler?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            guard let self = self,
                  let conn = self.activeConnections[serverId], conn.process.isRunning else { return }
            guard let rect = WindowMetrics.mainWindowRect(pid: pid) else { return }
            let scale = WindowMetrics.backingScaleFactor(for: rect)
            let w = Int((rect.width * scale).rounded())
            let h = Int((rect.height * scale).rounded())
            if let old = Self.rememberedWindowSize(for: serverId), old.0 == w, old.1 == h { return }
            Self.rememberWindowSize(rect, for: serverId)
        }
        activeConnections[serverId]?.sampler = timer
    }

    private func stopSizeSampling(serverId: String) {
        activeConnections[serverId]?.sampler?.invalidate()
        activeConnections[serverId]?.sampler = nil
    }

    /// 记录远程窗口尺寸（入参是窗口矩形，单位点；落库前折算成像素）
    private static func rememberWindowSize(_ rect: CGRect, for serverId: String) {
        let scale = WindowMetrics.backingScaleFactor(for: rect)
        let w = Int((rect.width * scale).rounded())
        let h = Int((rect.height * scale).rounded())
        // 过滤启动瞬间/连接失败时的中间态小窗口，避免把脏值一直沿用下去
        guard w >= 1024, h >= 640 else { return }
        UserDefaults.standard.set("\(w)x\(h)", forKey: "remoteWindowSize.\(serverId)")
    }

    static func rememberedWindowSize(for serverId: String) -> (Int, Int)? {
        guard let raw = UserDefaults.standard.string(forKey: "remoteWindowSize.\(serverId)") else { return nil }
        let parts = raw.split(separator: "x")
        guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]) else { return nil }
        return (w, h)
    }
}

/// 读取其他进程窗口尺寸（CoreGraphics，无需辅助功能权限）
enum WindowMetrics {
    /// 指定进程面积最大的可见窗口矩形（单位：点；坐标是 CGWindowList 坐标系，主屏左上角为原点、Y 向下）
    static func mainWindowRect(pid: pid_t) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        var best: (CGFloat, CGRect)?
        for info in list {
            guard let owner = info[kCGWindowOwnerPID as String] as? pid_t, owner == pid,
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"],
                  let w = bounds["Width"], let h = bounds["Height"],
                  w >= 320, h >= 240 else { continue }
            let rect = CGRect(x: x, y: y, width: w, height: h)
            let area = w * h
            if best == nil || area > best!.0 {
                best = (area, rect)
            }
        }
        return best?.1
    }

    /// 矩形所在屏幕的缩放比；多显示器按窗口中心判断，取不到时退回主屏
    ///
    /// 注意两套坐标系不能直接混用：CGWindowList 的原点在主屏左上角、Y 向下，
    /// NSScreen.frame 的原点在主屏左下角、Y 向上，必须先翻转 Y 再判断落在哪块屏。
    static func backingScaleFactor(for rect: CGRect) -> CGFloat {
        let center = appKitPoint(fromCG: CGPoint(x: rect.midX, y: rect.midY))
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) {
            return screen.backingScaleFactor
        }
        return NSScreen.main?.backingScaleFactor ?? 2
    }

    /// CGWindowList 坐标（主屏左上角原点、Y 向下）→ NSScreen 坐标（主屏左下角原点、Y 向上）
    private static func appKitPoint(fromCG p: CGPoint) -> CGPoint {
        let mainScreen = NSScreen.screens.first ?? NSScreen.main
        let mainHeight = mainScreen?.frame.height ?? 0
        return CGPoint(x: p.x, y: mainHeight - p.y)
    }
}

extension Server {
    var shellSafeHost: String {
        let allowed = CharacterSet(charactersIn: "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz.-")
        return host.unicodeScalars.filter { allowed.contains($0) }.map { Character($0) }.map { String($0) }.joined()
    }
}
