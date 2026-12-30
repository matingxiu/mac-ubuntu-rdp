# 协作约定（AI 助手 / 协作者必读）

> 本文件固化项目所有者明确提出的工作方式要求。接手前先读完，再动代码或服务器。
> 违反这些约定的改动，即使技术上正确，也不会被接受。

## 一、硬性约束

1. **先方案、后动手**
   任何代码或服务器变更前，先说明方案与影响，得到用户确认。讨论阶段用自然语言讲清楚，不要用选项式提问。

2. **只改被要求的部分**
   不顺手重构、不扩大范围。发现别的问题先报告，让用户决定是否处理。

3. **每批必须闭环**
   改完要重新编译安装，给出构建时间、MD5、实测证据；同步 `docs/VERIFICATION.md` 并在需要时重导 PDF。

4. **结论必须有证据**
   文件路径 + 行号、日志原文、命令输出、截图。**不得声称未实测的通过**。

5. **不擅自改服务器**
   服务端没有免密 sudo。涉及 `sudo`、`grdctl --system`、`loginctl terminate`、重启 gdm 等操作，必须先获授权。

6. **绝不输出密码**
   密码以明文存在 `servers.json`（用户已明确同意）。任何回答、日志、文档、诊断包里都不得出现。诊断包已做脱敏。

7. **不要加「鸡肋」功能**
   用户明确拒绝：最近连接列表、自动重连、统计面板、主题、托盘常驻、多标签、分组标签、自动更新。

8. **不引入系统钥匙串**
   应用是 ad-hoc 签名，每次重编 cdhash 都会变，钥匙串条目会被视为「另一个应用」而反复弹授权（历史教训，已彻底移除钥匙串方案）。

## 二、构建与验证

```bash
cd /Users/mtx/Documents/Ubuntu-RDP

./build_freerdp_patched.sh   # 解压 / 打 3 个补丁 / 编译 sdl-freerdp，缓存到 build/freerdp-patched/
./build.sh install           # 编译 Swift、打包 .app、写 BuildTime、ad-hoc 签名、安装到 /Applications
./dmg.sh                     # 打 DMG（版本号取 git tag）
```

注意：

- `build.sh` 在签名**前**写 `Info.plist` 的 `BuildTime`；MD5 不写进 plist，诊断包运行时对自身可执行文件现算（与 `md5` 命令一致）。
- `bundle_freerdp.sh` 用 brew 版二进制跑 `dylibbundler` 收集依赖，再替换成 patched 二进制；依赖路径统一由 `fix_patched_binary_deps()` 处理（清空 rpath、全部改成 `@executable_path/../Frameworks/<实际文件名>`）。**打包后必须确认无 `/opt/homebrew` 残留**，否则换机器会 `Library not loaded`。

## 三、常用验证命令

```bash
# 自检（12 项纯逻辑检查）
"/Applications/Ubuntu RDP.app/Contents/MacOS/Ubuntu-RDP" --selftest

# 当前构建信息
defaults read "/Applications/Ubuntu RDP.app/Contents/Info.plist" BuildTime
defaults read "/Applications/Ubuntu RDP.app/Contents/Info.plist" CFBundleShortVersionString
md5 -q "/Applications/Ubuntu RDP.app/Contents/MacOS/Ubuntu-RDP"

# 配置（只看结构，不要打印 password）
python3 -c "import json,os;d=json.load(open(os.path.expanduser('~/.config/ubuntu-rdp/servers.json')));print([(s['name'],s['host'],s['port'],len(s['password'])) for s in d['servers']])"

# 打包完整性
otool -L "/Applications/Ubuntu RDP.app/Contents/Resources/FreeRDP.app/Contents/MacOS/sdl-freerdp" | grep -c /opt/homebrew
```

服务端排查命令见 [SERVER.md](SERVER.md#5-只读诊断命令)。

## 四、MAC 上做 GUI 自动化的注意点

- 可用 `osascript` + System Events（AX）点击菜单/按钮、读取窗口；进程名是 `Ubuntu RDP` 与 `sdl-freerdp`。
- `NSTableView` 的 `button` / `row` 顺序与视觉顺序**可能不同**，要按 `name` 精确匹配，不要按索引。
- 会断开远程会话的操作（重启 App、`kill` 进程），先确认用户已知晓。

## 五、文档索引

| 文档 | 内容 |
|---|---|
| [README.md](README.md) | 项目简介、安装、使用 |
| [docs/TECHNICAL.md](docs/TECHNICAL.md) | 为什么 Mac 版 Windows App 黑屏（技术原理） |
| [docs/DESIGN.md](docs/DESIGN.md) | 架构、模块、数据流、构建分发 |
| [docs/SERVER.md](docs/SERVER.md) | 服务端环境、端口架构、**未闭环的重连问题** |
| [docs/VERIFICATION.md](docs/VERIFICATION.md) | 验证手册 + 逐轮修复记录（问题根因与实测证据） |

## 六、当前未闭环事项

按优先级：

1. **重连落在 GDM / 提示「会话已在运行」**——服务端机制问题，候选方案见 [SERVER.md](SERVER.md#3-未闭环问题重连落在-gdm-登录界面--提示会话已在运行)
2. `tools/server` 脚本尚未在服务端以 sudo 安装
3. 系统通知未授权，横幅与「重新连接」动作无法端到端验证
4. 需用户本人验证：远程声音听感、双向剪贴板、拖动排序、绿键全屏
5. FreeRDP 升级评估（3.30 → 3.3x）未做；升级需重打补丁并全量回归
6. `servers.json` 中可能有测试期遗留条目需确认清理
