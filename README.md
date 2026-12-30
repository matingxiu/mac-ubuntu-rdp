# Mac Ubuntu RDP Client

> macOS 原生 RDP 客户端，解决 Mac 版 Windows App 连接 Ubuntu `gnome-remote-desktop` 黑屏问题。

## 背景

Mac 版 Windows App（前身 Microsoft Remote Desktop）连接 Ubuntu gnome-remote-desktop 时出现**黑屏**：能连上但画面传不过来。而 Windows 系统自带的 `mstsc.exe` 却能正常显示。

根本原因是 **RDP 编码协商不兼容**：gnome-remote-desktop 的 screen-share 模式只支持基础位图编码，而 Mac 版 Windows App 强制使用 GFX/AVC444 高级编码，且回退机制有缺陷，又不严格尊重 `.rdp` 文件中的禁用参数。详见 [技术原理](docs/TECHNICAL.md)。

本项目用 **FreeRDP + 原生 Swift GUI** 替代：FreeRDP 在初始协商就主动声明"只用基础编码"，绕过 GFX 协商路径，画面正常显示。

## 功能

- 🖥️ **原生 Cocoa GUI**：Swift 编写，支持 macOS 14+
- 📋 **多服务器管理**：添加 / 编辑 / 删除 / 双击连接 / 拖动排序
- 🔍 **搜索过滤**：按名称、地址、用户名边输入边过滤
- ⚡ **快速连接**：⌘K 直接连一次不存配置
- 🧪 **测试连接**：一键检查端口可达性
- 📤 **导入 / 导出**：JSON 格式配置文件，导入自动去重、缺密码时提示
- 🔒 **TLS 指纹固定**：首次连接记录 SHA-256 指纹，此后不一致直接阻止；可一键「清除指纹并重试」
- 📝 **日志体系**：应用日志 2MB 运行期轮转 + 日志查看器（搜索 / 自动刷新 / 只读尾部）+ 一键导出诊断包
- 🎨 **Ubuntu 图标**：官方 Circle of Friends 配色
- 🔔 **系统通知**：掉线/失败横幅，带「重新连接」动作（需在系统设置授权）
- 🖥️ **无黑窗启动**：内置 FreeRDP 补丁，首帧绘制完成才显示窗口（见下）
- ✅ **无头自检**：`--selftest` 覆盖 12 项纯逻辑检查

## 依赖

**DMG 安装包已内置 FreeRDP 及全部依赖（约 50MB），无需额外安装。**

自行构建时需要 FreeRDP（打包脚本会自动将其及依赖复制进 .app）：

```bash
brew install freerdp
```

## 安装

### 方式一：下载 DMG 安装包（推荐）

1. 从 [Releases](../../releases) 下载 `Ubuntu-RDP-x.x.x.dmg`
2. 打开 DMG，把 **Ubuntu RDP** 拖到 **Applications** 文件夹
3. 首次打开右键 → 打开（绕过 Gatekeeper）

> DMG 已内置 FreeRDP，无需额外安装任何依赖。

### 方式二：自行构建

```bash
git clone https://github.com/matingxiu/mac-ubuntu-rdp.git
cd mac-ubuntu-rdp
brew install freerdp dylibbundler cmake pkgconf  # 构建依赖
./build_freerdp_patched.sh   # 编译带剪贴板修复的 FreeRDP（推荐）
./build.sh install
```

> `build_freerdp_patched.sh` 会下载 FreeRDP 3.30.0 源码、应用剪贴板修复 patch 并编译。
> 跳过此步仍可构建，但 Mac→Linux 剪贴板同步不可用（FreeRDP issue #13118）。

## 使用

1. 打开 **Ubuntu RDP**（Spotlight 搜索或 `/Applications`）
2. 点工具栏 **➕** 添加服务器
   - 名称、主机地址、端口、用户名、密码、分辨率、窗口模式
3. **双击**表格行或点 ▶️ 连接
4. SDL 窗口显示 Ubuntu 桌面

### 窗口模式

| 模式 | 说明 |
|------|------|
| smart | 可调整大小窗口（默认，支持最大化，画面动态缩放） |
| fixed | 固定大小窗口 |

> 想要真全屏：连接后手动点 sdl-freerdp 窗口的绿色全屏按钮（效果稳定）。

### 快捷键（SDL 窗口内）

| 快捷键 | 作用 |
|--------|------|
| 右 Shift + 回车 | 切换全屏 |
| 右 Shift + R | 切换窗口可调整大小 |
| 右 Shift + D | 断开连接 |

## 配置文件

`~/.config/ubuntu-rdp/servers.json`

```json
{
  "servers": [
    {
      "id": "UUID",
      "name": "Ubuntu 主机",
      "host": "192.168.1.100",
      "port": 3389,
      "user": "username",
      "password": "your-password",
      "width": 1920,
      "height": 1080,
      "window_mode": "smart",
      "trusted_fingerprint": null,
      "auto_fit_screen": true,
      "smart_sizing": true,
      "swap_ctrl_cmd": true
    }
  ],
  "lastSelectedId": "UUID"
}
```

支持从旧版 `~/.config/ubuntu-rdp/config`（KEY=VALUE 格式）自动迁移。

## 安全

- **密码不落盘**：凭据通过子进程环境变量 `RDP_USER` / `RDP_PASS` 传入，不写入脚本、也不生成临时凭据文件
- **密码不在进程列表**：FreeRDP 启动后自动用星号遮蔽 argv 中的密码
- **配置权限**：`servers.json` 与导出的配置文件均为 0600，配置目录 0700（内含明文密码）
- **TLS 指纹**：首次连接由 FreeRDP 的 `/cert:tofu` 固定 host key（`~/.config/freerdp/server/`），App 在连接成功后把证书 SHA-256 指纹写入配置；此后每次连接都会比对，指纹不一致直接阻止并提示，防中间人
- **配置文件权限**：runner.sh 0o600，仅 owner 可读写

## 构建

```bash
./build.sh           # 构建到 build/
./build.sh install   # 构建并安装到 /Applications
```

要求：macOS 13+，Xcode Command Line Tools（`swiftc`）。

## 项目结构

```
mac-ubuntu-rdp/
├── Sources/
│   ├── main.swift                 # 应用入口 + AppDelegate + 通知 + 崩溃兜底 + --selftest
│   ├── Logger.swift               # 线程安全日志 + 运行期轮转 + 坏字节容错
│   ├── Models.swift               # Server / AppConfig 容错解码 + host 校验
│   ├── ConfigStore.swift          # 串行队列原子写 + .bak 备份 + 导入去重 + 旧格式迁移
│   ├── ConnectionManager.swift    # FreeRDP 启动 + 会话判定 + TLS 指纹 + 尺寸采样
│   ├── ServerFormController.swift # 添加/编辑表单（校验 + 默认值记忆）
│   ├── MainWindowController.swift # 主窗口 + 工具栏 + 搜索 + 失败/证书弹窗
│   ├── SidebarViewController.swift # 侧边栏列表 + 右键菜单 + 拖动排序
│   ├── DetailViewController.swift # 详情面板
│   └── LogViewerController.swift  # 日志查看器 + 诊断包
├── Resources/
│   ├── Info.plist
│   └── Ubuntu.icns
├── docs/
│   ├── TECHNICAL.md              # 技术原理
│   ├── DESIGN.md                 # 设计说明
│   └── VERIFICATION.md           # 验证手册（含问题修复记录）
├── patches/                       # FreeRDP 3.30.0 源码补丁（顺序敏感）
│   ├── freerdp-3.30.0-clipboard-mac-fix.patch      # Mac→远端剪贴板
│   ├── freerdp-3.30.0-sdl-clipboard-poll.patch     # 剪贴板轮询
│   └── freerdp-3.30.0-sdl-window-first-frame.patch # 首帧后再显示窗口
├── tools/
│   ├── md2pdf.py                 # 验证手册转 PDF
│   └── server/                   # 服务端辅助脚本（剪贴板中文、锁屏）
├── build.sh                       # 构建 + 安装
├── bundle_freerdp.sh              # FreeRDP + 依赖打包进 .app
├── build_freerdp_patched.sh       # 编译带补丁的 FreeRDP
├── dmg.sh                         # DMG 打包
├── LICENSE
└── README.md
```

## 内置 FreeRDP 补丁

DMG 里的 `sdl-freerdp` 由 `build_freerdp_patched.sh` 从 FreeRDP 3.30.0 源码编译，依次打 3 个补丁：

| 补丁 | 解决的问题 |
|------|-----------|
| `clipboard-mac-fix` | macOS 上 `SDL_HasClipboardData` 与 `Get` 语义不一致，导致 Mac→Linux 粘贴为空（FreeRDP issue #13118） |
| `sdl-clipboard-poll` | 剪贴板更新轮询时机，保证远端复制能及时同步到本机 |
| `sdl-window-first-frame` | 连接时先闪一下近乎全屏的黑窗口；改为暗探针窗口 + 首帧绘制 ≥60% 后才显示主窗口 |

## 技术原理

为什么 Mac 版 Windows App 黑屏？详见 [docs/TECHNICAL.md](docs/TECHNICAL.md)。

## 更多文档

| 文档 | 内容 |
|------|------|
| [docs/TECHNICAL.md](docs/TECHNICAL.md) | 技术原理：为什么 Mac 版 Windows App 黑屏 |
| [docs/DESIGN.md](docs/DESIGN.md) | 架构、模块、数据流、构建分发 |
| [docs/SERVER.md](docs/SERVER.md) | 服务端环境、RDP 端口架构、已知问题（重连落 GDM） |
| [docs/VERIFICATION.md](docs/VERIFICATION.md) | 验证手册 + 逐轮修复记录（根因与实测证据） |
| [AGENTS.md](AGENTS.md) | 协作约定与硬性约束（接手前必读） |

## 已知问题

- **重连落在 GDM 登录界面 / 提示「会话已在运行」**：服务端 `gnome-remote-desktop` 远程登录的既有行为，与客户端无关。机制与候选方案见 [docs/SERVER.md](docs/SERVER.md)。
- 系统通知需在 系统设置 → 通知 中允许，否则掉线只在状态栏提示。

## License

MIT
