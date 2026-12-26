# PersonalDataWipe

> Windows 个人数据清理工具 —— 换电脑 / 退租 / 二手出售前，批量清理本机个人痕迹与凭证。

一个 PowerShell 单文件脚本，内置 21 个清理模块，按"从简单到困难"的顺序统一执行，覆盖系统缓存、浏览器数据、通讯软件、密码管理器、版本控制凭证、开发工具 token、微软账户、DPAPI 主密钥、WSL 发行版等常见个人数据载体。所有操作均有实时进度与**脱敏结构化摘要**（默认不写 transcript，可用 `-Transcript` 显式开启），并内置**测试模式 / DryRun** 供先扫描后删除。

- **作者**: Lendo527
- **版本**: v2.9.0
- **发布日期**: 2026-12-26
- **适用系统**: Windows 10 / Windows 11
- **PowerShell**: Windows PowerShell 5.1 与 PowerShell 7 均受支持（CI 双版本矩阵）

---

## 目录

- [安全声明（务必先读）](#安全声明务必先读)
- [默认作用域与危险开关](#默认作用域与危险开关)
- [参数说明](#参数说明)
- [确认页预览](#确认页预览v230-引入--v260-确认页-20)
- [DryRun 计划模式](#dryrun-计划模式)
- [逐目标结果文件](#逐目标结果文件personaldatawiperesultsv1)
- [Doctor 只读体检](#doctor-只读体检v270)
- [模块选择与排除](#模块选择与排除)
- [21 个清理模块](#21-个清理模块)
- [使用方法](#使用方法)
- [测试模式](#测试模式)
- [可选：空闲空间擦除与卷影副本](#可选空闲空间擦除与卷影副本)
- [日志位置与脱敏](#日志位置与脱敏)
- [退出码](#退出码)
- [注意事项与风险提示](#注意事项与风险提示)
- [2.9.0 修复摘要](#290-修复摘要)
- [2.8.0 修复摘要](#280-修复摘要)
- [2.7.0 修复摘要](#270-修复摘要)
- [2.6.0 修复摘要](#260-修复摘要)
- [2.5.1 修复摘要](#251-修复摘要)
- [2.5.0 修复摘要](#250-修复摘要)
- [2.4.0 修复摘要](#240-修复摘要)
- [2.3.0 修复摘要](#230-修复摘要)
- [2.2.0 修复摘要](#220-修复摘要)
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
                       [-DryRun] [-Doctor] [-ReportPath <path>] [-FullReport]
                       [-MaxReportTargets <n>] [-ResultPath <path.json>]
                       [-PreviewLimit <n>] [-MaxScanEntries <n>] [-FullPreview]
                       [-Modules <id|name,...>] [-Exclude <id|name,...>]
                       [-Transcript] [-NoTranscript] [-LogPath <path>]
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
| `-TestMode` | 强制测试模式（等价于 `WIPE_TEST_MODE=1`）；保留 `[TEST]` 输出与脱敏摘要，默认不写 transcript |
| `-DryRun` | 计划模式：零破坏性副作用枚举目标，输出模块/动作/状态与汇总；不写 transcript |
| `-Doctor` | 只读前置体检：8 项环境检查，输出 PASS/WARN/FAIL；不删除/不停服务/不杀进程/不写 transcript，不进入删除流程；可与 `-DryRun` 组合 |
| `-ReportPath` | 与 `-DryRun` 或 `-Doctor` 配合：按扩展名导出 JSON（`.json`）或文本（其他）报告；默认脱敏 |
| `-FullReport` | 作用于 `-DryRun` 计划报告与 `*.results.json`：保留原始路径（用户名/机器名），并在文件首部提示含个人数据 |
| `-MaxReportTargets` | 逐目标明细上限（默认 `5000`；`0` = 不限）：同时作用于 DryRun 报告与结果文件。截断时优先保留 `failed/blocked/skipped/protected/out-of-scope/not-found/planned`，只截断 `deleted`，失败行永不截断；写 `Truncated/Omitted/OmittedByStatus/OmittedByModule`，汇总仍按全量 |
| `-ResultPath` | 逐目标结果文件路径，必须为 `.json`；真实运行默认写到与结构化摘要同目录的 `*.results.json`；`-DryRun` 默认不落盘，显式指定本参数或 `-ReportPath`（同目录 `<报告名>.results.json`）才写；与 `-Doctor` 组合会以退出码 4 中止 |
| `-PreviewLimit` | **仅**限制确认页/控制台每个模块的显示行数（默认 `50`），不参与 DryRun/TestMode 的计划与结果枚举；超出时显示「其余 N 项」 |
| `-MaxScanEntries` | 显式限制每个目录/通配符/WSL 目标组的扫描条数（默认 `0` = 不限），只作用于计划/预览/TestMode 的只读枚举，不改变真实删除集合。发生截断时结果文件写 `PlanHashTruncated: true` / `PlanHashComparable: false` / `Unenumerated: N` |
| `-FullPreview` | 解除显示上限并显示**原始路径**（含用户名/机器名）；默认预览按日志口径脱敏。枚举本身默认已完整 |
| `-Modules` | 只执行指定模块，按 ID 或完整名称匹配，逗号分隔或重复传参 |
| `-Exclude` | 排除指定模块，按 ID 或完整名称匹配；排除优先于选择 |
| `-Transcript` | 显式开启 `Start-Transcript`；正常结束后会对 transcript 再做一次脱敏 |
| `-NoTranscript` | 兼容旧参数：强制关闭 transcript（默认行为）；与 `-Transcript` 同时使用会以退出码 4 中止 |
| `-LogPath` | 自定义日志路径；默认 `%ProgramData%\PersonalDataWipe\Logs`，无权限时回退 |

无参数运行时，行为与 2.0.0 一致（清理全部 21 个模块），但作用域仅限当前用户。

`-DryRun` 与 `-TestMode` 的区别：

| | `-TestMode` | `-DryRun` |
|---|---|---|
| 破坏性副作用 | 无（仅只读枚举） | 无（仅只读枚举） |
| 会写入的文件 | 脱敏 `*.summary.json` + `*.results.json`（用 `-Transcript` 时另有脱敏 `.log`） | `-ReportPath` 指定的报告；`*.results.json` **默认不写**，仅显式 `-ResultPath` 或 `-ReportPath`（同目录）时写 |
| 控制台输出 | 兼容的 `[TEST][FOUND]` 明细 | 按模块聚合的目标汇总 + 脱敏样例 |
| transcript | 默认不生成（`-Transcript` 可开启） | 不生成 |
| 报告 | 无 | 可用 `-ReportPath` 导出（默认脱敏） |
| 进程枚举 | M20.1/M20.2 做只读枚举 | 只读枚举，区分 would-delete / skipped |

两者可以组合；组合时仍以 `-DryRun` 的报告为准，且**不写 transcript**。

---

## 确认页预览（v2.3.0 引入 / v2.6.0 确认页 2.0）

从 v2.3.0 起，脚本在询问 Y/N **之前**先打印「确认页」，逐项列出本次将处理的内容。确认页来自统一的只读计划枚举（`Get-WipePlan`），与 `-DryRun` 共用同一份计划（v2.5.0 起只生成一次），**不改变实际删除路径、顺序或整目录粒度**。

v2.6.0 把确认页升级为「影响清单」：每个目标显示**删除单位**，按稳定 **Stage 分组**，并给出由目录元数据驱动的**风险标签**、**对账文案**与 **R / V 交互式真实路径**。

```powershell
.\PersonalDataWipe.ps1                 # 交互式：展开逐项预览（受 -PreviewLimit 限制）→ 询问 Y/N
.\PersonalDataWipe.ps1 -Yes            # 不询问，只打印汇总与标签（内容不展开、不泄露真实路径）
.\PersonalDataWipe.ps1 -FullPreview    # 完整递归枚举，并直接显示原始路径
.\PersonalDataWipe.ps1 -PreviewLimit 20
.\PersonalDataWipe.ps1 -DryRun         # 复用同一计划，零副作用
```

示意（默认脱敏、默认 `-PreviewLimit 50`，数字为示意）：

```
========== 确认页：本次将处理的内容（按 Stage 分组）==========
  总览：3 个 Stage · 3 个模块 · 87 项 · 敏感项 21 项
  计划：87 项 / 已展开 12 项 / 未展开 75 项
  按已展开 12 项统计：目录 4 · 文件 5 · 链接 1 · 注册表 1 · 服务 0 · 命令/动态 1
  标记：[PLAN] 计划处理  [LINK] 仅删链接本身  [SCOPE] 作用域外  [PROTECT] 受保护  [ADMIN] 需管理员  [MISSING] 不存在  [ERROR] 枚举失败
  删除单位：[整目录] 目录递归删除  [逐项] 只删子项、父目录保留  [单文件]  [注册表键]  [注册表值]  [服务]  [命令]  [通配符]
  风险标签：[敏感] 凭据/私钥/浏览器密码  [不可恢复]  [需管理员]  [链接]  [作用域外]  [受保护]  [未枚举]  [截断]  [常规]
  路径按日志口径脱敏（%USERPROFILE% / <USER> / <SID> / <HOST>）；需要原始路径请加 -FullPreview，或在 Y/N 提示处按 R 切换

  ── Stage 1/3：临时文件（1 个模块）──
[M01] 临时文件与缓存（Temp/ThumbCache） [常规]（计划：5 项 / 已展开 5 项 / 未展开 0 项）
  [PLAN] #1 [逐项] 路径  %TEMP%（顶层 ≥50 项（其余仅折叠显示）） [截断]
  [PLAN] #2 [通配符] 路径  %LOCALAPPDATA%\Microsoft\Windows\Explorer\thumbcache_*.db（5 个匹配） [常规]

  ── Stage 2/3：浏览器（1 个模块）──
[M07] 浏览器数据（Edge/Chrome/Firefox 含密码） [敏感][不可恢复]（计划：9 项 / 已展开 9 项 / 未展开 0 项）
  [PLAN] #3 [整目录] 路径  %USERPROFILE%\AppData\Local\Microsoft\Edge\User Data（顶层 ≥50 项（其余仅折叠显示）） [敏感][不可恢复][截断]

  ── Stage 3/3：远程与凭据（1 个模块）──
[M15] 远程连接（SSH/PuTTY/WinSCP/TeamViewer/FileZilla） [敏感][不可恢复]（计划：35 项 / 已展开 5 项 / 未展开 30 项）
  [PLAN] #4 [逐项] 路径  %USERPROFILE%\.ssh\id_rsa（1.6 KB） [敏感][不可恢复]
  [PLAN] #5 [单文件] 路径  %APPDATA%\WinSCP\WinSCP.ini（2.0 KB） [敏感][不可恢复]
  [截断] 其余 30 项已省略（仅显示预算），仍会一并删除；需要完整列出请加 -FullPreview

  对账：本页列出 12 项目标，未列出的 75 项也会一并删除（整目录按目录递归、逐项只删子项）
  预览统计（按已展开 12 项）：可处理 9 · 缺失 1 · 需管理员 1 · 作用域外 1 · 受保护 0 · 失败 0
  文件合计 12.4 MB（不含未展开/未枚举项）
```

**删除单位（与实际删除语义一致，由目录元数据声明，不按路径字符串猜测）**

| 单位 | 含义 | 典型目标 |
|---|---|---|
| `整目录` | 递归删除整个目录（未列出的子项也会删） | 浏览器 `User Data`、`%TEMP%` 下的子项目录、云盘本地目录 |
| `逐项` | 逐个删除子项，**父目录保留** | `%TEMP%` 顶层子项、`~/.ssh` 内容、`%APPDATA%\PremiumSoft` 内容 |
| `单文件` | 只删除一个文件 | `%APPDATA%\WinSCP\WinSCP.ini`、`~/.git-credentials`、PSReadLine 历史 |
| `注册表键` / `注册表值` | 删除注册表键 / 单个值 | PuTTY Sessions、`IE Main\Identity` |
| `服务` | 停止服务并按原状态恢复 | `TokenBroker`、`wlidsvc`、`NgcSvc` |
| `命令` | 通过命令/应用接口执行的动作 | 清空剪贴板、凭据管理器、事件日志、WSL 内文件 |
| `通配符` | 按通配符匹配并删除匹配项 | `thumbcache_*.db`、Steam `ssfn*` |

**Stage 分组（仅影响展示，不影响执行顺序）**

固定 6 个 Stage：`临时文件`、`浏览器`、`远程与凭据`、`开发工具`、`系统与日志`、`应用与包`。组内保留模块 ID 与模块表顺序；执行顺序仍严格按模块表（M01 → M21），Stage 不会重排执行。

**风险标签**

- 静态标签来自目录元数据：`[敏感]`（凭据/私钥/浏览器密码）、`[不可恢复]`、`[需管理员]`；无特殊风险的模块显式标 `[常规]`。
- 运行时标签来自计划项状态：`[链接]`（只删链接本身）、`[作用域外]`（当前作用域不处理）、`[受保护]`（日志/报告路径）、`[截断]`（已知但仅折叠显示，给出剩余数量）、`[未枚举]`（`-MaxScanEntries` 截断扫描，结果不可对账）。
- 每个模块至少有一个风险标签或 `[常规]`；标签只用于解释影响，不改变删除范围。

**R / V 交互式真实路径**

- 默认仍脱敏；在 Y/N 提示处：
  - `R`：切换当前屏幕的真实路径显示（再按一次恢复脱敏）；
  - `V <序号>`：只打印该序号目标（目标行 `#N`）的真实路径。
- R/V **只影响当前屏幕**：不修改计划对象、不写入 `*.summary.json`、不写入报告、不写入日志；真实路径输出绕过 transcript。
- `-FullPreview` 仍直接显示原始路径；`-Yes` / `-NonInteractive` 不提示，只打印汇总与标签，**不会**显示真实路径。

规则：

- **M07 / M15 / M19 展开顶层内容**：浏览器 `User Data`、`~/.ssh`、开发工具整目录目标都会逐项列出文件名/子目录名、类型与大小（子目录给出条目数），不再只显示一个目录名。这**只是显示**，删除仍是原来的整目录粒度。
- **链接不跟随**：链接（junction / 符号链接）只显示链接本身并标记 `[LINK]` / `[链接]`，不会枚举或显示链接目标中的文件。
- **动态目标补报（v2.4.0）**：M20.4 Appx 按实际包逐项列出；M20.5 展开已加载的 HKU SID 与 `IE Main\Identity` 注册表值；M16 补报 Steam `config` / `loginusers.vdf` / `ssfn*`。这些枚举全部只读。
- **祖先链接拒绝（v2.4.0）**：目标的祖先目录若是 junction / 符号链接，实际删除会拒绝并计入失败，确认页标记 `[ERROR]`（避免穿透链接目标）。
- **截断区错误可见（v2.4.0）**：超出 `-PreviewLimit` 的已检查项若含 `[ERROR]` / `[ADMIN]`，会强制显示；「其余」行同时给出失败/作用域外/需管理员/未检查条数。
- **口径统一（v2.9.0）**：确认页只给一套数字——`计划 N 项 / 已展开 M 项 / 未展开 K 项`；类型与状态分项**只统计已展开项**且求和等于 `M`。默认完整枚举时 `N` 是精确总数；只有显式 `-MaxScanEntries` 截断时，才写成 `至少 N 项 … 其余未枚举`。
- **条数控制（v2.9.0）**：`-PreviewLimit`（默认 `50`）只限制**显示行数**，不再提前停止枚举；计划与 DryRun/TestMode 默认完整枚举。需要限制扫描成本时显式 `-MaxScanEntries <n>`（默认 `0` = 不限），截断后结果文件标记 `PlanHashComparable: false`；`-FullPreview` 同时解除显示上限。
- **对账（v2.9.0）**：页尾明确「本页列出 M 项目标，未列出的 K 项也会一并删除」；`[截断]` 项给出剩余数量（仅显示折叠），`[未枚举]` 项只在显式 `-MaxScanEntries` 截断扫描时出现，并提示结果不可对账。
- **脱敏边界**：默认控制台路径与日志同一口径（用户名 / SID / 用户目录 / 机器名 → `<USER>` / `<SID>` / `%USERPROFILE%` / `<HOST>`），可直接截图求助；只有 `-FullPreview` 或交互式 `R` / `V` 才显示原始路径，此时请勿外发。
- **交互差异（v2.6.0）**：交互式确认默认展开逐项预览并支持 `R` / `V`；`-Yes` / `-NonInteractive` / `-TestMode` / `-DryRun` 只显示计划路径与标签汇总，并明确标注「内容未展开」，**不逐子目录计数**（加 `-FullPreview` 可展开）。
- **零副作用**：预览阶段只做只读探测（`Test-Path` / `Get-Item` / `Get-ChildItem` / `Get-Service` / `Get-ItemProperty`），不删除、不改注册表、不停服务、不杀进程；`-DryRun` 复用同一份计划与枚举结果且保持零副作用。
- **枚举失败不中断**：单个目标枚举失败显示 `[ERROR]` 并计入预览统计，其余模块继续展示。

---

## DryRun 计划模式

`-DryRun` 在**不产生任何破坏性副作用**的前提下枚举当前作用域内计划处理的目标：

- 不删除文件、不写注册表、不停/启服务、不终止进程、不修改 Appx、不启动 WSL 发行版
- 不启动 `Start-Transcript`，不向真实日志目标写入内容
- 输出每个目标的 `模块 / 动作 / 状态` 与按模块聚合的汇总
- 状态固定为四种：`would-delete`、`skipped`、`requires-admin`、`scope-excluded`
- 未提权时，服务/其他用户注册表/事件日志等目标标记为 `requires-admin`（结果行落为 `skipped` + `ErrorCode: requires-admin`），而不是静默消失
- 复用「确认页」的同一份计划（v2.5.0 起一次运行只生成一次，DryRun/TestMode 的模块枚举复用同一份目录结果）；**默认完整枚举**，`-PreviewLimit` 只影响显示
- v2.8.0 起可写逐目标结果文件：DryRun 下只包含 `planned` 与只读观测状态，**不会出现 `deleted` / `failed` / `blocked`**；每条计划目标都带 `Stage`
- v2.9.0 起 DryRun **默认不落盘** results 文件：只有显式 `-ResultPath`，或 `-ReportPath`（结果写到同目录 `<报告名>.results.json`）时才写

```powershell
.\PersonalDataWipe.ps1 -DryRun
.\PersonalDataWipe.ps1 -DryRun -Modules M01,M07 -Exclude M07
.\PersonalDataWipe.ps1 -DryRun -SystemWide -IncludeOtherDrives -ReportPath .\wipe-plan.json
```

控制台输出示意（按模块聚合，只展示 3 条脱敏样例；明细写入报告）：

```
📋 计划（预览口径）：60 项 / 已展开 5 项 / 其余 55 项
   预览按 -PreviewLimit 只限制显示行数；目标枚举默认完整（-MaxScanEntries 可显式限制扫描）
📋 实际只读枚举（模块口径，共 4 项；控制台按模块聚合，明细见报告）
Id   Total WouldDelete Skipped RequiresAdmin ScopeExcluded
M01      1           1       0             0             0
M05      1           0       0             0             1
M07      1           0       1             0             0
M20      1           0       0             1             0
   M01 样例: [would-delete] %USERPROFILE%\AppData\Local\Temp\xxx
   目标路径已脱敏（-FullReport 可保留原始路径，请勿外发）

📊 实际只读枚举汇总：would-delete 1 | skipped 1 | requires-admin 1 | scope-excluded 1
```

> 两行数字口径不同：**计划**是完整枚举的静态目录去重结果；**实际只读枚举**来自模块运行时的逐目标记录（含凭据条目、事件日志、Appx 包等未在静态目录内逐条展开的项）。以「实际只读枚举」为删除范围的最终依据，报告同样按它导出。若显式 `-MaxScanEntries` 导致截断，两行都只能视为下限，并会打印 `PlanHashComparable=false` 警告。

### 报告隐私与体积

- **默认脱敏**：报告与控制台使用与日志一致的脱敏口径（用户名 `/` SID `/` 用户目录 `/` 机器名 → `<USER>` / `<SID>` / `%USERPROFILE%` / `<HOST>`），可直接归档或附到 Issue 前先自查
- `-FullReport`：确需原始路径时显式开启，报告**首行**会提示“含原始个人数据（用户名/计算机名/绝对路径），请勿外发”
- `-MaxReportTargets`：逐目标明细上限，默认 `5000`，`0` = 不限；截断时**只丢 `deleted`**，失败/阻断/跳过/受保护/作用域外/不存在/计划行全部保留。报告写 `Truncated: true`、`Omitted: N`、`OmittedByStatus`、`OmittedByModule`，`Summary` / `Modules` 仍按全量
- **枚举口径（v2.9.0）**：默认完整枚举；只有显式 `-MaxScanEntries` 才截断扫描，并写 `Unenumerated`（被截断的枚举处数）与 `PlanHashComparable: false`。`Summary.Total` 默认是精确值
- 报告格式：`-ReportPath .\wipe-plan.json` → JSON（`Warning` 为第一个键）；其他扩展名 → 文本（首行为隐私提示）

```powershell
# 默认脱敏，大机器上自动截断
.\PersonalDataWipe.ps1 -DryRun -ReportPath .\wipe-plan.json

# 需要原始路径做人工比对（不要在公网分享）
.\PersonalDataWipe.ps1 -DryRun -FullReport -MaxReportTargets 20000 -ReportPath .\wipe-plan.raw.json
```

- `-ReportPath` / `-FullReport` 仅能与 `-DryRun` 一起使用；单独使用会以退出码 `4` 中止

DryRun 的退出码与真实清理一致：枚举过程无错误为 `0`；出现非法路径/枚举失败等目标级错误时，DryRun 结果行仍不写 `failed`，错误进入 `Errors[]` 并计入 `Summary.Failed` / `Summary.Errors`，退出码 `2`。

---

## 逐目标结果文件（personaldatawipe.results/v1）

v2.8.0 起，每次运行都会写出**逐目标结构化结果**：不只统计「删了多少」，而是记录**每一个实际处理的目标**及其结果、原因与耗时，便于事后核对、附到 Issue 前自查，也为将来的「只重试失败项」提供稳定标识。

```powershell
# 真实运行默认：与结构化摘要同目录的 *.results.json（DryRun 默认不落盘）
.\PersonalDataWipe.ps1 -Modules M01,M07

# 指定路径（必须是 .json）
.\PersonalDataWipe.ps1 -Modules M01 -ResultPath .\wipe.results.json

# 需要原始路径做人工比对（不要在公网分享）
.\PersonalDataWipe.ps1 -Modules M07 -FullReport -ResultPath .\wipe.raw.results.json

# 计划模式：结果文件只包含 planned 与只读观测状态
.\PersonalDataWipe.ps1 -DryRun -ResultPath .\wipe-plan.results.json
```

### schema

顶层字段：

| 字段 | 说明 |
|---|---|
| `Warning` | **第一个键**，等价于「首行提示」：本文件含个人数据位置，请勿外发 |
| `SchemaVersion` | 固定 `personaldatawipe.results/v1` |
| `Tool` / `Version` / `GeneratedAt` / `Mode` | 工具名、版本、生成时间、运行模式（`real` / `dry-run` / `test-mode` / `dry-run+test-mode`） |
| `RunId` | 本次运行标识（时间戳 + 随机 6 位） |
| `FullReport` | 是否包含原始路径 |
| `PlanHash` | 计划指纹（见下） |
| `PlanHashTruncated` / `PlanHashComparable` / `Unenumerated` | 是否因 `-MaxScanEntries` 截断扫描；截断时 `Comparable=false`，`Unenumerated` 为被截断的枚举处数（每处至少 1 项未枚举） |
| `Scope` | 六个作用域开关（`AllUsers` / `IncludeOtherDrives` / `IncludeRemovable` / `SystemWide` / `SecureErase` / `IncludeVss`） |
| `Selection.Modules` | 本次选中的模块（按模块表顺序） |
| `Summary` | 按状态的计数（`Total` / `Deleted` / `Failed` / `TargetFailed` / `Blocked` / `Errors` / `Skipped` / `Protected` / `OutOfScope` / `NotFound` / `Planned`）；`Failed = TargetFailed + Blocked + Errors` |
| `LegacyStats` | 由逐目标结果派生的兼容口径（`Deleted` / `Planned` / `Failed` / `Skipped` / `ProcessesKilled` / `LinksSkipped` / `Blocked` / `Errors`），与 `Summary` / 退出码同源 |
| `Truncated` / `Omitted` / `OmittedByStatus` / `OmittedByModule` / `MaxTargets` | 逐目标明细是否被 `-MaxReportTargets` 截断；只截断 `deleted`，失败行永不截断；`Summary` / `Modules` 仍按全量统计 |
| `Modules` | 按模块聚合的 `Total/Deleted/Failed/Blocked/Skipped/Planned`（全量口径） |
| `Errors[]` | 非目标错误（`Stage` / `Message` / `Time`）；与 `Summary.Errors` 对应，保证「有失败计数就有明细」 |
| `Targets[]` | 逐目标结果（见下） |

`Targets[]` 每个目标：

| 字段 | 说明 |
|---|---|
| `TargetId` | 稳定标识（见下），失败重试/对账只信任它 |
| `PlanHash` | 本次运行的 PlanHash（同一运行内所有目标相同） |
| `Stage` | 阶段标签（如 `M20.5 Reg`、`M21 Ubuntu`），与日志 `Stage` 同源 |
| `Module` | 模块 ID（`M01`…`M21`、`M20.8`、`OPT`） |
| `Unit` | 删除单位：`path` / `link` / `registry-key` / `registry-value` / `wildcard` / `service` / `process` / `appx` / `event-log` / `wsl` / `wsl-git-config` / `credential` / `vault` / `command` / `recycle-bin` / `secure-erase` / `vss` |
| `Action` | 动作标签（如 `delete`、`service`、`process-stop`、`vault`、`event-log`、`clipboard`、`registry-value`）；服务停止+恢复单条记录固定为 `service` |
| `Path` | 目标（默认脱敏；`-FullReport` 才写原始路径）。凭据类目标固定为 `<CREDENTIAL_TARGETS>#N` 占位，不回显 Target 明文 |
| `Status` | `deleted` / `skipped` / `failed` / `protected` / `out-of-scope` / `not-found` / `planned` / `blocked` |
| `Reason` | 简短原因（如 `not-found`、`protected-log-or-report`、异常消息） |
| `ErrorCode` | 固定词表：`in-use` / `access-denied` / `path-invalid` / `ancestor-junction` / `delete-failed` / `link-delete-failed` / `registry-delete-failed` / `enumeration-failed` / `service-stop-failed` / `service-restore-failed` / `process-blocked` / `process-not-exited` / `manifest-unavailable` / `register-failed` / `removal-failed` / `wsl-delete-failed` / `still-exists` / `probe-failed` / `command-failed` / `vault-clear-failed` / `vault-unavailable` / `clipboard-failed` / `event-log-clear-failed` / `scope-excluded` / `protected` / `not-found` / `requires-admin` / `empty-path` |
| `Bytes` | 单文件目标的字节数（目录/注册表/服务等为 `0`，不做递归统计） |
| `DurationMs` | 该目标的处理耗时（毫秒） |
| `Attempt` | 实际尝试次数（删除重试时为 1..3；DryRun 为 `0`） |
| `Sensitive` | 是否属于已知敏感内容（私钥、浏览器密码库、DPAPI/NGC、Office 激活、凭据等），仅提示性质，不参与删除判定 |

### 状态语义

| Status | 含义 | 计入退出码 2 |
|---|---|---|
| `deleted` | 目标已成功处理（删除 / 清空 / 重置；服务停止+恢复也只记一条 `deleted`，`Action=service`） | 否 |
| `failed` | 尝试失败或被安全护栏拒绝（非法路径、祖先 junction、进程/服务占用等） | **是** |
| `blocked` | 进程未在超时内退出后的 fail-closed 跳过；本模块后续删除不再执行 | **是** |
| `skipped` | 明确跳过（空路径、策略跳过、`requires-admin` 等） | 否 |
| `protected` | 目标是当前日志/报告/结果文件本身，拒绝删除 | 否 |
| `out-of-scope` | 超出本次作用域（需 `-AllUsers` / `-IncludeOtherDrives` 等） | 否 |
| `not-found` | 目标不存在（幂等：重复运行视为已满足） | 否 |
| `planned` | 仅计划模式（DryRun / TestMode） | 否 |

### TargetId 与 PlanHash

- **TargetId = `SHA256("module|unit|normalized_path")` 的前 12 位十六进制**。`module` 大写，`unit` 小写，路径统一分隔符与大小写并去掉尾部反斜杠（`Registry::HKEY_USERS` 归一为 `HKU:`）。同一目标在 DryRun 与真实运行、以及多次运行之间都可重算出同一个 ID；同一次运行内身份完全相同的重复条目追加 `-2` / `-3` 序号，保证文件内唯一。
- **PlanHash = `SHA256(版本 + 作用域开关 + 选中模块 + 排序后的目标身份)` 的前 16 位**。目标集合、模块选择、作用域开关、脚本版本任一变化都会改变指纹；反之同样的计划会得到同样的指纹（用于「这份结果对不对得上那份计划」的核对）。v2.9.0 起：只有显式 `-MaxScanEntries` 造成扫描截断时，才写 `PlanHashTruncated: true` / `PlanHashComparable: false`；此时指纹只覆盖已枚举部分，**不再承诺可对账**。

示例（节选）：

```json
{
  "Warning": "本结果文件已脱敏（用户名/SID/用户目录/机器名），仍会暴露软件与路径结构，请勿外发；核查后请删除。",
  "SchemaVersion": "personaldatawipe.results/v1",
  "Version": "2.9.0",
  "Mode": "real",
  "PlanHash": "8e91c2f28bafb0c7",
  "PlanHashTruncated": false,
  "PlanHashComparable": true,
  "Unenumerated": 0,
  "Summary": { "Total": 3, "Deleted": 1, "Failed": 1, "TargetFailed": 1, "Blocked": 0, "Errors": 0, "Skipped": 0, "Protected": 0, "OutOfScope": 0, "NotFound": 1, "Planned": 0 },
  "OmittedByStatus": {},
  "OmittedByModule": {},
  "Errors": [],
  "Targets": [
    { "TargetId": "3f1c0a9d7b24", "PlanHash": "8e91c2f28bafb0c7", "Stage": "M01 Temp", "Module": "M01", "Unit": "path",
      "Action": "delete", "Path": "%USERPROFILE%\\AppData\\Local\\Temp\\a.tmp", "Status": "deleted", "Reason": "deleted", "ErrorCode": "",
      "Bytes": 1024, "DurationMs": 3, "Attempt": 1, "Sensitive": false },
    { "TargetId": "9a2b7c4d1e05", "PlanHash": "8e91c2f28bafb0c7", "Stage": "M01 Temp", "Module": "M01", "Unit": "path",
      "Action": "delete", "Path": "%USERPROFILE%\\AppData\\Local\\Temp\\b.tmp", "Status": "failed", "Reason": "文件被占用", "ErrorCode": "in-use",
      "Bytes": 2048, "DurationMs": 1520, "Attempt": 3, "Sensitive": false },
    { "TargetId": "c7d3e5f10a86", "PlanHash": "8e91c2f28bafb0c7", "Stage": "M01 Temp", "Module": "M01", "Unit": "path",
      "Action": "delete", "Path": "%USERPROFILE%\\AppData\\Local\\Temp\\c.tmp", "Status": "not-found", "Reason": "not-found", "ErrorCode": "not-found",
      "Bytes": 0, "DurationMs": 0, "Attempt": 1, "Sensitive": false }
  ]
}
```

> 示例中的 TargetId 仅示意格式；真实值按上面的算法计算。

### 控制台输出

真实运行与 `-DryRun` 结束前都会打印按模块聚合的结果表，并把失败项（最多 10 条）逐条列出：`TargetId` + 脱敏路径 + 原因 + `ErrorCode`。退出码契约不变：

| 情况 | 退出码 |
|---|---|
| 无 `failed` / `blocked` / `Errors`（`protected` / `out-of-scope` / `not-found` / `skipped` 不计失败） | `0` |
| 存在 `failed` / `blocked` 或非目标 `Errors[]` | `2` |
| 用户取消 / 非交互未确认 | `3` |
| 参数或前置检查失败 | `4` |

### 隐私边界

- 结果文件默认与日志同口径脱敏：`<USER>` / `<SID>` / `%USERPROFILE%` / `<HOST>`；文件首部 `Warning` 明确「含个人数据位置，请勿外发」。
- `-FullReport` 才写原始路径（含用户名/机器名），此时首部提示改为「含原始个人数据」；该文件不应上传到任何公开位置。
- 凭据类目标（`cmdkey` 条目、PasswordVault）只写 `<CREDENTIAL_TARGETS>#N` 占位，**不写凭据 Target 原文**；PasswordVault 以 `<PASSWORDVAULT>` 单行记录成功/空/不可用。
- `Bytes` 只统计单文件大小，不做目录递归；`DurationMs` 是处理耗时，不含计划枚举。
- `-DryRun` 的结果文件只包含 `planned` 与只读观测状态（`skipped` / `not-found` / `protected` / `out-of-scope`），**绝不会出现 `deleted` / `failed` / `blocked`**；目标级错误进入 `Errors[]`。
- 服务「停止 + 恢复」只记一条目标（`Action: service`），不会同时出现 `stopped` 与 `restored` 两条 `deleted`。
- 进程在超时内未退出时，本模块后续删除写 `blocked`（`ErrorCode: process-blocked`），不会继续删；下一模块开始前复位。

---

## Doctor 只读体检（v2.7.0）

`-Doctor` 只做前置条件体检，然后退出：**不删除文件/注册表、不停止服务、不终止进程、不写 transcript、不进入删除流程**。它不要求 `-Yes`，也不会弹出删除确认。

```powershell
.\PersonalDataWipe.ps1 -Doctor
.\PersonalDataWipe.ps1 -Doctor -ReportPath .\doctor.json
.\PersonalDataWipe.ps1 -Doctor -DryRun              # 先体检，再输出 DryRun 计划摘要
```

### 检查项

| # | 检查 | PASS | WARN | FAIL | 阻断真实清理 |
|---|---|---|---|---|---|
| 1 | PowerShell 版本 / edition | 5.1 Desktop / 7.x Core | 6.x、edition 与主版本不匹配 | < 5.1 | 是（< 5.1） |
| 2 | 管理员权限 | 已提权 | 未提权 + `-Doctor -DryRun` | 未提权（单独 `-Doctor`） | 是（未提权） |
| 3 | 执行策略 / MOTW | 策略允许且无 `Zone.Identifier` | 仅 MOTW 或仅受限策略 | 两者同时存在 | 否 |
| 4 | 日志 / 报告路径 | 首选日志目录与报告父目录可写 | 回退到其他候选 | 全部不可写 | 否 |
| 5 | 磁盘剩余空间 | 系统盘 ≥ 1 GB | 100 MB – 1 GB | < 100 MB | 否 |
| 6 | 用户目录 / Known Folder / junction | 无重定向、无链接 | 有重定向或 junction | USERPROFILE 无效 | 是（USERPROFILE 无效） |
| 7 | 相关服务状态（只读） | `TokenBroker` / `wlidsvc` / `NgcSvc` 可查询且运行 | 缺失或未运行 | 无法查询 | 否 |
| 8 | OS build / 长路径 | Win10 1809+ / Win11，`LongPathsEnabled=1` | build 过旧或长路径未启用 | 非 Windows | 是（非 Windows） |

> **唯一写操作**在检查 4：会创建并立即删除一个探针文件；必要时创建日志目录，探针完成后删除空目录。除此之外 Doctor 不写入任何文件、不写 transcript、不写日志。
> 检查 7 只调用 `Get-Service` 读取状态，不会启动/停止服务。

### 输出、报告与退出码

每项输出 `PASS` / `WARN` / `FAIL`，并给出**实际值、期望值/建议、是否阻断真实清理**；末尾汇总 `PASS/WARN/FAIL` 与阻断项数。

| 情况 | 退出码 |
|---|---|
| 全部 PASS / WARN | `0` |
| 存在 FAIL | `2` |
| 参数错误（如 `-PreviewLimit 0`、`-Modules ""`、`-LogPath` 指向目录） | `4` |

- `-Doctor -ReportPath .\doctor.json`：导出 JSON 报告；其他扩展名为文本报告
- 控制台与报告默认与日志同口径脱敏（`<USER>` / `<SID>` / `%USERPROFILE%` / `<HOST>`），报告首行提示仍可能暴露系统与软件信息，请勿外发
- `-Doctor` 不支持 `-FullReport`（原始路径导出仅用于 `-DryRun` 计划报告）
- 与 `-DryRun` 组合时：**先输出 Doctor，再输出 DryRun 计划摘要**；`-ReportPath` 仍用于 DryRun 计划报告，Doctor 报告写入同名 `.doctor` 文件（如 `wipe-plan.doctor.json`）；Doctor 存在 FAIL 时最终退出码仍为 `2`，但不中断 DryRun 的只读枚举。Doctor 的日志/报告可写性探针仍会执行（创建并立即删除探针文件，不触碰用户数据），不改变 DryRun 的删除语义。

示例（节选）：

```text
[ 1/8 ] [PASS] PowerShell 版本 / edition
      实际: PowerShell 7.4.6（Core）
      期望: Windows PowerShell 5.1 或 PowerShell 7.x
      阻断: 否
      建议: PowerShell 7 下 M20.6 PasswordVault 不可用会跳过；需要完整清理请用 Windows PowerShell 5.1
...
[ 6/8 ] [WARN] 用户目录 / Known Folder 重定向与 junction
      实际: USERPROFILE=%USERPROFILE%；Known Folder 重定向 0 项；junction/链接 1 个；%USERPROFILE%\AppData\Local\Temp
      期望: 用户目录有效、Known Folder 未重定向、目标根上无 junction/链接
      阻断: 否
      建议: 目标根上存在 junction/符号链接：相关目标会被拒绝删除（[REJECT]），请先确认链接指向

汇总: PASS 5 | WARN 3 | FAIL 0 | 阻断项 0 -> 退出码 0
```

### ISE

在 ISE 中无参数执行仍会被拒绝（退出码 `4`）；显式 `-Doctor` 是允许的只读入口：

```powershell
.\PersonalDataWipe.ps1 -Doctor
```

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
| 19 | M19 | 开发工具 token | VSCode/Cursor、JetBrains、Visual Studio、云 CLI（AWS/Azure/GCP/K8s）、包管理器（npm/pip/NuGet）、编辑器配置、容器/VM、Android、Maven、Cargo、Helm、Terraform、Vagrant、Conda/Jupyter、Go、Postman/Insomnia、Hugging Face/OpenAI；确认页会展开整目录目标的顶层内容 |
| 20 | M20 | 微软账户 + 凭据管理器 + DPAPI + 系统日志 | OneDrive、Office（含 `Licensing`，会丢失激活）、AAD Broker、**当前用户** Appx 重置（先存清单再重注册，排除 Edge Stable）、WAM 账户注册表、凭据管理器、PasswordVault、**当前用户 SID** 的 DPAPI 主密钥、Windows Hello、NGC、事件日志 |
| 21 | M21 | WSL 发行版内个人数据 | 从注册表枚举发行版，删除 `~/.ssh`、`~/.aws`、`~/.git-credentials`、`~/.bash_history` 等 15 项目标，并清理 git 全局凭证配置 |

> **删除粒度（v2.3.0 未改变）**：M07 仍删除整个浏览器 `User Data`（含书签）、M15 仍清空整个 `~/.ssh`（含私钥）、M19 仍删除部分整目录。v2.3.0 只是把「会被删掉的内容」在确认页逐项列出来（见[确认页预览](#确认页预览v230)），**不保留**书签或 SSH 私钥；需要保留请自行备份。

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

- 查看脱敏摘要 `%ProgramData%\PersonalDataWipe\Logs\PersonalDataWipe_<时间戳>.summary.json`（核查后请删除）
- 只有显式加 `-Transcript` 才会额外生成同名 `.log`；正常结束后会对 transcript 再做一次脱敏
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

默认（不写 transcript）只生成脱敏结构化摘要 + 逐目标结果（两者同目录）：

```
%ProgramData%\PersonalDataWipe\Logs\PersonalDataWipe_<yyyyMMdd_HHmmss>.summary.json
%ProgramData%\PersonalDataWipe\Logs\PersonalDataWipe_<yyyyMMdd_HHmmss>.results.json   # v2.8.0 起
```

结果文件可用 `-ResultPath <path.json>` 指定位置；它含个人数据位置，默认脱敏，`-FullReport` 才写原始路径。

显式加 `-Transcript` 时，另生成同名 `.log`：

```
%ProgramData%\PersonalDataWipe\Logs\PersonalDataWipe_<yyyyMMdd_HHmmss>.log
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
- DryRun 报告与控制台使用同一脱敏口径，默认不输出真实用户名/机器名/绝对路径（`-FullReport` 例外）
- 同时写出 `*.summary.json`：版本、模式、模块级删除/计划/失败/跳过/耗时、错误表；内容同样脱敏

### `-Transcript`（默认关闭）与 `-NoTranscript`

transcript 从 v2.2.0 起**默认关闭**：默认只写脱敏结构化摘要，避免在磁盘留下完整控制台记录。需要完整控制台文本时显式开启：

```powershell
.\PersonalDataWipe.ps1 -Transcript
```

- `-Transcript` 开启 `Start-Transcript`，正常结束后对文件再做一次脱敏
- `-NoTranscript` 是兼容旧行为的显式关闭开关（默认即关闭）；两者同时使用会以退出码 4 中止
- `-DryRun` 永远不写 transcript

**强杀 / 断电边界**：`Start-Transcript` 的头部由 PowerShell 宿主直接写入，脚本只能在正常结束后二次脱敏；如果进程被强制结束（任务管理器结束进程、`Stop-Process -Force`）、断电、蓝屏或宿主未刷新文件，transcript 的头部/尾部可能保留原始用户名或机器名，且不会执行脱敏重写。此时请直接删除该 `.log` 文件；`.summary.json` 在正常结束时写入，强杀场景也可能缺失。任何日志/摘要都仍可能包含目标路径（已替换用户目录与 SID），核查后请自行删除。

---

## 退出码

| 退出码 | 含义 |
|---|---|
| 0 | 全部成功（或测试/DryRun/Doctor 扫描完成且无 FAIL） |
| 2 | 存在失败项（见日志错误表）；也包括主流程未处理的终止异常与 `-Doctor` 存在 FAIL |
| 3 | 用户取消、输入非 `Y`，或 stdin EOF / 非交互宿主下无法确认 |
| 4 | 前置检查失败（未提权、参数冲突、`-Modules` 为空、`-Doctor` 参数错误、ISE 无参运行等） |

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
- 祖先 junction（v2.4.0）：若目标的**父目录链**中存在 junction / 符号链接，删除会穿透到链接目标，因此该目标会被拒绝删除并计入失败；确认页同步标记 `[ERROR]`
- Appx 重置会先保存 `AppxManifest.xml` 副本再删除；v2.4.0 起为 fail-closed：清单副本保存失败时**不删除**包并计入失败；重注册失败同样显式报错（退出码 2），需从 Microsoft Store / winget 重新安装该应用
- 默认 Appx 清理名单已排除 `Microsoft.MicrosoftEdge.Stable`（该包通常不允许被移除）
- `Start-Transcript` 只能做事后脱敏；强制结束进程/断电时头部可能保留原始用户名或机器名（见“日志位置与脱敏”的边界说明）；v2.2.0 起默认不生成 transcript
- M04 会在真实运行前把当前会话的 PSReadLine 切换为 `SaveNothing`，阻止会话退出时把 `ConsoleHost_history.txt` 写回；但 Windows Terminal / Snip & Sketch 会在关闭窗口时重建 `LocalState`，建议**先关闭所有终端窗口，再单独跑一次 `-Modules M04`**
- 事件日志清理（M20.8）已移到所有模块、`-SecureErase`、`-IncludeVss` 之后执行；清除动作本身仍会写入 1102/104 事件
- NgcSvc 停止前会保存原状态，删除后按原状态恢复；若原本为停止/禁用，不会被重新启动
- 覆盖缺口（下一批）：M07 仍删除整个浏览器 `User Data`（含书签）、M15 仍清空整个 `~/.ssh`（含私钥）、M19 仍删除部分整目录；`Prefetch` / `Timeline(ActivitiesCache)` / `InputPersonalization` 尚未纳入（`C:\Windows\Prefetch` 受路径守卫限制），见 VERSION 2.2.0 记录
- v2.3.0 补充：上述整目录目标已在确认页逐项展开（只读显示），删除粒度本身未改变

---

## 2.9.0 修复摘要

v2.9.0（第 4 轮修复 A：结果可信度）修正「枚举/显示/计数/记录」四处口径不一致。**删除集合、删除顺序与退出码 `0/2/3/4` 契约不变**。

1. **枚举与显示解耦**：`-PreviewLimit` 只限制确认页/控制台显示行数，不再截断 `-DryRun` / `-TestMode` 的计划与结果枚举；两者默认完整枚举。新增 `-MaxScanEntries`（默认 `0` = 不限），只有显式设置才限制扫描。
2. **截断可对账**：一旦 `-MaxScanEntries` 截断，结果文件写 `PlanHashTruncated: true`、`PlanHashComparable: false`、`Unenumerated: N`（被截断的枚举处数，每处至少 1 项未枚举），不再承诺与完整计划对账。
3. **结果截断保护**：`-MaxReportTargets` 截断时优先保留 `failed` / `blocked` / `skipped` / `protected` / `out-of-scope` / `not-found` / `planned`，只截断 `deleted`；失败行永不截断。新增 `OmittedByStatus` / `OmittedByModule`，`Summary` / `Modules` 仍按全量统计；`-MaxReportTargets 0` 表示不限。
4. **单一计数源**：`Summary`、`LegacyStats`、退出码全部由逐目标结果派生；`Add-ErrorItem` 的非目标错误进入 `Errors[]`，并计入 `Summary.Errors` / `Summary.Failed`，不再出现「有失败计数、无明细」。
5. **服务单行**：服务「停止 + 恢复」只记一条目标（`Action: service`）：成功恢复记一条 `deleted`，原本非 Running 记 `skipped`，停止/恢复失败记 `failed`；不再记两条 `deleted`。
6. **补漏记 / 错记**：PasswordVault、剪贴板、IE `Identity`、进程终止、回收站 scope-excluded、cipher、vssadmin、WSL、事件日志都有结果行；DryRun / TestMode 与真实运行使用同一套状态词表。
7. **进程 fail-closed**：进程在超时内未退出时，本模块后续删除一律跳过并写 `blocked`（`ErrorCode: process-blocked`），下一模块开始前复位；不会在进程未退出时继续删。
8. **DryRun 结果**：计划目标带 `Stage`；只写 `planned` 与只读观测状态，不出现 `deleted` / `failed` / `blocked`；`-DryRun` 默认不落盘 results 文件，只有显式 `-ResultPath` 或 `-ReportPath`（同目录 `<报告名>.results.json`）才写。
9. **测试与发布**：Pester 覆盖 `-PreviewLimit 1` 完整枚举、`-MaxScanEntries` 不可对账、截断保留失败行、Summary/LegacyStats/退出码三方一致、服务单行、vault/剪贴板/进程/回收站记录、blocked fail-closed、DryRun Stage；Windows CI 增加 results.json 结构与对账断言。版本升至 `2.9.0`。

### 升级注意（2.9.0）

- `-PreviewLimit` 语义变更：不再限制枚举，只限制显示。需要控制扫描成本请显式 `-MaxScanEntries <n>`，并注意结果文件会标记 `PlanHashComparable: false`。
- `-DryRun` 默认不再写 `*.results.json`；需要留存请加 `-ResultPath`，或加 `-ReportPath`（结果写到同目录 `<报告名>.results.json`）。
- `-MaxReportTargets 0` 现在表示不限；默认仍为 `5000`。截断只影响 `deleted` 明细，失败行始终保留。
- 结果文件新增 `PlanHashTruncated` / `PlanHashComparable` / `Unenumerated` / `OmittedByStatus` / `OmittedByModule` / `Errors`，目标行新增 `Action`；`SchemaVersion` 仍为 `personaldatawipe.results/v1`（向后兼容的新增字段）。

---

## 2.8.0 修复摘要

v2.8.0（第 3 轮修复 F）新增 **逐目标结构化结果 `personaldatawipe.results/v1`**：每次运行不仅给计数，还为**每个实际处理的目标**留下 `TargetId` / 状态 / 原因 / 耗时，为对账与「只重试失败项」打基础。删除集合、删除顺序与退出码 `0/2/3/4` 契约不变。

1. **逐目标结果**：每个目标记录 `TargetId` / `PlanHash` / `Stage` / `Module` / `Unit` / `Path` / `Status` / `Reason` / `ErrorCode` / `Bytes` / `DurationMs` / `Attempt` / `Sensitive`。
2. **稳定 TargetId**：`module|unit|normalized_path` 的 SHA256 前 12 位；重复身份追加 `-2` / `-3`，跨运行可重算。
3. **PlanHash**：版本 + 作用域开关 + 选中模块 + 排序后的目标身份 的 SHA256 前 16 位；计划变化必然改变指纹。
4. **全路径接入**：`Remove-PathSafe`、`Remove-RegistryKey`、`Remove-PathWildcard`、`Remove-ItemProperty`（IE Identity）、`Invoke-NativeCommand`（wevtutil / cmdkey / reg / cipher / vssadmin）、服务停止与恢复、Appx 重置、WSL 都有明确状态：成功 / 跳过 / 失败 / 受保护 / 作用域外 / 不存在。
5. **结果文件**：默认与结构化摘要同目录的 `*.results.json`；新增 `-ResultPath`（必须 `.json`）；首部 `Warning` 提示含个人数据；默认脱敏，`-FullReport` 才写原始路径。
6. **DryRun**：结果文件只写 `planned` 与只读观测状态，**不产生 `deleted` / `failed`**。
7. **控制台**：按模块汇总 + 失败项打印 `TargetId` + 脱敏路径 + 原因；退出码仍按 `0/2/3/4` 契约。
8. **测试与发布**：Pester 覆盖 TargetId 稳定性、PlanHash 变化、状态全覆盖、脱敏与 `-FullReport`、DryRun planned、结果与计数一致、删除路径/顺序不变；版本升至 `2.8.0`，CI 5.1/7 全绿后打 annotated tag `v2.8.0` 并创建 Release。

### 升级注意（2.8.0）

- 新增 `*.results.json`：真实运行会写一个新的结果文件（与 `*.summary.json` 同目录）。它含个人数据位置，默认脱敏，仍请勿外发。
- `-FullReport` 语义扩展：不再限制「仅 `-DryRun`」，现在同时作用于 DryRun 计划报告与结果文件；`-Doctor` 与 `-FullReport` / `-ResultPath` 组合仍以退出码 `4` 中止。
- 新增 `-ResultPath` 必须是 `.json`，否则退出码 `4`；相对路径会先归一为绝对路径。
- 结果文件的 `Summary` 是从逐目标记录推导的状态计数，`LegacyStats` 保留旧的 `Stats` 口径，便于对照；两者在纯路径/注册表场景下应当一致。
- 删除范围、删除顺序、`*.summary.json` 结构均未改变。

---

## 2.7.0 修复摘要

v2.7.0（第 3 轮修复 E）新增 **`-Doctor` 只读体检**：只做前置条件检查并退出，**不删除文件/注册表、不停服务、不杀进程、不写 transcript、不进入删除流程**；删除集合、删除顺序、退出码 `0/2/3/4` 契约与 DryRun 报告结构保持不变。

1. **8 项检查**：PowerShell 版本/edition、管理员权限、执行策略与 MOTW/`Zone.Identifier`、日志/报告路径可写（可创建目录）、系统盘剩余空间、用户目录/Known Folder 重定向与目标根 junction/链接汇总、相关服务状态（只读）、OS build/长路径支持。
2. **PASS/WARN/FAIL**：每项输出实际值、期望值/建议、是否阻断真实清理；汇总 `PASS/WARN/FAIL` 与阻断项数。全 PASS/WARN 退出码 `0`，存在 FAIL 退出码 `2`，参数错误仍为 `4`。
3. **报告导出**：`-Doctor -ReportPath` 支持 JSON/文本，默认与日志同口径脱敏；与 `-DryRun` 组合时 Doctor 报告写入同名 `.doctor` 文件，`-ReportPath` 仍为 DryRun 计划报告。
4. **与 DryRun 组合**：先输出 Doctor，再输出 DryRun 计划摘要；Doctor 不改变 DryRun 零副作用语义，存在 FAIL 时最终退出码为 `2` 但不中断只读枚举。
5. **ISE**：显式 `-Doctor` 允许在 ISE 中运行；无参数 ISE 执行仍拒绝（退出码 `4`）。
6. **不做**：不自动修复、不自动提权、不修改执行策略、不解除 MOTW、不检查/修改 Defender/UAC/防火墙、不联网。
7. **测试与 CI**：Pester 覆盖每项 PASS/WARN/FAIL 分支、退出码、无删除/无服务操作、ISE 显式 Doctor、`-Doctor -DryRun` 与报告脱敏；Windows `smoke` 增加 Doctor smoke（8 项检查、脱敏报告、退出码 0/4）。
8. **版本与发布**：版本升至 `2.7.0`，更新 README/VERSION/`SHA256SUMS.txt`；CI 5.1/7 全绿后打 annotated tag `v2.7.0` 并创建 Release。

### 升级注意（2.7.0）

- `-Doctor` 是新增只读开关，不影响现有调用；不传 `-Doctor` 时行为与 v2.6.0 完全一致。
- `-Doctor -ReportPath` 的报告结构与 `-DryRun` 计划报告不同（`Doctor.Summary` / `Doctor.Checks`）；解析方请按 `Tool` / `Mode` 区分。
- `-Doctor` 单独运行且未提权时，管理员检查为 FAIL，退出码 `2`；只读环境核对请用 `-Doctor -DryRun`。
- 检查 4 会创建并删除探针文件/空目录，这是 Doctor 唯一的写操作；不写 transcript、不写日志。

---

## 2.6.0 修复摘要

v2.6.0（第 3 轮修复 D）只改**确认页与展示元数据**：可读性、分组、风险标签、R/V 真实路径与对账文案；**不改删除路径、删除顺序、整目录粒度、退出码或默认作用域**。Pester 5.1 / 7、语法解析、发布闸门与 `SHA256SUMS.txt` 校验保持。

1. **删除单位标签**：`WipePlanCatalog` 每条条目新增 `Unit`（`整目录` / `逐项` / `单文件` / `注册表键` / `注册表值` / `服务` / `命令` / `通配符`），确认页每个目标行显示 `[单位]`；单位与实际删除语义一致，不由路径字符串或类型猜测。
2. **Stage 分组**：每条条目新增稳定 `Group`（`临时文件` / `浏览器` / `远程与凭据` / `开发工具` / `系统与日志` / `应用与包`）。确认页按 Stage 分组、组内保留模块 ID 与顺序；Stage **只影响展示**，执行顺序仍为 M01 → M21。
3. **风险标签**：每条条目新增 `Risk`（`敏感` / `不可恢复` / `需管理员` / `常规`），模块头显示标签并集（无特殊风险时显式 `[常规]`）；运行时状态补充 `[链接]` / `[作用域外]` / `[受保护]` / `[未枚举]` / `[截断]`。全部由目录元数据或计划项状态驱动。
4. **R / V 交互式真实路径**：默认仍脱敏；Y/N 提示处支持 `R` 切换当前屏幕真实路径、`V <序号>` 查看单项真实路径。两者只影响当前屏幕，不修改计划对象、不写摘要/报告/日志；真实路径输出绕过 transcript。`-FullPreview` 仍直接显示原始路径；`-Yes` / `-NonInteractive` 只打印汇总与标签，不提示、不泄露真实路径。
5. **对账文案**：页尾明确「本页列出 M 项目标，未列出的 K 项也会一并删除」；`[截断]` 项给出剩余数量，`[未枚举]` 项提示 `-FullPreview`；页首汇总同时给出 Stage 数、模块数、目标数与敏感项数。
6. **测试**：新增目录元数据覆盖（每条都有 Unit/Group/Risk）、单位语义映射、Stage 分组顺序、风险标签、R/V 只影响屏幕、默认脱敏、`-Yes` 不提示、`[截断]`/`[未枚举]` 等用例；现有 Golden / Plan / Privacy 删除路径与顺序回归不变。
7. **版本与发布**：版本升至 `2.6.0`，更新 README 示例、VERSION 历史与 `SHA256SUMS.txt`；CI 5.1 / 7 全绿后打 annotated tag `v2.6.0` 并创建 Release。

### 升级注意（2.6.0）

- 确认页输出变长（新增单位、Stage 标题、风险标签、对账行），但删除集合与顺序不变；不需要修改任何调用参数。
- `R` / `V` 仅用于交互式核对，不是新的删除参数；`-Yes` / `-NonInteractive` 行为保持“跳过确认、只看汇总”。
- 如果依赖旧版确认页文案做解析，请以 `*.summary.json` / `-ReportPath` 报告为准；报告结构未变。

---

## 2.5.1 修复摘要

v2.5.1（第 3 轮修复 C）只改**测试真实性与 CI 可信度**，**不改删除逻辑、不扩大删除范围、不改退出码契约**；脚本仅新增一个可选参数（见第 3 条）。

1. **Golden 测试不再“掏空”**：删除原先全局 `Mock Test-Path { $false }` 的做法。现在按 `WipePlanCatalog` 为 21 个模块逐个播种一份“真实存在”的假文件系统 / 假注册表（临时目录、测试注册表键模型），模块的 `Test-Path` / `Get-Item` / `Get-ChildItem` / `Get-ItemProperty` 只对命中的目标返回结果；断言目录里的每个静态目标都被发现并交给对应删除原语，mock 原语不再自增统计，统计只来自模块自身逻辑。
2. **补齐行为测试**：`Remove-PathWildcard`（有匹配 / 无匹配 / 枚举失败 / 非法模式）、删除重试（首次失败第二次成功、超过 3 次）、`Invoke-NativeCommand`（退出码 0 / 非 0 / 异常 / 复位 `LASTEXITCODE` / 超时）、服务停止失败与按原状态恢复、Appx 清单不可用 / 重注册失败 / 删除后清单消失 / 测试模式 planned。
3. **`Invoke-NativeCommand` 新增可选 `-TimeoutSeconds`**（默认 `0` = 不限制，既有调用行为不变）：超时后在后台作业中终止并返回 `Code = -2`，避免 `wevtutil` / `wsl` / `cmdkey` 卡死整轮清理。内部 `Clear-WipeRecycleBin` / `Invoke-M02RecycleBin` 新增可选 `-Shell` 用于测试注入假 COM（默认 `$null` → 真实 `Shell.Application`）。
4. **计划目录双向一致（AST）**：从模块源码 AST 提取删除目标，覆盖 `@(...) | ForEach-Object { Remove-* -Path $_ }` 数组风格、`Join-Path`（Steam）、通配符、`Remove-RegistryKey` 与 `Remove-ItemProperty` 注册表值；同时做「目录 → 模块」与「模块 → 目录」双向断言，要求静态条目 100% 对齐。`dynamic` 条目必须在测试中显式登记并具备模块存在性锚点（不再是“跳过就算过”），共提取并核对 300+ 条静态目标。
5. **Windows `-DryRun` smoke**：`windows-latest` 上创建 sentinel 文件与注册表值，执行 `-DryRun -NonInteractive -Yes -Modules M01,M03`，断言 sentinel 未删、未写 transcript、报告 JSON 生成、退出码为 0，且控制台含计划摘要；再执行 `-Modules ""` 断言退出码为 4。该作业与 Pester、发布闸门同为 Release 的前置依赖。
6. **CI 缓存**：Pester 模块按 PowerShell 5.1 / 7 分别缓存（缓存键含 shell 与固定 Pester 版本），命中时跳过联网安装；缓存未命中或模块不可用时回退安装，安装失败直接失败，不会假绿。发布闸门与 `SHA256SUMS.txt` 校验保持不变。

### 升级注意（2.5.1）

- 与 2.5.0 相比**没有任何面向使用者的行为变化**：参数、删除集合、删除顺序、退出码、DryRun 报告结构均一致。
- v2.5.0 的 tag 指向 `738c327`，其后 main 上还有一个 docs 提交；v2.5.1 从最新 main 发布，tag 与 HEAD 对齐，便于校验和与 Release 资产一一对应。
- 新增的 `-TimeoutSeconds` 只有显式传参时才生效，默认不限制，不影响现有调用。

---

## 2.5.0 修复摘要

v2.5.0（第 3 轮修复 B）聚焦「预览成本与输出口径」，**不改变删除集合**（真实运行的枚举与删除路径/顺序未变）。

1. **`-PreviewLimit` 真正限制枚举**：`children` 目标（`%TEMP%`、`~/.ssh`、`%APPDATA%\PremiumSoft` 等）改为按上限提前停止（只读 `N+1` 条判断是否还有剩余），不再先 `Get-ChildItem` 全量读入内存再截断；`-FullPreview` 才做完整递归。
2. **避免重复枚举**：计划一次运行只生成一次（`$script:LastPlan`），目录枚举结果进入缓存；`-DryRun` / `-TestMode` 的模块枚举复用同一份结果，不再对同一目录二次全量枚举。真实运行仍完整枚举，删除路径与顺序完全不变。
3. **消除 O(N²)**：`DryRunTargets` 与计划 `$items` 改用 `List[object]`；`Get-DryRunModuleSummary` 改为单次遍历，控制台与报告复用同一份汇总。
4. **输出口径统一**：统一为「计划 N 项 / 已展开 M 项 / 未展开 K 项」，提前停止时写「至少 N 项 … 其余未枚举」；类型与状态分项只统计已展开项且求和等于 `M`；DryRun 的「计划（预览口径）」与「实际只读枚举（模块口径）」分两行标注。
5. **`-Yes` / `-NonInteractive` 不展开**：只显示计划路径与「内容未展开」，不逐子目录计数；DryRun 报告同样遵守，除非 `-FullPreview`。
6. **统计修正**：服务停止失败不再双计（`Stop-ServiceTracked` 只记上下文，`Test-ServiceStopped` 统一判定一次）；`cipher` / `vssadmin` 以 `OPT` 行进入模块汇总表；删除死代码 `Get-WipePlanStatusMarker`。

### 升级注意（2.5.0）

- 确认页与 DryRun 的数字会变：大目录不再给出「精确总数」，而是「至少 N 项 / 其余未枚举」。这是为不再全量枚举付出的可观测性代价，需要精确清单时加 `-FullPreview`。
- `-Yes` / `-NonInteractive` 的确认页现在是真正的「汇总」（只有路径与条数），比旧版更短。
- 删除范围、删除顺序、退出码契约均未改变；`-DryRun` 报告结构保持兼容（`Summary` / `Modules` / `Targets` 字段不变）。

---

## 2.4.0 修复摘要

v2.4.0（第 3 轮修复 A）针对删除安全边界与确认页真实性做了 5 项修复，**不扩大删除范围**。

1. **祖先 junction 穿透**：删除前逐级检查目标的祖先目录；只要任一祖先是 junction / 符号链接，就拒绝删除该目标（`[REJECT]`，计入失败），确认页对应目标标记 `[ERROR]`。此前只检查目标本身，父目录是链接时递归删除会穿透到链接目标。
2. **确认页漏报**：M20.4 Appx 改为按实际包逐项列出（`-AllUsers` 下标记 `[SCOPE]`，与实际阻止行为一致）；M20.5 展开当前已加载的 HKU SID，并补报 `HKCU\...\Internet Explorer\Main\Identity` 注册表值；M16 补报 Steam `config`、`steamapps\loginusers.vdf` 与 `ssfn*`。
3. **Appx fail-closed**：删除前必须成功保存**非空**的 `AppxManifest.xml` 副本；暂存目录不可用或保存失败时，跳过所有 Appx 重置并计入失败，不再退回“仅依赖安装目录清单”的删除路径。
4. **截断 / 错误可见**：目录、通配符、Appx、HKU 枚举失败统一标记 `[ERROR]`，不再伪装成“空目录 / 无匹配”；预览截断区中的 `[ERROR]` / `[ADMIN]` 强制显示，并统计失败、作用域外与未做存在性检查的条数。
5. **HKU .DEFAULT**：默认仍不处理（需 `-AllUsers`）；新增存在性检查与提权检查，`reg.exe` 退出码 0 / 1 / 其他分别记录为成功 / 跳过 / 失败，不再静默。

### 升级注意（2.4.0）

- 如果目标目录的**祖先**被重定向为 junction（例如部分 Known Folder Move / 手动链接场景），该目标会被拒绝删除并计入失败；请先确认链接指向，再决定是否手工处理。
- Appx 重置现在严格 fail-closed：清单副本保存失败时宁可不删，退出码会变为 2（存在失败项）。
- 确认页会多做少量只读枚举（`Get-AppxPackage`、`HKU` SID、SteamPath），不会删除、写注册表、停服务或杀进程。

---

## 2.3.0 修复摘要

v2.3.0（C 批）聚焦「删除前可见性」：保持现有整目录删除范围不变，只在确认环节逐项列出会被删掉的内容。

1. **统一计划枚举**：新增 `Get-WipePlan`，按已解析作用域、`-Modules` / `-Exclude`、TestMode/DryRun 生成目标列表（模块 / 路径 / 动作 / 类型 / 大小 / 目录顶层条目数），确认页与 `-DryRun` 共用；Pester 一致性用例防止预览与实现漂移。
2. **确认页**：新增 `Show-WipeConfirmationPreview`，在 Y/N 之前按模块分组打印，每个目标显示路径、类型、大小/条目数、状态标记（`[PLAN]` / `[LINK]` / `[SCOPE]` / `[PROTECT]` / `[ADMIN]` / `[MISSING]` / `[ERROR]`）。
3. **M07 / M15 / M19 展开**：浏览器 `User Data`、`~/.ssh`、开发工具整目录目标展开顶层内容逐项列出（文件名/子目录名、类型、大小；子目录给条目数）；链接只显示链接本身并标记不跟随。
4. **大目录控制**：新增 `-PreviewLimit`（默认 50，每个模块的打印行数上限）与 `-FullPreview`（不限条数）；超出打印「其余 N 项，使用 -FullPreview 查看」。
5. **脱敏边界**：控制台默认与日志同一脱敏口径；只有 `-FullPreview` 显示原始路径。
6. **交互规则**：交互式默认先显示完整预览再询问 Y/N；`-Yes` / `-NonInteractive` 不询问但仍打印按模块汇总（`-FullPreview` 可展开）；`-DryRun` 复用同一计划且保持零副作用。
7. **安全契约**：预览阶段不删除、不改注册表、不停服务、不杀进程；单个目标枚举失败标记 `[ERROR]` 并计入统计，不中断整个预览。
8. **未改变**：M07/M15/M19 仍是整目录删除，不新增保留书签/SSH 私钥的行为。

### 升级注意（2.3.0）

- 真实运行会多出一段确认页输出；这是只读展示，不改变删除范围与顺序
- 确认页默认脱敏；需要对照真实路径时加 `-FullPreview`，并注意不要外发
- 脚本化调用若解析控制台输出，请以 `[PLAN]` / `[MISSING]` 等标记行为准；`-Yes` 模式只输出按模块汇总

---

## 2.2.0 修复摘要

v2.2.0 聚焦「测试真实性、DryRun 隐私、发布闸门、日志与事件顺序」，默认删除集合不变（事件日志时机、NgcSvc 恢复语义除外）。

1. **测试真实性**：新增 golden 测试真正调用 21 个 `Invoke-Mxx`（文件/注册表/服务/进程/Appx/WSL 全部 mock），断言每个模块被执行、执行顺序、统计与退出码一致；补齐进程 kill/等待超时/拒绝退出、服务停止失败与恢复、事件日志、WSL、Appx 路径。
2. **DryRun 隐私**：报告与控制台使用与日志一致的脱敏口径（用户名/SID/用户目录/机器名）；新增 `-FullReport` 保留原始路径并在报告首行提示含个人数据。
3. **DryRun 体积护栏**：新增 `-MaxReportTargets`（默认 5000），超出写入 `Truncated/Omitted`；控制台改为按模块聚合 + 最多 3 条脱敏样例。
4. **DryRun 状态校验**：`Add-DryRunTarget` 只接受四种状态，未知状态直接报错，避免汇总静默丢行。
5. **transcript 默认关闭**：默认只写脱敏 `*.summary.json`；新增 `-Transcript` 显式开启并保留脱敏 transcript；`-NoTranscript` 兼容保留。
6. **事件日志收尾**：M20.8 从 M20 内部抽为收尾步骤，在所有模块、`-SecureErase`、`-IncludeVss` 之后执行，避免清理后又被写入；失败与 200 条上限未清理项计入统计。
7. **系统服务**：NgcSvc 与 M20.5 对齐——停止前保存原状态、校验确实停止后再删 NGC 容器、结束后按原状态恢复，失败计入 `Failed`。
8. **M04 历史写回**：真实运行前把 PSReadLine 切换为 `SaveNothing`，阻止当前会话退出时把历史文件写回。
9. **发布闸门**：CI 校验 tag ↔ VERSION ↔ 脚本常量 ↔ README 版本/发布日期；Release 前执行 `sha256sum -c`；新增 `.gitattributes` 固定 LF 与编码。

### 升级注意（2.2.0）

- 默认不再生成 `.log` transcript；需要完整控制台记录请显式加 `-Transcript`
- DryRun 报告默认脱敏；需要原始路径时显式加 `-FullReport`，且不要外发该报告
- 事件日志现在在全部模块与可选擦除之后清理，日志行序与 M20.8 统计归属会变化
- NgcSvc 原本为停止/禁用时不会再被启动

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
- **模块 golden（v2.5.1 重写）**：真正调用 21 个 `Invoke-Mxx`，按 `WipePlanCatalog` 为每个模块播种“真实存在”的假文件系统 / 假注册表（临时目录、测试注册表键模型），模块的 `Test-Path` / `Get-Item` / `Get-ChildItem` / `Get-ItemProperty` 只对命中目标返回结果；断言目录中每个静态目标都被发现并交给删除原语、`Stats.Failed = 0`、mock 原语不自增统计，并额外断言 18 个数据模块合计覆盖 300+ 条静态目标。回收站用注入的假 `Shell.Application` 验证条目发现，M20 在测试模式验证计划目标与“不写 HKCU 注册表”，M21 验证 15 项计划 / 16 项 DryRun 目标
- **行为分支**：`Remove-PathWildcard`（有匹配 / 无匹配 / 枚举失败 / 非法模式）、删除重试（首次失败第二次成功、超过 3 次）、进程 kill / 等待超时 / 拒绝退出，服务停止失败与按原状态恢复，事件日志成功/失败/上限，`Invoke-NativeCommand`（退出码 0 / 非 0 / 异常 / `LASTEXITCODE` 复位 / `-TimeoutSeconds` 超时），WSL 探测/删除/复检，Appx 重置状态接线与清单失败路径
- `-DryRun` 目标记录、四种状态、默认脱敏、`-FullReport`、`-MaxReportTargets` 截断、JSON/文本报告
- **确认页计划枚举**：M07/M15/M19 顶层展开（文件大小、子目录条目数）、链接不跟随、`-PreviewLimit` 提前停止、`-FullPreview` 完整枚举与原始路径、默认脱敏、`-Yes` 汇总、DryRun 零副作用、枚举失败不中断
- **计划目录双向一致（v2.5.1，AST）**：从模块源码 AST 提取删除目标，覆盖 `@(...) | ForEach-Object { Remove-* -Path $_ }` 数组风格、`Join-Path`（Steam `config` / `loginusers.vdf` / `ssfn*`）、通配符、`Remove-RegistryKey` 与 `Remove-ItemProperty` 注册表值；同时断言「目录 → 模块」与「模块 → 目录」，静态条目必须 100% 对齐；`dynamic` 条目显式登记并要求模块存在性锚点
- **确认页补报（v2.4.0）**：Appx 按实际包逐项、HKU SID 展开、IE `Identity` 值、Steam `loginusers.vdf` / `ssfn*`；截断区 `[ERROR]` / `[ADMIN]` 强制显示
- **预览成本与口径（v2.5.0）**：5000 条大目录的提前停止计数、`-FullPreview` 完整枚举、汇总模式不展开、计划只生成一次（DryRun 复用同一份枚举）、`List[object]` 顺序/统计、类型与状态分项求和、`Get-DryRunModuleSummary` 单次遍历
- transcript 默认关闭、`-Transcript` 显式开启、与 `-NoTranscript`/`-DryRun` 的组合规则
- 日志路径候选、脱敏函数与结构化摘要
- 退出码与统计口径（Planned / Deleted / Failed / Skipped），以及 `Start-PersonalDataWipe` 的 0 / 2 / 4 收敛与 EOF 取消（3）
- Appx 多用户边界（禁止 `Remove-AppxPackage -AllUsers`）、清单保存顺序与重注册失败、清单保存失败时 fail-closed 不删除
- 安全递归删除（含 Windows 临时目录 junction 集成测试；无权限自动 skip）、祖先 junction 拒绝删除、`HKU\.DEFAULT` 状态判定
- `cipher /w` 盘符作用域、`-Modules` 顺序与空值、ISE 守卫、`-LogPath` 归一化、失败统计
- 入口守卫、`$MyInvocation.InvocationName` 在 `-File` 与 dot-source 下的行为
- **Doctor（v2.7.0）**：8 项检查各自的 PASS/WARN/FAIL 分支、汇总与退出码（0/2）、`-Doctor` 不删除/不停服务/不杀进程/不写 transcript、ISE 显式 `-Doctor`、`-Doctor -DryRun` 先体检后计划摘要、Doctor JSON/文本报告默认脱敏
- 静态红线（`Remove-Item` / `Stop-Process` 只出现在辅助函数内、无网络调用、文件树不用 `Remove-Item -Recurse`）
- 版本号与发布日期一致性（脚本 `$script:Version` / `$script:BuildDate` 为唯一真相源）

本地运行（Windows PowerShell 5.1 或 PowerShell 7）：

```powershell
Install-Module Pester -MinimumVersion 5.5.0 -Force -Scope CurrentUser
Import-Module Pester
Invoke-Pester ./tests
```

CI：`.github/workflows/ci.yml` 在 `windows-latest` 上使用 `powershell`（5.1）与 `pwsh`（7）矩阵，分别执行语法解析与 Pester 5。Pester 模块按 PowerShell 版本分别缓存（缓存键含 shell 与固定 Pester 版本），命中时跳过联网安装，未命中/缓存不可用时回退 `Install-Module`，安装失败会让作业失败（不会假绿）。**CI 的 Pester 只做解析、dot-source 与 mock 测试，不执行真实清理**。

Windows smoke（`smoke` 作业，同样在 `windows-latest`）：

1. 在 `%TEMP%` 创建 sentinel 文件、在 `HKCU:\Software\PersonalDataWipeSmoke` 创建 sentinel 注册表值；
2. 执行 `.\PersonalDataWipe.ps1 -DryRun -NonInteractive -Yes -Modules M01,M03 -PreviewLimit 5 -ReportPath <temp>\dryrun.json`，断言：sentinel 文件与注册表值都还在、没有 transcript / 日志文件、报告 JSON 生成且含 `Summary`、退出码为 0、控制台输出含 `DRY-RUN` 与计划摘要；
3. 再执行 `.\PersonalDataWipe.ps1 -Modules ""`，断言退出码为 4（模块选择为空）；
4. 执行 `.\PersonalDataWipe.ps1 -Doctor -NonInteractive -ReportPath <temp>\doctor.json`，断言：sentinel 仍在、退出码为 0、控制台含 Doctor 标题 / `[PASS]` / 汇总、报告含 `Doctor.Checks` 且至少 8 项、报告默认脱敏、`-PreviewLimit 0` 退出码为 4。

smoke 只做只读枚举与 Doctor 体检，不删除任何真实数据。

发布闸门（任何 push / PR 都会运行）：

- `.github/scripts/verify-release.ps1` 校验 **脚本 `$script:Version` ↔ VERSION ↔ README 版本行 ↔ README 发布日期**；tag 推送时额外校验 **tag 名 ↔ 脚本版本**
- 换行/编码门禁：脚本/文档必须是 **LF**，`PersonalDataWipe.ps1` 必须带 UTF-8 BOM（`.gitattributes` 固定）
- `checksums` 作业生成 `SHA256SUMS.txt` 后立即执行 `sha256sum -c` 自校验
- `release` 作业依赖 `release-gate`、`checksums` 与 Windows `smoke`，上传前再次 `sha256sum -c`，并校验仓库中提交的 `SHA256SUMS.txt` 与本次构建一致；**闸门不通过不会上传资产**

发布产物：

- `SHA256SUMS.txt` 覆盖 `PersonalDataWipe.ps1`、`README.md`、`VERSION`、`LICENSE`（仓库中提交一份，Release 资产使用 CI 生成的一份）
- tag `v*` 触发 Release（非 draft、非 prerelease），自动上传 `SHA256SUMS.txt` 与脚本/文档/许可证
- 校验方法（Windows PowerShell）：

```powershell
Get-FileHash .\PersonalDataWipe.ps1 -Algorithm SHA256
Get-Content .\SHA256SUMS.txt
# 或 Linux/macOS：sha256sum -c SHA256SUMS.txt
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

A: 用 `-DryRun`。它不会删除/写注册表/停服务/杀进程/启动 WSL，输出按模块聚合的 `would-delete / skipped / requires-admin / scope-excluded` 汇总；加 `-ReportPath .\wipe-plan.json` 可导出计划（默认已脱敏，超过 `-MaxReportTargets` 会截断并标记）。

### Q: 怎么先确认这台机器能不能跑？

A: 用 `-Doctor`。它只做 8 项前置体检（PowerShell、管理员、执行策略/MOTW、日志/报告路径、磁盘、用户目录/junction、服务、OS build/长路径），输出 `PASS/WARN/FAIL` 后退出，不删除、不停服务、不杀进程、不写 transcript。全 PASS/WARN 退出码 `0`，存在 FAIL 退出码 `2`；加 `-ReportPath .\doctor.json` 可导出脱敏报告。`-Doctor -DryRun` 会先体检再给计划摘要。

### Q: 日志里会不会泄露用户名或路径？

A: 默认不生成 transcript，只写脱敏 `*.summary.json`；DryRun 报告/控制台同样对用户名、SID、用户目录、机器名做脱敏（`<USER>` / `<SID>` / `%USERPROFILE%` / `<HOST>`），凭据只记录数量。需要原始路径时显式 `-FullReport`，报告首行会提示含个人数据。`-Transcript` 的强杀/断电场景无法保证完全脱敏，详见“日志位置与脱敏”的边界说明。

### Q: 为什么默认没有 `.log` 文件了？

A: v2.2.0 起 transcript 默认关闭，只写脱敏结构化摘要，减少磁盘上的完整控制台记录。需要完整文本时加 `-Transcript`；`-NoTranscript` 仍可用于显式关闭。

### Q: 清完 PSReadLine 历史，关掉窗口怎么又出现了？

A: v2.2.0 已在真实运行前把当前会话切换为 `SaveNothing`，阻止会话退出时写回；Windows Terminal / Snip & Sketch 仍会在关闭窗口时重建 `LocalState`。建议关闭所有终端后，再单独执行一次 `.\PersonalDataWipe.ps1 -Modules M04`。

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

- 顶层 `param()` 声明全部参数（含 `-Doctor` / `-DryRun` / `-Modules` / `-Exclude` / `-Transcript` / `-NoTranscript` / `-ReportPath` / `-FullReport` / `-MaxReportTargets`）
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
| `Add-DryRunTarget` | DryRun 目标记录（模块/目标/动作/状态；状态白名单校验） |
| `Get-DryRunModuleSummary` | DryRun 按模块聚合（控制台只展示聚合 + 3 条脱敏样例） |
| `Export-WipeDryRunReport` | JSON/文本计划报告导出（默认脱敏、`-FullReport`、`-MaxReportTargets` 截断） |
| `Write-WipeSummaryFile` | 脱敏结构化摘要 |
| `Invoke-WipeEventLogCleanup` | 事件日志收尾（在所有模块与可选擦除之后执行） |
| `Remove-PathSafe` | 断言 + 目标/祖先 junction 防护 + 3 次重试删除 |
| `Remove-TreeSafe` | 安全递归删除（逐层 reparse point，链接只删链接本身） |
| `Get-WipeAncestorReparsePoint` | 检查祖先目录链是否含 junction / 符号链接（命中即拒绝删除） |
| `Get-WipeHkuDefaultStatus` | `HKU\.DEFAULT` 计划状态（默认排除 / 需管理员 / 不存在 / 可删） |
| `Get-WipeSecureEraseDrives` | `cipher /w` 目标盘符（系统盘 + 显式开关） |
| `Reset-WipeAppxPackage` | 保存清单（fail-closed）→ 移除 → 用清单重注册 → 复检 |
| `Get-WipeLogPathCandidatesSafe` | 日志候选目录过滤（`%PUBLIC%` 不在清理范围） |
| `Resolve-WipeLogPathInput` | `-LogPath` 归一化与边界校验 |
| `Resolve-WipeConfirmation` | 开始前确认判定（含 EOF / 非交互） |
| `Test-WipeDoctor*` / `Get-WipeDoctorChecks` | 8 项只读体检（PASS/WARN/FAIL；不删除、不停服务、不杀进程） |
| `Export-WipeDoctorReport` | Doctor JSON/文本报告导出（默认与日志同口径脱敏） |
| `Test-WipeEntryAllowed` | 入口守卫（ISE 无参执行拒绝；显式 `-Doctor` 放行） |
| `Remove-RegistryKey` | 注册表键删除（`-LiteralPath` 语义） |
| `Remove-PathWildcard` | 通配符删除（父目录先过断言） |
| `Stop-ProcessAndWait` | 进程终止并等待（测试模式 / 安全开关保护；kill / 超时 / 拒绝退出均有测试） |
| `Stop-ServiceTracked` / `Restore-ServiceState` | 服务停止前快照、按原状态恢复（M20.5 / M20.7 NgcSvc） |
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
