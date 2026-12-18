# PersonalDataWipe

> Windows 个人数据清理工具 —— 换电脑 / 退租 / 二手出售前，批量清理本机个人痕迹与凭证。

一个 PowerShell 单文件脚本，内置 21 个清理模块，按"从简单到困难"的顺序统一执行，覆盖系统缓存、浏览器数据、通讯软件、密码管理器、版本控制凭证、开发工具 token、微软账户、DPAPI 主密钥、WSL 发行版等常见个人数据载体。所有操作均有实时进度与完整日志，并内置**测试模式**供先扫描后删除。

- **作者**: Lendo527
- **版本**: v2.0.0
- **发布日期**: 2026-12-18
- **适用系统**: Windows 10 / Windows 11
- **PowerShell**: 5.1+（Windows 内置，无需额外运行时）

---

## 目录

- [安全声明（务必先读）](#安全声明务必先读)
- [默认作用域与危险开关](#默认作用域与危险开关)
- [参数说明](#参数说明)
- [21 个清理模块](#21-个清理模块)
- [使用方法](#使用方法)
- [测试模式](#测试模式)
- [可选：空闲空间擦除与卷影副本](#可选空闲空间擦除与卷影副本)
- [日志位置](#日志位置)
- [退出码](#退出码)
- [注意事项与风险提示](#注意事项与风险提示)
- [从 1.x / 6.0 升级到 2.0.0](#从-1x--60-升级到-200)
- [测试与 CI](#测试与-ci)
- [常见问题](#常见问题)
- [技术实现](#技术实现)
- [许可证](#许可证)

---

## 安全声明（务必先读）

**本工具执行的是「逻辑删除」，不是防取证级擦除。**

它使用 `Remove-Item`、注册表删除、应用级登出/重置来移除数据位置与凭证。被删除的内容仍然可能通过以下途径恢复：

| 途径 | 说明 |
|---|---|
| SSD（TRIM / 磨损均衡） | 无法保证物理块被覆写，删除后的数据可能残留 |
| 云同步 | 浏览器同步、OneDrive、网盘、密码管理器云端可能仍保留副本 |
| 卷影副本 / 系统还原点 | 快照中可能保存删除前的完整文件（可用 `-IncludeVss` 处理） |
| 备份 / 文件历史 | 本工具不触及任何备份介质 |
| 事件日志清除 | 清除动作本身会写入 1102 / 104 事件，无法做到"无痕" |

DPAPI 主密钥销毁可以让**本机残留的旧凭据文件**无法再解密，但这只覆盖 DPAPI 这一条路径，不等于"磁盘上的文件不可恢复"。

如果你的目标是"设备彻底不可恢复地清除"，正确做法是**重置此电脑 / 重装系统 / 全盘加密后销毁密钥**，而不是依赖本工具。

---

## 默认作用域与危险开关

v2.0.0 起，默认作用域被收紧为**当前用户**，其余范围必须显式开启：

| 范围 | 默认 | 开启方式 | 涉及位置 |
|---|---|---|---|
| 当前用户 profile | ✅ 处理 | — | `%USERPROFILE%`、`%APPDATA%`、`%LOCALAPPDATA%`、`%TEMP%` |
| 当前用户注册表 | ✅ 处理 | — | `HKCU:\...`、当前用户 SID 的 `HKEY_USERS\...` |
| 当前用户 Appx | ✅ 处理 | — | `Get-AppxPackage`（当前用户） |
| 其他用户数据 | ❌ 跳过 | `-AllUsers` | `HKEY_USERS\S-1-5-21-*` 其他 SID、`HKU\.DEFAULT`、所有用户的回收站目录 |
| 非系统盘 | ❌ 跳过 | `-IncludeOtherDrives` | 如 `D:\Steam`、其他盘 `$Recycle.Bin` |
| 可移动盘 | ❌ 跳过 | `-IncludeRemovable` | U 盘 / 移动硬盘的 `$Recycle.Bin` |
| 机器级目录 | ❌ 跳过 | `-SystemWide` | `%ProgramData%\...`、`Program Files\OpenVPN\config` |
| 空闲空间擦除 | ❌ 关闭 | `-SecureErase` | `cipher /w`（best-effort） |
| 删除卷影副本 | ❌ 关闭 | `-IncludeVss` | `vssadmin delete shadows`（需二次确认） |

> 被跳过的目标会以 `[SCOPE]` 前缀记录在日志里，而不是静默消失。

---

## 参数说明

```powershell
.\PersonalDataWipe.ps1 [-AllUsers] [-IncludeOtherDrives] [-IncludeRemovable]
                       [-SystemWide] [-SecureErase] [-IncludeVss]
                       [-NonInteractive] [-Yes] [-TestMode] [-LogPath <path>]
```

| 参数 | 作用 |
|---|---|
| `-AllUsers` | 处理其他用户的数据（其他 HKU SID、`HKU\.DEFAULT`、所有用户的回收站目录） |
| `-IncludeOtherDrives` | 允许处理非系统盘上的目标 |
| `-IncludeRemovable` | 允许处理可移动盘的回收站 |
| `-SystemWide` | 允许处理 `%ProgramData%` / `Program Files` 等机器级目录 |
| `-SecureErase` | 清理后对已启用磁盘执行 `cipher /w` 空闲空间擦除 |
| `-IncludeVss` | 删除卷影副本；执行前需输入 `DELETE-VSS` 二次确认；测试模式跳过 |
| `-NonInteractive` | 不进行任何交互（不 `Read-Host`、不 `pause`）；必须同时指定 `-Yes` |
| `-Yes` | 跳过开始前的 Y/N 确认 |
| `-TestMode` | 强制测试模式（等价于 `WIPE_TEST_MODE=1`） |
| `-LogPath` | 自定义日志路径；默认写入当前用户桌面 |

无参数运行时，行为与旧版本一致（清理全部 21 个模块），但作用域仅限当前用户。

---

## 21 个清理模块

模块按执行顺序排列（从简单到困难）。"覆盖内容"按**实际实现**描述，粒度以代码为准。

| # | 模块 ID | 模块名称 | 实际覆盖内容 |
|---|---------|---------|-------------|
| 1 | M01 | 临时文件与缓存 | `%TEMP%` 与 `INetCache` 下的子项、`thumbcache_*.db`、`iconcache_*.db`、`IconCache.db` |
| 2 | M02 | 回收站清空 | 当前用户回收站项 + 系统盘 `$Recycle.Bin\<当前用户SID>`（其他盘/可移动盘需开关） |
| 3 | M03 | 系统使用痕迹 | `Recent`（含 Jumplist 子目录）、`INetCache`、`History`、剪贴板历史与内容、Office File MRU、AutoComplete |
| 4 | M04 | 命令行历史与 PROFILE | PSReadLine 历史文件、`RunMRU`、Windows Terminal `LocalState`、Snip & Sketch、PowerShell/Python PROFILE |
| 5 | M05 | 下载工具配置 | IDM、迅雷、qBittorrent、uTorrent/BitTorrent 配置 |
| 6 | M06 | 截图与搜索工具历史 | Snipaste、ShareX、Everything、Listary |
| 7 | M07 | 浏览器数据（含密码） | Edge / Chrome / Brave / Vivaldi 的整个 `User Data`、Firefox `Profiles` 与 `profiles.ini`、Opera Stable、Edge 注册表 Profiles |
| 8 | M08 | 通讯软件 | QQ、微信、企业微信、Telegram、Discord、Slack、钉钉、飞书 |
| 9 | M09 | 邮件客户端 | **Outlook**（OST/缓存目录）、Thunderbird、Foxmail、网易邮箱大师 |
| 10 | M10 | 网盘客户端 | 百度网盘、坚果云、Dropbox、阿里云盘（OneDrive 由 M20.1 处理） |
| 11 | M11 | 远程会议与录屏 | Zoom、Teams（旧版缓存与新版 MSTeams 包缓存）、腾讯会议、WebEx、OBS |
| 12 | M12 | 笔记与知识库 | Obsidian、Notion、Evernote/印象笔记、为知笔记 |
| 13 | M13 | 密码管理器 | Sticky Password、1Password（含 UWP 包目录）、Bitwarden、KeePass/KeePassXC **配置目录**、LastPass |
| 14 | M14 | 数据库工具 | Navicat、DBeaver、SSMS、MySQL Workbench、Redis/Mongo 工具 |
| 15 | M15 | 远程连接 | 清空 `~/.ssh` **目录下全部内容**、PuTTY、WinSCP、MobaXterm、RDP、TeamViewer、AnyDesk、向日葵、ToDesk、RustDesk、FileZilla |
| 16 | M16 | 游戏与创意软件 | Unity、Steam（`config`、`loginusers.vdf`、`ssfn*`）、Epic、Battle.net/EA/Ubisoft/Riot/GOG、Adobe、Figma、Minecraft |
| 17 | M17 | 网络隧道工具 | OpenVPN、WireGuard、Clash 系、V2Ray/Nekoray、Nord/Express/Atlas、Tailscale、ZeroTier、sing-box |
| 18 | M18 | 版本控制凭证 | Git（`.git-credentials`、`.gitconfig`、凭证管理器注册表/目录）、SVN auth、Mercurial |
| 19 | M19 | 开发工具 token | VSCode/Cursor、JetBrains、Visual Studio、云 CLI（AWS/Azure/GCP/K8s）、包管理器（npm/pip/NuGet）、编辑器配置、容器/VM、Android、Maven、Cargo、Helm、Terraform、Vagrant、Conda/Jupyter、Go、Postman/Insomnia、Hugging Face/OpenAI |
| 20 | M20 | 微软账户 + 凭据管理器 + DPAPI + 系统日志 | OneDrive、Office（含 `Licensing`，会丢失激活）、AAD Broker、**当前用户** Appx 重置、WAM 账户注册表、凭据管理器、PasswordVault、**当前用户 SID** 的 DPAPI 主密钥、Windows Hello、NGC、事件日志 |
| 21 | M21 | WSL 发行版内个人数据 | 从注册表枚举发行版，删除 `~/.ssh`、`~/.aws`、`~/.git-credentials`、`~/.bash_history` 等 15 项目标，并清理 git 全局凭证配置 |

---

## 使用方法

### 1. 下载脚本

```powershell
git clone https://github.com/Lendo527/PersonalDataWipe.git
cd PersonalDataWipe
```

或直接下载 [`PersonalDataWipe.ps1`](./PersonalDataWipe.ps1) 单文件。

### 2. 设置 PowerShell 执行策略（首次运行必读）

PowerShell 默认执行策略为 `Restricted`，会阻止本地未签名脚本运行。以管理员身份打开 PowerShell，执行一次：

```powershell
Set-ExecutionPolicy -Scope CurrentUser -ExecutionPolicy RemoteSigned
Unblock-File .\PersonalDataWipe.ps1
```

- `RemoteSigned` = 本地脚本可直接运行，从网络下载的脚本仍需数字签名
- `Unblock-File` 解除"来自互联网"标记（MOTW）
- 如果公司组策略覆盖了用户设置，只能临时绕过：`powershell -ExecutionPolicy Bypass -File .\PersonalDataWipe.ps1`

> 本脚本未购买代码签名证书。对一个以管理员身份删除数据的脚本，请自行审阅源码后再运行。

### 3. 以管理员身份运行 PowerShell

> 实际清理模式必须管理员权限，否则脚本以退出码 4 结束。

- 右键开始菜单 → "Windows PowerShell (管理员)" 或 "终端 (管理员)"
- `cd` 到脚本所在目录

### 4. （强烈推荐）先用测试模式扫描

```powershell
$env:WIPE_TEST_MODE = '1'
.\PersonalDataWipe.ps1
```

或：

```powershell
.\PersonalDataWipe.ps1 -TestMode
```

测试模式**不删除、不修改、不终止进程**，只输出计划。

### 5. 执行真实清理

```powershell
.\PersonalDataWipe.ps1
```

输入 `Y` 确认后开始执行。如需扩大作用域：

```powershell
.\PersonalDataWipe.ps1 -SystemWide -IncludeOtherDrives
```

### 6. 执行完毕

- 查看桌面日志 `PersonalDataWipe_<时间戳>.log`（含完整路径清单，核查后请删除）
- 建议重启电脑后再次以测试模式跑一遍确认

---

## 测试模式

测试模式支持两种启用方式：

```powershell
$env:WIPE_TEST_MODE = '1'      # 环境变量
.\PersonalDataWipe.ps1 -TestMode   # 命令行开关
```

`WIPE_TEST_MODE` 的取值解析是 **fail-safe** 的：

- 接受 `1` / `true` / `yes` / `on`（大小写与首尾空格不敏感）
- 空值 → 未开启（无警告）
- 其他取值（`0`、`false`、`off`、`2`、`maybe` 等）→ **按未开启处理，并打印明确警告**，不会静默进入真实删除

测试模式下的保证：

| 类别 | 行为 |
|---|---|
| 文件删除 | 只输出 `[TEST][FOUND] 路径`，不删除 |
| 注册表 | 只输出 `[TEST][REGFOUND]`，不写入 |
| 服务 | 不 `Stop-Service` / `Start-Service` |
| Appx | 不 `Remove-AppxPackage` / `Add-AppxPackage` |
| 进程 | 不 `Stop-Process`，不调用 `CloseMainWindow()` |
| cmdkey / wsl / git config / wevtutil | 只输出计划，不执行（不启动 WSL 发行版） |
| 剪贴板 | 不清空 |
| 统计 | 计入"计划删除"，不计入"已删除" |

测试模式的目标枚举与真实运行一致：HKU 只读枚举照常执行，管理员专属目标会标记为 `[TEST][NEEDS-ADMIN]`，而不是从清单里消失。

示例输出：

```
[#0001] [TEST][FOUND] C:\Users\xxx\AppData\Local\Temp\pub
[#0002] [TEST][REGFOUND] HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\RunMRU
[#0003] [TEST][LINK] C:\Users\xxx\Dropbox（junction/符号链接，仅删链接本身）
[#0004] [SCOPE] 机器级目录（需 -SystemWide）: C:\ProgramData\Thunder Network
```

---

## 可选：空闲空间擦除与卷影副本

### `-SecureErase`（默认关闭）

调用 Windows 内置 `cipher /w:<盘符>` 擦除磁盘**空闲空间**。

- 只影响空闲空间，不针对具体文件
- 是 **best-effort**：SSD 因 TRIM / 磨损均衡**不能保证**被删除的数据不可恢复
- 耗时可能很长（与磁盘容量、可用空间有关）
- 测试模式下只打印计划

### `-IncludeVss`（默认关闭）

调用 `vssadmin delete shadows /for=<盘符> /all /quiet` 删除卷影副本（系统还原点、文件历史快照）。

- 执行前需要输入 `DELETE-VSS` 二次确认
- 测试模式下跳过
- `-NonInteractive` 下会直接跳过（无法二次确认）
- 需要管理员权限

---

## 日志位置

默认在当前用户桌面生成时间戳日志：

```
C:\Users\<你的用户名>\Desktop\PersonalDataWipe_<yyyyMMdd_HHmmss>.log
```

- 可用 `-LogPath` 自定义
- 日志通过 `Start-Transcript` 写入，包含每一次删除/跳过/失败/拒绝记录
- **日志本身含完整个人数据路径清单**：核查后请自行删除，不要随意外发
- 即使 Ctrl+C 中断，也会尽力关闭日志（不保证在所有宿主下成功）

---

## 退出码

| 退出码 | 含义 |
|---|---|
| 0 | 全部成功（或测试模式扫描完成） |
| 2 | 存在失败项（见日志错误表） |
| 3 | 用户取消，或 `-NonInteractive` 未配合 `-Yes` |
| 4 | 前置检查失败（未提权、参数冲突等） |

---

## 注意事项与风险提示

### 不可逆操作

- **M20 会销毁当前用户的 DPAPI 主密钥**：本机残留的旧凭据文件将无法再解密，不可逆
- 浏览器密码 / Cookie / 登录态删除后无法恢复（除非有云同步备份）
- 微软账户会从本机注销，需要重新登录
- M20.2 会删除 Office `Licensing` 目录，**会丢失 Office 激活**，重启后需重新激活
- M20.8 会清理事件日志，清除动作本身会留下 1102 / 104 事件

### 只删数据，不动程序

脚本不卸载软件、不删除游戏库、不修改系统文件。删除的是"用户数据目录 + 特定注册表键"。

### 建议备份

- 浏览器书签（未开启云同步时）
- KeePass / 1Password 等本地保险库文件（`.kdbx`、`.opvault`）
- 未推送的 Git commit、WSL 内未推送的代码
- 微信 / QQ 本地聊天记录（未开启同步时）
- Office / Adobe 等需要重新激活的信息

### 不要在生产环境随意跑

- 不要在共享主机 / 公司办公电脑上跑（除非是 IT 流程的正式退役步骤）
- 不要在多账户共用机器上直接使用 `-AllUsers`
- 建议在"个人电脑换机 / 二手出售"场景使用

### 已知限制

- 长路径（>260 字符）在未启用 `LongPathsEnabled` 的系统上可能删除失败，会记为 `[FAIL]`
- PowerShell 7 下 WinRT `PasswordVault` 不可用，脚本会打印警告并跳过（其余功能正常）
- `cmdkey /list` 与 `wevtutil el` 的输出解析依赖系统语言；解析不到时会告警而不是静默成功
- 目录 junction / 符号链接只删除链接本身，不会递归到链接目标（目标数据会保留）

---

## 从 1.x / 6.0 升级到 2.0.0

**这是一次破坏性（行为变更）升级，请先读完本节：**

1. **默认作用域变小**：旧版本会清理所有 HKU SID、所有磁盘（含 U 盘）的回收站、`%ProgramData%` 机器级目录。2.0.0 默认只处理当前用户。如需旧行为，显式加：
   ```powershell
   .\PersonalDataWipe.ps1 -AllUsers -IncludeOtherDrives -IncludeRemovable -SystemWide
   ```
2. **测试模式更严格**：旧版测试模式仍会强杀进程、关闭 Office 文档；2.0.0 测试模式零副作用。
3. **`WIPE_TEST_MODE` 取值变化**：只有 `1/true/yes/on` 会开启测试模式；其他非空值会**警告并按真实清理流程运行**。如果之前用的是 `'True'` 这类写法，现在同样有效；如果是 `'yes '` 也能识别；但 `'2'` 之类不再被当作"开启"。
4. **退出码变化**：旧版取消返回 0，现在返回 3；有失败项返回 2。批处理 / 计划任务请按新契约调整。
5. **Appx 不再使用 `-AllUsers`**：即使指定 `-AllUsers`，Appx 重置也只处理当前用户并打印阻止说明（避免其他账户永久丢包）。
6. **新增 `-NonInteractive`**：无 TTY 环境请使用 `-NonInteractive -Yes`，否则 `Read-Host` 会阻塞。

---

## 测试与 CI

仓库包含 Pester 5 测试（`tests/`），只做 **dot-source + 纯函数 + mock** 验证，**不会执行任何真实删除**：

- 测试模式解析（含 fail-safe 取值表）
- 路径边界（`.`、相对路径、盘符根、系统目录、通配符、上跳、junction）
- 默认作用域与 `-AllUsers` / `-SystemWide` / `-IncludeOtherDrives` 开关
- 进程终止跳过（测试模式 / 未开启进程终止）
- 退出码与统计口径（Planned / Deleted / Failed / Skipped）
- Appx 多用户边界（禁止 `Remove-AppxPackage -AllUsers`）
- 入口守卫与模块注册一致性
- 静态红线（`Remove-Item` / `Stop-Process` 只出现在辅助函数内、无网络调用）
- 版本号一致性（脚本 / VERSION / README）

本地运行（Windows PowerShell 5.1 或 PowerShell 7）：

```powershell
Install-Module Pester -MinimumVersion 5.5.0 -Force -Scope CurrentUser
Import-Module Pester
Invoke-Pester ./tests
```

CI：`.github/workflows/ci.yml` 在 `windows-latest` 上做 PowerShell 语法解析 + 运行 Pester。

---

## 常见问题

### Q: 运行时提示"无法加载脚本"或"没有数字签名"？

A: 见"使用方法 → 步骤 2"：`Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` + `Unblock-File`。

### Q: 跑完之后某些软件还在自动登录？

A: 部分软件把 token 写入服务或机器级位置。本工具默认只清当前用户数据；确认需要时再加 `-SystemWide`。建议执行后重启再验证。

### Q: 某些文件显示 `[FAIL]` 删除失败？

A: 通常是文件被占用或长路径限制。脚本会对每个目标重试 3 次。建议关闭程序后重跑；仍失败请查看日志中的具体路径。

### Q: 为什么某些目录显示 `[SCOPE]` 被跳过？

A: 说明该目标超出默认作用域（其他用户 / 其他磁盘 / 机器级目录）。按提示加对应开关即可。

### Q: 可以选择只跑某些模块吗？

A: 当前版本仍是统一执行 21 个模块。可按需先用测试模式核对目标范围，再执行真实清理。

### Q: 会不会删除系统文件导致 Windows 崩溃？

A: 所有删除入口都会做路径边界断言：拒绝相对路径、通配符、盘符根、`..` 上跳、`C:\Windows` 及系统目录；展开后必须落在允许的作用域根内。`$Recycle.Bin` 清理只针对当前用户 SID 目录。

### Q: WSL 里的数据怎么处理？

A: M21 优先从注册表枚举发行版（不启动 WSL），再在真实清理时用 `bash` 删除 15 个常见 dotfile/目录，并做删除后校验。测试模式**不会启动发行版**。

### Q: 删除后还能恢复吗？

A: 可能可以。本工具是逻辑删除，详见[安全声明](#安全声明务必先读)。需要更强的不可恢复性请考虑 `-SecureErase`、`-IncludeVss`，或直接重装系统。

---

## 技术实现

### 文件编码

脚本使用 **UTF-8 with BOM** 保存，确保中文注释在所有 PowerShell 版本下正确显示。

### 入口结构

- 顶层 `param()` 声明全部参数
- 全部可执行业务位于 `Start-PersonalDataWipe`
- 文件末尾 `if ($MyInvocation.InvocationName -ne '.') { exit (Start-PersonalDataWipe @PSBoundParameters) }`
- dot-source（`. .\PersonalDataWipe.ps1`）只定义函数，不校验管理员、不读输入、不删除

### 安全辅助函数

| 函数 | 职责 |
|---|---|
| `Resolve-WipeTestMode` | 测试模式取值解析（fail-safe） |
| `Get-NormalizedTargetPath` | 路径规范化（拒绝相对路径 / 通配符 / 上跳） |
| `Test-TargetPathAllowed` | 路径边界断言（白名单根 + 系统目录拒绝） |
| `Test-RegistryPathAllowed` | 注册表作用域断言（默认 HKCU） |
| `Remove-PathSafe` | 断言 + junction 防护 + 3 次重试删除 |
| `Remove-RegistryKey` | 注册表键删除（`-LiteralPath` 语义） |
| `Remove-PathWildcard` | 通配符删除（父目录先过断言） |
| `Stop-ProcessAndWait` | 进程终止并等待（测试模式 / 安全开关保护） |
| `Invoke-NativeCommand` | 原生命令包装，复位并校验退出码 |

---

## 许可证

本项目采用 [MIT License](./LICENSE)。

你可以自由使用、修改、分发本脚本，但作者不对使用后果承担任何责任。**请务必先在测试模式下核对范围，确认无误后再实际执行。**

---

## 更新日志

详见 [VERSION](./VERSION) 文件中的版本历史。

---

## 反馈与贡献

- Issue: [提交问题](https://github.com/Lendo527/PersonalDataWipe/issues)
- PR: 欢迎补充新的清理模块或修复已知问题

如果你发现了某个软件的残留数据没被清理，欢迎在 Issue 中提供软件名称与数据位置。
