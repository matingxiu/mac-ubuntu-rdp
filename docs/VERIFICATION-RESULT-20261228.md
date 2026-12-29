# Ubuntu RDP 客户端验证结果（2026-12-28）

> 验证手册：`/Users/mtx/Documents/Ubuntu-RDP/docs/VERIFICATION.md`
> 适用构建：`/Applications/Ubuntu RDP.app`（bundle id `com.mtx.ubuntu-rdp`，版本 1.0.2，2026-12-28 构建）
> 执行时间：2026-12-28 00:17–00:27 CST
> 执行方式：Muse 操作 Mac GUI + 只读核查日志/配置文件。Mac 无终端执行能力，文档中的 `pgrep` / `kill` / `dd` / `security` / `defaults` 命令未由执行者直接运行，相关用例按 BLOCKED 或替代证据处理，不假装通过。
> 配置备份：`~/.config/ubuntu-rdp/servers.json.bak-20261228-0017-verification`

## 结论汇总

| 编号 | 结果 | 证据路径 | 备注 |
|---|---|---|---|
| B1-1 | PASS | app.log 00:22:02–00:24:21；界面观察 | 关主窗口后 App 未退出，连接状态保持，重新打开主窗口恢复 |
| B1-2 | BLOCKED | servers.json 未新增；两次保存后 App 退出 | 添加 `FAIL-TEST` 保存时 App 两次退出，未能进入连接失败弹窗验证；见下文缺陷记录 |
| B1-3 | BLOCKED | app.log 历史记录仅作参考 | 需 `kill -9` 模拟异常，执行者无终端能力，未在本轮实测；不以历史日志冒充本轮通过 |
| B1-4 | BLOCKED | — | 需 `kill -STOP`，执行者无终端能力，未实测 |
| B1-5 | BLOCKED | app.log 229,791 字节，无 app.log.1 | 需 `dd` 灌日志至 >2MB，未执行；当前日志未达轮转阈值 |
| B2-1 | PASS | 界面观察；app.log 00:22:06 连接就绪 | 连接后主窗口自动收起；主动断开后主窗口恢复，状态栏「共 2 个服务器」 |
| B2-2 | PASS | 日志窗口观察 | ⌘L 打开日志窗口，应用/连接日志可切换，刷新时间戳 00:23:05 → 00:23:09，4012 字符 |
| B2-3 | PASS | `/tmp/verification/B2-3/diag.zip` | zip 含 app.log、system.txt、servers.sanitized.json、4 份 freerdp 日志；password 均为空串 |
| B2-4 | BLOCKED | — | 快速连接需手动输入正确密码，执行者不能代填密码字段，未实测 |
| B2-5 | BLOCKED | — | 本轮未执行排序拖动与重启保持验证，避免在 App 保存异常未明时继续改配置 |
| B2-6 | BLOCKED | plist `remoteWindowSize.FEF4E98A-… = 864x545` | 已有尺寸记忆值，但未完成改尺寸→重连对比，不判 PASS |
| B3-1 | PASS（部分） | servers.json；diag.zip；app.log 连接成功 | 配置 password 全为空串，连接自动带入成功，诊断包导出不含密码；钥匙串明文未读取，未验证删除即清 |
| B3-2 | BLOCKED | runner 脚本无 audio 参数 | 声音开启状态下 runner 未见 audio 参数；未做开/关听感对比，不判 PASS/FAIL，需复核 |
| B3-3 | BLOCKED | runner 脚本 `-gfx` | 当前为清晰（位图）档，未切 H.264 重连验证 |
| R-1 | BLOCKED | runner 脚本 `+clipboard` | 远程窗口不在可控窗口列表，未做中文剪贴板双向实测 |
| R-2 | PASS | app.log 00:22:02–00:24:21；freerdp 日志 | 基本连接/断开正常，连接日志生成且不含密码明文 |

统计：PASS 5 项（B1-1、B2-1、B2-2、B2-3、R-2），部分 PASS 1 项（B3-1），BLOCKED 10 项，FAIL 0 项。另发现 1 个需优先排查的问题：添加服务器保存时 App 退出（见下）。

## 基线

- 服务器 2 台：Ubuntu 服务器主机（局域网）`10.0.10.68:3389`、Ubuntu 服务器主机（外网）`mtxlinuxserver:3389`，用户 `mtx`，配置中 `password` 均为空串。
- `~/Library/Logs/ubuntu-rdp/app.log` 验证前 228,500 字节，无 `app.log.1`。
- 系统通知授权记录为 `false`（app.log 00:18:28），与文档已知限制一致：未授权时只有状态栏文字，通知类预期不能判通过。

## 详细证据

### 连接与断开（B2-1 / R-2 / B1-1）

- 00:22:02 开始连接局域网服务器，FreeRDP PID=8415；00:22:06「已激活 FreeRDP 窗口（连接就绪）」。连接后主窗口从窗口列表消失，符合自动收起。
- 重新打开主窗口后状态为「已启动连接：Ubuntu 服务器主机（局域网）」，按钮为「断开」。
- ⌘W 关主窗口后 App 进程未退出（PID 不变），再次打开主窗口恢复且连接状态保持，符合 B1-1。
- 00:24:21 请求断开，FreeRDP 进程退出，运行 138 秒，日志记录「已主动断开」，其后无自动重连记录。状态栏恢复「共 2 个服务器」。
- 连接日志 `freerdp_FEF4E98A-16A4-4B90-BF2B-D99603471387.log` 共 28 行、4012 字节，含自签名证书警告，无密码明文。runner 脚本注明凭据经环境变量传入、不落盘，脚本中无明文密码。

### 日志查看器与诊断包（B2-2 / B2-3）

- ⌘L 打开「日志」窗口，默认应用日志；切换「连接日志」后显示当前连接日志；点「刷新」后底部时间戳更新。
- 诊断包保存为 `/tmp/verification/B2-3/diag.zip`（19,536 字节），内容：
  - `system.txt`、`app.log`、`servers.sanitized.json`
  - 4 份 `freerdp_*.log`（不超过 5 份）
  - `servers.sanitized.json` 中两处 `"password" : ""`

### 密码与钥匙串（B3-1，部分）

- `servers.json` 两台服务器 `password` 均为空串；本次连接未手动输入密码即成功，说明自动带入路径可用。
- 诊断包导出配置不含密码。
- 未读取钥匙串明文，未验证删除服务器后钥匙串清理，故只判部分 PASS。
- 首次打开 App 时出现钥匙串授权弹窗，需用户亲自输入登录钥匙串密码并选择始终允许，执行者未代填。

## 缺陷 / 异常记录（需优先排查）

### 添加服务器保存时 App 退出（影响 B1-2、B2-5 等配置类用例）

- 现象：两次按 B1-2 添加 `FAIL-TEST`（10.0.10.68:3399，用户 mtx，密码留空，因密码字段不能由执行者代填），点击「保存」后 Ubuntu RDP 退出，系统通知中心窗口被带到前台；重新打开后服务器仍为 2 台，`servers.json` 未新增条目，app.log 无保存相关新记录。
- 影响：B1-2 连接失败弹窗未能在本轮进入验证；配置类用例暂停，避免反复触发退出。
- 待排查方向（未定论）：保存时写钥匙串的授权弹窗处理、空密码保存路径、或保存按钮的无障碍派发异常。建议先手动在 Mac 上添加一台测试服务器并保存，确认是 App 本身问题还是自动化派发问题，再决定是否判 FAIL。
- 历史日志参考（非本轮证据）：app.log 中 2026-12-27 23:53–23:57 有「测试-错误端口 @ 10.0.10.68:3399」的连接失败与自动重连记录，含中文原因「网络连接失败（地址解析失败或端口不可达）」及 2s/5s/10s 共 3 次后停止。这说明该路径此前曾跑通，但不能替代本轮 B1-2/B1-3 实测。

### 远程声音 runner 参数待复核（B3-2）

- 当前服务器远程声音显示「开启」，但 `runner_FEF4E98A-….sh` 中未见 audio 相关参数。未做开/关对比，不判 FAIL，建议开发确认开启时是否应出现音频重定向参数、关闭时是否出现 `/audio-mode:none`。

## 未验证项与下一步建议

1. 先手动复现添加服务器保存退出问题；修好或确认是自动化问题后，再跑 B1-2、B2-4 保存、B2-5 排序。
2. B1-3/B1-4 需要终端配合执行 `kill -9` / `kill -STOP`，或提供可由 GUI 触发的模拟入口。
3. B1-5 需要终端 `dd` 灌日志，或在测试构建提供日志轮转触发方式。
4. B2-6、B3-2、B3-3、R-1 需要能操作远程窗口或用户配合听感/画面确认。
5. 通知类预期需先在系统设置允许 Ubuntu RDP 通知，否则只能验证状态栏文字。

## 配置恢复情况

- 未新增、未删除服务器；服务器顺序、声音、画质保持原样（声音开启、画质清晰位图）。
- `servers.json` 被 App 写回后增加了 `audio_enabled: true`、`quality: "bitmap"` 字段，服务器条目仍为 2 台，password 仍为空串。原配置备份在 `servers.json.bak-20261228-0017-verification`，未自动覆盖恢复，避免覆盖 App 的正常写回；如需恢复原文件，请确认后再执行。
- 诊断包证据保留在 `/tmp/verification/B2-3/diag.zip`。

---

## 第二轮补测（2026-12-28 00:31 构建，Muse + Trae 分工）

> Trae 修复保存崩溃（formModeIdx 脏值）与远程声音 runner 参数后，00:31 构建为待测基线。Muse 负责 GUI 证据，Trae 负责终端命令证据（`/tmp/verification/Trae/`），Muse 逐份读日志核对后判定。

| 编号 | 结果 | 证据 | 备注 |
|---|---|---|---|
| R-3 | PASS | 界面 + servers.json | SMOKE-SAVE 保存不崩溃，编辑 fixed 再保存正常，删除恢复 2 台 |
| B1-2 | PASS | app.log 01:01:56–01:03:05；弹窗 | 中文失败原因正确，自动重连 2s/5s/10s 三次后停止并弹窗 |
| B1-3 | FAIL（文案） | `/tmp/verification/Trae/B1-3.log` | kill -9 后 2 秒自动重连成功，但文案误报「证书校验失败」；通知授权 false |
| B1-4 | FAIL（菜单） | `/tmp/verification/Trae/B1-4.log` | kill -STOP 后 3 秒强制结束通过；主窗口收起时菜单/⌘D 失效 |
| B1-5 | PASS | `/tmp/verification/Trae/B1-5.log` | 3.37MB 轮转到 app.log.1，新日志 231 字节 |
| B2-4 | 部分 | 界面观察 | 快速连接弹窗可打开；真实密码不能代填，未实测连接/保存 |
| B2-5 | 部分 | 界面观察 | 按名称排序与恢复默认通过；拖动/重启保持未测 |
| B3-1 | 部分 | `/tmp/verification/Trae/B3-1.log` | 配置 password 空串、钥匙串条目存在、dummy 探针删除后 44；删除服务器清钥匙串待 Trae dummy 验证 |
| B3-2 | PASS（runner） | runner 脚本 | 关含 `/audio-mode:none`，开含 `/sound`；听感未测，已恢复开 |
| B3-3 | 部分 PASS | runner + freerdp 日志 | H.264 连接就绪，`+gfx /gfx:AVC444`，无 gfx 错误；画面/CPU 未测，已恢复清晰 |

待 Trae 修复 B1-3 文案与 ⌘D/菜单转发后，Muse 回归 B1-3、B1-4 及受影响项。配置已恢复：2 台服务器、原顺序、声音开、画质清晰位图。

### 修复回归（2026-12-28 01:10 构建）

- B3-1 删除清钥匙串 PASS：`/tmp/verification/Trae/B3-1-delete.log`，dummy 服务器保存后磁盘 password 空串、内存读回长度 15，删除前钥匙串退出码 0、删除后 44，恢复后 2 台且真实条目仍在。
- B1-4 回归 PASS：`/tmp/verification/Trae/fix-regression.log`，主窗口自动收起后直接 ⌘D，01:11:11 断开，进程数 0。
- B1-3 回归 PASS：kill -9 后文案为「会话被中断（可能是网络中断或对端主动结束）」，不再误报证书错误，2 秒自动重连成功。
- 仍部分/未测：B2-4 真实密码连接/保存、B2-5 拖动/重启、B2-6 改尺寸对比、B3-2 听感、B3-3 画面/CPU、R-1 剪贴板双向；系统通知授权 false，横幅未验。
