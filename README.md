# PersonalDataWipe

> Windows 个人数据清理工具 —— 换电脑 / 退租 / 二手出售前，批量清理本机个人痕迹与凭证。

一个 PowerShell 单文件脚本，内置 21 个清理模块，按"从简单到困难"的顺序统一执行，覆盖系统缓存、浏览器数据、通讯软件、密码管理器、版本控制凭证、开发工具 token、微软账户、DPAPI 主密钥、WSL 发行版等常见个人数据载体。所有操作均有实时进度与完整日志，并内置**测试模式**供先扫描后删除。

- **作者**: Lendo527
- **版本**: v2.1.1
- **发布日期**: 2026-12-18
- **适用系统**: Windows 10 / Windows 11
- **PowerShell**: Windows PowerShell 5.1 与 PowerShell 7 均受支持（CI 双版本矩阵）

---

## 目录

- [安全声明（务必先读）](#安全声明务必先读)
- [默认作用域与危险开关](#默认作用域与危险开关)
- [参数说明](#参数说明)
- [DryRun 计划模式](#dryrun-计划模式)
- [模块选择与排除](#模块选择与排除)
- [21 个清理模块](#21-个清理模块)
- [使用方法](#使用方法)
- [测试模式](#测试模式)
- [可选：空闲空间擦除与卷影副本](#可选空闲空间擦除与卷影副本)
- [日志位置与脱敏](#日志位置与脱敏)
- [退出码](#退出码)
- [注意事项与风险提示](#注意事项与风险提示)
- [2.1.1 修复摘要](#211-修复摘要)
- [从 1.x / 6.0 / 2.0 升级到 2.1.0](#从-1x--60--20-升级到-210)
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
| 可移动盘 | ❌ 跳过 | `-IncludeRemovable` | U 盘 / 移动硬盘的 `$Recycle.Bin`；`cipher /w` 的可移动盘 |
| 机器级目录 | ❌ 跳过 | `-SystemWide` | `%ProgramData%\...`、`Program Files\OpenVPN\config` |
| 空闲空间擦除 | ❌ 关闭 | `-SecureErase` | `cipher /w`（默认仅系统盘；其他固定盘需 `-IncludeOtherDrives`，可移动盘需 `-IncludeRemovable`） |
| 删除卷影副本 | ❌ 关闭 | `-IncludeVss` | `vssadmin delete shadows`（需二次确认） |

> 被跳过的目标会以 `[SCOPE]` 前缀记录在日志里，而不是静默消失。

### `-AllUsers` 的实际语义（v2.1.0 核对）

- **整个参数没有被禁用**：`-AllUsers` 会开启其他用户 `HKEY_USERS\S-1-5-21-*` 配置单元、`HKU\.DEFAULT` 与所有用户回收站 SID 目录的处理。
- **只有 Appx 的 `-AllUsers` 路径被明确阻止**：`Remove-AppxPackage -AllUsers` 会让其他账户永久丢失包注册，脚本只对当前用户执行 Appx 重置，并在日志中写入“已阻止 Appx 的 -AllUsers 路径”。
- 该参数不会把其他用户的 profile 文件目录加入删除白名单；文件侧仍只处理当前用户 profile。
- 真实执行 `-AllUsers` 仍需通过开始前的 Y/N 确认；非交互场景必须同时提供 `-NonInteractive -Yes`，否则以退出码 4 中止。

---

## 参数说明

```powershell
.\PersonalDataWipe.ps1 [-AllUsers] [-IncludeOtherDrives] [-IncludeRemovable]
                       [-SystemWide] [-SecureErase] [-IncludeVss]
                       [-NonInteractive] [-Yes] [-TestMode]
                       [-DryRun] [-ReportPath <path>]
                       [-Modules <id|name,...>] [-Exclude <id|name,...>]
                       [-NoTranscript] [-LogPath <path>]
```

| 参数 | 作用 |
|---|---|
| `-AllUsers` | 处理其他用户的数据（其他 HKU SID、`HKU\.DEFAULT`、所有用户的回收站目录）；Appx 仍只处理当前用户 |
| `-IncludeOtherDrives` | 允许处理非系统盘上的目标（文件、回收站、`cipher /w` 的固定盘） |
| `-IncludeRemovable` | 允许处理可移动盘的回收站与 `cipher /w` 的可移动盘；**不会**扩大其他固定盘 |
| `-SystemWide` | 允许处理 `%ProgramData%` / `Program Files` 等机器级目录 |
| `-SecureErase` | 清理后对已启用磁盘执行 `cipher /w` 空闲空间擦除（默认仅系统盘） |
| `-IncludeVss` | 删除卷影副本；执行前需输入 `DELETE-VSS` 二次确认；测试模式跳过 |
| `-NonInteractive` | 不进行任何交互（不 `Read-Host`、不 `pause`）；必须同时指定 `-Yes` |
| `-Yes` | 跳过开始前的 Y/N 确认 |
| `-TestMode` | 强制测试模式（等价于 `WIPE_TEST_MODE=1`）；保留 `[TEST]` 输出与 transcript |
| `-DryRun` | 计划模式：零副作用枚举目标，输出模块/目标/动作/状态与汇总；不写 transcript |
| `-ReportPath` | 仅与 `-DryRun` 配合：按扩展名导出 JSON（`.json`）或文本（其他）计划报告 |
| `-Modules` | 只执行指定模块，按 ID 或完整名称匹配，逗号分隔或重复传参 |
| `-Exclude` | 排除指定模块，按 ID 或完整名称匹配；排除优先于选择 |
| `-NoTranscript` | 不启动 `Start-Transcript`，仍写入脱敏结构化 JSON 摘要 |
| `-LogPath` | 自定义日志路径；默认 `%ProgramData%\PersonalDataWipe\Logs`，无权限时回退 |

无参数运行时，行为与 2.0.0 一致（清理全部 21 个模块），但作用域仅限当前用户。

`-DryRun` 与 `-TestMode` 的区别：

| | `-TestMode` | `-DryRun` |
|---|---|---|
| 副作用 | 零副作用 | 零副作用 |
| 控制台输出 | 兼容的 `[TEST][FOUND]` 明细 | 结构化目标清单 + 汇总 |
| transcript | 默认生成（脱敏） | 不生成 |
| 报告 | 无 | 可用 `-ReportPath` 导出 |
| 进程枚举 | 不调用 `Get-Process` | 只读枚举，区分 would-delete / skipped |

两者可以组合；组合时仍以 `-DryRun` 的报告为准，且**不写 transcript**。

---

## DryRun 计划模式

`-DryRun` 在**不产生任何副作用**的前提下枚举当前作用域内计划处理的目标：

- 不删除文件、不写注册表、不停/启服务、不终止进程、不修改 Appx、不启动 WSL 发行版
- 不启动 `Start-Transcript`，不向真实日志目标写入内容
- 输出每个目标的 `模块 / 目标 / 动作 / 状态 / 详情` 与汇总
- 状态固定为四种：`would-delete`、`skipped`、`requires-admin`、`scope-excluded`
- 未提权时，服务/其他用户注册表/事件日志等目标标记为 `requires-admin`，而不是静默消失

```powershell
.\PersonalDataWipe.ps1 -DryRun
.\PersonalDataWipe.ps1 -DryRun -Modules M01,M07 -Exclude M07
.\PersonalDataWipe.ps1 -DryRun -SystemWide -IncludeOtherDrives -ReportPath .\wipe-plan.json
```

控制台输出示意：

```
📋 DryRun 目标清单（共 4 项）
模块  目标                                              动作           状态
----  ------------------------------------------------  -------------  --------------
M01   %USERPROFILE%\AppData\Local\Temp\xxx              DeletePath     would-delete
M07   %USERPROFILE%\AppData\Roaming\Mozilla\Profiles    DeletePath     skipped
M05   C:\ProgramData\Thunder Network                    DeletePath     scope-excluded
M20   Security                                          ClearEventLog  requires-admin

📊 DryRun 汇总：would-delete 1 | skipped 1 | requires-admin 1 | scope-excluded 1
```

报告导出：

- `-ReportPath .\wipe-plan.json` → JSON（含版本、模式、作用域、汇总、模块明细、逐目标清单）
- `-ReportPath .\wipe-plan.txt` → 文本（人读版）
- 报告首尾均含“此文件含个人数据位置，请勿外发”提示
- `-ReportPath` 仅能与 `-DryRun` 一起使用；单独使用会以退出码 4 中止

DryRun 的退出码与真实清理一致：枚举过程无错误为 `0`，出现非法路径/枚举失败为 `2`。

---

## 模块选择与排除

默认执行全部 21 个模块。可以按模块 ID 或完整名称选择/排除：

```powershell
# 只清临时文件、浏览器和开发工具 token
.\PersonalDataWipe.ps1 -Modules M01,M07,M19

# 全量但跳过 WSL 与微软账户终极清理
.\PersonalDataWipe.ps1 -Exclude M20,M21

# 名称匹配（完整名称，大小写不敏感）
.\PersonalDataWipe.ps1 -Modules "临时文件与缓存（Temp/ThumbCache）"

# 先预览选择结果
.\PersonalDataWipe.ps1 -DryRun -Modules M01,M07 -Exclude M07
```

规则：

- ID 大小写不敏感（`m01` 等同 `M01`）
- `-Exclude` 优先于 `-Modules`
- 非法名称会在确认前中止，打印错误与全部可用模块列表，退出码 `4`
- 过滤后没有可执行模块同样退出码 `4`
- 选择的模块**始终按模块表“从简单到困难”的固定顺序执行**，与传参顺序无关（`-Modules M20,M01` 实际执行 `M01 → M20`）
- `-Modules ""`、`-Modules @()`、`-Modules ","` 会直接报错并打印可用列表（退出码 `4`），**不会**静默变成全量清理；包装脚本用变量传参时要特别注意

> 排除模块会造成状态不一致。例如排除 M10（网盘客户端）却执行 M20（DPAPI），网盘保存的加密 token 可能变成无法解密的残留。脚本不会强制阻止，但建议先 `-DryRun` 核对。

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
| 20 | M20 | 微软账户 + 凭据管理器 + DPAPI + 系统日志 | OneDrive、Office（含 `Licensing`，会丢失激活）、AAD Broker、**当前用户** Appx 重置（先存清单再重注册，排除 Edge Stable）、WAM 账户注册表、凭据管理器、PasswordVault、**当前用户 SID** 的 DPAPI 主密钥、Windows Hello、NGC、事件日志 |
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

- 查看日志 `%ProgramData%\PersonalDataWipe\Logs\PersonalDataWipe_<时间戳>.log` 与同名 `.summary.json`（日志已脱敏，核查后请删除）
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
[#0001] [TEST][FOUND] %USERPROFILE%\AppData\Local\Temp\pub
[#0002] [TEST][REGFOUND] HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\RunMRU
[#0003] [TEST][LINK] %USERPROFILE%\Dropbox（junction/符号链接，仅删链接本身）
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
- **盘符作用域**（v2.1.1 修正）：
  - 系统盘（`%SystemDrive%`）始终参与
  - 其他固定盘只有显式 `-IncludeOtherDrives` 才参与
  - 可移动盘只有显式 `-IncludeRemovable` 才参与
  - 单独使用 `-IncludeRemovable` **不会**把本地固定盘一起擦除
- 运行时 banner 与 `[SecureErase]` 段会列出实际参与擦除的盘符

### `-IncludeVss`（默认关闭）

调用 `vssadmin delete shadows /for=<盘符> /all /quiet` 删除卷影副本（系统还原点、文件历史快照）。

- 执行前需要输入 `DELETE-VSS` 二次确认
- 测试模式下跳过
- `-NonInteractive` 下会直接跳过（无法二次确认）
- 需要管理员权限

---

## 日志位置与脱敏

默认日志目录已移出被清理范围：

```
%ProgramData%\PersonalDataWipe\Logs\PersonalDataWipe_<yyyyMMdd_HHmmss>.log
%ProgramData%\PersonalDataWipe\Logs\PersonalDataWipe_<yyyyMMdd_HHmmss>.summary.json
```

回退顺序：

1. `-LogPath <path>` 指定的目录（相对路径会先归一化为绝对路径；目录路径会被拒绝，退出码 `4`）
2. `%ProgramData%\PersonalDataWipe\Logs`
3. `%PUBLIC%\PersonalDataWipe\Logs`（仅当它**不在本次清理范围内**时）
4. `%TEMP%\PersonalDataWipe\Logs`

每个候选目录都会实际写入一次探针文件验证可写性，失败自动回退到下一个。如果日志路径正好位于某个删除目标内，脚本会输出 `[PROTECT]` 并跳过该目标，避免“自己删自己的日志”。

### 脱敏策略

- `Write-Log` 在写屏前统一脱敏，因此 `Start-Transcript` 捕获到的内容也是脱敏后的
- 用户名 → `<USER>`
- 当前用户 SID / 任何 `S-1-5-*` SID → `<SID>`
- 当前用户目录 → `%USERPROFILE%`
- 机器名 → `<HOST>`
- 凭据管理器只记录条目数量，**不记录 Target 值**
- 正常结束后会对 transcript 文件再做一次脱敏，覆盖 `Start-Transcript` 自动写入的头部（用户名/机器名）
- 同时写出 `*.summary.json`：版本、模式、模块级删除/计划/失败/跳过/耗时、错误表；内容同样脱敏

### `-NoTranscript`

```powershell
.\PersonalDataWipe.ps1 -NoTranscript
```

- 不启动 `Start-Transcript`
- 仍写入 `*.summary.json` 结构化摘要
- 适合不愿在磁盘留下完整控制台记录的场景

**边界说明**：`Start-Transcript` 的头部由 PowerShell 宿主直接写入，脚本只能在正常结束后二次脱敏；如果进程被强制结束、断电或宿主未刷新文件，尾部/头部可能保留原始用户名或机器名。任何日志/摘要都仍可能包含目标路径（已替换用户目录与 SID），核查后请自行删除。

---

## 退出码

| 退出码 | 含义 |
|---|---|
| 0 | 全部成功（或测试/DryRun 扫描完成） |
| 2 | 存在失败项（见日志错误表）；也包括主流程未处理的终止异常 |
| 3 | 用户取消、输入非 `Y`，或 stdin EOF / 非交互宿主下无法确认 |
| 4 | 前置检查失败（未提权、参数冲突、`-Modules` 为空、ISE 无参运行等） |

契约保证：脚本不会以 `1`（未处理异常）退出。`Start-PersonalDataWipe` 外层有兜底 `catch`，`Read-Host` 在 EOF 下按取消处理。

### ISE 限制

在 Windows PowerShell ISE 中按 **F5** 或 **F8（运行选中内容）** 时，脚本不会经过 `param()` 绑定，等价于“无参数全量执行”。为避免误触，v2.1.1 起：

- 检测到 ISE 且没有任何显式参数时，直接拒绝执行并退出 `4`
- 需要预览/执行时，请在命令中显式带参数（如 `-DryRun`），或改用控制台 / `powershell -File`

### 非交互调用

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\PersonalDataWipe.ps1 -NonInteractive -Yes
```

- `-NonInteractive` 必须与 `-Yes` 同时使用，否则退出码 `4`
- stdin 被关闭（EOF）时确认环节按取消处理，退出码 `3`，不会抛裸异常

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
- PowerShell 7 下 WinRT `PasswordVault` 不可用，脚本会打印警告并跳过（其余功能正常）；Windows PowerShell 5.1 下该功能可用
- PowerShell 7 的 `Get-AppxPackage` / 注册表 provider 行为与 5.1 略有差异，CI 已在两个版本上分别运行 Pester
- `cmdkey /list` 与 `wevtutil el` 的输出解析依赖系统语言；解析不到时会告警而不是静默成功
- 目录 junction / 符号链接：从 v2.1.1 起改为自实现递归删除，**任意层级**遇到 reparse point 都只删除链接本身，不进入链接目标；文件树不再使用 `Remove-Item -Recurse`
- Appx 重置会先保存 `AppxManifest.xml` 副本再删除，删除后用清单重新注册；若重注册失败会显式报错并计入失败项（退出码 2），需从 Microsoft Store / winget 重新安装该应用
- 默认 Appx 清理名单已排除 `Microsoft.MicrosoftEdge.Stable`（该包通常不允许被移除）
- `Start-Transcript` 只能做事后脱敏；强制结束进程/断电时头部可能保留原始用户名或机器名（见“日志位置与脱敏”的边界说明）

---

## 2.1.1 修复摘要

v2.1.1 是正确性与安全契约修复版，默认作用域与清理范围没有扩大（可移动盘 `cipher` 作用域反而收窄）。

1. **修复 `-Modules` 完全不执行**：`$modules` 与 `[string[]]$Modules` 参数同名，被强制转换为字符串数组，模块循环拿不到 `Id`，任何模块都不会运行。现已改用独立变量名。
2. **嵌套 junction 安全**：新增 `Remove-TreeSafe` 逐层检测 reparse point，链接只删链接本身；文件树不再使用 `Remove-Item -Recurse`（PS 5.1 会跟随嵌套 junction 删目标）。
3. **`-SecureErase` 盘符作用域**：系统盘 + 显式 `-IncludeOtherDrives`（固定盘）+ 显式 `-IncludeRemovable`（可移动盘），单独 `-IncludeRemovable` 不再波及所有固定盘。
4. **Appx 重注册**：删除前保存清单副本，删除后用清单重新注册；失败显式报错并计入 `Failed`；默认排除 Edge Stable。
5. **退出码契约**：主流程与外层守卫都有 `catch`，终止异常收敛到 `2`；stdin EOF 的确认按取消处理（`3`）。
6. **`-Modules` 顺序与空值**：固定按模块表顺序执行；空字符串/空数组报错（`4`）并打印可用列表。
7. **ISE 守卫**：ISE 中无参数执行（F5/F8）直接拒绝（`4`）。
8. **`-LogPath` 归一化**：相对路径转绝对路径并校验；`%PUBLIC%` 回退目录要求不在清理范围内。
9. **失败统计统一**：`Add-ErrorItem` 默认递增 `Failed`，移除 24 处重复计数；M02 失败时不再打印“回收站已清空”。

---

## 从 1.x / 6.0 / 2.0 升级到 2.1.0

2.1.0 保持 2.0.0 的默认作用域与安全边界，新增可核对、可选择、隐私日志与发布校验。

1. **新增 `-DryRun` / `-ReportPath`**：先计划、再执行；`-DryRun` 零副作用并输出四种状态。
2. **新增 `-Modules` / `-Exclude`**：按 ID 或名称选择模块；非法名称退出码 4。
3. **日志默认位置变化**：从桌面移到 `%ProgramData%\PersonalDataWipe\Logs`，并增加 `<USER>` / `<SID>` / `%USERPROFILE%` / `<HOST>` 脱敏与 `*.summary.json`。
4. **新增 `-NoTranscript`**：不写 transcript，仍保留脱敏摘要。
5. **`-AllUsers` 语义明确**：参数整体可用（注册表/回收站），仅 Appx 的 `-AllUsers` 路径继续被阻止；文件侧仍不清理其他用户 profile。
6. **CI 双版本矩阵**：Windows PowerShell 5.1 + PowerShell 7 分别做语法解析与 Pester 5；发布附 `SHA256SUMS.txt`。
7. **2.0.0 的行为变更仍然有效**：默认作用域收紧、测试模式零副作用、退出码 `0/2/3/4`、`-NonInteractive` 需配合 `-Yes`。

---

## 测试与 CI

仓库包含 Pester 5 测试（`tests/`），只做 **dot-source + 纯函数 + mock** 验证，**不会执行任何真实删除**：

- 测试模式解析（含 fail-safe 取值表）
- 路径边界（`.`、相对路径、盘符根、系统目录、通配符、上跳、junction）
- 默认作用域与 `-AllUsers` / `-SystemWide` / `-IncludeOtherDrives` / `-IncludeRemovable` 开关
- `-Modules` / `-Exclude` 选择、名称匹配、非法名称与排除优先
- `-DryRun` 目标记录、四种状态、JSON/文本报告导出
- 日志路径候选、`-NoTranscript`、脱敏函数与结构化摘要
- 进程终止跳过（测试模式 / DryRun / 未开启进程终止）
- 退出码与统计口径（Planned / Deleted / Failed / Skipped），以及 `Start-PersonalDataWipe` 的 0 / 2 / 4 收敛与 EOF 取消（3）
- Appx 多用户边界（禁止 `Remove-AppxPackage -AllUsers`）、清单保存顺序与重注册失败
- 安全递归删除（含 Windows 临时目录 junction 集成测试；无权限自动 skip）
- `cipher /w` 盘符作用域、`-Modules` 顺序与空值、ISE 守卫、`-LogPath` 归一化、失败统计
- 入口守卫、`$MyInvocation.InvocationName` 在 `-File` 与 dot-source 下的行为
- 静态红线（`Remove-Item` / `Stop-Process` 只出现在辅助函数内、无网络调用、文件树不用 `Remove-Item -Recurse`）
- 版本号一致性（脚本 `$script:Version` 为唯一真相源，VERSION / README 跟随）

本地运行（Windows PowerShell 5.1 或 PowerShell 7）：

```powershell
Install-Module Pester -MinimumVersion 5.5.0 -Force -Scope CurrentUser
Import-Module Pester
Invoke-Pester ./tests
```

CI：`.github/workflows/ci.yml` 在 `windows-latest` 上使用 `powershell`（5.1）与 `pwsh`（7）矩阵，分别执行语法解析与 Pester 5。**CI 只做解析、dot-source 与 mock 测试，不执行真实清理**。

发布产物：

- `SHA256SUMS.txt` 覆盖 `PersonalDataWipe.ps1`、`README.md`、`VERSION`
- tag `v*` 触发 Release，自动上传 `SHA256SUMS.txt` 与脚本/文档
- 校验和在 Linux 发布作业中对同一份 checkout 计算，与 Release 资产逐字节一致
- 校验方法（Windows PowerShell）：

```powershell
Get-FileHash .\PersonalDataWipe.ps1 -Algorithm SHA256
Get-Content .\SHA256SUMS.txt
# 对比哈希值；校验和只防传输损坏，不防篡改
```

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

A: 可以。用 `-Modules M01,M07` 选择、`-Exclude M20,M21` 排除（支持 ID 或完整名称）；非法名称会打印可用列表并以退出码 4 中止。建议先加 `-DryRun` 核对选择结果。

### Q: 怎么先看会删什么、但不真的删？

A: 用 `-DryRun`。它不会删除/写注册表/停服务/杀进程/启动 WSL，输出每个目标的 `would-delete / skipped / requires-admin / scope-excluded` 状态与汇总；加 `-ReportPath .\wipe-plan.json` 可导出计划。

### Q: 日志里会不会泄露用户名或路径？

A: 默认日志已移到 `%ProgramData%\PersonalDataWipe\Logs`，并对用户名、SID、用户目录、机器名做脱敏（`<USER>` / `<SID>` / `%USERPROFILE%` / `<HOST>`），凭据只记录数量。`Start-Transcript` 头部的强杀场景无法保证完全脱敏，详见“日志位置与脱敏”的边界说明。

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

- 顶层 `param()` 声明全部参数（含 `-DryRun` / `-Modules` / `-Exclude` / `-NoTranscript` / `-ReportPath`）
- `Start-PersonalDataWipe` 是外层包装：只负责把未处理的终止错误收敛到退出码 `2`
- 全部可执行业务位于 `Invoke-WipeMain`（由 `Start-PersonalDataWipe` 以 `@PSBoundParameters` 调用）
- 文件末尾守卫依次做 ISE 无参检测与入口判断：
  `if ($MyInvocation.InvocationName -ne '.') { ... Test-WipeEntryAllowed ... exit (Start-PersonalDataWipe @PSBoundParameters) }`
- dot-source（`. .\PersonalDataWipe.ps1`）只定义函数，不校验管理员、不读输入、不删除
- CI 在 Windows PowerShell 5.1 与 PowerShell 7 下分别验证该守卫：`-File` 执行入口，dot-source 不执行

### 安全辅助函数

| 函数 | 职责 |
|---|---|
| `Resolve-WipeTestMode` | 测试模式取值解析（fail-safe） |
| `Resolve-WipeModuleSelection` | `-Modules` / `-Exclude` 选择（ID/名称、非法项） |
| `Get-NormalizedTargetPath` | 路径规范化（拒绝相对路径 / 通配符 / 上跳） |
| `Test-TargetPathAllowed` | 路径边界断言（白名单根 + 系统目录拒绝） |
| `Test-RegistryPathAllowed` | 注册表作用域断言（默认 HKCU） |
| `Protect-WipeText` | 日志/摘要脱敏（用户名、SID、用户目录、机器名） |
| `Get-WipeLogPathCandidates` | 默认日志目录候选（ProgramData → Public → Temp） |
| `Test-ProtectedWipeArtifact` | 防止删除当前日志/报告所在路径 |
| `Add-DryRunTarget` | DryRun 目标记录（模块/目标/动作/状态） |
| `Export-WipeDryRunReport` | JSON/文本计划报告导出 |
| `Write-WipeSummaryFile` | 脱敏结构化摘要 |
| `Remove-PathSafe` | 断言 + 逐层 junction 防护 + 3 次重试删除 |
| `Remove-TreeSafe` | 安全递归删除（逐层 reparse point，链接只删链接本身） |
| `Get-WipeSecureEraseDrives` | `cipher /w` 目标盘符（系统盘 + 显式开关） |
| `Reset-WipeAppxPackage` | 保存清单 → 移除 → 用清单重注册 → 复检 |
| `Get-WipeLogPathCandidatesSafe` | 日志候选目录过滤（`%PUBLIC%` 不在清理范围） |
| `Resolve-WipeLogPathInput` | `-LogPath` 归一化与边界校验 |
| `Resolve-WipeConfirmation` | 开始前确认判定（含 EOF / 非交互） |
| `Test-WipeEntryAllowed` | 入口守卫（ISE 无参执行拒绝） |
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
