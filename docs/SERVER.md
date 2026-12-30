# 服务端环境与已知问题

> 本文记录 Ubuntu RDP 客户端**依赖的服务端事实**，以及一个尚未闭环的服务端问题。
> 所有命令均为只读；涉及 `sudo` / `grdctl --system` / `loginctl terminate` / 重启 gdm 的操作，必须先获得用户授权。
> 最后核实：2026-12-30（`ssh mtx@10.0.10.68` 实测）

## 1. 服务器

| 项 | 值 |
|---|---|
| 系统 | Ubuntu 26.04.1 LTS |
| 主机名 | `mtxlinuxserver` |
| 局域网地址 | `10.0.10.68`（客户端配置里的「Ubuntu 服务器主机（局域网）」） |
| 远程访问 | Tailscale 地址见本地归档文档，不写入版本库 |
| 硬件 | ThinkPad（Intel i915，`eDP-1` connected，通常合盖 / headless 使用） |
| 登录用户 | `mtx` |
| SSH | 已配置免密（`ssh mtx@10.0.10.68` 直接可用） |
| sudo | **没有免密**：`sudo -n true` 返回 `sudo: interactive authentication is required`。需要交互密码，因此远程无法无人值守执行系统改动 |
| 远程桌面 | gnome-remote-desktop `50.2-0ubuntu0.1` |

## 2. RDP 端口与进程架构

理解这一点是排查「连不上 / 连上掉」的前提：

| 端口 | 归属 | 说明 |
|---|---|---|
| `3389` | 系统级 `gnome-remote-desktop.service`（当前 `active`） | 「远程登录」入口。**每次连接都会新建一个 greeter 会话**，用户在 greeter 里认证后被 GDM 交接给用户会话 |
| `3390` | 用户会话内的 Desktop Sharing（当前 `inactive`） | 只在用户已有会话、且该会话的虚拟显示器存在时才能录屏 |
| `13389` | handover 端口（当前监听中） | 系统级 grd 把连接交接给用户会话时使用 |

关键结论（有服务端日志证据）：

- 无座位的 headless 会话，其**虚拟显示器随 RDP 连接创建、随断开销毁**。断开后会话和程序还在，但没有「屏幕」可录。
- 因此直连用户侧 `3390` 只在 `3389` 会话活着、显示器还在时可用；一旦 `3389` 断开，`3390` 会秒断，服务端日志表现为
  `Failed to record monitor: ... Unknown monitor` + `ERRINFO_RPC_INITIATED_DISCONNECT`。
- 「远程登录」按设计**拒绝在已有会话时再建新会话**，只能取消或强行停止（强行停止会杀掉程序）。

## 3. 未闭环问题：重连落在 GDM 登录界面 / 提示「会话已在运行」

**优先级最高**，也是当前唯一影响日常使用的痛点。

### 现象

断开远程后再连，先落在 GDM 登录界面；输密码后可能弹「会话已在运行，远程登录不可用，因为 mtx 已有本地会话在运行」；该框有时看不到，表现为回车后一直卡住。用户必须去服务器本机登录并「强行停止」旧会话才能恢复。

### 已确认的机制

见上一节端口架构。补充两条排查结论：

- 该行为在 2026-12-28 21:10（所有近期客户端优化之前）的日志里就已存在，**不是客户端回退**。
- 服务器当前仍有残留：`gdm-greeter` 会话（如 `c1`）与 headless 用户会话。
  清理需 `loginctl terminate-session <id>` 或重启 gdm，属系统操作。

### 用户约束

**不能关闭「远程登录」**——用户经常远程重启服务器，需要重启后能远程登录回来。因此不能简单地「只留 3390」。

### 候选方案（均需用户授权后才能动服务器）

1. **GDM 自动登录 + 固定用户侧端口 + 常驻显示器**
   - `/etc/gdm3/custom.conf` 开 `AutomaticLoginEnable` / `AutomaticLogin`
   - `grdctl rdp set-port 3390` + 关闭端口协商
   - 保证有常驻显示器（`eDP-1` 可用；合盖时可能需要 HDMI 假负载）
   - 效果：日常连 3390，断开不断会话；重启后自动登录恢复桌面；「远程登录」保留作兜底
2. **换持久会话方案**（xrdp + Xorg dummy，或 TigerVNC）
   - 天生支持「断开保留、重连回原桌面」
   - 代价：要装包、改端口；现有 GNOME 会话里的程序不会迁移

### 当前客户端侧的处理

客户端不猜测场景：会话结束只更新状态栏 + 发通知，**不自动重连**（`FreeRDP` 在「用户关窗」和「服务端断开」时退出码都是 `131`，客户端无法区分）。

## 4. 服务端辅助脚本（未安装）

`tools/server/` 下的脚本用于服务端侧修正中文剪贴板与锁屏自动化，**均未以 sudo 实跑**：

| 文件 | 用途 |
|---|---|
| `winpr-text-unescape.c` | winpr 文本转义修正（与服务器上 `/usr/local/src/winpr-text-unescape.c` 的 MD5 一致） |
| `install.sh` / `uninstall.sh` | 系统级 + 两个用户级 drop-in 的安装/卸载，支持指定登录用户 |
| `lockscreen-unlock.sh` / `lockscreen-unlock-force.sh` / `lockscreen-restore.sh` | 锁屏状态处理 |

`docs/server/HKLM.reg` 为对应的注册表项参考。

## 5. 只读诊断命令

```bash
# 系统与会话
ssh mtx@10.0.10.68 'loginctl list-sessions --no-legend'
ssh mtx@10.0.10.68 'ss -ltnp | grep -E ":(3389|3390|13389)\b"'
ssh mtx@10.0.10.68 'systemctl is-active gnome-remote-desktop; systemctl --user is-active gnome-remote-desktop'

# 连接/交接过程（近 10 分钟）
ssh mtx@10.0.10.68 'journalctl -b --since "-10 min" --no-pager | grep -E "Sending server redirection|RDP server (started|stopped)|session opened for user mtx|ERRINFO|New session"'

# 用户级 grd 日志
ssh mtx@10.0.10.68 'journalctl --user -u gnome-remote-desktop --since "-10 min" --no-pager | tail -30'

# H.264 档画质异常时（依赖服务端 VAAPI）
ssh mtx@10.0.10.68 'journalctl -u gnome-remote-desktop --since "-10 min" --no-pager'
```

判读要点：

- 出现 `Failed to record monitor ... Unknown monitor` → 用户会话没有可用显示器（见第 2 节）
- 出现 `ERRINFO_RPC_INITIATED_DISCONNECT` → 服务端主动断开
- 只有 greeter 会话、没有 `mtx` 用户会话 → 认证已完成但会话未建起来

## 6. 待办（需用户确认后执行）

- [ ] 清理残留 `gdm-greeter` / headless 会话（`loginctl terminate-session`）
- [ ] 确认 `servers.json` 中是否有测试期留下的 `mtxlinuxserver:3390` 条目需要清理
- [ ] 与用户确认第 3 节走哪个方案，再动服务端配置
- [ ] `tools/server` 脚本以 sudo 安装
