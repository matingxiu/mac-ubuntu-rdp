import Foundation

/// 一个 RDP 服务器配置
struct Server: Codable, Equatable {
    var id: UUID
    var name: String
    var host: String
    var port: Int
    var user: String
    var password: String
    var width: Int
    var height: Int
    var windowMode: String          // smart / fixed（旧 fullscreen/both 自动按 smart 处理）
    var trustedFingerprint: String?  // TLS 证书指纹（trust-on-first-use）
    /// 自动适配 Mac 屏幕逻辑分辨率：启动时自动取 Mac 主屏幕的 1x 逻辑分辨率，
    /// 避免 RDP 分辨率大于可用屏幕区域导致窗口越界、自动最大化、切换 Space
    var autoFitScreen: Bool
    /// 启用 smart-sizing：远程桌面按窗口大小缩放，不出现滚动条
    var smartSizing: Bool
    /// 交换 ⌃ 和 ⌘ 键：按 ⌘ 发送 ⌃，按 ⌃ 发送 ⌘
    var swapCtrlCmd: Bool
    /// 画质档：bitmap（位图无损，默认）/ h264（GFX AVC444，省带宽）
    var quality: String
    /// 是否启用远程音频输出
    var audioEnabled: Bool

    enum CodingKeys: String, CodingKey {
        case id, name, host, port, user, password
        case width, height
        case windowMode = "window_mode"
        case trustedFingerprint = "trusted_fingerprint"
        case autoFitScreen = "auto_fit_screen"
        case smartSizing = "smart_sizing"
        case swapCtrlCmd = "swap_ctrl_cmd"
        case quality
        case audioEnabled = "audio_enabled"
    }

    init(id: UUID = UUID(),
         name: String,
         host: String,
         port: Int = 3389,
         user: String,
         password: String,
         width: Int = 1920,
         height: Int = 1080,
         windowMode: String = "smart",
         trustedFingerprint: String? = nil,
         autoFitScreen: Bool = true,
         smartSizing: Bool = true,
         swapCtrlCmd: Bool = true,
         quality: String = "bitmap",
         audioEnabled: Bool = true) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.user = user
        self.password = password
        self.width = width
        self.height = height
        self.windowMode = windowMode
        self.trustedFingerprint = trustedFingerprint
        self.autoFitScreen = autoFitScreen
        self.smartSizing = smartSizing
        self.swapCtrlCmd = swapCtrlCmd
        self.quality = quality
        self.audioEnabled = audioEnabled
    }

    // 兼容旧配置：缺字段时用默认值补齐，避免一个字段缺失导致整份配置解析失败
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "未命名服务器"
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? ""
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 3389
        user = try c.decodeIfPresent(String.self, forKey: .user) ?? ""
        password = try c.decodeIfPresent(String.self, forKey: .password) ?? ""
        width = try c.decodeIfPresent(Int.self, forKey: .width) ?? 1920
        height = try c.decodeIfPresent(Int.self, forKey: .height) ?? 1080
        let rawMode = try c.decodeIfPresent(String.self, forKey: .windowMode) ?? "smart"
        // 旧配置 fullscreen/both 已废弃（SDL3 macOS 全屏黑屏关不了），自动按 smart 处理
        windowMode = (rawMode == "fullscreen" || rawMode == "both") ? "smart" : rawMode
        trustedFingerprint = try c.decodeIfPresent(String.self, forKey: .trustedFingerprint)
        autoFitScreen = try c.decodeIfPresent(Bool.self, forKey: .autoFitScreen) ?? true
        smartSizing = try c.decodeIfPresent(Bool.self, forKey: .smartSizing) ?? true
        swapCtrlCmd = try c.decodeIfPresent(Bool.self, forKey: .swapCtrlCmd) ?? true
        quality = try c.decodeIfPresent(String.self, forKey: .quality) ?? "bitmap"
        audioEnabled = try c.decodeIfPresent(Bool.self, forKey: .audioEnabled) ?? true
    }

    var address: String { "\(host):\(port)" }
    var resolution: String { "\(width)x\(height)" }

    /// 主机地址合法性：只允许字母、数字、点、连字符（IPv4/域名）。
    /// 生成 runner 脚本时会再过滤一次（防注入），但保存阶段就拦住，
    /// 避免 `10.0.0.1;x` 这类输入被静默改成 `10.0.0.1x` 后连接失败还查不出原因。
    static func isValidHost(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let allowed = CharacterSet(charactersIn:
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
        return text.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    var isValid: Bool {
        !name.isEmpty && !host.isEmpty && !user.isEmpty && (1...65535).contains(port)
    }

    var isComplete: Bool {
        isValid && !password.isEmpty
    }

    var windowModeDescription: String {
        switch windowMode {
        case "smart": return "smart (可调整大小)"
        case "fixed": return "fixed (固定大小)"
        default: return windowMode
        }
    }

    var qualityDescription: String {
        quality == "h264" ? "流畅 (H.264)" : "清晰 (位图)"
    }
}

/// 应用配置（所有服务器列表）
struct AppConfig: Codable {
    var servers: [Server]
    var lastSelectedId: UUID?

    static let empty = AppConfig(servers: [], lastSelectedId: nil)

    enum CodingKeys: String, CodingKey {
        case servers
        case lastSelectedId
    }

    init(servers: [Server], lastSelectedId: UUID?) {
        self.servers = servers
        self.lastSelectedId = lastSelectedId
    }

    /// 与 Server 保持一致：缺字段不整份失败（例如别的工具只导出了 lastSelectedId）
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        servers = try c.decodeIfPresent([Server].self, forKey: .servers) ?? []
        lastSelectedId = try c.decodeIfPresent(UUID.self, forKey: .lastSelectedId)
    }
}
