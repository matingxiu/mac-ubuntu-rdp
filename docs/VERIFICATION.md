# Ubuntu RDP 客户端验证手册（第一~三批改造后）

> 适用构建：`/Applications/Ubuntu RDP.app`（bundle id `com.mtx.ubuntu-rdp`，版本 **1.1.0 (110)**，2026-12-30 **01:16** 构建，App MD5 `b2b3e893bd2d41bb4ece6d3b6b82c263`；内置 FreeRDP MD5 `fad8ab2eff01ff450884a9b7de6fbd8b`，已打 3 个补丁）  
> 文档用途：交给可操作 macOS GUI 的 AI 执行回归验证  
> 编写日期：2026-12-28；2026-12-30 更新构建信息  
> 相关文档：服务端环境与未闭环问题见 [SERVER.md](SERVER.md)；协作约定见 [AGENTS.md](../AGENTS.md)

## 一、约定

- 每个用例给出：目的 → 前置 → 步骤 → 预期 → 证据 → 失败判据。
- 结果分三类：**PASS / FAIL / BLOCKED**（BLOCKED 需说明原因，例如需要用户登录服务端）。
- 证据统一放在 `/tmp/verification/<用例编号>/`，至少包含：截图 + 相关日志片段 + 命令输出。
- 判定以"界面实际表现 + 日志/文件内容"共同为准，不能只看界面。
- **任何会断开远程会话的操作，先确认用户已知晓**（重启 App、kill 进程都会断开会话）。

## 二、环境与准备

| 项 | 值 |
|---|---|
| 应用 | `/Applications/Ubuntu RDP.app` |
| 配置文件 | `~/.config/ubuntu-rdp/servers.json`（权限应为 0600，`password` 字段以明文保存，不再使用系统钥匙串） |
| 应用日志 | `~/Library/Logs/ubuntu-rdp/app.log`（另有 `app.log.1` 轮转文件） |
| 连接日志 | `~/Library/Logs/ubuntu-rdp/freerdp_<serverId>.log` |
| 运行脚本 | `~/Library/Logs/ubuntu-rdp/runner_<serverId>.sh` |
| 配置域 | `defaults read com.mtx.ubuntu-rdp` |
| 服务端 | 局域网 `10.0.10.68:3389`（名：Ubuntu 服务器主机（局域网））、外网 `mtxlinuxserver:3389` |
| 服务端登录 | 用户 `mtx`，密码向用户索取；SSH 已配置免密。**没有免密 sudo**（`sudo -n` 需交互密码），涉及 `sudo` 的用例必须先获用户授权 |

准备步骤：

1. 先让用户确认可以断开当前远程会话，然后 **⌘Q 退出 App 再用 Launchpad/Spotlight 重新打开**（必须，确保跑的是最新构建）。
2. 首次启动会申请「通知」权限，选择允许；若之前拒绝过，到 系统设置 → 通知 → Ubuntu RDP 打开。
3. 启动与连接全过程**不应**再出现「Ubuntu RDP 想要使用您储存在钥匙串中的机密信息」提示（01:42 构建起已不再访问系统钥匙串）。
4. 记录基线：
   ```bash
   ls -l ~/Library/Logs/ubuntu-rdp/
   python3 -c "import json,os;d=json.load(open(os.path.expanduser('~/.config/ubuntu-rdp/servers.json')));print([(s['name'],s['id'],len(s['password'])) for s in d['servers']])"
   ```
   预期：两个服务器，`password` 为真实密码（长度非 0）。

## 三、用例总览

| 编号 | 批次 | 用例 | 优先级 |
|---|---|---|---|
| B1-1 | 一 | 关主窗口不断开远程会话，Dock 可唤回 | 高 |
| B1-2 | 一 | 连接失败弹窗（含中文原因） | 高 |
| B1-3 | 一 | 会话结束只提示、不自动重连（含手动关窗静默） | 高 |
| B1-4 | 一 | 断开超时强杀（SIGTERM 无响应时 3 秒后 SIGKILL） | 中 |
| B1-5 | 一 | 日志轮转（app.log > 2MB） | 中 |
| B1-6 | 一 | 连接过程中不出现黑窗口（22:11 构建新增） | 高 |
| B2-1 | 二 | 连接建立后主窗口自动收起，全部断开后自动恢复 | 高 |
| B2-2 | 二 | 内置日志查看器（⌘L，切换/刷新/Finder） | 中 |
| B2-3 | 二 | 诊断包导出（zip 内容完整、配置脱敏） | 中 |
| B2-4 | 二 | 快速连接（⌘K，不保存 / 连接并保存） | 高 |
| B2-5 | 二 | 排序（按名称 / 默认顺序拖动、重启后保持） | 中 |
| B2-6 | 二 | 记忆每个服务器的远程窗口尺寸 | 中 |
| B3-1 | 三 | 密码随配置落盘（文件 0600、重启后仍在、导出不含、无钥匙串弹窗） | 高 |
| B3-2 | 三 | 远程声音开关（开/关对比） | 中 |
| B3-3 | 三 | 画质档 H.264（切档重连，画面正常） | 中 |
| B3-4 | 三 | 证书变化弹窗 +「清除指纹并重试」自助恢复 | 中 |
| R-1 | 回归 | 剪贴板中文双向 | 高 |
| R-2 | 回归 | 基本连接/断开（⌘D）与连接日志生成 | 高 |
| R-3 | 回归 | 新增服务器保存不崩溃（2026-12-28 修复项） | 高 |

## 四、详细步骤

### B1-1 关主窗口不断开远程会话

- **目的**：确认关主窗口只是关界面，远程会话继续。
- **前置**：已连接至少一台服务器。
- **步骤**：
  1. 点主窗口左上角红叉（或 ⌘W）。
  2. 观察：
     ```bash
     pgrep -f "FreeRDP.app/Contents/MacOS/sdl-freerdp" | wc -l
     ```
  3. 点击 Dock 中的 Ubuntu RDP 图标。
- **预期**：
  - 主窗口消失，App 未退出（菜单栏仍显示 Ubuntu RDP，Dock 图标无黑点退出）。
  - `pgrep` 仍返回 1 个进程。
  - 点 Dock 图标后主窗口重新出现，`⌘L` 等菜单可用。
- **证据**：步骤 1 后截图 + `pgrep` 输出 + 重开窗口截图。
- **失败判据**：关窗口后 App 退出（进程消失）、或 Dock 点击无法唤回窗口。

### B1-2 连接失败弹窗

- **目的**：连不上时给出中文原因，而不是静默失败。
- **前置**：主窗口可见。
- **步骤**：
  1. 添加服务器：名称 `FAIL-TEST`，地址 `10.0.10.68`，端口 `3399`（故意关闭的端口），用户名 `mtx`，密码随便填。
  2. 双击该行连接。
  3. 等待约 15 秒。
- **预期**（21:39 构建起）：
  - 约 15 秒后弹出「连接失败」对话框，内容包含服务器名与原因，典型文案：`网络连接失败（地址解析失败或端口不可达）`，按钮为 **「重试」/「查看日志」/「好」**；点「重试」会立即重新发起连接（日志出现新的 `开始连接：…` 与新的 PID），点「查看日志」直接打开该服务器本次失败会话的连接日志。
  - 认证类失败（日志/原因含「用户名或密码错误」「认证失败」「拒绝凭据」「LOGON_FAILURE」）时第一个按钮改为 **「编辑服务器」**，点它直接打开该服务器的编辑表单。
  - 若已授权通知，同时收到系统通知「<服务器名> 连接失败」。
  - 状态栏显示该服务器连接失败；**不自动重连**（01:32 构建起已取消自动重连，重连由用户手动点「连接」或弹窗里的「重试」触发）。
  - 主窗口**不**会被收起（因为连接没建立）。
  4. 测试完删除 `FAIL-TEST`。
- **证据**：弹窗截图（含两个按钮名）+ `tail -30 ~/Library/Logs/ubuntu-rdp/app.log`。
- **失败判据**：无任何提示、或提示内容为英文/空白、或按钮缺失、或主窗口被误收起。

### B1-3 会话结束只提示、不自动重连

- **目的**：会话结束（含用户手动关窗、网络/服务端断开）时只做提示，**不再自动重连、不弹窗**。
- **前置**：已连接一台真实服务器并看到桌面。
- **步骤**：
  1. 在终端执行（模拟异常崩溃）：
     ```bash
     kill -9 $(pgrep -f "FreeRDP.app/Contents/MacOS/sdl-freerdp" | head -1)
     ```
  2. 观察状态栏与系统通知，并记录时间点。
  3. 再手动点远程窗口的关闭按钮，重复观察一次（此场景应完全静默）。
- **预期**（01:32 构建起）：
  - 状态栏先显示「<服务器名> 已断开：<原因>」，约 6 秒后恢复为「共 N 个服务器」。
  - 已授权通知时收到「<服务器名> 连接已断开」，正文附带原因与"需要时点「连接」重新连接"。
  - **不弹任何对话框**，**不会自动重连**（`pgrep` 20 秒后仍为 0）。
  - 手动关窗场景：不应出现「自动重连失败」弹窗，也不应自动拉起新窗口。
- **证据**：状态栏/通知截图 + `grep -E "进程退出|会话已结束|自动重连" ~/Library/Logs/ubuntu-rdp/app.log | tail -10`。
- **失败判据**：出现自动重连；或关闭窗口后弹出「自动重连失败」；或掉线后状态栏无任何提示。
- **补充**：FreeRDP 在"用户关窗"和"服务端断开"时退出码都是 131，客户端无法区分，因此统一按"会话结束"处理，重连由用户手动触发。

### B1-4 断开超时强杀

- **目的**：FreeRDP 卡死时"断开"不会永远卡在「正在断开…」。
- **前置**：已连接一台真实服务器。
- **步骤**：
  1. 让进程挂起（不响应 SIGTERM）：
     ```bash
     kill -STOP $(pgrep -f "FreeRDP.app/Contents/MacOS/sdl-freerdp" | head -1)
     ```
  2. 立即在 App 里点「断开」（或 ⌘D）。
  3. 等待 5 秒后检查：
     ```bash
     pgrep -f "FreeRDP.app/Contents/MacOS/sdl-freerdp" | wc -l
     ```
- **预期**：
  - 正常情况下点「断开」（主窗口可见或已收起都可以，01:10 构建起支持）：1~2 秒内进程退出，状态栏恢复且**不**触发自动重连。
  - 被 `kill -STOP` 卡死时：3 秒后进程被强制结束，`pgrep` 返回 0。
  - 日志出现「3 秒内未退出，强制结束 PID=…」类似记录。
  - 状态栏恢复正常，且**不**触发自动重连（因为是用户主动断开）。
- **证据**：`pgrep` 输出 + 日志片段。
- **失败判据**：进程一直存在、或主动断开后被自动重连。

### B1-5 日志轮转

- **目的**：`app.log` 不会无限增长。
- **前置**：App 已退出（⌘Q）。
- **步骤**：
  1. 灌大日志：
     ```bash
     dd if=/dev/zero bs=1m count=3 2>/dev/null | tr '\0' 'x' >> ~/Library/Logs/ubuntu-rdp/app.log
     ls -l ~/Library/Logs/ubuntu-rdp/app.log*
     ```
  2. 重新打开 App。
  3. 再次查看：
     ```bash
     ls -l ~/Library/Logs/ubuntu-rdp/app.log*
     ```
- **预期**：出现 `app.log.1`（约 3MB），新的 `app.log` 很小（几 KB 以内）。
- **证据**：两次 `ls -l` 输出。
- **失败判据**：`app.log` 仍超过 2MB 且没有 `.1` 文件。

### B1-6 连接过程中不出现黑窗口（22:11 构建新增）

- **目的**：连接开始到桌面出现之间，屏幕上不应出现任何黑色窗口（既没有近乎全屏的黑框，也没有"尺寸正确但纯黑"的窗口）。
- **前置**：主窗口可见，选一台能连上的服务器。
- **步骤**：
  1. 观察屏幕，双击该服务器连接。
  2. 同时用窗口采样确认远程窗口出现的时间点与尺寸：
     ```bash
     PID=$(pgrep -f "FreeRDP.app/Contents/MacOS/sdl-freerdp" | head -1)
     /tmp/wdump2/wdump $PID     # 每 0.2 秒跑一次，看 onscreen=true 的窗口何时出现
     ```
  3. 桌面出现后再截一张图。
- **预期**（22:11 构建起）：
  - 连接期间屏幕保持原样，**没有**任何黑色窗口；主窗口留在前台。
  - 远程窗口第一次出现时就已经是正确尺寸（等于记忆尺寸，例如 1200×960），并且里面已经画好桌面（登录界面/桌面内容），不是纯黑。
  - `~/Library/Logs/ubuntu-rdp/app.log` 里「已激活 FreeRDP 窗口（连接就绪）」的时间与窗口首次出现时间一致（约 2~3 秒）。
- **证据**：连接过程截图（连接中 + 桌面出现）+ `wdump` 时序输出。
- **失败判据**：连接期间出现全屏黑框、或出现纯黑的远程窗口后再"变亮"。
- **备注**：根因与修复见第六节第 17 条；补丁在 `patches/freerdp-3.30.0-sdl-window-first-frame.patch`，重新打包 FreeRDP 时才会生效。
- **注意**：验证后可以删除 `app.log.1`（不影响功能）。

### B2-1 连接后主窗口自动收起 / 断开后恢复

- **目的**：连接成功后自动让位给远程窗口。
- **步骤**：
  1. 主窗口在前台，双击某服务器连接。
  2. 等到远程桌面出现（约 3~5 秒）。
  3. 观察主窗口是否消失。
  4. 断开该连接（远程窗口内右 Shift+D 或 App 的「断开」）。
- **预期**：
  - 远程窗口出现后，主窗口自动收起（不是退出）。
  - 断开后主窗口自动回到前台，状态栏显示「共 N 个服务器」。
- **证据**：前后截图。
- **失败判据**：主窗口一直挡在前面、或断开后主窗口不回来。

### B2-2 内置日志查看器

- **步骤**：
  1. 连接一台服务器后按 ⌘L（或工具栏「日志」）。
  2. 在「应用日志 / 连接日志」下拉间切换。
  3. 点「刷新」。
- **预期**：
  - 弹出标题为「日志」的窗口，默认显示应用日志并把光标滚到末尾。
  - 切到「连接日志」后显示当前/最近连接日志内容（`[时间] [PID:线程] [级别] ...`）。
  - 「刷新」后底部状态文字的时间戳更新。
  - 会话结束后（断开或掉线）再打开同一台服务器的「连接日志」，仍能看到上一次会话的日志（22:22 构建起，显示 N 字符而不是 0）；只有在从未连接过时才显示「这台服务器还没有连接日志」。
- **证据**：两种日志的截图。

### B2-3 诊断包导出

- **步骤**：
  1. ⌘L 打开日志窗口 → 点「导出诊断包…」→ 保存到 `/tmp/verification/B2-3/diag.zip`。
  2. 检查内容：
     ```bash
     unzip -l /tmp/verification/B2-3/diag.zip
     unzip -p /tmp/verification/B2-3/diag.zip servers.sanitized.json | grep '"password"'
     ```
- **预期**：
  - zip 内含：`app.log`、`system.txt`、`servers.sanitized.json`、最多 5 份 `freerdp_*.log`。
  - 所有 `"password"` 均为空字符串。
- **失败判据**：缺少 app.log、或配置里出现非空 password。

### B2-4 快速连接

- **步骤（不保存）**：
  1. ⌘K 打开「快速连接」，地址填 `10.0.10.68:3389`，用户名 `mtx`，密码正确。
  2. 点「连接」。
  3. 连接成功后检查配置条目数未增加。
- **步骤（保存）**：⌘K → 「连接并保存」→ 检查列表新增一项。
- **预期**：
  - 「连接」不写配置文件；「连接并保存」会出现在侧边栏且写入 `servers.json`（password 为空串）。
  - 地址不带端口时默认 3389。
- **证据**：连接成功截图 + `servers.json` 条目数前后对比。
- **注意**：服务端同一时间可能只允许一个会话，验证前先断开其它连接。

### B2-5 排序

- **步骤**：
  1. 菜单 服务器 → 排序方式 → 按名称，观察侧边栏顺序变为名称升序。
  2. 切回「默认顺序（可拖动排序）」，拖动某一行到另一位置。
  3. ⌘Q 重启 App，检查顺序是否保持。
- **预期**：
  - 按名称时顺序按中文名称排序，且此时拖动不生效。
  - 默认顺序下可拖动，松手后立即生效并写盘；重启后顺序保持。
- **证据**：改动前后截图 + `python3 -c "...print([s['name'] for s in d['servers']])"`。

### B2-6 记忆远程窗口尺寸

- **步骤**：
  1. 连接一台服务器，把远程窗口拖到明显小于屏幕的尺寸（例如手动缩到 800×600 左右），保持 3 秒以上再断开。
  2. 重新连接同一台服务器。
  3. 对比两次远程窗口大小。
- **预期**：第二次连接时远程窗口尺寸与上次接近（误差几十像素内），不再是铺满屏幕。
- **证据**：两次窗口截图 + `defaults read com.mtx.ubuntu-rdp | grep remoteWindowSize`。
- **注意**（01:51 构建起）：记忆值存的是**像素**（点×屏幕缩放比），Retina 屏上看到的是数值的一半；小于 1024×640 像素的窗口不记录，所以不要把窗口缩得比这更小来测。

### B3-1 密码随配置落盘

- **步骤**：
  1. 检查配置（应是明文密码、长度非 0）与权限：
     ```bash
     python3 -c "import json,os;d=json.load(open(os.path.expanduser('~/.config/ubuntu-rdp/servers.json')));print([(s['name'],len(s['password'])) for s in d['servers']])"
     ls -l ~/.config/ubuntu-rdp/servers.json
     ```
  2. 用该服务器连接，确认密码自动带入、无需重新输入。
  3. 退出并重启 App，再次连接，确认密码仍自动带入（说明落盘生效）。
  4. 导出配置到 `/tmp/verification/B3-1/export.json`，检查 `password` 字段。
  5. 启动与连接全过程观察是否出现钥匙串授权弹窗。
- **预期**：
  - 配置里 `password` 为真实密码，文件权限 `-rw-------`（0600），目录 0700。
  - 连接成功、重启后仍成功（说明从配置读取正常）。
  - 导出文件里 `password` 为空。
  - 全程无「想要使用钥匙串」弹窗。
- **注意**：01:42 构建起已彻底移除系统钥匙串读写；旧钥匙串条目已清理。

### B3-2 远程声音开关

- **步骤**：
  1. 编辑服务器，勾选「启用远程声音」，连接，在远程桌面播放一段音频（例如打开浏览器播放或 `speaker-test`/`paplay /usr/share/sounds/...`）。
  2. 断开，取消勾选「启用远程声音」，重连，再播放同一段音频。
- **预期**：开启时 Mac 出声；关闭时 Mac 无声。对应 runner 脚本参数：开启为 `/sound`，关闭为 `/audio-mode:none`。
- **证据**：两次截图 + `cat ~/Library/Logs/ubuntu-rdp/runner_<serverId>.sh | grep audio`。
- **失败判据**：两种情况表现一致（说明开关无效）。

### B3-3 画质档 H.264

- **步骤**：
  1. 编辑服务器 → 画质选「流畅（H.264，省带宽）」→ 保存 → 连接。
  2. 观察画面是否正常（文字是否清晰、有无花屏/黑屏）。
  3. 打开活动监视器，记录 `sdl-freerdp` 的 CPU 占用。
  4. 切回「清晰（位图无损）」重连，再记录一次 CPU。
- **预期**：
  - H.264 档能正常连接并显示桌面（画面可能有轻微压缩痕迹，属正常）。
  - CPU 占用通常低于位图档（现代内容尤其明显）。
  - 运行脚本中出现 `+gfx /gfx:AVC444`。
- **证据**：两次截图 + `grep -E "gfx|AVC" ~/Library/Logs/ubuntu-rdp/freerdp_<serverId>.log | head`。
- **失败判据**：H.264 档黑屏/花屏/连不上。
- **处理**：若失败，记录日志中 `gfx`/`AVC`/`vaapi` 相关报错，把画质改回「清晰」并标记 FAIL（服务端依赖 VAAPI，可能是服务端编码问题，不一定是客户端缺陷）。

### B3-4 证书变化弹窗与「清除指纹并重试」（21:39 构建新增）

- **目的**：服务端重装/轮换证书后，用户能在弹窗里自助恢复，不必手工删配置文件和 pem。
- **前置**：App 已退出；先备份配置：
  ```bash
  cp ~/.config/ubuntu-rdp/servers.json /tmp/servers.before-cert.bak
  ```
- **步骤**：
  1. 把某服务器的指纹改成假值（模拟证书变化）：
     ```bash
     python3 -c "
     import json,os
     p=os.path.expanduser('~/.config/ubuntu-rdp/servers.json')
     d=json.load(open(p))
     for s in d['servers']:
         if '局域网' in s['name']: s['trusted_fingerprint']='00:11:22:33:44'
     json.dump(d,open(p,'w'),ensure_ascii=False,indent=2)"
     ```
  2. 打开 App，连接该服务器。
  3. 观察弹窗内容与按钮，然后点「清除指纹并重试」。
- **预期**：
  - 弹窗标题「服务器证书已变化」，正文含「已信任：… / 当前证书：…」两行指纹，以及说明「确认服务器确实重装或轮换过证书后，可清除本地指纹（含 FreeRDP 固定的证书）并重试。」；按钮为 「清除指纹并重试」+「取消」。
  - 点「清除指纹并重试」后日志依次出现：`已清除 FreeRDP 固定的服务器证书：…/server/<host>_<port>.pem` → `已按用户操作清除证书指纹：<名称>` → `开始连接：…` → `已激活 FreeRDP 窗口（连接就绪）` → `已记录证书指纹：<真实指纹>`。
  - 连接成功；`servers.json` 里该服务器的 `trusted_fingerprint` 变为真实指纹；`~/.config/freerdp/server/<host>_<port>.pem` 的修改时间刷新。
- **证据**：弹窗截图 + 上述 `grep -E "清除|指纹|开始连接|已激活" ~/Library/Logs/ubuntu-rdp/app.log | tail` 输出 + 配置指纹查询。
- **失败判据**：不弹窗直接失败、按钮点了没反应、清除后仍连不上、或配置里留下假指纹。
- **恢复**：验证完把 `/tmp/servers.before-cert.bak` 拷回（如需要）。

## 五、回归项

### R-1 剪贴板中文双向

1. Mac 复制一段中文（例如 `鸡胸肉测试 ABC-20261227`），到远程终端按 Ctrl+Shift+V 粘贴 → 应显示正常汉字，不是 `\u9e21…`。
2. 远程复制一段中文（终端里 `printf '远程中文-1' | wl-copy` 若未装 wl-clipboard 可跳过），到 Mac 粘贴 → 应为正常汉字。

### R-2 基本连接 / 断开

1. 双击连接 → 出现桌面；⌘D 或「断开」→ 进程退出、状态栏恢复。
2. 检查 `~/Library/Logs/ubuntu-rdp/freerdp_<serverId>.log` 有新内容且不含密码明文。

### R-3 新增服务器保存不崩溃（2026-12-28 修复项）

详见第六节。步骤：

1. 添加服务器：名称 `SMOKE-SAVE`，地址 `10.0.10.68`，端口 `3389`，用户名 `mtx`，密码随意。
2. 其余项保持默认（窗口模式 smart、画质 清晰、勾选启用远程声音），点「保存」。
3. 预期：App 不退出，侧边栏出现 `SMOKE-SAVE`；配置新增一条且 `password` 为空串。
4. 再点「编辑」，把窗口模式改为 fixed 并保存，确认仍正常。
5. 删除该测试条目。

- **证据**：保存前后截图 + `python3 -c "import json,os;d=json.load(open(os.path.expanduser('~/.config/ubuntu-rdp/servers.json')));print([(s['name'],repr(s['password']),s['window_mode']) for s in d['servers']])"`。
- **失败判据**：点保存后 App 退出（Dock 图标消失），需收集 `~/Library/Logs/DiagnosticReports/` 下最新 `Ubuntu-RDP-*.ips` 与 `app.log`。

## 六、已修复问题记录（2026-12-28）

### 1. 新增服务器点「保存」时 App 崩溃退出

- **现象**：主窗口「添加服务器」→ 填完点保存 → App 直接退出（Dock 图标消失，系统通知中心被带到前台）；配置未写入、`app.log` 没有保存记录。
- **现场**：崩溃报告 `~/Library/Logs/DiagnosticReports/Ubuntu-RDP-2026-12-28-002612.ips`、`Ubuntu-RDP-2026-12-28-002801.ips`，两次同一位置。
- **根因**（已用崩溃报告 + 反汇编 + UserDefaults 三方对齐）：
  1. 崩溃类型 `EXC_BREAKPOINT (SIGTRAP)`，faulting frame 为 `ServerFormController.save()`；反汇编在 `save()+1792` 处为 `bl indexOfSelectedItem → cmp x0,#1 → b.ls → brk #0x1`，即"数组只有 2 个元素、索引越界"。
  2. `defaults read com.mtx.ubuntu-rdp formModeIdx` 的值为 **2**，而当前「窗口模式」下拉只有 2 项（合法索引 0/1）。
  3. 该脏值来自早期版本（当时有 smart/fixed/fullscreen 三档）。`selectItem(at: 2)` 越界后下拉处于"无选中项"状态，`indexOfSelectedItem` 返回 `-1`，`modes[-1]` 触发 Swift 数组越界 trap。
- **修复**：
  - 恢复上次默认值时把索引夹到 `0..<numberOfItems`；
  - `save()` 改为统一走安全取索引的方法，`-1`/越界一律回落 0（窗口模式、画质两处）；
  - 清理历史脏值：`formModeIdx` 已重置为 0。
- **回归**：见 R-3。

### 2. 远程声音开启时 runner 脚本看不到音频参数

- **现象**：验证时服务器为「开启远程声音」，但 `runner_<serverId>.sh` 中没有音频相关参数，无法判断音频是否被请求。
- **原因**：此前"开启"走 FreeRDP 默认行为（不写参数），只有"关闭"才写 `/audio-mode:none`。
- **修复**：开启时显式写 `/sound`，关闭时仍为 `/audio-mode:none`。
- **回归**：重新连接后检查
  ```bash
  grep -E "sound|audio" ~/Library/Logs/ubuntu-rdp/runner_<serverId>.sh
  ```
  开启应出现 `/sound`，关闭应出现 `/audio-mode:none`。

### 3. 第二轮修复（2026-12-28 01:10 构建，MD5 `41203331cfb0dcf5d53675e8a55c2376`）

| 问题 | 现象 | 修复 | 回归结果 |
|---|---|---|---|
| 掉线原因误报"证书校验失败" | `kill -9` 模拟掉线后，原因显示「证书校验失败」 | 删掉宽泛的 `certificate` 规则（正常连接时的自签证书提示 `Certificate verification failure 'self-signed certificate'` 会误命中），改为只匹配 `does not match the expected host key` / `BIO_do_handshake failed` / `SSL routines`；对"已连上过但无明确错误"的掉线补中性文案 | 01:11 实测：`会话意外断开：会话被中断（可能是网络中断或对端主动结束）`，2 秒后重连成功（PID 38146 → 38376） |
| 主窗口收起后 ⌘D / 菜单失效 | 连接成功后主窗口自动 orderOut，此时按 ⌘D「断开连接」无反应 | `AppDelegate` 增加同名转发方法（connect/disconnect/newServer/edit/delete/test/quickConnect/sort/viewLog/import/export），窗口存在时仍由 `MainWindowController` 优先响应 | 01:11 实测：无可见窗口时直接 ⌘D，日志记录 `断开连接`，进程 1 秒内归零，无需强杀 |

证据：`/tmp/verification/Trae/fix-regression.log`。

### 4. 第三轮修复（2026-12-28 01:32 构建，MD5 `e00c4fee44dd8464205583b43606a9cd`）

| 问题 | 现象 | 修复 | 回归结果 |
|---|---|---|---|
| 手动关闭远程窗口后弹「自动重连失败」 | 用户点远程窗口关闭按钮，被当成"意外掉线"，自动重连 3 次（每次都因服务端旧会话未释放而失败），最后弹窗 | **去掉自动重连**：会话结束只更新状态栏 + 发系统通知，不弹窗、不重连，需要时手动点「连接」 | 01:33 实测：关窗后 3 秒/20 秒进程数均为 0，无弹窗、无重连；01:34 服务端重启 grd 掐断，状态栏显示「已断开：服务端在另一个会话里主动断开了本连接」，同样不重连 |

原因说明：FreeRDP 在"用户关窗"和"服务端/网络断开"时退出码都是 **131**（`reason=exit`），窗口与进程同一瞬间消失（实测 t=0.0s / 0.0s），客户端无法区分两种场景，因此不再猜测，统一按"会话结束"提示。

证据：`/tmp/verification/Trae/no-reconnect.log`。

### 5. 第四轮修复（2026-12-28 01:42 构建，MD5 `829aaf0cf7da22484784e68d9e765781`）

| 问题 | 现象 | 修复 | 回归结果 |
|---|---|---|---|
| 每次启动/重编都弹钥匙串授权 | 启动 App 或连接时弹「Ubuntu RDP 想要使用您储存在钥匙串的 "ubuntu-rdp" 中的机密信息」，要点「始终允许」，重编后又弹 | **彻底移除系统钥匙串**：删除 `Sources/Keychain.swift`，密码改为随 `servers.json` 落盘（目录 0700、文件 0600）；`ConfigStore.load/write/delete` 不再做钥匙串迁移与清理；导出配置仍剔除密码 | 01:44 实测：启动后 20 秒内 `SecurityAgent` 进程数恒为 0（修复前每次启动 9~13 秒间出现）；配置写入/读回 harness 验证：JSON 含明文、读回一致、权限 600 |

同时清理了历史遗留的钥匙串条目（`security delete-generic-password -s com.mtx.ubuntu-rdp`，两台服务器条目均已删除，复查退出码 44＝不存在）。

原因说明：应用使用 ad-hoc 签名，每次重编 cdhash 都变，钥匙串 ACL 把条目绑到"本应用"后新构建就被视为另一个应用；实测把条目改为"允许任意应用"（`security add ... -A` 与 `SecAccessCreate(..., nil, ...)` 两种方式都试过）仍然会弹授权，因此放弃钥匙串方案，改为与改造前同级的本地文件保存（不再明文暴露在可被他人读取的路径，权限收紧到 0600/0700）。

证据：`/tmp/verification/Trae/no-keychain-launch.log`。

### 6. 第五轮修复（2026-12-28 01:51 构建，MD5 `830e37a82878fd93199ad4d9e8e6c4a7`）

| 问题 | 现象 | 修复 | 回归结果 |
|---|---|---|---|
| 连接后初始远程窗口太小 | 连接后远程窗口只有屏幕的约四分之一（Retina 屏上更明显），runner 脚本里 `/size:` 是 `1728x1025`，两台服务器还是 `432x305` | 统一单位：`CGWindowList` 拿到的是**点**，`/size:` 要的是**像素**，记录时按窗口所在屏幕 `backingScaleFactor` 折算成像素（多显示器按窗口中心判屏），使用时与"屏幕可见区域×缩放比"按像素比较；无可信记忆时用整屏像素；记录加 1024×640 下限挡住启动瞬间/失败窗口的脏值 | 01:52 实测：清理旧记忆后连接，`runner_*.sh` 为 `/size:3456x2050`（＝可见区域 1728×1025 点 ×2），与屏幕一致；连接仍报「用户名或密码错误」是密码为空所致，视觉尺寸待填密码后确认 |

说明：本轮同时清理了 `com.mtx.ubuntu-rdp` 偏好域里已被污染的 `remoteWindowSize.*`（`432x305`）。清理时用了 `defaults delete com.mtx.ubuntu-rdp`，顺带把主窗口位置、表单默认值等偏好一并重置，不影响服务器配置。

### 7. 第六轮修复（2026-12-28 02:05 构建，MD5 `76bb0c24ca41ae8c63fc38a790e4cc2c`）

代码复盘后修的第一批 6 个问题：

| 问题 | 根因 | 修复 | 回归结果 |
|---|---|---|---|
| 某台服务器"主动断开"后再掉线，状态栏/通知完全静默 | `disconnect()` 在判断"进程是否还在跑"之前就写了 `intentionallyClosed` 标记，进程已退出时直接 return，标记永久残留 | 改为先判断进程状态，已退出只清登记、不写标记 | 代码级修复；该场景需要真实会话，留待下次连接时顺带复核 |
| App 长时间运行时 `app.log` 不轮转 | `rotateIfNeeded()` 只在 `openHandle()`（启动/句柄失效）时执行 | 记录 `currentSize`，每次写入前判断超 2MB 就 `rotateNow()`（关句柄 → 移到 `.1` → 重开） | 02:04 用 Logger 单独 harness 连写 3.4MB：`app.log.1` 达 2097048 字节后自动轮转，新 `app.log` 从 0 重新计数 ✓ |
| 连上后 10 秒内关窗会被弹「连接失败」 | 判据只有"运行时长 < 10 秒" | `ActiveConnection` 增加 `established` 标记（远程窗口出现即置位），已建立的会话退出统一按"会话结束"处理，不再按时间猜 | 代码级修复；需真实会话复核 |
| 主窗口收起时按 ⌘⌫ 删除像没反应 | 确认框以 sheet 形式挂到已 `orderOut` 的主窗口上 | 窗口不可见时退回独立弹窗（与 `showError` 一致） | 代码级修复；需连接中复核 |
| 多显示器时窗口尺寸可能按错屏的缩放比折算（本轮引入的缺陷） | `CGWindowList` 是主屏左上角原点、Y 向下，`NSScreen.frame` 是左下角原点、Y 向上，直接 `contains` 判屏会错 | 新增 `appKitPoint(fromCG:)` 先翻转 Y 再判屏 | 02:06 单屏复测：`/size:3456x2050` 不变 ✓；多屏需接不同缩放比副屏复核 |
| 配置里缺一个字段就整份加载失败 | `Server.init(from:)` 对 name/host/port/user/password/width/height/window_mode 用强制 `decode` | 全部改为 `decodeIfPresent` + 默认值（名称兜底「未命名服务器」） | 02:04 harness 用 `{"name":"残缺配置","host":"10.0.0.1"}` 解析成功：port=3389、1920x1080、smart、bitmap、audio=true ✓ |

证据：`/tmp/fixtest/`（`main.swift`、`fixtest` 可执行文件、日志备份 `app.log.bak`）。

### 8. 第七轮修复（第二批，2026-12-28 02:09 构建，MD5 `1e0d3bbcdc6ea106214681413a6eede2`）

| 问题 | 根因 | 修复 | 回归结果 |
|---|---|---|---|
| 主机地址/名称可注入脚本命令 | `buildRunnerScript` 直接把 `host`、`name` 拼进 bash；且标题只放在双引号里，`$(...)`/反引号在双引号内仍会展开 | `host` 走 `shellSafeHost` 只留 IP/域名合法字符；标题先去掉换行，再整体包成单引号字面量（`shellQuoted`，内部单引号用 `'\''` 转义） | 02:09 用 `host = "10.0.10.68; touch /tmp/pwn-host"`、`name = 注入"测试\n$(touch /tmp/pwn-name)` 实测：runner 生成 `/v:10.0.10.68touchtmppwn-host:3389`、`/t:'注入"测试 $(touch /tmp/pwn-name)'`，两个落点文件均未创建 ✓（修复前该用例确实创建了 `/tmp/pwn-name`，说明双引号方案无效） |
| 旧格式配置迁移后明文密码残留 | `migrateFromLegacy` 只读取不删除旧文件 | 迁移成功后 `removeItem(legacyPath)` | 02:07 harness：迁移后 `~/.config/ubuntu-rdp/config` 已不存在 ✓ |
| 旧格式解析只认第一行（迁移删除前的必须修复项） | `extract()` 用 `^KEY=` 正则但没开 `anchorsMatchLines`，`^` 只匹配整段开头，`USER/PASS` 全部落默认值；配合"迁移后删旧文件"会丢凭据 | 改为按行匹配 `hasPrefix("KEY=")` | 02:07 harness：`USER='legacy'`、`PASS='LegacyPass'` 正确解析（修复前 user 落成 `username`）✓ |
| 合并导入可能产生重复 id，拖动排序崩溃 | `merge` 只按 host/port/user 去重；`reorder` 用 `Dictionary(uniqueKeysWithValues:)` 遇重复 key 直接崩 | `merge` 额外排除已存在的 UUID；`reorder` 改用 `reduce(into:)` 建索引 | 02:07 harness：合并"同 id 不同地址"条目后数量保持 2；配置里手工塞入重复 id 后 `reorder` 正常返回 3 条，无崩溃 ✓ |
| 导入配置后密码为空却无提示 | 导出文件本就不含密码，导入后直接连只会看到「用户名或密码错误」 | 导入/合并完成后统计缺密码条目，状态栏提示 + 弹窗列出前 5 台 | 代码级；需 GUI 复核（用户回归） |

证据：`/tmp/batch2/`（harness、`servers.json` 备份）。

### 9. 第八轮修复（第三批，2026-12-28 02:11 构建，MD5 `f593b05ee2e510c200d813d23fca6134`）

| 问题 | 根因 | 修复 | 回归结果 |
|---|---|---|---|
| 日志查看器整份读文件、卡主线程 | `Logger.readAll()` + `NSTextView.string` 全量替换；连接日志同理 | 新增 `Logger.tail(path:maxBytes:)`（默认 200KB）与 `readTail()`，查看器与连接日志都只取尾部；超大时首行标注"文件共 N KB，仅显示最后 N KB" | 02:10 harness：321KB 文件读回 195KB 并带说明行 ✓ |
| 每次切换选中行都整份重写配置 | `rememberSelection` 直接 `load()+write()`，含全部密码 | 0.5 秒防抖合并写一次 | 代码级；GUI 复核"上下键连续切换后重启仍记住最后选中" |
| 主窗口拖动/缩放每帧写 UserDefaults | `windowDidMove/Resize` 直接落盘 | 0.3 秒防抖（`saveFrameDebounced`），全屏退出仍立即写 | 代码级；GUI 复核"拖动后重启窗口位置保持" |
| 通知授权状态只在启动读一次、且非线程安全 | `authorized` 无锁，仅 `requestAuthorization` 回调赋值；用户事后在系统设置允许也要重启 | 加锁读写 + 启动时用 `getNotificationSettings` 同步真实状态；未授权时写一条 WARN 提示去系统设置开启 | 02:11 实测日志出现「系统通知未授权：掉线/失败只在状态栏提示，可在 系统设置 → 通知 → Ubuntu RDP 打开」✓ |
| 无辅助功能权限时收起主窗口，用户找不到界面 | 把远程窗口带到前台依赖 `System Events` 脚本，未授权时静默失败，而主窗口已被 `orderOut` | 新增 `ConnectionManager.accessibilityTrusted`（`AXIsProcessTrusted()`）；未授权时 `activateWindow` 跳过脚本并记日志，`onConnectionEstablished` 不再收起主窗口，状态栏提示"未授予辅助功能权限" | 代码级；GUI 复核（撤销 App 的辅助功能权限后连接，主窗口应保持可见） |
| 死代码/不一致 | 侧边栏三元两边同值；`readFreeRDPLog` 在目标服务器未连接时回退显示别台日志；退出时只 `terminate()` 不等不杀 | 去掉无意义三元；指定 serverId 且无会话时返回空；`terminateAll` 等 1.5 秒后对仍在的进程 `SIGKILL` | 02:10 harness：未连接 serverId 读取结果为空 ✓；其余为代码级 |

证据：`/tmp/batch3/`（harness、`big.log`）。

### 10. 第九轮修复（GUI 回归 FAIL 修复，2026-12-28 02:16 构建，MD5 `337cad24a7072d2625452b4802a17f1c`）

| 问题 | 现象 | 根因 | 修复 | 回归结果 |
|---|---|---|---|---|
| 日志窗口一片空白 | GUI 回归：日志窗口显示「（暂无日志）」0 字符、刷新仍为 0，而磁盘 `app.log` 有 44143 字节 | `app.log` 中间存在**非法 UTF-8 字节**（一个多字节汉字被截断），`String(contentsOfFile:encoding:.utf8)` 遇坏字节整体失败返回 nil，`readAll/tail` 于是都返回空串 | 新增 [Logger.lossyText](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/Logger.swift#L132-L140)：按字节解码、坏字节替换为 `�`，并在首行提示"日志含无法解码的字节，已用 � 占位"；`readAll`/`tail` 都走它 | 02:16 实测（同一份坏日志）：日志窗口显示 **34131 字符**，含坏字节提示行；切换到"连接日志"显示「（该服务器当前没有活跃连接，暂无连接日志）」✓ |

坏字节来源说明：第八轮做日志轮转测试时，我用 `cp` 把备份覆盖到**运行中 App 仍持有句柄**的 `app.log`，App 继续按旧偏移写入，造成多字节字符被截断。属于测试操作污染，不是 App 正常写入路径的缺陷；但"一个坏字节导致整份日志不可读"是真实健壮性缺口，已修。

### 11. 本轮 GUI 回归记录（2026-12-28，Trae 执行，构建 02:16 / MD5 `337cad24a7072d2625452b4802a17f1c`）

| 测试点 | 证据 | 结果 |
|---|---|---|
| 日志窗口显示/刷新（第 11 条） | 打开「查看日志…」后状态栏：34945 字符 → 刷新后时间戳更新、字符数不变 | PASS |
| 主窗口位置尺寸记忆（第 13 条防抖） | AX 设 980×640@(150,130) → 退出重启 → 读回 `150,130,980,640`，`defaults mainWindowFrame={{150,347},{980,640}}` | PASS |
| 选中项记忆（第 12 条防抖） | 方向键切到第 1 行 → `lastSelectedId=FEF4E98A…` → 重启后仍选中第 1 行 | PASS |
| 导入缺密码提示（第 8 条） | 导入 1 台无密码配置并合并 → 弹「合并完成，1 台服务器缺少密码」+ 状态栏同步 | PASS |
| 通知未授权提示（第 14 条） | 启动日志 `系统通知未授权：掉线/失败只在状态栏提示…` | PASS |
| 连接后主窗口收起（第 15 条） | 状态栏「已连接：…（未授予辅助功能权限，远程窗口可能不在最前）」，主窗口 `onscreen=true 980×640` 保持可见 | PASS（App 自身未获辅助功能权限） |
| B1-3 关窗（运行 30 秒 / 4 秒各一次） | 进程归零、无弹窗（`sheets=0`）、无重连；日志 `会话已结束：连接被服务端断开`；状态栏「已断开」 | PASS |
| B2-6 初始尺寸 | 窗口 `1728×1025` 点，runner `/size:3456x2050` | PASS |
| B2-6 记忆尺寸 | 调到 `1200×800` → 断开 → `remoteWindowSize=2400x1600` → 重连窗口 `1200×832`、参数 `/size:2400x1600` | PASS |
| B3-3 H.264 | 进程参数 `+gfx /gfx:AVC444 -rfx -nsc`，窗口 `1200×864`，画面正常可辨（截图 `/tmp/gui-import/h264-shot.png`） | PASS（测完已切回位图） |

未完成项（需用户介入）：
- **服务端掐断**（`systemctl restart gnome-remote-desktop`）需要 sudo 交互密码，未执行；该场景与本轮已验证的关窗共用退出码 131 处理链路。
- **B3-2 远程声音听感**、**R-1 双向剪贴板**：需要在已登录的远程会话里用耳朵/键盘验证，ssh 独立会话读不到 RDP 剪贴板。
- **B2-5 拖动排序持久化**：需要真实鼠标拖拽，AX 无法模拟。
- **系统通知横幅**：需在 系统设置 → 通知 允许 Ubuntu RDP（当前每轮启动日志均为未授权）。

### 12. 第十轮优化（体验 1~4，最终构建 2026-12-28 21:00，MD5 `7ec654f1c066cc147764f1e4ea7c00b8`）

| 优化 | 实现 | 证据 |
|---|---|---|
| 辅助功能权限引导 | 启动时若 `AXIsProcessTrusted()=false` 且从未引导过，调用 `AXIsProcessTrustedWithOptions(prompt)` 弹系统引导并写 WARN 日志（[main.swift:52-62](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/main.swift#L52-L62)） | 首次启动出现 `universalAccessAuthWarn` 进程 + 日志「未授予辅助功能权限，弹出系统引导」✓ |
| 单实例保护 | `applicationDidFinishLaunching` 检测同 bundle id 的其他实例，激活它后自己退出（避免两个实例各自整份重写 `servers.json`） | `open -n` 启动第二实例：日志「检测到已运行实例（PID=513），激活后退出」，进程数保持 1 ✓ |
| 退出前落盘防抖 | 新增 `flushPendingSaves()`，`applicationWillTerminate` 先刷窗口位置与选中项 | 改窗口尺寸后立刻 ⌘Q：`mainWindowFrame` 仍写成 `{{150,327},{1010,660}}` ✓ |
| 连接中周期采样窗口尺寸 | 会话建立后每 5 秒采样一次（尺寸变化才写），断开/退出/关窗时失效（[ConnectionManager.swift:640-665](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/ConnectionManager.swift#L640-L665)） | 连上后把窗口调到 1000×700，**不点断开直接关窗**：`remoteWindowSize.C719… = 2000x1400` ✓（旧逻辑只在断开前采样，此场景会丢） |

### 13. 第十一轮优化（维护性 5~9 + 会话判定重构，最终构建 2026-12-28 21:00）

| 优化 | 实现 | 证据 / 状态 |
|---|---|---|
| 通知点击激活对应窗口 | `Notifier.post` 带 `userInfo["serverId"]`；`AppDelegate` 实现 `UNUserNotificationCenterDelegate.didReceive` → `activateWindow`，且前台也弹横幅（[main.swift:242-262](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/main.swift#L242-L262)） | 代码级；本机通知未授权（`authorizationStatus=denied`），无法端到端验证 |
| 诊断包补全 | 复制最近 10 份 `freerdp_*` 与 `runner_*.sh`；`system.txt` 增加构建时间、运行时 MD5、`sdl-freerdp --version`（[LogViewerController.swift:159-235](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/LogViewerController.swift#L159-L235)） | 解包核对：含 5 份 runner、`system.txt` 显示 `Build: 2026-12-28 20:46`、`FreeRDP 版本: This is FreeRDP version 3.30.0` ✓；MD5 改为运行时现算，`CryptoKit` 结果与 `md5` 命令一致（`7ec654f1…`）✓ |
| 崩溃日志 | `NSSetUncaughtExceptionHandler` 直接追加到 `app.log`（含异常名、原因、调用栈） | 代码级；未做人为崩溃验证 |
| 快速连接去重 | 按 `host+port+user` 复用已有条目，不再每次新建 UUID | 连续两次「连接并保存」同一目标：条目数 3（原 2 + 1），未产生重复 ✓；测试条目已用应用内删除清理 |
| 构建信息 | `build.sh` 在签名前写入 `BuildTime`；MD5 因签名会改动二进制而改为诊断包运行时现算 | `Info.plist BuildTime=2026-12-28 21:00`、启动日志「构建时间：…」、`codesign -v` 通过 ✓ |

**会话建立判定重构（本轮 B1-3 修复的补充）**：原实现用「运行时长 < 10 秒」猜"没连上"，慢失败（如 `10.0.0.1` 要 15 秒才报错）会被误判成"已连上然后掉线"。现改为读 FreeRDP 日志里"会话已初始化"的标记（`gdi_init_ex` / `dvcman_load_addin`）：每秒确认一次、最多 15 秒，`established` 只在该标记出现时置位，退出时 `failedToConnect = !established`（[ConnectionManager.swift:263-315](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/ConnectionManager.swift#L263-L315)）。
- 失败路径已实测：`10.0.0.1:3389` 运行 15 秒后弹「连接失败：网络连接失败（地址解析失败或端口不可达）」，不再显示"会话已结束" ✓。
- 成功路径待复核：测试时 `10.0.10.68` 上残留多个 `mtx` 会话（`loginctl` 见 id 3/4/29），grd 一直不给新会话，日志停在 `nsc_init_neon` 不再出 `gdi_init_ex`；需在服务端退出残留会话/重新登录后再确认"连上后快速关窗＝会话结束、不弹错误框"。

### 14. 第十二轮优化（2026-12-28 21:12 构建，后续并入 21:30）

| 优化 | 实现 | 证据 |
|---|---|---|
| 断线通知可一键重连 | 通知注册 `RECONNECT_CATEGORY`（动作「重新连接」），掉线通知携带该类别；`AppDelegate.didReceive` 按 `actionIdentifier` 调 `MainWindowController.reconnect(serverId:)`（[main.swift:243-258](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/main.swift#L243-L258)、[main.swift:396-412](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/main.swift#L396-L412)） | 代码级；本机通知未授权（denied），无法端到端点击验证 |
| 会话迟迟不建立时给可见提示 | 新增 `onSessionTimeout`；15 秒仍无 `gdi_init_ex` 时状态栏显示「尚未建立会话（可能服务端会话被占用），可断开后重试」并记 WARN，不弹窗（[ConnectionManager.swift:301-305](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/ConnectionManager.swift#L301-L305)） | 实测：连接卡住的局域网服务器，第 19 秒状态栏出现该文案、无弹窗 ✓ |
| 「权限设置」入口 | App 菜单新增「权限设置…」，面板显示辅助功能/通知授权状态，并可一键跳到系统设置对应面板（[main.swift:272-301](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/main.swift#L272-L301)） | 实测：面板显示「辅助功能：未授权…／系统通知：未授权…」✓ |
| 主机地址合法性校验 | `Server.isValidHost`（字母/数字/点/连字符）；编辑表单与快速连接均校验，端口范围一并校验（[Models.swift:96-104](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/Models.swift#L96-L104)） | 实测：快速连接输入 `10.0.0.1;touch /tmp/pwn-qc` 弹出「主机地址只能包含字母、数字、点和连字符」，未发起连接、注入落点未创建 ✓ |
| 崩溃信号兜底 | 除 `NSSetUncaughtExceptionHandler` 外，对 SIGTRAP/SIGILL/SIGABRT/SIGFPE/SIGSEGV/SIGBUS 安装处理：写一行 `[CRASH]` 后恢复默认处理并重新抛出（[main.swift:26-51](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/main.swift#L26-L51)） | 实测：`kill -TRAP` 后 `app.log` 出现「[CRASH] 收到致命信号 5…」，进程按系统默认终止 ✓ |
| 无头自检 `--selftest` | 不启动界面，跑 12 项纯逻辑检查：配置缺字段解析、配置缺 `servers` 解析、重复 id 去重、host 合法/非法、脚本单引号转义、host 过滤、日志尾部截取、坏字节日志可读、会话标记识别、失败原因容忍坏字节、构建时间（[main.swift:421-518](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/main.swift#L421-L518)） | 实测：`--selftest` 12 项全 PASS、退出码 0 ✓ |

**关窗误报「连接失败」的修复（21:23 构建，MD5 `7a566eb7ac46ed9e016ea2d42810d85d`）**

现象：用户关闭远程窗口后弹「连接失败：连接被服务端断开」，而会话其实是连上的。

根因：FreeRDP 的日志是**带 4KB 缓冲**写文件的——实测文件大小按 4096 字节台阶增长，会话期间 `gdi_init_ex`、`dvcman_load_addin` 这些行常常还在缓冲区里没落盘。第十二轮"每秒读日志判断会话已建立"因此读不到标记，`established` 始终为 false，关窗就被归为"没连上"。

修复：
- 界面行为回到"窗口出现即算就绪"（收起主窗口、记尺寸、激活前台），不再依赖日志；
- 退出判定改成两条独立证据任一成立即视为"连上过"：①日志里出现过会话标记（退出后缓冲一定已落盘）；②FreeRDP 退出码 `131`（正常退出路径，用户关窗/服务端断开都是它）且运行 ≥3 秒。慢失败（地址不可达）退出码是 141/134，不会命中。
- `--selftest` 增加"会话标记识别"一项，锁住这个判定。

回归：关窗（运行 7 秒、退出码 131）→ 状态栏「已断开」、`sheets=0` 无弹窗 ✓；`10.0.0.1`（运行 15 秒、退出码 141）→ 仍弹「连接失败：网络连接失败（地址解析失败或端口不可达）」✓。

### 15. 第十三轮优化（2026-12-28 21:30 构建，MD5 `16b47fd688accd36a5b13875d6e0e3e1`）

| 优化 | 实现 | 证据 |
|---|---|---|
| 排序方式持久化 | `sortMode` 从 `UserDefaults["sortMode"]` 读取，修改时写回（[MainWindowController.swift:24-31](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/MainWindowController.swift#L24-L31)）；启动日志打印当前排序 | 菜单切「按名称」→ `defaults sortMode=name` → 退出重启 → 日志「列表排序方式：按名称」✓ |
| 日志时间戳改本地时区 | `ISO8601DateFormatter.timeZone = .current`，格式带偏移（[Logger.swift:29-37](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/Logger.swift#L29-L37)） | 新日志形如 `[2026-12-28T21:29:09+08:00]`，与系统崩溃报告/用户口述时间一致 ✓ |
| 配置读写串行化 | `ConfigStore` 增加串行队列，`load/write/update/delete/merge/reorder/import/export` 全部在队列内完成，并新增原子 `mutate`（[ConfigStore.swift:22-27](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/ConfigStore.swift#L22-L27)） | `--selftest` 通过；启动/连接/导入流程实测无异常（日志「加载配置成功」正常）✓ |
| 日志查看器搜索 + 自动刷新 | 顶部加过滤框（按关键字筛选并显示「匹配 N 行」）与「自动刷新」开关（2 秒），关窗时停掉定时器（[LogViewerController.swift:37-60](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/LogViewerController.swift#L37-L60)） | 输入「会话」→ 状态栏「3712 字符 · 匹配 39 行」；勾选自动刷新后时间从 21:30:28 跳到 21:30:36 ✓ |
| 服务端剪贴板修复进工具目录 | 新增 `tools/server/`：`winpr-text-unescape.c`（与服务器上的文件 MD5 一致 `0b39cc7a…`）、`install.sh`、`uninstall.sh`（系统 + 两个用户级 drop-in，支持 sudo 指定登录用户） | `bash -n` 语法检查通过；源码与 `/usr/local/src/winpr-text-unescape.c` MD5 一致 ✓；安装/卸载需在服务端 sudo 执行，未在本机代跑 |

### 16. 第十四轮优化（2026-12-28 21:39 构建，MD5 `29ce89ebe969cf6e568ae0e5cff9fae9`）

| 优化 | 实现 | 证据 |
|---|---|---|
| 连接失败弹窗给自助动作 | `showConnectionFailure(server:reason:)`：认证类关键词（「用户名或密码错误」「认证失败」「拒绝凭据」「LOGON_FAILURE」）给「编辑服务器」，其余给「重试」；窗口可见用 sheet，否则 `runModal`（[MainWindowController.swift:404-435](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/MainWindowController.swift#L418-L442)） | 连 `10.0.0.1` → 弹窗按钮为 `["好","重试"]`，点「重试」后日志新增 `开始连接：10.0.0.1:3389`、`FreeRDP 已启动…PID=43909` ✓ |
| 证书变化自助恢复 | 新增 `showCertificateChanged(server:trusted:current:)`：「清除指纹并重试」→ 清配置指纹 + `ConfigStore.update` + `ConnectionManager.clearPinnedHostKey` + 重新连接（[MainWindowController.swift:437-472](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/MainWindowController.swift#L445-L478)）；`clearPinnedHostKey` 删 `~/.config/freerdp/server/<host>_<port>.pem`（[ConnectionManager.swift:514-528](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/ConnectionManager.swift#L521-L524)） | 把局域网服务器指纹改成 `00:11:22:33:44` → 弹「服务器证书已变化」，按钮 `["清除指纹并重试","取消"]`；点击后日志：`已清除 FreeRDP 固定的服务器证书：…/10.0.10.68_3389.pem` → `已按用户操作清除证书指纹` → `开始连接` → `已激活 FreeRDP 窗口（连接就绪）` → `已记录证书指纹：66:43:bb:…`，`sheets=0`，pem 时间刷新为 21:42 ✓ |
| 文案更正 | `ConnectionError.certificateChanged` 提示从「点编辑重新确认」改为「可在弹窗里点『清除指纹并重试』」，与真实入口一致（[ConnectionManager.swift](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/ConnectionManager.swift)） | 弹窗正文含「…可清除本地指纹（含 FreeRDP 固定的证书）并重试。」✓ |

### 17. 第十五轮优化（2026-12-28 22:11 构建，MD5 `0ef3f8d279db68aeb347749fbabc9053`）

#### 17.1 连接过程中的黑窗口：根因与修复

实测（每 0.2 秒采样窗口 + 截图）发现黑窗其实是**两个不同来源**：

| 阶段 | 现象 | 真实来源 |
|---|---|---|
| 0.2~1.4 秒 | 近乎全屏的黑色窗口，随后自己消失 | FreeRDP 取显示器几何用的**探针窗口**（`createDummy`，64×64 → 立即切成 borderless 全屏），代码里把它设成了"显示" |
| 1.4~2.2 秒 | 无窗口（已修正） | — |
| 2.2 秒起 | 远程窗口出现 | 主窗口在第一帧真正画完后才显示 |

修复（[`patches/freerdp-3.30.0-sdl-window-first-frame.patch`](file:///Users/mtx/Documents/Ubuntu-RDP/patches/freerdp-3.30.0-sdl-window-first-frame.patch)，替代原来的 `sdl-hidpi-window-size.patch`）：

1. 探针窗口改为**隐藏创建**（原来显式 `HIDDEN=false`），它只用来读显示器边界，不需要出现在屏幕上；
2. 主窗口创建后保持隐藏，等 `endPaint` 送来真实更新、且**累计绘制面积达到窗口的 60%（或连续 3 批更新）**后再 `SDL_ShowWindow`；
3. 保留"按像素密度修正窗口尺寸"的逻辑（`resizeToScale`），尺寸在显示前就已是记忆值。

证据：
- 修复前：`wdump` 在 0.2s 就看到 `onscreen=true size=1728x1117`（屏幕尺寸），截图整屏全黑。
- 修复后（22:11 构建，连接局域网）：0~1.8 秒**没有任何窗口**；窗口第一次出现时就是 `1200x960`（记忆尺寸），截图里已是登录界面，没有纯黑阶段。日志 `已激活 FreeRDP 窗口（连接就绪）` 与窗口出现同一时刻。
- H.264 档（`+gfx /gfx:AVC444`）同样生效：窗口约 2.7 秒出现（比位图档慢约 0.5 秒），出现时已是登录界面，没有纯黑阶段。
- 内置 FreeRDP MD5 `b6555a000f186cde7eed27c15a221d4c`；`build_freerdp_patched.sh` 在干净源码上依次应用 3 个补丁可成功。

#### 17.2 同批修复的代码问题

| 问题 | 修复 | 证据 |
|---|---|---|
| 清除证书指纹后内存里的服务器仍是旧指纹，从列表再连接会反复弹「证书已变化」 | 清完指纹后 `reload()` 重新加载配置，再 `connect(to:)`（[MainWindowController.swift:475-486](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/MainWindowController.swift#L475-L486)） | 22:11:39 触发弹窗并清除 → 22:11:43 连接成功并回写真实指纹 → 22:11:58 再次连接**没有**再出现 `证书指纹不一致`，`sheets=0` ✓（21:51 旧构建同一操作会再次弹窗） |
| 列表重载（搜索/排序/刷新）会丢选中行，详情面板可能跳到别的服务器 | `applyFilter` 记住当前选中 id，刷新后按 id 选回（[MainWindowController.swift:289-312](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/MainWindowController.swift#L289-L312)）；搜索框改为边输入边过滤（`sendsSearchStringImmediately` + target/action，[MainWindowController.swift:173-186](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/MainWindowController.swift#L173-L186)） | 复核结论：之前观察到的"输入即跳到另一行"是自动化点击落到了列表上、触发 NSTableView 首字母定位（type-select），不是过滤逻辑；保留本次按 id 重选的防御，避免列表重载后选中丢失 |
| 旧进程退出回调可能误删刚建立的新连接（重连竞态） | `handleProcessExit` 先比对 `current.process === process`，过期回调只记日志；重新连接时清掉旧的"主动断开"标记（[ConnectionManager.swift:372-381](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/ConnectionManager.swift#L372-L381)、[L185-L187](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/ConnectionManager.swift#L185-L187)） | 代码路径复核；断开→立即重连反复操作，日志无「忽略过期进程退出回调」以外的异常，状态栏/断开按钮正确 |
| 失败原因诊断用严格 UTF-8 读日志，坏字节会让提示退化成"没有产生日志" | 改用 `Logger.lossyText`（[ConnectionManager.swift:427-434](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/ConnectionManager.swift#L427-L434)） | `--selftest` 新增用例：含坏字节的 `ERRCONNECT_CONNECT_FAILED` 日志仍解析出「网络连接失败」✓ |
| 配置文件缺 `servers` 字段时整份解析失败 | `AppConfig` 增加容错 `init(from:)`（[Models.swift:127-150](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/Models.swift#L127-L150)） | `--selftest` 新增用例：`{"lastSelectedId":null}` 可解析为空列表 ✓ |

自检从 9 项扩到 **12 项**，`--selftest` 全 PASS、退出码 0。

### 18. 第十六轮优化（2026-12-28 22:22 构建，MD5 `ccb6ce0482370ab521da4ff5f9c31fc5`）

| 问题/优化 | 实现 | 证据 |
|---|---|---|
| 掉线后日志查看器显示 0 字符，正好在最需要看日志时失效 | `readFreeRDPLog(serverId:)` 在当前无活跃连接时回退读 `freerdp_<serverId>.log`（[ConnectionManager.swift:502-520](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/ConnectionManager.swift#L502-L520)）；空状态文案改为「这台服务器还没有连接日志」 | 修复前：连上后 `kill -9`，⌘L→连接日志显示 `0 字符 · 该服务器当前没有活跃连接`（磁盘上日志 28 行/4040 字节）；修复后同样操作显示 **4040 字符** ✓ |
| 旧连接的尺寸采样定时器可能残留（旧进程未退干净时重连） | 建立新连接前先 `activeConnections[serverId]?.sampler?.invalidate()`（[ConnectionManager.swift:185-189](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/ConnectionManager.swift#L185-L189)） | 代码路径复核；连续断开/重连无异常，窗口尺寸记忆仍正常 |
| 导入「替换」不清理重复 id，出现两行相同且编辑不生效 | 新增 `ConfigStore.deduplicated`，导入时去重并校验 `lastSelectedId`（[ConfigStore.swift:169-188](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/ConfigStore.swift#L169-L188)） | `--selftest` 新增「重复 id 去重」PASS ✓ |
| 每次加载配置都写 INFO，日志噪音大 | 改为 `debug` 级别（[ConfigStore.swift:68](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/ConfigStore.swift#L68)） | 连接/选中等操作不再产生「加载配置成功」INFO 行 ✓ |
| 勾了「自动适配屏幕」时宽/高仍可编辑，容易误解 | 勾选时禁用两个输入框，取消勾选恢复（[ServerFormController.swift:66-78](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/ServerFormController.swift#L66-L78)） | 打开「编辑服务器」：`1920`/`1080` 两个输入框 `enabled=false` ✓ |
| 删除无调用死代码 | 移除 `ConfigStore.mutate`、`Logger.readAll`、`Logger.clear` | 全项目 grep 无调用；编译通过、自检 12 项 PASS ✓ |
| 配置误覆盖后无法挽回 | 每次写盘前把上一份复制为 `servers.json.bak`（0600）（[ConfigStore.swift:81-111](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/ConfigStore.swift#L81-L111)） | `ls -l ~/.config/ubuntu-rdp/` 出现 `servers.json.bak`（`-rw-------`），可解析出 2 台服务器 ✓ |
| 连接失败弹窗还得回主窗口找日志 | 弹窗增加「查看日志」按钮，直接打开该服务器的连接日志（[MainWindowController.swift:437-467](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/MainWindowController.swift#L437-L467)、[L637-649](file:///Users/mtx/Documents/Ubuntu-RDP/Sources/MainWindowController.swift#L637-L649)） | 快速连接 `10.0.0.1` 失败 → 弹窗按钮为 `重试 / 查看日志 / 好`；点「查看日志」后切到连接日志显示 **3671 字符**（该次失败会话的日志）✓ |

## 七、已知限制（避免误判为失败）
| 现象 | 说明 |
|---|---|
| 收不到系统通知 | 需在 系统设置 → 通知 里允许 Ubuntu RDP；未授权时只有状态栏文字，不算功能失败但需记录 |
| H.264 档问题 | 依赖服务端 VAAPI；出错先查服务端 `journalctl -u gnome-remote-desktop` |
| 驱动器映射、多显示器 | 服务端 gnome-remote-desktop 50.2 不支持，不在本次范围 |
| 快速连接不保存时列表看不到 | 属预期，只建立会话 |
| 连接失败要等约 15 秒 | FreeRDP 默认连接超时，不是卡死 |

## 八、结果汇总模板

| 编号 | 结果 | 证据路径 | 备注 |
|---|---|---|---|
| B1-1 |  |  |  |
| B1-2 |  |  |  |
| B1-3 |  |  |  |
| B1-4 |  |  |  |
| B1-5 |  |  |  |
| B2-1 |  |  |  |
| B2-2 |  |  |  |
| B2-3 |  |  |  |
| B2-4 |  |  |  |
| B2-5 |  |  |  |
| B2-6 |  |  |  |
| B3-1 |  |  |  |
| B3-2 |  |  |  |
| B3-3 |  |  |  |
| R-1 |  |  |  |
| R-2 |  |  |  |
| R-3 |  |  |  |
