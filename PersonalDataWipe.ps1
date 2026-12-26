# ============================================
# PersonalDataWipe
# 适用系统：Windows 10 / Windows 11
# 用途：换电脑 / 退租 / 二手出售前，清理本机个人使用记录与凭证
#
# 安全声明：本脚本执行的是「逻辑删除」（Remove-Item / 注册表删除 / 应用级登出），
#           不是防取证级擦除。被删除的文件在 SSD（TRIM/Wear-Leveling）、
#           云同步端、卷影副本（VSS）、备份中可能仍然存在并可被恢复。
#           如需降低可恢复性，可显式使用 -SecureErase（cipher /w 空闲空间擦除，
#           best-effort，SSD 不保证）与 -IncludeVss（删除卷影副本）。
# ============================================

#Requires -Version 5.1

<#
.SYNOPSIS
    清理 Windows 本机个人数据（逻辑删除）。

.DESCRIPTION
    默认作用域：当前用户 profile + HKCU + 当前用户 Appx。
    其他用户、非系统盘、可移动盘、机器级（%ProgramData% / Program Files）目录
    必须分别使用 -AllUsers / -IncludeOtherDrives / -IncludeRemovable / -SystemWide 显式开启。

    测试模式（WIPE_TEST_MODE 环境变量或 -TestMode）：不删除任何文件、不写注册表、
    不停服务、不修改 Appx、不执行 cmdkey / wsl / git config / wevtutil 等副作用，
    也不终止任何进程。仅做只读枚举与计划输出。

.PARAMETER AllUsers
    清理其他用户的数据（HKEY_USERS 下其他 SID 的键、所有用户的回收站目录）。
    默认只处理当前用户。

.PARAMETER IncludeOtherDrives
    允许处理非系统盘上的目标（如 D:\Steam 等）。默认只处理系统盘。

.PARAMETER IncludeRemovable
    允许处理可移动盘（U 盘 / 移动硬盘）的回收站。默认跳过。

.PARAMETER SystemWide
    允许处理机器级目录（%ProgramData%、Program Files）。默认跳过并提示。

.PARAMETER SecureErase
    清理结束后对已启用磁盘执行 cipher /w 空闲空间擦除（best-effort，SSD 不保证）。

.PARAMETER IncludeVss
    删除卷影副本（vssadmin delete shadows）。需二次确认；测试模式跳过。

.PARAMETER NonInteractive
    不进行任何交互（不 Read-Host、不 pause、不使用 R/V）。必须同时指定 -Yes，否则直接退出。

.PARAMETER Yes
    跳过开始前的 Y/N 确认；只打印汇总与风险标签，不提示、不显示真实路径。

.PARAMETER TestMode
    强制进入测试模式（等价于 WIPE_TEST_MODE=1）。
    测试模式：零破坏性副作用扫描，保留兼容的 [TEST] 控制台输出与脱敏摘要；
    默认不启动 transcript。

.PARAMETER DryRun
    计划模式：零副作用枚举当前作用域内会处理的目标，输出
    模块/目标/动作/状态（would-delete / skipped / requires-admin / scope-excluded）
    与汇总。不启动 transcript、不写真实日志、不停止服务、不终止进程、
    不修改 Appx、不启动 WSL 发行版。可与 -TestMode 组合（组合时仍不写 transcript）。
    默认完整枚举（-PreviewLimit 只影响显示）；默认不落盘 *.results.json，
    仅在显式 -ResultPath 或 -ReportPath（同目录 <报告名>.results.json）时写出。

.PARAMETER Doctor
    只读前置体检：执行 8 项环境检查（PowerShell 版本/edition、管理员、执行策略与 MOTW、
    日志/报告路径、磁盘空间、用户目录/Known Folder/junction、服务状态、OS build/长路径），
    输出 PASS/WARN/FAIL 并退出。不删除文件/注册表、不停服务、不杀进程、不写 transcript、
    不进入删除流程；不要求 -Yes。可与 -DryRun 组合（先体检，再输出计划摘要）。

.PARAMETER ReportPath
    与 -DryRun 或 -Doctor 配合，把计划/体检结果导出为 JSON（扩展名 .json）或文本（其他扩展名）。
    报告含个人数据位置，请勿外发。

.PARAMETER Modules
    只执行指定模块，按模块 ID（M01）或完整名称匹配，逗号分隔或重复传参。
    默认执行全部 21 个模块。

.PARAMETER Exclude
    排除指定模块，按模块 ID 或完整名称匹配。排除优先于 -Modules。

.PARAMETER Transcript
    显式开启 Start-Transcript。默认不启动 transcript，只写入脱敏的结构化摘要
    （*.summary.json）；开启后的 transcript 在正常结束时会再次脱敏。

.PARAMETER NoTranscript
    兼容旧参数：强制不启动 transcript（默认行为）。与 -Transcript 同时使用时以本开关为准。

.PARAMETER FullReport
    在计划报告（-DryRun）与逐目标结果文件（*.results.json）中保留原始路径（含用户名/机器名），
    并在文件首部提示含个人数据。默认报告/结果/控制台使用与日志一致的脱敏口径。

.PARAMETER ResultPath
    逐目标结果文件（personaldatawipe.results/v1，JSON）的输出路径，扩展名必须是 .json。
    默认写到与结构化摘要同目录的 *.results.json；结果含个人数据位置，请勿外发。

.PARAMETER MaxReportTargets
    逐目标明细的最大条数（默认 5000，0 = 不限）：同时作用于 -DryRun 计划报告与
    *.results.json。截断时优先保留 failed / blocked / skipped / protected /
    out-of-scope / not-found / planned，只截断 deleted；失败行永不截断，并在
    报告中标记 Truncated、Omitted 及按模块/状态的省略计数。

.PARAMETER PreviewLimit
    只限制确认页/控制台每个模块最多打印的条目行数（默认 50），不参与 DryRun /
    TestMode 的计划与结果枚举。超出时打印「其余 N 项，使用 -FullPreview 查看」。
    如需限制扫描规模，请显式使用 -MaxScanEntries。

.PARAMETER MaxScanEntries
    显式限制每个目录/通配符/WSL 目标组的扫描条数（默认 0 = 不限）。
    只作用于计划/预览/TestMode 的只读枚举，不改变真实删除集合。
    一旦发生截断，结果文件的 PlanHashTruncated=true、PlanHashComparable=false，
    并写出 Unenumerated 计数（被截断的枚举处数，每处至少 1 项未枚举）。

.PARAMETER FullPreview
    确认页不限条数，并直接显示原始路径（含用户名/机器名）。默认预览按日志口径脱敏。
    交互式 Y/N 提示处也可临时按 R 切换真实路径、V <序号> 查看单项，均只影响当前屏幕。

.PARAMETER LogPath
    自定义日志路径。默认写入 %ProgramData%\PersonalDataWipe\Logs，
    无写权限时依次回退到 %PUBLIC%\PersonalDataWipe\Logs、临时目录。

.EXAMPLE
    .\PersonalDataWipe.ps1 -DryRun -ReportPath .\wipe-plan.json

.EXAMPLE
    .\PersonalDataWipe.ps1 -DryRun -Modules M01,M07 -Exclude M07

.EXAMPLE
    $env:WIPE_TEST_MODE='1'; .\PersonalDataWipe.ps1

.EXAMPLE
    .\PersonalDataWipe.ps1 -SystemWide -IncludeOtherDrives

.NOTES
    作者: Lendo527
    项目: https://github.com/Lendo527/PersonalDataWipe
#>

[CmdletBinding()]
param(
    [switch]$AllUsers,
    [switch]$IncludeOtherDrives,
    [switch]$IncludeRemovable,
    [switch]$SystemWide,
    [switch]$SecureErase,
    [switch]$IncludeVss,
    [switch]$NonInteractive,
    [switch]$Yes,
    [switch]$TestMode,
    [switch]$DryRun,
    [switch]$Doctor,
    [string]$ReportPath,
    [string[]]$Modules,
    [string[]]$Exclude,
    [switch]$Transcript,
    [switch]$NoTranscript,
    [switch]$FullReport,
    [int]$MaxReportTargets = 5000,
    [int]$PreviewLimit = 50,
    [int]$MaxScanEntries = 0,
    [switch]$FullPreview,
    [string]$LogPath,
    [string]$ResultPath
)

$ErrorActionPreference = "Continue"

# ========== 版本与常量 ==========
$script:Version = "2.9.0"
$script:BuildDate = "2026-12-26"
$script:ProcStopTimeoutSec = 10
$script:DeleteRetries = 3
$script:DeleteRetryDelayMs = 500
$script:RecycleBinNamespace = 0xA

# ========== 全局状态（dot-source 时也会初始化，保证纯函数/辅助函数可被测试）==========
$script:LogFile = $null
$script:LogPathOverride = $LogPath
$script:ErrorRecords = @()
$script:Stats = @{ Deleted = 0; Planned = 0; Failed = 0; Skipped = 0; ProcessesKilled = 0; LinksSkipped = 0 }
$script:ModuleStats = @{}
$script:OpCounter = 0
$script:TestMode = $false
$script:TestModeExplicit = $false
$script:DryRun = $false
$script:DoctorMode = $false
# DryRun 目标用 List 累积：数组 += 在大目录（数万条）上是 O(N²) 引用拷贝
$script:DryRunTargets = New-Object System.Collections.Generic.List[object]
$script:DryRunFullReport = $false
$script:DryRunMaxTargets = 5000
# 逐目标结果（personaldatawipe.results/v1）：内存保留原始路径，写盘时默认脱敏
$script:ResultsSchema = 'personaldatawipe.results/v1'
$script:ResultTargets = New-Object System.Collections.Generic.List[object]
$script:ResultIdCounters = @{}
$script:ResultPath = $ResultPath
$script:ResultFile = $null
$script:WipeResultStatuses = @('deleted', 'skipped', 'failed', 'protected', 'out-of-scope', 'not-found', 'planned', 'blocked')
$script:WipeResultUnits = @(
    'path', 'link', 'registry-key', 'registry-value', 'wildcard', 'service', 'process',
    'appx', 'event-log', 'wsl', 'wsl-git-config', 'credential', 'vault', 'command',
    'recycle-bin', 'secure-erase', 'vss', 'other'
)
$script:CurrentModule = $null
$script:ReportPath = $null
$script:SummaryFile = $null
$script:IsAdministrator = $false
$script:CurrentUserSid = $null
$script:TranscriptActive = $false
$script:Options = @{
    AllUsers           = [bool]$AllUsers
    IncludeOtherDrives = [bool]$IncludeOtherDrives
    IncludeRemovable   = [bool]$IncludeRemovable
    SystemWide         = [bool]$SystemWide
    SecureErase        = [bool]$SecureErase
    IncludeVss         = [bool]$IncludeVss
    NonInteractive     = [bool]$NonInteractive
    AutoConfirm        = [bool]$Yes
    DryRun             = [bool]$DryRun
    TranscriptEnabled  = [bool]($Transcript -and -not $NoTranscript -and -not $DryRun)
    NoTranscript       = [bool]$NoTranscript
    FullReport         = [bool]$FullReport
    MaxReportTargets   = $MaxReportTargets
    PreviewLimit       = $PreviewLimit
    MaxScanEntries     = $MaxScanEntries
    FullPreview        = [bool]$FullPreview
    ReportPath         = $ReportPath
}
$script:PreviewLimit = $PreviewLimit
$script:FullPreview = [bool]$FullPreview
# 计划枚举缓存：一次运行内同一目录只枚举一次（确认页 → DryRun/TestMode 模块复用）
$script:PlanCache = @{}
$script:LastPlan = $null
$script:PlanGenerationCount = 0
$script:PlanEnumLimit = 0
# 扫描上限（0=不限）与截断标记：只有显式 -MaxScanEntries 才会产生截断
$script:MaxScanEntries = [int]$MaxScanEntries
$script:ScanTruncated = $false
$script:ScanUnenumerated = 0
# 进程未退出（fail-closed）：本模块后续删除一律标 blocked，下一模块开始前复位
$script:ProcessBlocked = $false
$script:AllowedPathRoots = @()
$script:DisabledMachineRoots = @()

# ============================================================
# 纯函数区（无副作用，可被 Pester 直接测试）
# ============================================================

# 解析 WIPE_TEST_MODE 取值：1/true/yes/on（大小写与首尾空格不敏感）→ 开启
# 空值 → 未开启（无警告）；其他取值 → 未开启 + 明确警告（fail-safe，绝不静默走真实删除）
function Resolve-WipeTestMode {
    param(
        [string]$EnvironmentValue,
        [switch]$ForceTestMode
    )
    $result = [pscustomobject]@{
        Enabled = $false
        Warning = $null
    }
    if ($ForceTestMode) {
        $result.Enabled = $true
        return $result
    }
    if ([string]::IsNullOrWhiteSpace($EnvironmentValue)) {
        return $result
    }
    $normalized = $EnvironmentValue.Trim().ToLowerInvariant()
    if (@('1', 'true', 'yes', 'on') -contains $normalized) {
        $result.Enabled = $true
        return $result
    }
    $result.Warning = "WIPE_TEST_MODE='$EnvironmentValue' 未被识别（仅接受 1/true/yes/on），已按未开启处理：本次将进入真实清理流程，请确认这是你想要的结果"
    return $result
}

# 构造本次运行的选项集合（纯函数，便于测试）
function New-WipeOptions {
    param(
        [switch]$AllUsers,
        [switch]$IncludeOtherDrives,
        [switch]$IncludeRemovable,
        [switch]$SystemWide,
        [switch]$SecureErase,
        [switch]$IncludeVss,
        [switch]$NonInteractive,
        [switch]$Yes,
        [switch]$DryRun,
        [switch]$Doctor,
        [switch]$Transcript,
        [switch]$NoTranscript,
        [switch]$FullReport,
        [int]$MaxReportTargets = 5000,
        [int]$PreviewLimit = 50,
        [int]$MaxScanEntries = 0,
        [switch]$FullPreview,
        [string]$ReportPath,
        [string]$ResultPath,
        [bool]$TestModeEnabled = $false
    )
    return @{
        AllUsers           = [bool]$AllUsers
        IncludeOtherDrives = [bool]$IncludeOtherDrives
        IncludeRemovable   = [bool]$IncludeRemovable
        SystemWide         = [bool]$SystemWide
        SecureErase        = [bool]$SecureErase
        IncludeVss         = [bool]$IncludeVss
        NonInteractive     = [bool]$NonInteractive
        AutoConfirm        = [bool]$Yes
        DryRun             = [bool]$DryRun
        Doctor             = [bool]$Doctor
        # transcript 默认关闭；只有显式 -Transcript 且未同时 -NoTranscript / -DryRun / -Doctor 时开启
        TranscriptEnabled  = [bool]($Transcript -and -not $NoTranscript -and -not $DryRun -and -not $Doctor)
        NoTranscript       = [bool]$NoTranscript
        FullReport         = [bool]$FullReport
        MaxReportTargets   = $MaxReportTargets
        PreviewLimit       = $PreviewLimit
        MaxScanEntries     = $MaxScanEntries
        FullPreview        = [bool]$FullPreview
        ReportPath         = $ReportPath
        ResultPath         = $ResultPath
        # 测试模式 / 计划模式下一律不终止进程
        AllowProcessStop   = -not ($TestModeEnabled -or $DryRun)
    }
}

# 退出码契约：0=全部成功 / 2=存在失败项 / 3=用户取消或非交互未确认 / 4=前置检查失败
function Get-WipeExitCode {
    param(
        [int]$Failed = 0,
        [switch]$Cancelled,
        [switch]$PrerequisiteFailed
    )
    if ($PrerequisiteFailed) { return 4 }
    if ($Cancelled) { return 3 }
    if ($Failed -gt 0) { return 2 }
    return 0
}

# 解析 -Modules / -Exclude（纯函数）：按模块 ID 或完整名称匹配，大小写不敏感
# 返回 @{ Selected; Invalid; EmptySelection }
# - EmptySelection=$true 表示显式传入了 -Modules，但解析不出任何有效 token（"" / @() / ","）
# - Selected 始终按模块表的规范顺序（从简单到困难）排列，不受传参顺序影响
function Resolve-WipeModuleSelection {
    param(
        [object[]]$AllModules = @(),
        [string[]]$Include = @(),
        [string[]]$Exclude = @(),
        [switch]$IncludeSpecified
    )
    $all = @($AllModules)
    $selected = @($all)
    $invalid = @()

    $includeTokens = @($Include | ForEach-Object { "$_" -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($IncludeSpecified -and $includeTokens.Count -eq 0) {
        # 显式传入空值时必须报错，绝不再静默等于“全部模块”
        return [pscustomobject]@{
            Selected       = @()
            Invalid        = @()
            EmptySelection = $true
        }
    }
    if ($includeTokens.Count -gt 0) {
        $selectedIds = @{}
        foreach ($token in $includeTokens) {
            $needle = $token
            $matched = @($all | Where-Object { $_.Id -ieq $needle -or $_.Name -ieq $needle })
            if ($matched.Count -eq 0) {
                $invalid += $needle
                continue
            }
            foreach ($module in $matched) {
                $selectedIds[$module.Id] = $true
            }
        }
        # 按模块表顺序重排（README 承诺“仍按从简单到困难的固定顺序执行”）
        $selected = @($all | Where-Object { $selectedIds.ContainsKey($_.Id) })
    }

    foreach ($token in @($Exclude | ForEach-Object { "$_" -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })) {
        $needle = $token
        $matched = @($all | Where-Object { $_.Id -ieq $needle -or $_.Name -ieq $needle })
        if ($matched.Count -eq 0) {
            $invalid += $needle
            continue
        }
        $matchedIds = @($matched | ForEach-Object { $_.Id })
        $selected = @($selected | Where-Object { $matchedIds -notcontains $_.Id })
    }

    return [pscustomobject]@{
        Selected       = @($selected)
        Invalid        = @($invalid)
        EmptySelection = $false
    }
}

# 日志/报告脱敏（纯函数）：用户名、SID、用户目录、机器名替换为占位符
function Protect-WipeText {
    param(
        [string]$Text,
        [string]$UserName = $env:USERNAME,
        [string]$UserProfile = $env:USERPROFILE,
        [string]$UserSid = $script:CurrentUserSid,
        [string]$ComputerName = $env:COMPUTERNAME
    )
    if ([string]::IsNullOrEmpty($Text)) { return $Text }
    $result = $Text
    if ($UserProfile) {
        $result = [regex]::Replace($result, [regex]::Escape($UserProfile), '%USERPROFILE%', 'IgnoreCase')
    }
    if ($UserSid) {
        $result = [regex]::Replace($result, [regex]::Escape($UserSid), '<SID>', 'IgnoreCase')
    }
    $result = [regex]::Replace($result, 'S-1-5-\d+(?:-\d+)+', '<SID>')
    if ($ComputerName) {
        $result = [regex]::Replace($result, '(?i)\b' + [regex]::Escape($ComputerName) + '\b', '<HOST>')
    }
    if ($UserName) {
        $result = [regex]::Replace($result, '(?i)\b' + [regex]::Escape($UserName) + '\b', '<USER>')
    }
    # 兜底：任意 C:\Users\<名字> 形式都折叠为 <USER>
    $result = [regex]::Replace($result, '(?i)([A-Za-z]:\\Users\\)([^\\\s"''<>]+)', '$1<USER>')
    return $result
}

# 默认日志目录候选（纯函数）：机器级优先，其次公共目录，最后临时目录
function Get-WipeLogPathCandidates {
    param(
        [string]$ProgramData = $env:ProgramData,
        [string]$Public = $env:PUBLIC,
        [string]$Temp = $env:TEMP
    )
    $candidates = @()
    if ($ProgramData) { $candidates += (Join-Path $ProgramData 'PersonalDataWipe\Logs') }
    if ($Public) { $candidates += (Join-Path $Public 'PersonalDataWipe\Logs') }
    if ($Temp) { $candidates += (Join-Path $Temp 'PersonalDataWipe\Logs') }
    return @($candidates)
}

# 首选日志文件路径（纯函数）：-LogPath 覆盖优先，否则用第一个默认候选目录
function Get-PreferredWipeLogPath {
    param(
        [string]$Override,
        [string]$TimeStamp = (Get-Date -Format 'yyyyMMdd_HHmmss'),
        [string]$ProgramData = $env:ProgramData,
        [string]$Public = $env:PUBLIC,
        [string]$Temp = $env:TEMP
    )
    $fileName = "PersonalDataWipe_{0}.log" -f $TimeStamp
    if (-not [string]::IsNullOrWhiteSpace($Override)) { return $Override }
    $candidates = @(Get-WipeLogPathCandidates -ProgramData $ProgramData -Public $Public -Temp $Temp)
    if ($candidates.Count -eq 0) { return $null }
    return (Join-Path $candidates[0] $fileName)
}

# 判断某个路径是否落在本次清理会枚举/删除的范围内（纯函数）
function Test-WipePathInCleanupScope {
    param(
        [string]$Path,
        [string[]]$ScopeRoots = @()
    )
    $normalized = Get-NormalizedTargetPath -Path $Path
    if (-not $normalized) { return $false }
    foreach ($root in @($ScopeRoots)) {
        if (-not $root) { continue }
        $normalizedRoot = Get-NormalizedTargetPath -Path $root
        if (-not $normalizedRoot) { continue }
        if ($normalized -ieq $normalizedRoot) { return $true }
        if (Test-PathUnderRoot -FullPath $normalized -Root $normalizedRoot) { return $true }
    }
    return $false
}

# 日志目录候选过滤（纯函数）：默认顺序不变，但 %PUBLIC% 是共享目录，
# 只有它不落在本次清理范围内时才允许作为日志回退目录（可写性由 Resolve-WipeWritableLogPath 探测）
function Get-WipeLogPathCandidatesSafe {
    param(
        [string[]]$Candidates = @(),
        [string]$Public = $env:PUBLIC,
        [string[]]$ScopeRoots = @()
    )
    $publicRoot = Get-NormalizedTargetPath -Path $Public
    $result = @()
    foreach ($candidate in @($Candidates)) {
        if (-not $candidate) { continue }
        if ($publicRoot) {
            $normalizedCandidate = Get-NormalizedTargetPath -Path $candidate
            if ($normalizedCandidate -and
                ($normalizedCandidate -ieq $publicRoot -or (Test-PathUnderRoot -FullPath $normalizedCandidate -Root $publicRoot))) {
                if (Test-WipePathInCleanupScope -Path $normalizedCandidate -ScopeRoots $ScopeRoots) {
                    continue
                }
            }
        }
        $result += $candidate
    }
    return @($result)
}

# 归一化用户传入的 -LogPath（纯函数）：相对路径必须转为绝对路径，目录/无法解析一律拒绝
# 返回 @{ Ok; Path; Message }
function Resolve-WipeLogPathInput {
    param(
        [string]$Path,
        [scriptblock]$PathResolver = $null
    )
    $result = [pscustomobject]@{ Ok = $true; Path = $null; Message = $null }
    if ([string]::IsNullOrWhiteSpace($Path)) { return $result }
    $resolved = $null
    if ($PathResolver) {
        try { $resolved = [string](& $PathResolver $Path) } catch { $resolved = $null }
    }
    if (-not $resolved) {
        try { $resolved = [IO.Path]::GetFullPath($Path) } catch { $resolved = $null }
    }
    if ([string]::IsNullOrWhiteSpace($resolved)) {
        $result.Ok = $false
        $result.Message = '无法解析为绝对路径'
        return $result
    }
    if ($resolved.EndsWith('\') -or $resolved.EndsWith('/')) {
        $result.Ok = $false
        $result.Message = '路径指向目录，-LogPath 必须是文件路径'
        return $result
    }
    if ($resolved -notmatch '^(?:[A-Za-z]:[\\/]|\\\\|/)') {
        $result.Ok = $false
        $result.Message = '归一化后仍不是绝对路径'
        return $result
    }
    # 自行按两种分隔符取父目录：Pester 在非 Windows 上也会跑这些纯函数
    $lastSeparator = $resolved.LastIndexOfAny([char[]]@('\', '/'))
    if ($lastSeparator -le 0) {
        $result.Ok = $false
        $result.Message = '缺少父目录'
        return $result
    }
    $result.Path = $resolved
    return $result
}

# cipher /w 的目标盘符（纯函数）：系统盘始终包含；
# 其他固定盘仅在 -IncludeOtherDrives 时包含，可移动盘仅在 -IncludeRemovable 时包含。
# 关键：单独使用 -IncludeRemovable 绝不会把其他固定盘带进来。
function Get-WipeSecureEraseDrives {
    param(
        [string]$SystemDrive = $env:SystemDrive,
        [switch]$IncludeOtherDrives,
        [switch]$IncludeRemovable,
        [object[]]$LogicalDisks = @()
    )
    $drives = @()
    if (-not [string]::IsNullOrWhiteSpace($SystemDrive)) {
        $drives += ($SystemDrive.TrimEnd('\') + '\')
    }
    foreach ($disk in @($LogicalDisks)) {
        if (-not $disk) { continue }
        $deviceId = [string]$disk.DeviceID
        if ([string]::IsNullOrWhiteSpace($deviceId)) { continue }
        $driveType = 0
        try { $driveType = [int]$disk.DriveType } catch { $driveType = 0 }
        if ($driveType -eq 3 -and $IncludeOtherDrives) { $drives += $deviceId }
        elseif ($driveType -eq 2 -and $IncludeRemovable) { $drives += $deviceId }
    }
    return @($drives | Select-Object -Unique)
}

# Appx 目标判定（纯函数）：默认清单 + 显式排除受保护包（Edge Stable 移除后无法可靠重注册）
function Test-AppxPackageTargeted {
    param(
        [string]$Name,
        [string[]]$Excluded = @('Microsoft.MicrosoftEdge.Stable')
    )
    if ([string]::IsNullOrWhiteSpace($Name)) { return $false }
    $pattern = '^(Microsoft\.(AccountsControl|AAD\.BrokerPlugin|WindowsCommunicationsApps|WindowsStore|MicrosoftEdge|Office\.Hub|OneDriveSync|SkypeApp|Teams|YourPhone|Windows\.CloudExperienceHost)|MSTeams)'
    if ($Name -notmatch $pattern) { return $false }
    foreach ($excludedName in @($Excluded)) {
        if ($excludedName -and ($Name -ieq $excludedName)) { return $false }
    }
    return $true
}

# 入口守卫判定（纯函数）：ISE 中无参数执行（F5/F8/运行选中内容）会按默认参数触发全量真实清理，
# 返回非空字符串表示拒绝原因，$null 表示放行。
function Test-WipeEntryAllowed {
    param(
        [string]$HostName,
        [int]$BoundParameterCount = 0,
        [string]$InvocationName = ''
    )
    if ($HostName -eq 'Windows PowerShell ISE Host' -and $BoundParameterCount -eq 0) {
        return '在 PowerShell ISE 中无参数执行（F5/F8/运行选中内容）会按默认参数触发全量真实清理'
    }
    return $null
}

# ============================================================
# Doctor 只读体检（v2.7.0）
# 约束：只做前置条件检查；不删除文件/注册表、不停服务、不杀进程、不写 transcript、
#       不进入删除流程。唯一写操作是日志/报告目录可写性检查的探针文件
#       （创建后立即删除；必要时创建目录，探针完成后删除空目录）。
# ============================================================

# 构造一条体检结果（纯函数）：Status 仅接受 PASS / WARN / FAIL
function New-WipeDoctorCheck {
    param(
        [Parameter(Mandatory = $true)][string]$Id,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][ValidateSet('PASS', 'WARN', 'FAIL')][string]$Status,
        [string]$Actual = '',
        [string]$Expected = '',
        [string]$Suggestion = '',
        [bool]$Blocking = $false
    )
    return [pscustomobject]@{
        Id         = $Id
        Name       = $Name
        Status     = $Status
        Actual     = $Actual
        Expected   = $Expected
        Suggestion = $Suggestion
        Blocking   = [bool]$Blocking
    }
}

# 汇总体检结果（纯函数）：存在 FAIL 时退出码为 2，否则为 0
function Get-WipeDoctorSummary {
    param([object[]]$Checks = @())
    $pass = 0
    $warn = 0
    $fail = 0
    $blockingFail = 0
    foreach ($check in @($Checks)) {
        if (-not $check -or -not $check.Status) { continue }
        switch ([string]$check.Status) {
            'PASS' { $pass++ }
            'WARN' { $warn++ }
            'FAIL' {
                $fail++
                if ($check.Blocking) { $blockingFail++ }
            }
        }
    }
    $exitCode = if ($fail -gt 0) { 2 } else { 0 }
    return [pscustomobject]@{
        Total        = @($Checks).Count
        Pass         = $pass
        Warn         = $warn
        Fail         = $fail
        BlockingFail = $blockingFail
        ExitCode     = $exitCode
    }
}

# Doctor 运行模式文本
function Get-WipeDoctorModeText {
    param([switch]$DryRun)
    if ($DryRun) { return 'doctor+dry-run' }
    return 'doctor'
}

# 目录写探针：创建目录（如需）、写一个探针文件并立即删除，最后删除自己创建的空目录。
# -Probe 仅供测试注入；返回 $true 表示可写。
function Test-WipeDoctorDirectoryWritable {
    param(
        [string]$Path,
        [scriptblock]$Probe = $null
    )
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    if ($Probe) {
        try { return [bool](& $Probe $Path) } catch { return $false }
    }
    $created = $false
    $probeFile = $null
    try {
        if (-not (Test-Path -LiteralPath $Path)) {
            New-Item -ItemType Directory -Path $Path -Force -ErrorAction Stop | Out-Null
            $created = $true
        }
        $probeFile = Join-Path $Path ('.wipe-doctor-{0}.tmp' -f [guid]::NewGuid().ToString('N'))
        [IO.File]::WriteAllText($probeFile, '')
        [IO.File]::Delete($probeFile)
        $probeFile = $null
        return $true
    } catch {
        return $false
    } finally {
        if ($probeFile) {
            try { [IO.File]::Delete($probeFile) } catch { }
        }
        if ($created) {
            try { [IO.Directory]::Delete($Path, $false) } catch { }
        }
    }
}

# 同时兼容 \ 与 / 的父目录 / 叶名解析（Pester 在非 Windows 上也会跑这些函数）
function Get-WipeDoctorParentPath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    $trimmed = $Path.TrimEnd('\', '/')
    $index = $trimmed.LastIndexOfAny([char[]]@('\', '/'))
    if ($index -le 0) { return $null }
    return $trimmed.Substring(0, $index)
}

function Get-WipeDoctorLeafPath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return '' }
    $trimmed = $Path.TrimEnd('\', '/')
    $index = $trimmed.LastIndexOfAny([char[]]@('\', '/'))
    if ($index -lt 0) { return $trimmed }
    return $trimmed.Substring($index + 1)
}

# 1. PowerShell 版本 / edition
function Test-WipeDoctorPowerShellVersion {
    param(
        [version]$PSVersion = $PSVersionTable.PSVersion,
        [string]$Edition = [string]$PSVersionTable.PSEdition
    )
    $editionText = if ($Edition) { $Edition } else { '未知 edition' }
    $actual = ('PowerShell {0}（{1}）' -f $PSVersion, $editionText)
    $expected = 'Windows PowerShell 5.1 或 PowerShell 7.x'
    $status = 'PASS'
    $suggestion = ''
    $blocking = $false
    $major = 0
    try { $major = [int]$PSVersion.Major } catch { $major = 0 }
    if ($major -eq 5) {
        if ($PSVersion -lt [version]'5.1') {
            $status = 'FAIL'
            $blocking = $true
            $suggestion = '需要 Windows PowerShell 5.1 或更高版本'
        } elseif ($Edition -and $Edition -ne 'Desktop') {
            $status = 'WARN'
            $suggestion = '5.x 通常应为 Desktop edition；当前 edition 与主版本不匹配'
        } else {
            $suggestion = 'Windows PowerShell 5.1 下 M20.6 PasswordVault 可用'
        }
    } elseif ($major -ge 7) {
        if ($Edition -and $Edition -ne 'Core') {
            $status = 'WARN'
            $suggestion = '7.x 通常应为 Core edition；当前 edition 与主版本不匹配'
        } else {
            $suggestion = 'PowerShell 7 下 M20.6 PasswordVault 不可用会跳过；需要完整清理请用 Windows PowerShell 5.1'
        }
    } elseif ($major -eq 6) {
        $status = 'WARN'
        $suggestion = 'PowerShell 6 已停止支持；建议升级到 7.x 或使用 5.1'
    } else {
        $status = 'FAIL'
        $blocking = $true
        $suggestion = '需要 Windows PowerShell 5.1 或 PowerShell 7.x'
    }
    return New-WipeDoctorCheck -Id 'PSVersion' -Name 'PowerShell 版本 / edition' -Status $status `
        -Actual $actual -Expected $expected -Suggestion $suggestion -Blocking $blocking
}

# 2. 管理员权限（真实清理阻断；-Doctor -DryRun 仅告警）
function Test-WipeDoctorAdministrator {
    param(
        [bool]$IsAdministrator = $false,
        [bool]$DryRun = $false
    )
    if ($IsAdministrator) {
        return New-WipeDoctorCheck -Id 'Administrator' -Name '管理员权限' -Status 'PASS' `
            -Actual '已提权（Administrator）' -Expected '真实清理需要管理员权限' -Blocking $false
    }
    if ($DryRun) {
        return New-WipeDoctorCheck -Id 'Administrator' -Name '管理员权限' -Status 'WARN' `
            -Actual '未提权（当前用户）' -Expected '真实清理需要管理员权限' `
            -Suggestion '当前为 -Doctor -DryRun，只读体检不受影响；真实清理请以管理员身份运行' -Blocking $false
    }
    return New-WipeDoctorCheck -Id 'Administrator' -Name '管理员权限' -Status 'FAIL' `
        -Actual '未提权（当前用户）' -Expected '真实清理需要管理员权限' `
        -Suggestion '右键 PowerShell → 以管理员身份运行，或先加 -DryRun 做只读核对' -Blocking $true
}

# 3. 执行策略与 MOTW / Zone.Identifier（不自动修改策略、不自动 Unblock）
function Test-WipeDoctorExecutionPolicy {
    param(
        [string]$EffectivePolicy = '',
        [object[]]$PolicyList = @(),
        [bool]$MotwPresent = $false,
        [string]$ScriptPath = ''
    )
    $listParts = @()
    foreach ($entry in @($PolicyList)) {
        if (-not $entry) { continue }
        $scope = [string]$entry.Scope
        $policy = [string]$entry.ExecutionPolicy
        if ($scope) { $listParts += ('{0}={1}' -f $scope, $policy) }
    }
    $motwText = if ($MotwPresent) { '存在（Zone.Identifier）' } else { '不存在' }
    $policyText = if ($EffectivePolicy) { $EffectivePolicy } else { '未知' }
    $actual = ('有效策略={0}；MOTW/Zone.Identifier={1}' -f $policyText, $motwText)
    if ($listParts.Count -gt 0) { $actual += ('；{0}' -f ($listParts -join ', ')) }
    $expected = '执行策略允许当前脚本运行，且脚本未被 MOTW 标记'
    $status = 'PASS'
    $suggestion = ''
    $restricted = @('Restricted', 'AllSigned') -contains $EffectivePolicy
    if ($MotwPresent -and $restricted) {
        $status = 'FAIL'
        $suggestion = ('脚本带 Zone.Identifier 且执行策略为 {0}；请手动 Unblock-File，或仅本次使用 -ExecutionPolicy Bypass（本工具不会自动修改策略/解除 MOTW）' -f $EffectivePolicy)
    } elseif ($MotwPresent) {
        $status = 'WARN'
        $suggestion = '检测到 Zone.Identifier；如需长期使用请手动 Unblock-File，本工具不会自动解除 MOTW'
    } elseif ($restricted) {
        $status = 'WARN'
        $suggestion = ('当前执行策略为 {0}；脚本能运行说明已通过显式 Bypass；本工具不会自动修改执行策略' -f $EffectivePolicy)
    } elseif (-not $EffectivePolicy) {
        $status = 'WARN'
        $suggestion = '无法读取执行策略；请确认当前宿主允许运行本地脚本'
    }
    if ($ScriptPath -and $MotwPresent) {
        $suggestion += ('；目标脚本: {0}' -f $ScriptPath)
    }
    return New-WipeDoctorCheck -Id 'ExecutionPolicy' -Name '执行策略与 MOTW / Zone.Identifier' -Status $status `
        -Actual $actual -Expected $expected -Suggestion $suggestion -Blocking $false
}

# 4. 日志 / 报告路径可写（可创建目录）
function Test-WipeDoctorStoragePaths {
    param(
        [string]$LogPath = '',
        [string]$ReportPath = '',
        [string[]]$CandidateDirectories = @(),
        [scriptblock]$Probe = $null
    )
    $candidates = @($CandidateDirectories | Where-Object { $_ })
    $writableIndex = -1
    for ($i = 0; $i -lt $candidates.Count; $i++) {
        if (Test-WipeDoctorDirectoryWritable -Path $candidates[$i] -Probe $Probe) {
            $writableIndex = $i
            break
        }
    }
    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $status = 'PASS'
    $actualParts = @()
    $suggestions = @()

    if ($LogPath) {
        $logParent = Get-WipeDoctorParentPath -Path $LogPath
        $explicitOk = $false
        if ($logParent) {
            $explicitOk = Test-WipeDoctorDirectoryWritable -Path $logParent -Probe $Probe
        }
        if ($explicitOk) {
            $actualParts += ('指定 -LogPath 可写: {0}' -f $LogPath)
        } elseif ($writableIndex -ge 0) {
            $fallback = Join-Path $candidates[$writableIndex] ('PersonalDataWipe_{0}.log' -f $stamp)
            $status = 'WARN'
            $actualParts += ('指定 -LogPath 不可写，将回退: {0}' -f $fallback)
            $suggestions += '检查 -LogPath 父目录权限，或改用可写目录'
        } else {
            $status = 'FAIL'
            $actualParts += '指定 -LogPath 与默认候选均不可写'
            $suggestions += '指定 -LogPath 到可写目录，或以管理员身份运行'
        }
    } else {
        if ($writableIndex -eq 0) {
            $resolved = Join-Path $candidates[0] ('PersonalDataWipe_{0}.log' -f $stamp)
            $actualParts += ('默认日志目录可写: {0}' -f $resolved)
        } elseif ($writableIndex -gt 0) {
            $resolved = Join-Path $candidates[$writableIndex] ('PersonalDataWipe_{0}.log' -f $stamp)
            $status = 'WARN'
            $actualParts += ('首选日志目录不可写；回退到第 {0} 个候选: {1}' -f ($writableIndex + 1), $resolved)
            $suggestions += '检查 %ProgramData% / %PUBLIC% 日志目录权限；回退路径仍可用'
        } else {
            $status = 'FAIL'
            $actualParts += '所有默认日志候选目录均不可写'
            $suggestions += '用 -LogPath 指定可写目录，或以管理员身份运行'
        }
    }

    if ($ReportPath) {
        $reportParent = Get-WipeDoctorParentPath -Path $ReportPath
        if (-not $reportParent) {
            $actualParts += ('报告路径缺少父目录: {0}' -f $ReportPath)
            $suggestions += '为 -ReportPath 指定完整的文件路径'
            $status = 'FAIL'
        } elseif (Test-WipeDoctorDirectoryWritable -Path $reportParent -Probe $Probe) {
            $actualParts += ('报告父目录可写: {0}' -f $reportParent)
        } else {
            $actualParts += ('报告父目录不可写: {0}' -f $reportParent)
            $suggestions += '将 -ReportPath 指向可写目录'
            $status = 'FAIL'
        }
    }

    return New-WipeDoctorCheck -Id 'Storage' -Name '日志 / 报告路径可写（可创建目录）' -Status $status `
        -Actual ($actualParts -join '；') -Expected '至少一个日志候选可写，且 -ReportPath 父目录可写' `
        -Suggestion (($suggestions | Select-Object -Unique) -join '；') -Blocking $false
}

# 5. 磁盘剩余空间（系统盘优先；仅提示，不设硬阈值修复）
function Test-WipeDoctorDiskSpace {
    param(
        [object[]]$Drives = @(),
        [string]$SystemDrive = $env:SystemDrive
    )
    $target = ''
    if ($SystemDrive) { $target = $SystemDrive.TrimEnd('\').TrimEnd(':') }
    $drive = $null
    foreach ($candidate in @($Drives)) {
        if (-not $candidate) { continue }
        $name = ([string]$candidate.Name).TrimEnd('\').TrimEnd(':')
        if ($target -and ($name -ieq $target)) { $drive = $candidate; break }
    }
    if (-not $drive -and @($Drives).Count -gt 0) { $drive = @($Drives)[0] }
    if (-not $drive) {
        return New-WipeDoctorCheck -Id 'DiskSpace' -Name '磁盘剩余空间' -Status 'WARN' `
            -Actual '未获取到系统盘容量信息' -Expected '系统盘剩余空间 ≥ 1 GB' `
            -Suggestion '无法读取磁盘信息；请手动确认系统盘剩余空间' -Blocking $false
    }
    $free = [long]$drive.FreeBytes
    $total = [long]$drive.TotalBytes
    $freeGB = [math]::Round($free / 1GB, 2)
    $totalGB = if ($total -gt 0) { [math]::Round($total / 1GB, 2) } else { 0 }
    $actual = ('{0}: 剩余 {1} GB / 共 {2} GB' -f $drive.Name, $freeGB, $totalGB)
    $expected = '系统盘剩余空间 ≥ 1 GB'
    $status = 'PASS'
    $suggestion = ''
    if ($free -lt 100MB) {
        $status = 'FAIL'
        $suggestion = '剩余空间 < 100 MB：日志、cipher /w、VSS 与临时文件操作可能失败'
    } elseif ($free -lt 1GB) {
        $status = 'WARN'
        $suggestion = '剩余空间 < 1 GB：建议先清理磁盘'
    }
    return New-WipeDoctorCheck -Id 'DiskSpace' -Name '磁盘剩余空间' -Status $status `
        -Actual $actual -Expected $expected -Suggestion $suggestion -Blocking $false
}

# 路径比较（仅用于 Known Folder 一致性判断）
function Test-WipeDoctorPathEqual {
    param([string]$Left, [string]$Right)
    if ([string]::IsNullOrWhiteSpace($Left) -or [string]::IsNullOrWhiteSpace($Right)) { return $false }
    $leftTrimmed = $Left.TrimEnd('\', '/')
    $rightTrimmed = $Right.TrimEnd('\', '/')
    return [string]::Equals($leftTrimmed, $rightTrimmed, [StringComparison]::OrdinalIgnoreCase)
}

# 6. 用户目录 / Known Folder 重定向与目标根上的 junction / 链接汇总
function Test-WipeDoctorUserPaths {
    param(
        [string]$UserProfile = $env:USERPROFILE,
        [string]$AppData = $env:APPDATA,
        [string]$LocalAppData = $env:LOCALAPPDATA,
        [string]$KnownUserProfile = '',
        [string]$KnownAppData = '',
        [string]$KnownLocalAppData = '',
        [object[]]$ReparsePaths = @()
    )
    $invalid = [string]::IsNullOrWhiteSpace($UserProfile) -or ($UserProfile -notmatch '^(?:[A-Za-z]:[\\/]|\\\\|/)')
    $redirects = @()
    if ($KnownUserProfile -and $UserProfile -and -not (Test-WipeDoctorPathEqual -Left $UserProfile -Right $KnownUserProfile)) {
        $redirects += ('UserProfile: {0} → {1}' -f $UserProfile, $KnownUserProfile)
    }
    if ($KnownAppData -and $AppData -and -not (Test-WipeDoctorPathEqual -Left $AppData -Right $KnownAppData)) {
        $redirects += ('AppData: {0} → {1}' -f $AppData, $KnownAppData)
    }
    if ($KnownLocalAppData -and $LocalAppData -and -not (Test-WipeDoctorPathEqual -Left $LocalAppData -Right $KnownLocalAppData)) {
        $redirects += ('LocalAppData: {0} → {1}' -f $LocalAppData, $KnownLocalAppData)
    }
    $links = @($ReparsePaths | Where-Object { $_ } | Select-Object -Unique)
    $status = 'PASS'
    $blocking = $false
    $suggestions = @()
    if ($invalid) {
        $status = 'FAIL'
        $blocking = $true
        $suggestions += 'USERPROFILE 为空或不是绝对路径；请检查当前宿主环境变量'
    } elseif ($redirects.Count -gt 0 -or $links.Count -gt 0) {
        $status = 'WARN'
        if ($redirects.Count -gt 0) {
            $suggestions += 'Known Folder 已重定向：请用 -DryRun 核对目标实际落点，必要时加 -IncludeOtherDrives'
        }
        if ($links.Count -gt 0) {
            $suggestions += '目标根上存在 junction/符号链接：相关目标会被拒绝删除（[REJECT]），请先确认链接指向'
        }
    }
    $actualParts = @()
    $actualParts += ('USERPROFILE={0}' -f $(if ($UserProfile) { $UserProfile } else { '<空>' }))
    $actualParts += ('Known Folder 重定向 {0} 项' -f $redirects.Count)
    if ($redirects.Count -gt 0) { $actualParts += ($redirects -join '；') }
    $actualParts += ('junction/链接 {0} 个' -f $links.Count)
    if ($links.Count -gt 0) { $actualParts += (@($links | Select-Object -First 5) -join '；') }
    return New-WipeDoctorCheck -Id 'UserPaths' -Name '用户目录 / Known Folder 重定向与 junction' -Status $status `
        -Actual ($actualParts -join '；') -Expected '用户目录有效、Known Folder 未重定向、目标根上无 junction/链接' `
        -Suggestion (($suggestions | Select-Object -Unique) -join '；') -Blocking $blocking
}

# 7. 相关服务状态（只读；不启动/停止服务）
function Test-WipeDoctorServices {
    param(
        [object[]]$Services = @(),
        [string[]]$RequiredNames = @('TokenBroker', 'wlidsvc', 'NgcSvc'),
        [bool]$QueryFailed = $false
    )
    if ($QueryFailed) {
        return New-WipeDoctorCheck -Id 'Services' -Name '相关服务状态（只读）' -Status 'FAIL' `
            -Actual '无法查询服务状态' -Expected '可只读查询 TokenBroker / wlidsvc / NgcSvc' `
            -Suggestion '请在 Windows 上以可读取服务状态的账户运行 -Doctor' -Blocking $false
    }
    $parts = @()
    $missing = 0
    $notRunning = 0
    foreach ($name in @($RequiredNames)) {
        $found = $null
        foreach ($svc in @($Services)) {
            if ($svc -and ([string]$svc.Name -ieq $name)) { $found = $svc; break }
        }
        if (-not $found) {
            $parts += ('{0}=NotFound' -f $name)
            $missing++
            continue
        }
        $state = [string]$found.Status
        if (-not $state) { $state = 'Unknown' }
        $parts += ('{0}={1}' -f $name, $state)
        if ($state -ne 'Running') { $notRunning++ }
    }
    $status = 'PASS'
    $suggestions = @()
    if ($missing -gt 0 -or $notRunning -gt 0) {
        $status = 'WARN'
        if ($missing -gt 0) {
            $suggestions += '部分服务在当前系统不存在（不同 Windows 版本差异）；M20.5/M20.7 可能跳过相关目标'
        }
        if ($notRunning -gt 0) {
            $suggestions += '部分服务未运行；本工具不会启动/停止服务，M20.5/M20.7 可能失败或跳过'
        }
    }
    return New-WipeDoctorCheck -Id 'Services' -Name '相关服务状态（只读）' -Status $status `
        -Actual ($parts -join '; ') -Expected 'TokenBroker / wlidsvc / NgcSvc 可只读查询（缺失/停止仅提示）' `
        -Suggestion (($suggestions | Select-Object -Unique) -join '；') -Blocking $false
}

# 8. OS build / 长路径支持
function Test-WipeDoctorOsBuild {
    param(
        [bool]$WindowsHost = $true,
        [string]$OSDescription = '',
        [version]$OSVersion = $null,
        [int]$BuildNumber = 0,
        [bool]$LongPathsEnabled = $false
    )
    if (-not $WindowsHost) {
        $actual = '非 Windows 宿主'
        if ($OSDescription) { $actual = ('非 Windows 宿主: {0}' -f $OSDescription) }
        return New-WipeDoctorCheck -Id 'OsBuild' -Name 'OS build / 长路径支持' -Status 'FAIL' `
            -Actual $actual -Expected 'Windows 10 / Windows 11' `
            -Suggestion '本工具仅支持 Windows 10 / 11' -Blocking $true
    }
    if (-not $OSDescription) {
        try { $OSDescription = [System.Runtime.InteropServices.RuntimeInformation]::OSDescription }
        catch { $OSDescription = [Environment]::OSVersion.VersionString }
    }
    $actual = ('{0}；Build {1}；LongPathsEnabled={2}' -f $OSDescription, $BuildNumber, ([int]$LongPathsEnabled))
    $status = 'PASS'
    $suggestions = @()
    if ($BuildNumber -gt 0 -and $BuildNumber -lt 17763) {
        $status = 'WARN'
        $suggestions += 'OS build 低于 Windows 10 1809 (17763)；部分目标/服务可能不存在'
    }
    if (-not $LongPathsEnabled) {
        $status = 'WARN'
        $suggestions += '长路径未启用：>260 字符的深层路径可能删除失败并记 [FAIL]；可在组策略/注册表启用 LongPathsEnabled（本工具不会自动修改）'
    }
    return New-WipeDoctorCheck -Id 'OsBuild' -Name 'OS build / 长路径支持' -Status $status `
        -Actual $actual -Expected 'Windows 10 1809+ / Windows 11，LongPathsEnabled=1' `
        -Suggestion (($suggestions | Select-Object -Unique) -join '；') -Blocking $false
}

# 磁盘容量采集（只读）
function Get-WipeDoctorDriveInfo {
    $drives = @()
    try {
        foreach ($drive in @(Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue)) {
            if ($null -eq $drive -or $null -eq $drive.Free) { continue }
            $free = [long]$drive.Free
            $used = 0
            try { $used = [long]$drive.Used } catch { $used = 0 }
            $drives += [pscustomobject]@{
                Name       = [string]$drive.Name
                FreeBytes  = $free
                TotalBytes = ($free + $used)
            }
        }
    } catch { }
    return @($drives)
}

# 执行 8 项只读检查（采集函数只读；写探针仅发生在 Storage 检查）
function Get-WipeDoctorChecks {
    param(
        [string]$LogPath = '',
        [string]$ReportPath = '',
        [switch]$DryRun
    )
    $checks = New-Object System.Collections.Generic.List[object]

    # 1. PowerShell 版本 / edition
    [void]$checks.Add((Test-WipeDoctorPowerShellVersion))

    # 2. 管理员权限
    [void]$checks.Add((Test-WipeDoctorAdministrator -IsAdministrator ([bool]$script:IsAdministrator) -DryRun:$DryRun))

    # 3. 执行策略与 MOTW
    $effectivePolicy = ''
    $policyList = @()
    try { $effectivePolicy = [string](Get-ExecutionPolicy) } catch { $effectivePolicy = '' }
    try { $policyList = @(Get-ExecutionPolicy -List) } catch { $policyList = @() }
    $motwPresent = $false
    $scriptForMotw = $PSCommandPath
    if (-not $scriptForMotw) { try { $scriptForMotw = $MyInvocation.PSCommandPath } catch { $scriptForMotw = '' } }
    if ($scriptForMotw) {
        try {
            $zone = @(Get-Item -LiteralPath $scriptForMotw -Stream Zone.Identifier -ErrorAction SilentlyContinue)
            $motwPresent = ($zone.Count -gt 0)
        } catch { $motwPresent = $false }
    }
    [void]$checks.Add((Test-WipeDoctorExecutionPolicy -EffectivePolicy $effectivePolicy -PolicyList $policyList `
        -MotwPresent $motwPresent -ScriptPath $scriptForMotw))

    # 4. 日志 / 报告路径可写
    $candidates = @()
    try {
        $candidates = @(Get-WipeLogPathCandidatesSafe -Candidates (Get-WipeLogPathCandidates) `
            -Public $env:PUBLIC -ScopeRoots @($script:AllowedPathRoots))
    } catch {
        $candidates = @(Get-WipeLogPathCandidates)
    }
    [void]$checks.Add((Test-WipeDoctorStoragePaths -LogPath $LogPath -ReportPath $ReportPath -CandidateDirectories $candidates))

    # 5. 磁盘剩余空间
    [void]$checks.Add((Test-WipeDoctorDiskSpace -Drives (Get-WipeDoctorDriveInfo) -SystemDrive $env:SystemDrive))

    # 6. 用户目录 / Known Folder / junction
    $knownUserProfile = ''
    $knownAppData = ''
    $knownLocalAppData = ''
    try { $knownUserProfile = [string][Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile) } catch { }
    try { $knownAppData = [string][Environment]::GetFolderPath([Environment+SpecialFolder]::ApplicationData) } catch { }
    try { $knownLocalAppData = [string][Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData) } catch { }
    $linkRoots = @()
    foreach ($root in @($env:USERPROFILE, $env:APPDATA, $env:LOCALAPPDATA, $env:TEMP) + @($script:AllowedPathRoots)) {
        if ($root) { $linkRoots += $root }
    }
    $linkRoots = @($linkRoots | Select-Object -Unique)
    $reparsePaths = @()
    foreach ($root in $linkRoots) {
        try {
            $item = Get-Item -LiteralPath $root -Force -ErrorAction Stop
            if ($item -and (Test-IsReparsePoint -Item $item)) { $reparsePaths += $root }
        } catch { }
    }
    [void]$checks.Add((Test-WipeDoctorUserPaths -UserProfile $env:USERPROFILE -AppData $env:APPDATA `
        -LocalAppData $env:LOCALAPPDATA -KnownUserProfile $knownUserProfile -KnownAppData $knownAppData `
        -KnownLocalAppData $knownLocalAppData -ReparsePaths $reparsePaths))

    # 7. 服务状态（只读）
    $services = @()
    $queryFailed = $false
    if (Get-Command -Name 'Get-Service' -ErrorAction SilentlyContinue) {
        foreach ($name in @('TokenBroker', 'wlidsvc', 'NgcSvc')) {
            try {
                $svc = Get-Service -Name $name -ErrorAction Stop
                $services += [pscustomobject]@{ Name = $name; Status = [string]$svc.Status }
            } catch {
                $services += [pscustomobject]@{ Name = $name; Status = 'NotFound' }
            }
        }
    } else {
        $queryFailed = $true
    }
    [void]$checks.Add((Test-WipeDoctorServices -Services $services -QueryFailed $queryFailed))

    # 8. OS build / 长路径
    $windowsHost = $false
    try { $windowsHost = ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) }
    catch { $windowsHost = ($env:OS -eq 'Windows_NT') }
    $osVersion = $null
    try { $osVersion = [Environment]::OSVersion.Version } catch { $osVersion = $null }
    $build = 0
    if ($osVersion) { $build = [int]$osVersion.Build }
    $longPaths = $false
    try {
        $lp = Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' -Name 'LongPathsEnabled' -ErrorAction Stop
        if ($lp -and $null -ne $lp.LongPathsEnabled) { $longPaths = ([int]$lp.LongPathsEnabled -eq 1) }
    } catch { $longPaths = $false }
    $osArgs = @{ WindowsHost = $windowsHost; BuildNumber = $build; LongPathsEnabled = $longPaths }
    if ($osVersion) { $osArgs.OSVersion = $osVersion }
    [void]$checks.Add((Test-WipeDoctorOsBuild @osArgs))

    return [object[]]$checks
}

# 控制台文本（纯函数，便于测试）
function Format-WipeDoctorConsole {
    param(
        [object[]]$Checks = @(),
        [object]$Summary = $null,
        [switch]$DryRun
    )
    if ($null -eq $Summary) { $Summary = Get-WipeDoctorSummary -Checks $Checks }
    $lines = New-Object System.Collections.Generic.List[string]
    [void]$lines.Add('========================================')
    [void]$lines.Add('  PersonalDataWipe Doctor（只读体检）')
    [void]$lines.Add(('  版本: v{0} | 模式: {1}' -f $script:Version, (Get-WipeDoctorModeText -DryRun:$DryRun)))
    [void]$lines.Add('  只读：不删除文件/注册表、不停服务、不杀进程、不写 transcript')
    [void]$lines.Add('========================================')
    $total = @($Checks).Count
    $index = 0
    foreach ($check in @($Checks)) {
        if (-not $check) { continue }
        $index++
        [void]$lines.Add(('[ {0}/{1} ] [{2}] {3}' -f $index, $total, $check.Status, $check.Name))
        [void]$lines.Add(('      实际: {0}' -f $check.Actual))
        [void]$lines.Add(('      期望: {0}' -f $check.Expected))
        $blockingText = if ($check.Blocking) { '是' } else { '否' }
        [void]$lines.Add(('      阻断: {0}' -f $blockingText))
        if ($check.Suggestion) { [void]$lines.Add(('      建议: {0}' -f $check.Suggestion)) }
    }
    [void]$lines.Add('')
    [void]$lines.Add(('汇总: PASS {0} | WARN {1} | FAIL {2} | 阻断项 {3} -> 退出码 {4}' -f `
        $Summary.Pass, $Summary.Warn, $Summary.Fail, $Summary.BlockingFail, $Summary.ExitCode))
    if ($Summary.Fail -gt 0) {
        [void]$lines.Add(('⚠️ 存在 {0} 项 FAIL（退出码 2）；请先处理阻断项再执行真实清理' -f $Summary.Fail))
    }
    if ($DryRun) {
        [void]$lines.Add('→ Doctor 检查完成，继续生成 DryRun 计划摘要（不改变 DryRun 零副作用语义）')
    }
    return [string[]]$lines
}

function Write-WipeDoctorConsole {
    param(
        [object[]]$Checks = @(),
        [object]$Summary = $null,
        [switch]$DryRun,
        [string]$ReportPath = ''
    )
    if ($null -eq $Summary) { $Summary = Get-WipeDoctorSummary -Checks $Checks }
    $lines = Format-WipeDoctorConsole -Checks $Checks -Summary $Summary -DryRun:$DryRun
    foreach ($line in @($lines)) {
        $display = Protect-WipeText -Text ([string]$line)
        $color = 'Gray'
        if ($display -match '\[PASS\]') { $color = 'Green' }
        elseif ($display -match '\[WARN\]') { $color = 'Yellow' }
        elseif ($display -match '\[FAIL\]') { $color = 'Red' }
        elseif ($display -match '^(汇总:|⚠️)') { $color = 'Cyan' }
        elseif ($display -match '^→') { $color = 'Magenta' }
        elseif ($display -match '^(====|  PersonalDataWipe Doctor)') { $color = 'Cyan' }
        Write-Host $display -ForegroundColor $color
    }
    if ($ReportPath) {
        Write-Host (Protect-WipeText -Text ('📄 Doctor 报告已导出: {0}' -f $ReportPath)) -ForegroundColor Green
    }
}

# Doctor 报告导出：JSON（.json）或文本；默认与日志同口径脱敏
function Export-WipeDoctorReport {
    param(
        [string]$Path,
        [object[]]$Checks = @(),
        [object]$Summary = $null,
        [switch]$DryRun,
        [switch]$FullReport
    )
    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    if ($null -eq $Summary) { $Summary = Get-WipeDoctorSummary -Checks $Checks }
    $rows = @()
    foreach ($check in @($Checks)) {
        if (-not $check) { continue }
        $actual = if ($FullReport) { [string]$check.Actual } else { Protect-WipeText -Text ([string]$check.Actual) }
        $expected = if ($FullReport) { [string]$check.Expected } else { Protect-WipeText -Text ([string]$check.Expected) }
        $suggestion = if ($FullReport) { [string]$check.Suggestion } else { Protect-WipeText -Text ([string]$check.Suggestion) }
        $rows += [pscustomobject]@{
            Id         = $check.Id
            Name       = $check.Name
            Status     = $check.Status
            Actual     = $actual
            Expected   = $expected
            Suggestion = $suggestion
            Blocking   = [bool]$check.Blocking
        }
    }
    $warning = if ($FullReport) {
        '本报告含原始个人数据（用户名/计算机名/绝对路径），请勿外发；核查后请删除。'
    } else {
        '本报告已脱敏（用户名/SID/用户目录/机器名），仍可能暴露系统与软件信息，请勿外发；核查后请删除。'
    }
    $header = if ($FullReport) { '⚠️ ' + $warning } else { '# PersonalDataWipe Doctor（已脱敏）' }
    $report = [ordered]@{
        Warning     = $warning
        FullReport  = [bool]$FullReport
        Tool        = 'PersonalDataWipe'
        Version     = $script:Version
        GeneratedAt = (Get-Date).ToString('o')
        Mode        = (Get-WipeDoctorModeText -DryRun:$DryRun)
        Doctor      = [pscustomobject]@{
            Summary  = $Summary
            ExitCode = $Summary.ExitCode
            Checks   = @($rows)
        }
    }
    $resolved = $Path
    try { $resolved = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path) }
    catch {
        try { $resolved = [IO.Path]::GetFullPath($Path) } catch { }
    }
    $parent = Split-Path -Parent $resolved
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force -ErrorAction Stop | Out-Null
    }
    if ($resolved -match '(?i)\.json$') {
        Write-WipeUtf8File -Path $resolved -Content ($report | ConvertTo-Json -Depth 8)
    } else {
        $lines = New-Object System.Collections.ArrayList
        [void]$lines.Add($header)
        [void]$lines.Add(('版本: {0}  生成时间: {1}  模式: {2}' -f $report.Version, $report.GeneratedAt, $report.Mode))
        [void]$lines.Add(('汇总: PASS {0} | WARN {1} | FAIL {2} | 阻断项 {3} | 退出码 {4}' -f `
            $Summary.Pass, $Summary.Warn, $Summary.Fail, $Summary.BlockingFail, $Summary.ExitCode))
        [void]$lines.Add('')
        foreach ($row in $rows) {
            $blockingText = if ($row.Blocking) { '是' } else { '否' }
            $line = ('[{0}] {1} | {2} | 实际: {3} | 期望: {4} | 阻断: {5}' -f `
                $row.Status, $row.Id, $row.Name, $row.Actual, $row.Expected, $blockingText)
            if ($row.Suggestion) { $line += (' | 建议: {0}' -f $row.Suggestion) }
            [void]$lines.Add($line)
        }
        [void]$lines.Add('')
        [void]$lines.Add('⚠️ ' + $warning)
        Write-WipeUtf8File -Path $resolved -Content (($lines -join [Environment]::NewLine) + [Environment]::NewLine)
    }
    return $resolved
}

# -Doctor -DryRun 组合时，Doctor 报告使用同名 .doctor 文件，避免覆盖 DryRun 计划报告
function Get-WipeDoctorCompanionReportPath {
    param([string]$ReportPath)
    if ([string]::IsNullOrWhiteSpace($ReportPath)) { return $null }
    $leaf = Get-WipeDoctorLeafPath -Path $ReportPath
    if (-not $leaf) { $leaf = 'PersonalDataWipe-doctor.txt' }
    $dir = Get-WipeDoctorParentPath -Path $ReportPath
    $dot = $leaf.LastIndexOf('.')
    if ($dot -gt 0) {
        $base = $leaf.Substring(0, $dot)
        $ext = $leaf.Substring($dot)
    } else {
        $base = $leaf
        $ext = '.txt'
    }
    $name = '{0}.doctor{1}' -f $base, $ext
    if ($dir) { return (Join-Path $dir $name) }
    return $name
}

# Doctor 主编排：执行检查 -> 导出报告（可选）-> 打印 -> 返回结果与退出码
function Invoke-WipeDoctor {
    [CmdletBinding()]
    param(
        [string]$LogPath = '',
        [string]$ReportPath = '',
        [switch]$DryRun,
        [object[]]$Checks = $null,
        [switch]$NoConsole
    )
    $checkList = $Checks
    if ($null -eq $checkList) {
        $checkList = @(Get-WipeDoctorChecks -LogPath $LogPath -ReportPath $ReportPath -DryRun:$DryRun)
    } else {
        $checkList = @($checkList)
    }
    $exported = $null
    if ($ReportPath) {
        try {
            $exported = Export-WipeDoctorReport -Path $ReportPath -Checks $checkList -DryRun:$DryRun
        } catch {
            $checkList = @($checkList) + @(New-WipeDoctorCheck -Id 'ReportExport' -Name 'Doctor 报告导出' -Status 'FAIL' `
                -Actual $_.Exception.Message -Expected '报告可写入 -ReportPath' `
                -Suggestion '检查 -ReportPath 父目录权限或改用可写路径' -Blocking $false)
        }
    }
    $summary = Get-WipeDoctorSummary -Checks $checkList
    if (-not $NoConsole) {
        Write-WipeDoctorConsole -Checks $checkList -Summary $summary -DryRun:$DryRun -ReportPath $exported
    }
    return [pscustomobject]@{
        Checks     = @($checkList)
        Summary    = $summary
        ExitCode   = $summary.ExitCode
        ReportPath = $exported
    }
}

# 交互式真实路径输出：直接写控制台，绕开 PowerShell 宿主（避免被 Start-Transcript 记录）；
# 宿主不支持 Console 时退回 Write-Host，保持可见性。
function Write-WipeRawLine {
    param([string]$Text)
    try {
        [Console]::WriteLine($Text)
    } catch {
        Write-Host $Text
    }
}

# 开始前的确认判定（纯函数，可注入 Read-Host 以便测试 EOF）
# 返回：proceed / cancelled / eof / non-interactive-no-confirm
# 交互扩展（v2.6.0）：R 切换当前屏幕的真实路径，V <序号> 查看单项真实路径；
# 两者都只写入屏幕（默认绕过 transcript），不修改计划对象、不写报告/日志。
function Resolve-WipeConfirmation {
    param(
        [bool]$DryRun = $false,
        [bool]$TestMode = $false,
        [bool]$AutoConfirm = $false,
        [bool]$NonInteractive = $false,
        [scriptblock]$ReadHostAction = $null,
        [object]$Plan = $null,
        [int]$PreviewLimit = 50,
        [switch]$FullPreview,
        [scriptblock]$RawWriter = $null
    )
    if ($DryRun -or $TestMode -or $AutoConfirm) { return 'proceed' }
    if ($NonInteractive) { return 'non-interactive-no-confirm' }
    $revealPaths = $false
    while ($true) {
        $answer = $null
        try {
            if ($ReadHostAction) {
                $answer = & $ReadHostAction
            } else {
                $answer = Read-Host "确认执行以上全部清理？(Y/N；R 切换真实路径；V <序号> 查看单项真实路径)"
            }
        } catch {
            # stdin EOF / 宿主不支持 Read-Host：不向上抛裸异常，按取消处理
            $answer = $null
        }
        if ($null -eq $answer -or [string]::IsNullOrWhiteSpace([string]$answer)) { return 'eof' }
        $trimmed = ([string]$answer).Trim()
        if ($trimmed -match '^(?i)Y$') { return 'proceed' }
        if ($trimmed -match '^(?i)N$') { return 'cancelled' }
        if ($trimmed -match '^(?i)R$') {
            if (-not $Plan) {
                Write-Host '  当前没有可切换的计划对象' -ForegroundColor Yellow
                continue
            }
            if ($FullPreview) {
                Write-Host '  [R] 已由 -FullPreview 显示原始路径，无需切换；V <序号> 仍可查看单项' -ForegroundColor Yellow
                continue
            }
            $revealPaths = -not $revealPaths
            $previewLines = @(Format-WipePlanPreview -Plan $Plan -PreviewLimit $PreviewLimit -FullPreview:$FullPreview -RevealPaths:$revealPaths)
            foreach ($previewLine in $previewLines) {
                if ($RawWriter) { & $RawWriter $previewLine } else { Write-WipeRawLine -Text $previewLine }
            }
            if ($revealPaths) {
                Write-Host '  [R] 已切换为原始路径：仅当前屏幕，不写入报告/日志；再次按 R 恢复脱敏' -ForegroundColor Yellow
            } else {
                Write-Host '  [R] 已切换回脱敏路径' -ForegroundColor Yellow
            }
            continue
        }
        if ($trimmed -match '^(?i)V\s+(\d+)$') {
            $requestedIndex = [int]$Matches[1]
            $displayItems = @(Get-WipePlanDisplayItems -Plan $Plan)
            if ($Plan -and $requestedIndex -ge 1 -and $requestedIndex -le $displayItems.Count) {
                $rawLine = Format-WipePlanTargetLine -Item $displayItems[$requestedIndex - 1] -FullPreview -Index $requestedIndex
                if ($RawWriter) { & $RawWriter $rawLine } else { Write-WipeRawLine -Text $rawLine }
            } else {
                $upper = if ($displayItems.Count -gt 0) { [string]$displayItems.Count } else { '0' }
                Write-Host ("  未找到序号 {0}（可用 1 到 {1}；序号见目标行 #N）" -f $requestedIndex, $upper) -ForegroundColor Yellow
            }
            continue
        }
        Write-Host '  无法识别的输入：按取消处理（Y 执行 / N 取消；R 切换真实路径；V <序号> 查看单项）' -ForegroundColor Yellow
        return 'cancelled'
    }
}

# 实际可写日志路径（有副作用：创建目录 + 写探针），失败时依次回退
function Resolve-WipeWritableLogPath {
    param(
        [string]$PreferredPath,
        [string]$FileName,
        [string[]]$CandidateDirectories = @()
    )
    $directories = @()
    if ($PreferredPath) {
        $parent = Split-Path -Parent $PreferredPath
        if ($parent) { $directories += $parent }
        if (-not $FileName) { $FileName = Split-Path -Leaf $PreferredPath }
    }
    foreach ($dir in @($CandidateDirectories)) {
        if ($dir) { $directories += $dir }
    }
    $directories = @($directories | Select-Object -Unique)
    if (-not $FileName) { $FileName = "PersonalDataWipe_{0}.log" -f (Get-Date -Format 'yyyyMMdd_HHmmss') }
    foreach ($dir in $directories) {
        try {
            if (-not (Test-Path -LiteralPath $dir)) {
                New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop | Out-Null
            }
            $probe = Join-Path $dir ('.wipe-write-test-{0}.tmp' -f [guid]::NewGuid().ToString('N'))
            [IO.File]::WriteAllText($probe, '')
            [IO.File]::Delete($probe)
            return (Join-Path $dir $FileName)
        } catch {
            continue
        }
    }
    return $null
}

# 判断目标是否会覆盖当前日志 / 计划报告 / 摘要文件（含父目录与子路径）
function Test-ProtectedWipeArtifact {
    param([string]$Path)
    $target = Get-NormalizedTargetPath -Path $Path
    if (-not $target) { return $false }
    foreach ($artifact in @($script:LogFile, $script:ReportPath, $script:SummaryFile, $script:ResultPath, $script:ResultFile)) {
        if ([string]::IsNullOrWhiteSpace($artifact)) { continue }
        $artifactFull = Get-NormalizedTargetPath -Path $artifact
        if (-not $artifactFull) { continue }
        if ($target -ieq $artifactFull) { return $true }
        if (Test-PathUnderRoot -FullPath $artifactFull -Root $target) { return $true }
        if (Test-PathUnderRoot -FullPath $target -Root $artifactFull) { return $true }
    }
    return $false
}

# DryRun 状态汇总（纯函数）
function Get-DryRunSummary {
    param([object[]]$Targets = @())
    $statuses = @{
        'would-delete'   = 0
        'skipped'        = 0
        'requires-admin' = 0
        'scope-excluded' = 0
    }
    foreach ($target in @($Targets)) {
        if ($target -and $statuses.ContainsKey([string]$target.Status)) {
            $statusKey = [string]$target.Status
            $statuses[$statusKey] = $statuses[$statusKey] + 1
        }
    }
    return [pscustomobject]@{
        Total          = @($Targets).Count
        WouldDelete    = $statuses['would-delete']
        Skipped        = $statuses['skipped']
        RequiresAdmin  = $statuses['requires-admin']
        ScopeExcluded  = $statuses['scope-excluded']
    }
}

function Get-WipeRunModeText {
    if ($script:DryRun -and $script:TestModeExplicit) { return 'dry-run+test-mode' }
    if ($script:DryRun) { return 'dry-run' }
    if ($script:TestMode) { return 'test-mode' }
    return 'real'
}

function Write-WipeUtf8File {
    param([string]$Path, [string]$Content)
    # 带 BOM：Windows PowerShell 5.1 的 Get-Content 默认按 ANSI 读取无 BOM 文件
    $encoding = New-Object System.Text.UTF8Encoding($true)
    [IO.File]::WriteAllText($Path, $Content, $encoding)
}

# 生成 DryRun 计划报告（JSON 或文本），返回规范化后的绝对路径
# 隐私口径：默认与日志一致（用户名/SID/用户目录/机器名脱敏）；-FullReport 才写原始路径，
# 并在报告首行提示含个人数据。条数超过 -MaxReportTargets 时截断并标记。
function Export-WipeDryRunReport {
    param(
        [string]$Path,
        [object[]]$Targets = $null,
        [object[]]$Modules = @(),
        [switch]$FullReport,
        [int]$MaxTargets = 5000,
        # 控制台已经算过的同一份汇总可直接传入，避免报告再全量扫描一遍目标
        [object]$Summary = $null,
        [object[]]$ModuleRows = $null
    )
    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    if ($null -eq $Targets) { $Targets = [object[]]$script:DryRunTargets }
    if ($MaxTargets -lt 0) { $MaxTargets = 0 }
    $total = @($Targets).Count
    if ($null -eq $Summary) { $Summary = Get-DryRunSummary -Targets $Targets }
    # 0 = 不限；截断时只丢 would-delete（DryRun 的 deleted 等价物），
    # skipped/requires-admin/scope-excluded 全部保留，避免报告丢掉“为什么没删”。
    if ($MaxTargets -gt 0 -and $total -gt $MaxTargets) {
        $nonDelete = @($Targets | Where-Object { [string]$_.Status -ne 'would-delete' })
        $budget = [math]::Max(0, $MaxTargets - $nonDelete.Count)
        $kept = New-Object System.Collections.ArrayList
        foreach ($t in $Targets) {
            if ([string]$t.Status -ne 'would-delete') { [void]$kept.Add($t) }
            elseif ($budget -gt 0) { [void]$kept.Add($t); $budget-- }
        }
        $written = @($kept.ToArray())
    } else {
        $written = @($Targets)
    }
    $omitted = $total - $written.Count
    $scope = [pscustomobject]@{
        AllUsers           = [bool]$script:Options.AllUsers
        IncludeOtherDrives = [bool]$script:Options.IncludeOtherDrives
        IncludeRemovable   = [bool]$script:Options.IncludeRemovable
        SystemWide         = [bool]$script:Options.SystemWide
        SecureErase        = [bool]$script:Options.SecureErase
        IncludeVss         = [bool]$script:Options.IncludeVss
        Administrator      = [bool]$script:IsAdministrator
    }
    $moduleRows = if ($null -ne $ModuleRows) { @($ModuleRows) } else { @(Get-DryRunModuleSummary -Targets $Targets -Modules $Modules -FullReport:$FullReport) }
    if ($FullReport) {
        $warning = '本报告含原始个人数据（用户名/计算机名/绝对路径），请勿外发；核查后请删除。'
        $header = '⚠️ ' + $warning
    } else {
        $warning = '本报告已脱敏（用户名/SID/用户目录/机器名），仍可能暴露软件与路径结构，请勿外发；核查后请删除。'
        $header = '# PersonalDataWipe DryRun Plan（已脱敏）'
    }
    $targetRows = @()
    foreach ($target in $written) {
        $displayTarget = if ($FullReport) { $target.Target } else { Protect-WipeText -Text $target.Target }
        $displayDetail = if ($FullReport) { $target.Detail } else { Protect-WipeText -Text $target.Detail }
        $targetRows += [pscustomobject]@{
            Module = $target.Module
            Target = $displayTarget
            Action = $target.Action
            Status = $target.Status
            Detail = $displayDetail
        }
    }
    # 有序哈希：Warning 在 JSON 中保持第一个键，等价于“报告首行提示”
    $plan = [ordered]@{
        Warning     = $warning
        FullReport  = [bool]$FullReport
        Tool        = 'PersonalDataWipe'
        Version     = $script:Version
        GeneratedAt = (Get-Date).ToString('o')
        Mode        = (Get-WipeRunModeText)
        Scope       = $scope
        # 枚举口径：非 -FullPreview 时目标来自「提前停止」的只读枚举，Total 是下限
        PreviewLimit = [int]$script:PreviewLimit
        FullPreview  = [bool]$script:FullPreview
        Summary     = $summary
        Truncated   = ($omitted -gt 0)
        Omitted     = $omitted
        MaxTargets  = $MaxTargets
        Modules     = @($moduleRows)
        Targets     = @($targetRows)
    }

    $resolved = $Path
    try {
        $resolved = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    } catch {
        try { $resolved = [IO.Path]::GetFullPath($Path) } catch { }
    }
    $parent = Split-Path -Parent $resolved
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force -ErrorAction Stop | Out-Null
    }

    if ($resolved -match '(?i)\.json$') {
        $json = $plan | ConvertTo-Json -Depth 8
        Write-WipeUtf8File -Path $resolved -Content $json
    } else {
        $lines = New-Object System.Collections.ArrayList
        [void]$lines.Add($header)
        [void]$lines.Add(('版本: {0}  生成时间: {1}  模式: {2}' -f $plan.Version, $plan.GeneratedAt, $plan.Mode))
        [void]$lines.Add('')
        [void]$lines.Add(('汇总: 总目标 {0} | would-delete {1} | skipped {2} | requires-admin {3} | scope-excluded {4}' -f `
            $summary.Total, $summary.WouldDelete, $summary.Skipped, $summary.RequiresAdmin, $summary.ScopeExcluded))
        if (-not $script:FullPreview) {
            [void]$lines.Add(('枚举口径: -PreviewLimit {0}（提前停止；大目录可能仍有「其余未枚举」项，-FullPreview 才完整递归）' -f $script:PreviewLimit))
        }
        if ($omitted -gt 0) {
            [void]$lines.Add(('⚠️ 已截断：仅写出前 {0} 条，另有 {1} 条未写入（-MaxReportTargets 可调整；汇总按全量统计）' -f $MaxTargets, $omitted))
        }
        [void]$lines.Add('')
        foreach ($row in $targetRows) {
            [void]$lines.Add(('[{0}] {1} | {2} | {3} | {4}' -f $row.Module, $row.Status, $row.Action, $row.Target, $row.Detail))
        }
        [void]$lines.Add('')
        [void]$lines.Add('⚠️ ' + $warning)
        Write-WipeUtf8File -Path $resolved -Content (($lines -join [Environment]::NewLine) + [Environment]::NewLine)
    }
    return $resolved
}

# 结构化运行摘要（脱敏后的模块统计 + 错误表）
function Write-WipeSummaryFile {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    $moduleRows = @()
    foreach ($key in @($script:ModuleStats.Keys | Sort-Object)) {
        $stat = $script:ModuleStats[$key]
        $moduleRows += [pscustomobject]@{
            Id      = $key
            Deleted = $stat.Deleted
            Planned = $stat.Planned
            Failed  = $stat.Failed
            Skipped = $stat.Skipped
            Seconds = $stat.Seconds
        }
    }
    $errors = @()
    foreach ($errorRecord in @($script:ErrorRecords)) {
        $errors += [pscustomobject]@{
            Stage   = $errorRecord.Stage
            Message = (Protect-WipeText -Text $errorRecord.Message)
            Time    = $errorRecord.Time
        }
    }
    $summary = [pscustomobject]@{
        Tool        = 'PersonalDataWipe'
        Version     = $script:Version
        GeneratedAt = (Get-Date).ToString('o')
        Mode        = (Get-WipeRunModeText)
        Totals      = [pscustomobject]@{
            Deleted         = $script:Stats.Deleted
            Planned         = $script:Stats.Planned
            Failed          = $script:Stats.Failed
            Skipped         = $script:Stats.Skipped
            ProcessesKilled = $script:Stats.ProcessesKilled
            LinksSkipped    = $script:Stats.LinksSkipped
        }
        Modules     = @($moduleRows)
        Errors      = @($errors)
    }
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force -ErrorAction Stop | Out-Null
    }
    Write-WipeUtf8File -Path $Path -Content ($summary | ConvertTo-Json -Depth 6)
    return $Path
}

# 正常结束后对 transcript 做二次脱敏（Start-Transcript 头部由宿主写入，只能事后处理）
function Update-WipeTranscriptRedaction {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path)) { return }
    try {
        $text = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop
        $redacted = Protect-WipeText -Text $text
        if ($redacted -ne $text) {
            Write-WipeUtf8File -Path $Path -Content $redacted
        }
    } catch { }
}

# 把路径规范化为绝对路径字符串；相对路径 / 通配符 / 上跳 / 非法字符一律返回 $null
function Get-NormalizedTargetPath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    $p = $Path.Trim().Replace('/', '\')
    if ($p -match '[*?]') { return $null }
    $isUnc = $p.StartsWith('\\')
    if (-not $isUnc -and $p -notmatch '^[A-Za-z]:\\') { return $null }
    $segments = @($p -split '\\' | Where-Object { $_ -ne '' })
    if ($isUnc) {
        if ($segments.Count -lt 2) { return $null }
        $head = '\\' + $segments[0] + '\' + $segments[1]
        $tail = @()
        if ($segments.Count -gt 2) { $tail = $segments[2..($segments.Count - 1)] }
    } else {
        $head = $segments[0].ToUpperInvariant() + '\'
        $tail = @()
        if ($segments.Count -gt 1) { $tail = $segments[1..($segments.Count - 1)] }
    }
    $clean = @()
    foreach ($seg in $tail) {
        if ($seg -eq '.') { continue }
        if ($seg -eq '..') { return $null }
        $clean += $seg
    }
    if ($clean.Count -eq 0) { return $head }
    if ($isUnc) { return $head + '\' + ($clean -join '\') }
    return $head + ($clean -join '\')
}

# 路径层级（盘符根 / UNC 共享根为 0）
function Get-TargetPathDepth {
    param([string]$FullPath)
    if ([string]::IsNullOrWhiteSpace($FullPath)) { return -1 }
    if ($FullPath -match '^[A-Za-z]:\\?$') { return 0 }
    if ($FullPath.StartsWith('\\')) {
        $parts = @($FullPath.Substring(2) -split '\\' | Where-Object { $_ -ne '' })
        if ($parts.Count -le 2) { return 0 }
        return $parts.Count - 2
    }
    if ($FullPath -match '^[A-Za-z]:\\') {
        $parts = @($FullPath.Substring(3) -split '\\' | Where-Object { $_ -ne '' })
        return $parts.Count
    }
    return -1
}

# 判断路径是否位于某个根之下（不含根本身）
function Test-PathUnderRoot {
    param(
        [string]$FullPath,
        [string]$Root
    )
    $normalizedRoot = Get-NormalizedTargetPath -Path $Root
    if (-not $normalizedRoot) { return $false }
    if (-not $normalizedRoot.EndsWith('\')) { $normalizedRoot += '\' }
    if ($FullPath.Length -le $normalizedRoot.Length) { return $false }
    return $FullPath.StartsWith($normalizedRoot, [System.StringComparison]::OrdinalIgnoreCase)
}

# 是否为盘符根 / UNC 共享根
function Test-IsPathRoot {
    param([string]$FullPath)
    return ((Get-TargetPathDepth -FullPath $FullPath) -eq 0)
}

# 文件系统路径边界断言（纯函数）
# 返回 @{ Allowed; Reason; Message; FullPath }
function Test-TargetPathAllowed {
    param(
        [string]$Path,
        [string[]]$AllowedRoots = @(),
        [string[]]$MachineRoots = @(),
        [int]$MinDepth = 2,
        [string]$SystemRoot = $env:SystemRoot
    )
    $verdict = [pscustomobject]@{
        Allowed  = $false
        Reason   = 'Invalid'
        Message  = ''
        FullPath = $null
    }
    if ([string]::IsNullOrWhiteSpace($Path)) {
        $verdict.Message = '空路径'
        return $verdict
    }
    if ($Path.Trim() -match '[*?]') {
        $verdict.Message = '包含通配符'
        return $verdict
    }
    if ($Path.Trim() -match '^\\[^\\]') {
        $verdict.Message = '环境变量展开失败（路径以单个反斜杠开头）'
        return $verdict
    }
    $full = Get-NormalizedTargetPath -Path $Path
    if (-not $full) {
        $verdict.Message = '不是绝对路径、包含上跳（..）或非法字符'
        return $verdict
    }
    $verdict.FullPath = $full
    if ((Get-TargetPathDepth -FullPath $full) -lt $MinDepth) {
        $verdict.Message = "路径层级过浅（可能是盘符根）"
        return $verdict
    }
    # 系统目录拒绝：Windows 目录整体拒绝
    if ($full -match '^[A-Za-z]:\\Windows(\\|$)') {
        $verdict.Message = '位于 Windows 系统目录'
        return $verdict
    }
    if ($SystemRoot) {
        $sysRoot = Get-NormalizedTargetPath -Path $SystemRoot
        if ($sysRoot) {
            if ($full -eq $sysRoot -or (Test-PathUnderRoot -FullPath $full -Root $sysRoot)) {
                $verdict.Message = '位于 Windows 系统目录'
                return $verdict
            }
        }
    }
    # 回收站：仅允许 <盘符>:\$Recycle.Bin\<子项>
    if ($full -match '^[A-Za-z]:\\\$Recycle\.Bin\\') {
        $verdict.Allowed = $true
        $verdict.Reason = 'Allowed'
        return $verdict
    }
    # 机器级根（未开启 -SystemWide 时应被跳过，而不是报非法）
    foreach ($machineRoot in $MachineRoots) {
        if (-not $machineRoot) { continue }
        if (Test-PathUnderRoot -FullPath $full -Root $machineRoot) {
            $verdict.Reason = 'Scope:SystemWide'
            $verdict.Message = '机器级目录（需 -SystemWide）'
            return $verdict
        }
    }
    # 白名单根
    foreach ($root in $AllowedRoots) {
        if (-not $root) { continue }
        if ($full -eq (Get-NormalizedTargetPath -Path $root)) {
            $verdict.Reason = 'Invalid'
            $verdict.Message = '不能删除作用域根目录本身'
            return $verdict
        }
        if (Test-PathUnderRoot -FullPath $full -Root $root) {
            $verdict.Allowed = $true
            $verdict.Reason = 'Allowed'
            return $verdict
        }
    }
    $verdict.Reason = 'Scope:OutOfScope'
    $verdict.Message = '超出默认作用域（其他磁盘需 -IncludeOtherDrives，机器级需 -SystemWide）'
    return $verdict
}

# 注册表路径边界断言（纯函数）
# 默认仅 HKCU；其他 SID / HKU\.DEFAULT 需要 -AllUsers；HKLM 一律拒绝
function Test-RegistryPathAllowed {
    param(
        [string]$Path,
        [switch]$AllUsers,
        [string]$CurrentUserSid
    )
    $verdict = [pscustomobject]@{
        Allowed  = $false
        Reason   = 'Invalid'
        Message  = ''
        FullPath = $null
    }
    if ([string]::IsNullOrWhiteSpace($Path)) {
        $verdict.Message = '空路径'
        return $verdict
    }
    $p = $Path.Trim()
    if ($p -match '[*?]') {
        $verdict.Message = '包含通配符'
        return $verdict
    }
    $verdict.FullPath = $p
    if ($p -match '^(HKCU:|HKEY_CURRENT_USER|Registry::HKEY_CURRENT_USER|Microsoft\.PowerShell\.Core\\Registry::HKEY_CURRENT_USER)') {
        $verdict.Allowed = $true
        $verdict.Reason = 'Allowed'
        return $verdict
    }
    if ($p -match '^(HKLM:|HKEY_LOCAL_MACHINE|Registry::HKEY_LOCAL_MACHINE)') {
        $verdict.Message = 'HKLM 不在本工具作用域内'
        return $verdict
    }
    if ($p -match '^(HKU[:\\]|HKEY_USERS|Registry::HKEY_USERS|Microsoft\.PowerShell\.Core\\Registry::HKEY_USERS)') {
        $sid = $null
        if ($p -match '(S-1-5-21-[0-9\-]+)') { $sid = $Matches[1] }
        elseif ($p -match '(S-1-5-18)') { $sid = $Matches[1] }
        elseif ($p -match '\.DEFAULT') { $sid = '.DEFAULT' }
        if ($sid -and $CurrentUserSid -and ($sid -eq $CurrentUserSid)) {
            $verdict.Allowed = $true
            $verdict.Reason = 'Allowed'
            return $verdict
        }
        if ($AllUsers) {
            $verdict.Allowed = $true
            $verdict.Reason = 'Allowed'
            return $verdict
        }
        $verdict.Reason = 'Scope:AllUsers'
        $verdict.Message = '其他用户 / 默认配置单元（需 -AllUsers）'
        return $verdict
    }
    $verdict.Message = '不是受支持的注册表路径'
    return $verdict
}

# HKU\.DEFAULT 计划状态（纯函数）：默认不处理；-AllUsers 下再区分不存在 / 需管理员
function Get-WipeHkuDefaultStatus {
    param(
        [bool]$AllUsers = $false,
        [bool]$Administrator = $false,
        [bool]$Exists = $true
    )
    if (-not $AllUsers) { return 'scope-excluded' }
    # 先判权限：非管理员可能读不到 HKU\.DEFAULT，避免把“无权限”误报为“不存在”
    if (-not $Administrator) { return 'requires-admin' }
    if (-not $Exists) { return 'skipped' }
    return 'would-delete'
}

# ============================================================
# 运行时辅助（有副作用）
# ============================================================

function Test-IsAdministrator {
    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($identity)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        return $false
    }
}

function Get-CurrentUserSid {
    try {
        return [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    } catch {
        return $null
    }
}

# 重置一次运行的全局状态（每次 Start 都重新初始化，避免重复运行串状态）
function Initialize-WipeState {
    param(
        [hashtable]$Options,
        [bool]$TestModeEnabled
    )
    $script:ErrorRecords = @()
    $script:Stats = @{ Deleted = 0; Planned = 0; Failed = 0; Skipped = 0; ProcessesKilled = 0; LinksSkipped = 0 }
    $script:ModuleStats = @{}
    $script:OpCounter = 0
    $script:TestMode = $TestModeEnabled
    $script:Options = $Options
    $script:TranscriptActive = $false
    $script:TestModeExplicit = $false
    $script:DryRun = [bool]($Options.ContainsKey('DryRun') -and $Options.DryRun)
    $script:DoctorMode = [bool]($Options.ContainsKey('Doctor') -and $Options.Doctor)
    Reset-DryRunTargets
    Reset-WipeResultTargets
    Reset-WipePlanCache
    $script:DryRunFullReport = [bool]($Options.ContainsKey('FullReport') -and $Options.FullReport)
    # 0 = 不限（-MaxReportTargets 0）；负数已在参数校验阶段拒绝
    $script:DryRunMaxTargets = if ($Options.ContainsKey('MaxReportTargets')) { [int]$Options.MaxReportTargets } else { 5000 }
    $script:PreviewLimit = if ($Options.ContainsKey('PreviewLimit') -and [int]$Options.PreviewLimit -gt 0) { [int]$Options.PreviewLimit } else { 50 }
    $script:MaxScanEntries = if ($Options.ContainsKey('MaxScanEntries') -and [int]$Options.MaxScanEntries -gt 0) { [int]$Options.MaxScanEntries } else { 0 }
    $script:ScanTruncated = $false
    $script:ScanUnenumerated = 0
    $script:ProcessBlocked = $false
    $script:FullPreview = [bool]($Options.ContainsKey('FullPreview') -and $Options.FullPreview)
    $script:CurrentModule = $null
    $script:SummaryFile = $null
    if ($Options.ContainsKey('ReportPath')) { $script:ReportPath = $Options.ReportPath } else { $script:ReportPath = $null }
    if ($Options.ContainsKey('ResultPath') -and -not [string]::IsNullOrWhiteSpace([string]$Options.ResultPath)) {
        $script:ResultPath = [string]$Options.ResultPath
    } else {
        $script:ResultPath = $null
    }
    $script:ResultFile = $null
    $script:IsAdministrator = Test-IsAdministrator
    $script:CurrentUserSid = Get-CurrentUserSid

    $roots = @()
    foreach ($candidate in @($env:USERPROFILE, $env:APPDATA, $env:LOCALAPPDATA, $env:TEMP)) {
        if ($candidate) { $roots += $candidate }
    }
    $machineRoots = @()
    foreach ($candidate in @($env:ProgramData, $env:ProgramFiles, ${env:ProgramFiles(x86)})) {
        if (-not $candidate) { continue }
        if ($Options.SystemWide) { $roots += $candidate } else { $machineRoots += $candidate }
    }
    if ($Options.IncludeOtherDrives) {
        # 非系统盘：允许其下的用户自选目标（盘符根本身仍被 MinDepth 拦住）
        $systemDrive = $env:SystemDrive
        foreach ($letter in [char[]]'CDEFGHIJKLMNOPQRSTUVWXYZ') {
            $driveRoot = "${letter}:\"
            if ($systemDrive -and ($driveRoot -eq "$systemDrive\")) { continue }
            $roots += $driveRoot
        }
    }
    $script:AllowedPathRoots = $roots
    $script:DisabledMachineRoots = $machineRoots

    if ($script:LogPathOverride) {
        $script:LogFile = $script:LogPathOverride
    } elseif ($script:DryRun) {
        # DryRun 不写 transcript / 真实日志；报告由 -ReportPath 显式指定
        $script:LogFile = $null
    } else {
        $script:LogFile = Get-PreferredWipeLogPath -Override $null
    }
}

# ========== 辅助：错误收集（写入前脱敏；默认同时计入 Failed）==========
# 统一口径：错误表里的每一条记录都计入 Failed，避免“错误表有内容但退出码 0”。
# 调用方不再自行 $script:Stats.Failed++，避免同一事件被重复计数。
function Add-ErrorItem {
    param(
        [string]$Stage,
        [string]$Message,
        [switch]$NoCount
    )
    $script:ErrorRecords += [PSCustomObject]@{
        Stage   = (Protect-WipeText -Text $Stage)
        Message = (Protect-WipeText -Text $Message)
        Time    = (Get-Date -Format "HH:mm:ss")
    }
    if (-not $NoCount) { $script:Stats.Failed++ }
}

# ========== 辅助：DryRun 目标记录 ==========
# 目标按原样保存在内存（-FullReport 需要原始路径）；控制台与报告出口统一脱敏。
# 容器用 List[object]：数组 += 在大目录下是 O(N²)，且会放大 GC 压力。
function Reset-DryRunTargets {
    $script:DryRunTargets = New-Object System.Collections.Generic.List[object]
}

function Add-DryRunTarget {
    param(
        [string]$Target,
        [string]$Action,
        [string]$Status = 'would-delete',
        [string]$Detail = '',
        [string]$Stage = ''
    )
    if (-not $script:DryRun) { return }
    $allowedStatuses = @('would-delete', 'skipped', 'requires-admin', 'scope-excluded')
    if ($allowedStatuses -notcontains $Status) {
        # 未知状态会让汇总静默丢行，直接抛错由模块循环记录
        throw "Add-DryRunTarget: 未知状态 '$Status'（允许：$($allowedStatuses -join ', ')）"
    }
    $module = if ($script:CurrentModule) { $script:CurrentModule } else { 'Unknown' }
    $stageText = if (-not [string]::IsNullOrWhiteSpace($Stage)) { $Stage } else { $module }
    # 兼容 dot-source / 测试里把 DryRunTargets 重置成数组的写法：首次写入时升级为 List
    if ($script:DryRunTargets -isnot [System.Collections.Generic.List[object]]) {
        $upgraded = New-Object System.Collections.Generic.List[object]
        foreach ($existing in [object[]]$script:DryRunTargets) {
            if ($null -ne $existing) { [void]$upgraded.Add($existing) }
        }
        $script:DryRunTargets = $upgraded
    }
    [void]$script:DryRunTargets.Add([PSCustomObject]@{
        Module = $module
        Target = $Target
        Action = $Action
        Status = $Status
        Detail = $Detail
        Stage  = $stageText
    })
}

# 按模块聚合 DryRun 目标（纯函数）：控制台只展示聚合行 + 少量样例，避免数万行刷屏
# 单次遍历：先把每个模块的计数与样例累积到字典，再按模块表顺序输出（不再按模块各扫一遍全表）
function Get-DryRunModuleSummary {
    param(
        [object[]]$Targets = @(),
        [object[]]$Modules = @(),
        [switch]$FullReport,
        [int]$SampleCount = 3
    )
    $order = New-Object System.Collections.Generic.List[string]
    $names = @{}
    foreach ($module in @($Modules)) {
        if (-not $module -or -not $module.Id) { continue }
        $id = [string]$module.Id
        if (-not $names.ContainsKey($id)) {
            $names[$id] = [string]$module.Name
            [void]$order.Add($id)
        }
    }
    $buckets = @{}
    foreach ($target in @($Targets)) {
        if (-not $target -or -not $target.Module) { continue }
        $id = [string]$target.Module
        if (-not $buckets.ContainsKey($id)) {
            $buckets[$id] = [pscustomobject]@{
                Total         = 0
                WouldDelete   = 0
                Skipped       = 0
                RequiresAdmin = 0
                ScopeExcluded = 0
                Samples       = (New-Object System.Collections.Generic.List[string])
            }
            if (-not $names.ContainsKey($id)) {
                $names[$id] = $id
                [void]$order.Add($id)
            }
        }
        $bucket = $buckets[$id]
        $bucket.Total++
        switch ([string]$target.Status) {
            'would-delete'   { $bucket.WouldDelete++ }
            'skipped'        { $bucket.Skipped++ }
            'requires-admin' { $bucket.RequiresAdmin++ }
            'scope-excluded' { $bucket.ScopeExcluded++ }
        }
        if ($SampleCount -gt 0 -and $bucket.Samples.Count -lt $SampleCount) {
            $sampleTarget = if ($FullReport) { $target.Target } else { Protect-WipeText -Text $target.Target }
            [void]$bucket.Samples.Add(('[{0}] {1}' -f $target.Status, $sampleTarget))
        }
    }
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($id in $order) {
        $bucket = $buckets[$id]
        # 控制台/报告只展示有目标的模块，避免 21 行空表
        if (-not $bucket -or $bucket.Total -eq 0) { continue }
        [void]$rows.Add([pscustomobject]@{
            Id            = $id
            Name          = $names[$id]
            Total         = $bucket.Total
            WouldDelete   = $bucket.WouldDelete
            Skipped       = $bucket.Skipped
            RequiresAdmin = $bucket.RequiresAdmin
            ScopeExcluded = $bucket.ScopeExcluded
            Samples       = [object[]]$bucket.Samples
        })
    }
    return [object[]]$rows
}

# ============================================================
# 逐目标结构化结果（personaldatawipe.results/v1）
# ============================================================
# 目的：每次运行留下「每个实际处理目标」的结果，而不是只有计数。
# 隐私：内存保留原始路径（-FullReport 需要），写出文件时默认按日志口径脱敏。
# 稳定标识：TargetId = SHA256(module|unit|normalized_path) 前 12 位，同一目标跨运行可重算；
#           同一次运行内身份相同的重复条目追加 -2 / -3 序号（保证结果文件里唯一）。
# 计划指纹：PlanHash = SHA256(版本 + 作用域开关 + 选中模块 + 排序后的目标身份) 前 16 位；
#           目标集合 / 模块 / 作用域 / 版本任一变化都会改变它。
# DryRun：不产生实际执行结果，逐目标结果由计划目标推导，只包含 planned 与只读观测状态
#         （skipped / not-found / protected / out-of-scope），绝不会出现 deleted / failed。

function Get-WipeSha256Hex {
    param([string]$Text, [int]$Length = 16)
    if ($Length -lt 1) { $Length = 16 }
    if ($Length -gt 64) { $Length = 64 }
    $algorithm = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes([string]$Text)
        $hash = $algorithm.ComputeHash($bytes)
    } finally {
        $algorithm.Dispose()
    }
    $hex = -join ($hash | ForEach-Object { $_.ToString('x2') })
    if ($Length -ge $hex.Length) { return $hex }
    return $hex.Substring(0, $Length)
}

# 目标身份规范化（纯函数）：大小写、分隔符、注册表提供程序前缀统一，去掉尾部反斜杠。
# 只用于 TargetId / PlanHash，不用于删除判定，也不用于展示。
function Get-WipeTargetIdentity {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return '' }
    $value = $Path.Trim()
    $value = $value -replace '(?i)^Registry::HKEY_USERS', 'HKU:'
    $value = $value -replace '(?i)^Registry::HKEY_CURRENT_USER', 'HKCU:'
    $value = $value -replace '(?i)^Registry::HKEY_LOCAL_MACHINE', 'HKLM:'
    $value = $value -replace '(?i)^HKEY_USERS(?=\\|:)', 'HKU'
    $value = $value -replace '(?i)^HKEY_CURRENT_USER(?=\\|:)', 'HKCU'
    $value = $value -replace '(?i)^HKEY_LOCAL_MACHINE(?=\\|:)', 'HKLM'
    $value = $value.Replace('/', '\')
    $isRegistry = $value -match '^(?i)(HKU|HKCU|HKLM|HKCR|HKCC):'
    if ($isRegistry) {
        $value = $value.TrimEnd('\')
    } elseif ($value.Length -gt 3) {
        $value = $value.TrimEnd('\')
    }
    return $value.ToLowerInvariant()
}

# TargetId（12 位十六进制）：module|unit|normalized_path 的 SHA256 前 12 位。
# -Counters 传 hashtable 可复用独立计数表（DryRun 结果推导与真实运行口径一致）。
function New-WipeTargetId {
    param(
        [string]$Module,
        [string]$Unit = 'path',
        [string]$Path,
        [hashtable]$Counters = $null
    )
    $moduleKey = if ([string]::IsNullOrWhiteSpace($Module)) { 'UNKNOWN' } else { $Module.Trim().ToUpperInvariant() }
    $unitKey = if ([string]::IsNullOrWhiteSpace($Unit)) { 'other' } else { $Unit.Trim().ToLowerInvariant() }
    $identity = Get-WipeTargetIdentity -Path $Path
    $payload = '{0}|{1}|{2}' -f $moduleKey, $unitKey, $identity
    $base = Get-WipeSha256Hex -Text $payload -Length 12
    $table = if ($null -ne $Counters) { $Counters } else { $script:ResultIdCounters }
    if ($null -eq $table) {
        $table = @{}
        $script:ResultIdCounters = $table
    }
    if ($table.ContainsKey($payload)) {
        $next = [int]$table[$payload] + 1
        $table[$payload] = $next
        return ('{0}-{1}' -f $base, $next)
    }
    $table[$payload] = 1
    return $base
}

# 执行动作 → 删除单位（结果文件的 Unit 字段）；与 DryRun 目标对齐，保证同一目标两种模式 TargetId 一致
function Get-WipeUnitFromAction {
    param([string]$Action)
    switch ([string]$Action) {
        'DeletePath' { return 'path' }
        'DeleteLink' { return 'link' }
        'DeleteRegistryKey' { return 'registry-key' }
        'DeleteRegistryValue' { return 'registry-value' }
        'DeletePathWildcard' { return 'wildcard' }
        'StopProcess' { return 'process' }
        'CloseProcessWindow' { return 'process' }
        'ResetAppx' { return 'appx' }
        'ClearEventLog' { return 'event-log' }
        'DeleteWslPath' { return 'wsl' }
        'ClearWslGitConfig' { return 'wsl-git-config' }
        'DeleteCredential' { return 'credential' }
        'ClearPasswordVault' { return 'vault' }
        'ClearClipboard' { return 'command' }
        'StopService' { return 'service' }
        'EnumerateWSL' { return 'wsl' }
        'WipeFreeSpace' { return 'secure-erase' }
        'DeleteShadowCopies' { return 'vss' }
        'ClearRecycleBin' { return 'recycle-bin' }
        default { return 'other' }
    }
}

# 敏感目标识别（纯函数）：只用于结果文件的 Sensitive 标记（提示内容性质），不参与删除判定
function Test-WipeSensitiveTarget {
    param([string]$Path, [string]$Unit = 'path')
    if ($Unit -in @('credential', 'vault')) { return $true }
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    $patterns = @(
        '(?i)\.ssh(\\|$)'
        '(?i)\.aws(\\|$)'
        '(?i)\.kube(\\|$)'
        '(?i)\.docker(\\|$)'
        '(?i)\.config\\gcloud'
        '(?i)\.git-credentials'
        '(?i)\.netrc'
        '(?i)\\microsoft\\protect(\\|$)'
        '(?i)\\microsoft\\ngc(\\|$)'
        '(?i)\\microsoft\\credentials(\\|$)'
        '(?i)\\identitycrl(\\|$)'
        '(?i)\\identitystore(\\|$)'
        '(?i)\\protectedstorage(\\|$)'
        '(?i)\\login data$'
        '(?i)\\web data$'
        '(?i)\\' + 'loginusers\.vdf$'
        '(?i)\\ssfn'
        '(?i)internet explorer\\main'
        '(?i)\\licensing(\\|$)'
        '(?i)huggingface'
        '(?i)hosts\.yml$'
    )
    foreach ($pattern in $patterns) {
        if ($Path -match $pattern) { return $true }
    }
    return $false
}

function Reset-WipeResultTargets {
    $script:ResultTargets = New-Object System.Collections.Generic.List[object]
    $script:ResultIdCounters = @{}
}

# 安全转数组：部分 PowerShell 构建对 New-Object 创建的泛型 List 直接做 @() 会抛
# “Argument types do not match”，这里对 List 统一走 ToArray()（语义等价于 @()）。
function ConvertTo-WipeResultArray {
    param($InputObject)
    if ($null -eq $InputObject) { return @() }
    if ($InputObject -is [System.Collections.Generic.List[object]]) { return $InputObject.ToArray() }
    return @($InputObject)
}

# 记录一个逐目标结果。DryRun 下不写 target 行（由计划目标推导 planned 行）；
# 目标级 failed/blocked 改记 Errors[]，保证 DryRun 结果不出现 failed 行但仍能退出 2。
function Add-WipeTargetResult {
    param(
        [string]$Path,
        [string]$Status,
        [string]$Unit = 'path',
        [string]$Module,
        [string]$Stage = '',
        [string]$Action = '',
        [string]$Reason = '',
        [string]$ErrorCode = '',
        [long]$Bytes = 0,
        [int]$Attempt = 1,
        [int]$DurationMs = 0,
        [switch]$Sensitive
    )
    if ($script:DryRun) {
        # DryRun 结果只写 planned（由 DryRunTargets 派生）；目标级失败改记非目标错误，
        # 既保留失败明细与退出码 2，又不会让计划结果里出现 failed 行。
        if ($Status -in @('failed', 'blocked')) {
            $stageText = if (-not [string]::IsNullOrWhiteSpace($Stage)) { $Stage } elseif ($script:CurrentModule) { $script:CurrentModule } else { 'Unknown' }
            Add-ErrorItem -Stage $stageText -Message ("{0}: {1}" -f $Path, $Reason)
        }
        return $null
    }
    if ($script:WipeResultStatuses -notcontains $Status) {
        throw "Add-WipeTargetResult: 未知状态 '$Status'（允许：$($script:WipeResultStatuses -join ', ')）"
    }
    if ($script:WipeResultUnits -notcontains $Unit) {
        throw "Add-WipeTargetResult: 未知删除单位 '$Unit'（允许：$($script:WipeResultUnits -join ', ')）"
    }
    # 兼容测试把 ResultTargets 重置成数组的写法：首次写入时升级为 List
    if (-not $script:ResultTargets -or $script:ResultTargets -isnot [System.Collections.Generic.List[object]]) {
        $upgraded = New-Object System.Collections.Generic.List[object]
        foreach ($existing in [object[]]$script:ResultTargets) {
            if ($null -ne $existing) { [void]$upgraded.Add($existing) }
        }
        $script:ResultTargets = $upgraded
    }
    $moduleId = if ($Module) { $Module } elseif ($script:CurrentModule) { $script:CurrentModule } else { 'Unknown' }
    $stageText = if (-not [string]::IsNullOrWhiteSpace($Stage)) { $Stage } else { $moduleId }
    $recordPath = if ([string]::IsNullOrWhiteSpace($Path)) { '<empty>' } else { $Path }
    $targetId = New-WipeTargetId -Module $moduleId -Unit $Unit -Path $recordPath
    [void]$script:ResultTargets.Add([pscustomobject]@{
        TargetId   = $targetId
        Module     = $moduleId
        Unit       = $Unit
        Stage      = $stageText
        Action     = $Action
        Path       = $recordPath
        Status     = $Status
        Reason     = $Reason
        ErrorCode  = $ErrorCode
        Bytes      = [long]$Bytes
        DurationMs = [int]$DurationMs
        Attempt    = [int]$Attempt
        Sensitive  = ([bool]$Sensitive -or (Test-WipeSensitiveTarget -Path $recordPath -Unit $Unit))
    })
    # 失败即时可见（最终仍会在主流程用 Update-WipeStatsFromResultRows 全量重算，二者同源）
    if ($Status -in @('failed', 'blocked')) { $script:Stats.Failed++ }
    return $targetId
}

# 删除失败错误分类（纯函数）：供结果文件的 ErrorCode 使用，词表固定
function Get-WipeResultErrorCode {
    param([string]$Message, [string]$Default = 'unknown')
    if ([string]::IsNullOrWhiteSpace($Message)) { return $Default }
    if ($Message -match '(?i)being used|in use|正在使用|占用|locked') { return 'in-use' }
    if ($Message -match '(?i)access|denied|拒绝访问|Unauthorized') { return 'access-denied' }
    if ($Message -match '(?i)not exist|not found|找不到|不存在') { return 'not-found' }
    if ($Message -match '(?i)junction|reparse|符号链接') { return 'ancestor-junction' }
    if ($Message -match '(?i)service|服务') { return 'service-failed' }
    return $Default
}

# DryRun 计划目标 → 结果行（只读观测，绝不产生 deleted / failed）
function Get-WipeResultRowsFromPlanTargets {
    param([object[]]$Targets = @())
    $rows = New-Object System.Collections.Generic.List[object]
    $counters = @{}
    foreach ($target in @($Targets)) {
        if (-not $target) { continue }
        # requires-admin 不再折叠成 out-of-scope：它是「在作用域内但缺权限」，单独用 skipped + 原因表达
        $status = switch ([string]$target.Status) {
            'would-delete' { 'planned' }
            'scope-excluded' { 'out-of-scope' }
            'requires-admin' { 'skipped' }
            default { 'skipped' }
        }
        $reason = [string]$target.Detail
        if ([string]$target.Status -eq 'requires-admin' -and -not $reason) { $reason = 'requires-admin' }
        if ($status -eq 'skipped') {
            switch ($reason) {
                'not-found' { $status = 'not-found' }
                'no-match' { $status = 'not-found' }
                'parent-not-found' { $status = 'not-found' }
                'not-running' { $status = 'not-found' }
                'protected-log-or-report' { $status = 'protected' }
            }
        }
        $unit = Get-WipeUnitFromAction -Action ([string]$target.Action)
        $moduleId = if ($target.Module) { [string]$target.Module } else { 'Unknown' }
        $rowPath = if ([string]::IsNullOrWhiteSpace([string]$target.Target)) { '<empty>' } else { [string]$target.Target }
        $stageText = if ($target.Stage) { [string]$target.Stage } else { $moduleId }
        $targetId = New-WipeTargetId -Module $moduleId -Unit $unit -Path $rowPath -Counters $counters
        $errorCode = ''
        if ($status -eq 'out-of-scope' -and $reason) { $errorCode = 'scope-excluded' }
        elseif ($status -in @('not-found', 'protected')) { $errorCode = $status }
        elseif ([string]$target.Status -eq 'requires-admin') { $errorCode = 'requires-admin' }
        [void]$rows.Add([pscustomobject]@{
            TargetId   = $targetId
            Module     = $moduleId
            Unit       = $unit
            Stage      = $stageText
            Action     = [string]$target.Action
            Path       = $rowPath
            Status     = $status
            Reason     = $reason
            ErrorCode  = $errorCode
            Bytes      = [long]0
            DurationMs = 0
            Attempt    = 0
            Sensitive  = (Test-WipeSensitiveTarget -Path $rowPath -Unit $unit)
        })
    }
    return [object[]]$rows
}

# 结果汇总（纯函数）：按状态计数；非目标错误（Errors[]）并入 Failed，保证计数与明细同时存在
function Get-WipeResultSummary {
    param([object[]]$Rows = @(), [int]$ErrorCount = 0)
    $counts = @{
        'deleted' = 0; 'skipped' = 0; 'failed' = 0; 'protected' = 0
        'out-of-scope' = 0; 'not-found' = 0; 'planned' = 0; 'blocked' = 0
    }
    foreach ($row in @($Rows)) {
        if (-not $row) { continue }
        $key = [string]$row.Status
        if ($counts.ContainsKey($key)) { $counts[$key] = [int]$counts[$key] + 1 }
    }
    if ($ErrorCount -lt 0) { $ErrorCount = 0 }
    return [pscustomobject]@{
        Total       = @($Rows).Count
        Deleted     = $counts['deleted']
        # Failed = 失败目标 + blocked 目标 + 非目标错误（Errors[] 提供明细）
        Failed      = $counts['failed'] + $counts['blocked'] + $ErrorCount
        TargetFailed = $counts['failed']
        Blocked     = $counts['blocked']
        Errors      = $ErrorCount
        Skipped     = $counts['skipped']
        Protected   = $counts['protected']
        OutOfScope  = $counts['out-of-scope']
        NotFound    = $counts['not-found']
        Planned     = $counts['planned']
    }
}

# 按模块聚合结果（纯函数）：控制台只输出聚合行，失败明细单独打印
function Get-WipeResultModuleSummary {
    param([object[]]$Rows = @(), [object[]]$Modules = @())
    $order = New-Object System.Collections.Generic.List[string]
    $buckets = @{}
    foreach ($module in @($Modules)) {
        if (-not $module -or -not $module.Id) { continue }
        $id = [string]$module.Id
        if (-not $order.Contains($id)) { [void]$order.Add($id) }
    }
    foreach ($row in @($Rows)) {
        if (-not $row) { continue }
        $id = [string]$row.Module
        if (-not $buckets.ContainsKey($id)) {
            $buckets[$id] = [pscustomobject]@{
                Total = 0; Deleted = 0; Failed = 0; Blocked = 0; Skipped = 0; Planned = 0
            }
            if (-not $order.Contains($id)) { [void]$order.Add($id) }
        }
        $bucket = $buckets[$id]
        $bucket.Total++
        switch ([string]$row.Status) {
            'deleted' { $bucket.Deleted++ }
            'failed' { $bucket.Failed++ }
            'blocked' { $bucket.Blocked++ }
            'planned' { $bucket.Planned++ }
            default { $bucket.Skipped++ }
        }
    }
    $result = New-Object System.Collections.Generic.List[object]
    foreach ($id in $order) {
        if (-not $buckets.ContainsKey($id)) { continue }
        $bucket = $buckets[$id]
        [void]$result.Add([pscustomobject]@{
            Id      = $id
            Total   = $bucket.Total
            Deleted = $bucket.Deleted
            Failed  = $bucket.Failed
            Blocked = $bucket.Blocked
            Skipped = $bucket.Skipped
            Planned = $bucket.Planned
        })
    }
    return [object[]]$result
}

# 单一计数源：Stats 全部由逐目标结果（+ 非目标 Errors）派生。
# 任何模块都不再手工维护 Deleted/Failed/Skipped；控制台、LegacyStats、退出码共用这一份数字。
function Update-WipeStatsFromResultRows {
    param([object[]]$Rows = @())
    $rows = @($Rows)
    $counts = @{
        'deleted' = 0; 'skipped' = 0; 'failed' = 0; 'protected' = 0
        'out-of-scope' = 0; 'not-found' = 0; 'planned' = 0; 'blocked' = 0
    }
    $processes = 0
    $links = 0
    foreach ($row in $rows) {
        if (-not $row) { continue }
        $key = [string]$row.Status
        if ($counts.ContainsKey($key)) { $counts[$key] = [int]$counts[$key] + 1 }
        if ([string]$row.Unit -eq 'process' -and [string]$row.Status -eq 'deleted') { $processes++ }
        if ([string]$row.Unit -eq 'link' -and [string]$row.Status -in @('deleted', 'planned')) { $links++ }
    }
    $errorCount = @($script:ErrorRecords).Count
    $script:Stats.Deleted = $counts['deleted']
    $script:Stats.Planned = $counts['planned']
    $script:Stats.Skipped = $counts['skipped'] + $counts['protected'] + $counts['out-of-scope'] + $counts['not-found']
    $script:Stats.Failed = $counts['failed'] + $counts['blocked'] + $errorCount
    $script:Stats.ProcessesKilled = $processes
    $script:Stats.LinksSkipped = $links
}

# 计划指纹（纯函数）：版本 + 作用域开关 + 选中模块 + 排序后的目标身份
function Get-WipePlanHash {
    param(
        [string]$Version,
        $Scope = @{},
        [string[]]$Modules = @(),
        [string[]]$TargetIdentities = @()
    )
    $scopeKeys = @('AllUsers', 'IncludeOtherDrives', 'IncludeRemovable', 'SystemWide', 'SecureErase', 'IncludeVss')
    $scopeParts = @()
    foreach ($key in $scopeKeys) {
        $enabled = 0
        if ($null -ne $Scope -and $Scope.Contains($key) -and $Scope[$key]) { $enabled = 1 }
        $scopeParts += ('{0}={1}' -f $key, $enabled)
    }
    $modulePart = ((@($Modules) |
        Where-Object { $_ } |
        ForEach-Object { ([string]$_).Trim().ToUpperInvariant() } |
        Sort-Object -Unique) -join ',')
    $identities = @(@($TargetIdentities) |
        Where-Object { $_ } |
        ForEach-Object { ([string]$_).ToLowerInvariant() } |
        Sort-Object -Unique)
    $targetDigest = Get-WipeSha256Hex -Text ($identities -join "`n") -Length 16
    $canonical = @(
        'personaldatawipe.plan/v1'
        ('version=' + [string]$Version)
        ('scope=' + ($scopeParts -join ';'))
        ('modules=' + $modulePart)
        ('targets=' + $targetDigest)
        ('count=' + $identities.Count)
    ) -join "`n"
    return (Get-WipeSha256Hex -Text $canonical -Length 16)
}

# 结果文件默认路径：与结构化摘要同目录的 *.results.json（summary.json → results.json）
function Get-WipeDefaultResultPath {
    $base = $null
    if (-not [string]::IsNullOrWhiteSpace($script:SummaryFile)) {
        $base = $script:SummaryFile
    } elseif (-not [string]::IsNullOrWhiteSpace($script:LogFile)) {
        $base = $script:LogFile
    }
    if ($base) {
        if ($base -match '(?i)\.summary\.json$') {
            return ($base -replace '(?i)\.summary\.json$', '.results.json')
        }
        return [IO.Path]::ChangeExtension($base, '.results.json')
    }
    $safeCandidates = @(Get-WipeLogPathCandidatesSafe -Candidates (Get-WipeLogPathCandidates) `
        -Public $env:PUBLIC -ScopeRoots @($script:AllowedPathRoots))
    $fileName = 'PersonalDataWipe_{0}.results.json' -f (Get-Date -Format 'yyyyMMdd_HHmmss')
    return (Resolve-WipeWritableLogPath -PreferredPath $null -FileName $fileName -CandidateDirectories $safeCandidates)
}

# 写出逐目标结果文件（JSON；Warning 为第一个键，等价于“首行提示含个人数据”）
function Write-WipeResultsFile {
    param(
        [string]$Path,
        [object[]]$Rows = $null,
        [object[]]$Modules = @(),
        [switch]$FullReport,
        [int]$MaxTargets = 5000
    )
    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    # 0 = 不限；只有正数才截断
    if ($MaxTargets -lt 0) { $MaxTargets = 0 }
    $rows = if ($null -ne $Rows) { ConvertTo-WipeResultArray $Rows } else { ConvertTo-WipeResultArray $script:ResultTargets }
    # Windows PowerShell 5.1 下函数返回单元素数组会被展开成标量，这里强制收敛为数组
    $rows = @($rows)
    $summary = Get-WipeResultSummary -Rows $rows -ErrorCount @($script:ErrorRecords).Count
    $moduleIds = @($Modules | Where-Object { $_ -and $_.Id } | ForEach-Object { [string]$_.Id })
    $scopeTable = [ordered]@{
        AllUsers           = [bool]$script:Options.AllUsers
        IncludeOtherDrives = [bool]$script:Options.IncludeOtherDrives
        IncludeRemovable   = [bool]$script:Options.IncludeRemovable
        SystemWide         = [bool]$script:Options.SystemWide
        SecureErase        = [bool]$script:Options.SecureErase
        IncludeVss         = [bool]$script:Options.IncludeVss
    }
    $identities = New-Object System.Collections.Generic.List[string]
    foreach ($row in $rows) {
        if (-not $row) { continue }
        [void]$identities.Add(('{0}|{1}|{2}' -f ([string]$row.Module).ToUpperInvariant(), [string]$row.Unit, (Get-WipeTargetIdentity -Path ([string]$row.Path))))
    }
    $planHash = Get-WipePlanHash -Version $script:Version -Scope $scopeTable -Modules $moduleIds -TargetIdentities ([string[]]$identities)
    # 截断保护：非 deleted 行永不截断（failed/blocked/skipped/protected/out-of-scope/not-found/planned），
    # 只按剩余预算截断 deleted；MaxTargets=0 表示不限。
    $written = New-Object System.Collections.Generic.List[object]
    $omittedRows = New-Object System.Collections.Generic.List[object]
    if ($MaxTargets -gt 0 -and $rows.Count -gt $MaxTargets) {
        $nonDeleted = @($rows | Where-Object { $_ -and [string]$_.Status -ne 'deleted' })
        $deletedBudget = [math]::Max(0, $MaxTargets - $nonDeleted.Count)
        foreach ($row in $rows) {
            if (-not $row) { continue }
            if ([string]$row.Status -ne 'deleted') {
                [void]$written.Add($row)
            } elseif ($deletedBudget -gt 0) {
                [void]$written.Add($row)
                $deletedBudget--
            } else {
                [void]$omittedRows.Add($row)
            }
        }
    } else {
        foreach ($row in $rows) { if ($row) { [void]$written.Add($row) } }
    }
    $omitted = $omittedRows.Count
    $omittedByStatus = [ordered]@{}
    $omittedByModule = [ordered]@{}
    foreach ($row in $omittedRows) {
        $statusKey = [string]$row.Status
        $moduleKey = [string]$row.Module
        if (-not $omittedByStatus.Contains($statusKey)) { $omittedByStatus[$statusKey] = 0 }
        $omittedByStatus[$statusKey] = [int]$omittedByStatus[$statusKey] + 1
        if (-not $omittedByModule.Contains($moduleKey)) { $omittedByModule[$moduleKey] = 0 }
        $omittedByModule[$moduleKey] = [int]$omittedByModule[$moduleKey] + 1
    }
    if ($FullReport) {
        $warning = '本结果文件含原始个人数据（用户名/计算机名/绝对路径），请勿外发；核查后请删除。'
    } else {
        $warning = '本结果文件已脱敏（用户名/SID/用户目录/机器名），仍会暴露软件与路径结构，请勿外发；核查后请删除。'
    }
    $targetRows = New-Object System.Collections.Generic.List[object]
    foreach ($row in $written) {
        $displayPath = if ($FullReport) { [string]$row.Path } else { Protect-WipeText -Text ([string]$row.Path) }
        $displayReason = if ($FullReport) { [string]$row.Reason } else { Protect-WipeText -Text ([string]$row.Reason) }
        [void]$targetRows.Add([pscustomobject]@{
            TargetId   = [string]$row.TargetId
            PlanHash   = $planHash
            Stage      = [string]$row.Stage
            Module     = [string]$row.Module
            Unit       = [string]$row.Unit
            Action     = [string]$row.Action
            Path       = $displayPath
            Status     = [string]$row.Status
            Reason     = $displayReason
            ErrorCode  = [string]$row.ErrorCode
            Bytes      = [long]$row.Bytes
            DurationMs = [int]$row.DurationMs
            Attempt    = [int]$row.Attempt
            Sensitive  = [bool]$row.Sensitive
        })
    }
    $errorRows = New-Object System.Collections.Generic.List[object]
    foreach ($errorRecord in @($script:ErrorRecords)) {
        if (-not $errorRecord) { continue }
        [void]$errorRows.Add([pscustomobject]@{
            Stage   = [string]$errorRecord.Stage
            Message = if ($FullReport) { [string]$errorRecord.Message } else { Protect-WipeText -Text ([string]$errorRecord.Message) }
            Time    = [string]$errorRecord.Time
        })
    }
    # LegacyStats 由逐目标结果派生（不再读 $script:Stats），保证 Summary / LegacyStats / 退出码同源
    $legacyDeleted = $summary.Deleted
    $legacyPlanned = $summary.Planned
    $legacyFailed = $summary.Failed
    $legacySkipped = $summary.Skipped + $summary.NotFound + $summary.Protected + $summary.OutOfScope
    $legacyProcesses = 0
    $legacyLinks = 0
    foreach ($row in $rows) {
        if (-not $row) { continue }
        if ([string]$row.Unit -eq 'process' -and [string]$row.Status -eq 'deleted') { $legacyProcesses++ }
        if ([string]$row.Unit -eq 'link' -and [string]$row.Status -in @('deleted', 'planned')) { $legacyLinks++ }
    }
    $document = [ordered]@{
        Warning       = $warning
        SchemaVersion = $script:ResultsSchema
        Tool          = 'PersonalDataWipe'
        Version       = $script:Version
        GeneratedAt   = (Get-Date).ToString('o')
        Mode          = (Get-WipeRunModeText)
        RunId         = ('{0}-{1}' -f (Get-Date -Format 'yyyyMMdd-HHmmss'), (Get-WipeSha256Hex -Text ([guid]::NewGuid().ToString('N')) -Length 6))
        FullReport    = [bool]$FullReport
        PlanHash      = $planHash
        PlanHashTruncated  = [bool]$script:ScanTruncated
        PlanHashComparable = (-not [bool]$script:ScanTruncated)
        Unenumerated       = [int]$script:ScanUnenumerated
        Scope         = $scopeTable
        Selection     = [ordered]@{
            Modules = $moduleIds
            PlanHash = $planHash
        }
        Summary       = $summary
        LegacyStats   = [ordered]@{
            Deleted         = $legacyDeleted
            Planned         = $legacyPlanned
            Failed          = $legacyFailed
            Skipped         = $legacySkipped
            ProcessesKilled = $legacyProcesses
            LinksSkipped    = $legacyLinks
            Blocked         = $summary.Blocked
            Errors          = $summary.Errors
        }
        Truncated     = ($omitted -gt 0)
        Omitted       = $omitted
        OmittedByStatus = $omittedByStatus
        OmittedByModule = $omittedByModule
        MaxTargets    = $MaxTargets
        Modules       = @(Get-WipeResultModuleSummary -Rows $rows -Modules $Modules)
        Errors        = [object[]]$errorRows
        Targets       = [object[]]$targetRows
    }
    $resolved = $Path
    try {
        $resolved = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    } catch {
        try { $resolved = [IO.Path]::GetFullPath($Path) } catch { }
    }
    $parent = Split-Path -Parent $resolved
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force -ErrorAction Stop | Out-Null
    }
    Write-WipeUtf8File -Path $resolved -Content ($document | ConvertTo-Json -Depth 8)
    $script:ResultFile = $resolved
    return $resolved
}

# 控制台：按模块汇总 + 失败项明细（TargetId + 脱敏路径 + 原因）
function Write-WipeResultsConsoleSummary {
    param(
        [object[]]$Rows = @(),
        [object[]]$Modules = @(),
        [string]$Path = $null,
        [switch]$FullReport,
        [int]$MaxFailures = 10
    )
    $rows = @($Rows)
    $summary = Get-WipeResultSummary -Rows $rows -ErrorCount @($script:ErrorRecords).Count
    Write-Host ("📊 逐目标结果（{0}）：共 {1} 项 | deleted {2} | failed {3}（含 blocked {4} / errors {5}）| skipped {6} | protected {7} | out-of-scope {8} | not-found {9} | planned {10}" -f `
        $script:ResultsSchema, $summary.Total, $summary.Deleted, $summary.Failed, $summary.Blocked, $summary.Errors, $summary.Skipped,
        $summary.Protected, $summary.OutOfScope, $summary.NotFound, $summary.Planned) -ForegroundColor Cyan
    if ($script:ScanTruncated) {
        Write-Host ("⚠️ 扫描被 -MaxScanEntries 截断：PlanHashComparable=false / Unenumerated={0}；不能再承诺与完整计划对账" -f $script:ScanUnenumerated) -ForegroundColor Yellow
    }
    $moduleRows = @(Get-WipeResultModuleSummary -Rows $rows -Modules $Modules)
    if ($moduleRows.Count -gt 0) {
        $moduleRows | Format-Table Id, Total, Deleted, Failed, Blocked, Skipped, Planned -AutoSize | Out-Host
        Write-Host "   说明：Skipped 含 skipped / protected / not-found / out-of-scope 四类非失败状态" -ForegroundColor DarkGray
    }
    $failures = @($rows | Where-Object { $_ -and [string]$_.Status -in @('failed', 'blocked') })
    if ($failures.Count -gt 0) {
        Write-Host ("📌 失败/阻断目标（共 {0} 项，最多显示 {1} 项）：" -f $failures.Count, $MaxFailures) -ForegroundColor Yellow
        foreach ($row in @($failures | Select-Object -First $MaxFailures)) {
            $displayPath = if ($FullReport) { [string]$row.Path } else { Protect-WipeText -Text ([string]$row.Path) }
            $reason = if ($FullReport) { [string]$row.Reason } else { Protect-WipeText -Text ([string]$row.Reason) }
            $codeText = if ($row.ErrorCode) { " [$($row.ErrorCode)]" } else { '' }
            Write-Host ("   {0}  {1}  {2}{3}" -f $row.TargetId, $displayPath, $reason, $codeText) -ForegroundColor Yellow
        }
        Write-Host "   逐项目标可核对结果文件；需要原始路径请加 -FullReport（请勿外发）" -ForegroundColor DarkGray
    }
    if ($Path) {
        Write-Host ("📄 结果文件: {0}" -f (Protect-WipeText -Text $Path)) -ForegroundColor Green
        if ($FullReport) {
            Write-Host "   注意：结果文件含原始个人数据（用户名/机器名/绝对路径），请勿外发" -ForegroundColor Red
        } else {
            Write-Host "   结果文件已按日志口径脱敏（-FullReport 可保留原始路径）" -ForegroundColor Yellow
        }
    } else {
        Write-Host "   结果文件未生成（路径不可写），以上聚合即为本次记录" -ForegroundColor Yellow
    }
}

# ============================================================
# 计划枚举（确认页与 -DryRun 共用；只读，绝不删除/写入）
# ============================================================
# 说明：目录只描述「将会处理什么」，不参与删除决策。实际删除路径与顺序
# 仍由各 Invoke-Mxx 中的 Remove-PathSafe / Remove-RegistryKey 决定；
# tests 中的一致性用例会校验目录与模块内字面量目标不漂移。
# 占位符：%VAR% 由环境变量展开，{SID} 由当前用户 SID 展开。
#
# 展示元数据（v2.6.0，只影响确认页，不参与删除）：
#   Unit  - 删除单位：整目录 / 逐项 / 单文件 / 注册表键 / 注册表值 / 服务 / 命令 / 通配符
#   Group - 稳定 Stage 分组（临时文件 / 浏览器 / 远程与凭据 / 开发工具 / 系统与日志 / 应用与包）
#   Risk  - 静态风险标签：敏感 / 不可恢复 / 需管理员 / 常规
# 运行时状态标签（链接 / 作用域外 / 受保护 / 未枚举 / 截断）由计划项状态推导，
# 不从路径字符串猜测。每个模块至少有一个风险标签，无特殊风险时显式标为「常规」。
$script:WipePlanCatalog = [ordered]@{
    'M01' = @(
        @{ Kind = 'children'; Path = '%TEMP%'; Stage = 'M01 Temp'; Unit = '逐项'; Group = '临时文件'; Risk = @('常规') }
        @{ Kind = 'children'; Path = '%LOCALAPPDATA%\Microsoft\Windows\INetCache'; Stage = 'M01 Temp'; Unit = '逐项'; Group = '临时文件'; Risk = @('常规') }
        @{ Kind = 'wildcard'; Path = '%LOCALAPPDATA%\Microsoft\Windows\Explorer\thumbcache_*.db'; Stage = 'M01 Temp'; Unit = '通配符'; Group = '临时文件'; Risk = @('常规') }
        @{ Kind = 'wildcard'; Path = '%LOCALAPPDATA%\Microsoft\Windows\Explorer\iconcache_*.db'; Stage = 'M01 Temp'; Unit = '通配符'; Group = '临时文件'; Risk = @('常规') }
        @{ Path = '%LOCALAPPDATA%\IconCache.db'; Stage = 'M01 Temp'; Unit = '单文件'; Group = '临时文件'; Risk = @('常规') }
    )
    'M02' = @(
        @{ Kind = 'dynamic'; Path = '%SystemDrive%\$Recycle.Bin'; Action = 'ClearRecycleBin'; Stage = 'M02 RecycleBin'; Detail = '按盘符动态枚举回收站（其他盘需 -IncludeOtherDrives，可移动盘需 -IncludeRemovable）'; Unit = '逐项'; Group = '临时文件'; Risk = @('不可恢复') }
    )
    'M03' = @(
        @{ Path = '%APPDATA%\Microsoft\Windows\Recent'; Stage = 'M03 Recent'; Unit = '整目录'; Group = '临时文件'; Risk = @('常规') }
        @{ Path = '%APPDATA%\Microsoft\Windows\Recent\AutomaticDestinations'; Stage = 'M03 Recent'; Unit = '整目录'; Group = '临时文件'; Risk = @('常规') }
        @{ Path = '%APPDATA%\Microsoft\Windows\Recent\CustomDestinations'; Stage = 'M03 Recent'; Unit = '整目录'; Group = '临时文件'; Risk = @('常规') }
        @{ Path = '%LOCALAPPDATA%\Microsoft\Windows\INetCache'; Stage = 'M03 Cache'; Unit = '整目录'; Group = '临时文件'; Risk = @('常规') }
        @{ Path = '%LOCALAPPDATA%\Microsoft\Windows\History'; Stage = 'M03 Cache'; Unit = '整目录'; Group = '临时文件'; Risk = @('常规') }
        @{ Path = '%LOCALAPPDATA%\Microsoft\Windows\Clipboard'; Stage = 'M03 Clipboard'; Unit = '整目录'; Group = '临时文件'; Risk = @('常规') }
        @{ Kind = 'command'; Path = '剪贴板内容'; Action = 'ClearClipboard'; Stage = 'M03 Clipboard'; Unit = '命令'; Group = '临时文件'; Risk = @('常规') }
        @{ Kind = 'registry'; Path = 'HKCU:\Software\Microsoft\Office\16.0\Word\File MRU'; Stage = 'M03 Office'; Unit = '注册表键'; Group = '临时文件'; Risk = @('常规') }
        @{ Kind = 'registry'; Path = 'HKCU:\Software\Microsoft\Office\16.0\Excel\File MRU'; Stage = 'M03 Office'; Unit = '注册表键'; Group = '临时文件'; Risk = @('常规') }
        @{ Kind = 'registry'; Path = 'HKCU:\Software\Microsoft\Office\16.0\PowerPoint\File MRU'; Stage = 'M03 Office'; Unit = '注册表键'; Group = '临时文件'; Risk = @('常规') }
        @{ Kind = 'registry'; Path = 'HKCU:\Software\Microsoft\Office\15.0\Word\File MRU'; Stage = 'M03 Office'; Unit = '注册表键'; Group = '临时文件'; Risk = @('常规') }
        @{ Kind = 'registry'; Path = 'HKCU:\Software\Microsoft\Office\15.0\Excel\File MRU'; Stage = 'M03 Office'; Unit = '注册表键'; Group = '临时文件'; Risk = @('常规') }
        @{ Kind = 'registry'; Path = 'HKCU:\Software\Microsoft\Office\15.0\PowerPoint\File MRU'; Stage = 'M03 Office'; Unit = '注册表键'; Group = '临时文件'; Risk = @('常规') }
        @{ Kind = 'registry'; Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\AutoComplete'; Stage = 'M03 AutoC'; Unit = '注册表键'; Group = '临时文件'; Risk = @('常规') }
    )
    'M04' = @(
        @{ Path = '%APPDATA%\Microsoft\Windows\PowerShell\PSReadLine\ConsoleHost_history.txt'; Stage = 'M04 PSReadLine'; Unit = '单文件'; Group = '临时文件'; Risk = @('敏感') }
        @{ Path = '%APPDATA%\Microsoft\PowerShell\PSReadLine\ConsoleHost_history.txt'; Stage = 'M04 PSReadLine'; Unit = '单文件'; Group = '临时文件'; Risk = @('敏感') }
        @{ Path = '%APPDATA%\Microsoft\Windows\PowerShell\PSReadLine\Visual Studio Code_host_history.txt'; Stage = 'M04 PSReadLine'; Unit = '单文件'; Group = '临时文件'; Risk = @('敏感') }
        @{ Path = '%APPDATA%\Microsoft\PowerShell\PSReadLine\Visual Studio Code_host_history.txt'; Stage = 'M04 PSReadLine'; Unit = '单文件'; Group = '临时文件'; Risk = @('敏感') }
        @{ Kind = 'registry'; Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\RunMRU'; Stage = 'M04 RunMRU'; Unit = '注册表键'; Group = '临时文件'; Risk = @('敏感') }
        @{ Path = '%LOCALAPPDATA%\Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState'; Stage = 'M04 WinTerm'; Unit = '整目录'; Group = '临时文件'; Risk = @('敏感') }
        @{ Path = '%LOCALAPPDATA%\Packages\Microsoft.WindowsTerminalPreview_8wekyb3d8bbwe\LocalState'; Stage = 'M04 WinTerm'; Unit = '整目录'; Group = '临时文件'; Risk = @('敏感') }
        @{ Path = '%LOCALAPPDATA%\Packages\Microsoft.ScreenSketch_8wekyb3d8bbwe\LocalState'; Stage = 'M04 SnipSketch'; Unit = '整目录'; Group = '临时文件'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\Documents\WindowsPowerShell\profile.ps1'; Stage = 'M04 Profile'; Unit = '单文件'; Group = '临时文件'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\Documents\PowerShell\profile.ps1'; Stage = 'M04 Profile'; Unit = '单文件'; Group = '临时文件'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\Documents\WindowsPowerShell\Microsoft.PowerShell_profile.ps1'; Stage = 'M04 Profile'; Unit = '单文件'; Group = '临时文件'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\Documents\PowerShell\Microsoft.PowerShell_profile.ps1'; Stage = 'M04 Profile'; Unit = '单文件'; Group = '临时文件'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.python_history'; Stage = 'M04 Profile'; Unit = '单文件'; Group = '临时文件'; Risk = @('敏感') }
    )
    'M05' = @(
        @{ Kind = 'registry'; Path = 'HKCU:\Software\DownloadManager'; Stage = 'M05 IDM'; Unit = '注册表键'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%APPDATA%\Thunder'; Stage = 'M05 Thunder'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%APPDATA%\Thunder Network'; Stage = 'M05 Thunder'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%LOCALAPPDATA%\Thunder'; Stage = 'M05 Thunder'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%ProgramData%\Thunder Network'; Stage = 'M05 Thunder'; Unit = '整目录'; Group = '应用与包'; Risk = @('需管理员') }
        @{ Path = '%APPDATA%\qBittorrent\qBittorrent.ini'; Stage = 'M05 BT'; Unit = '单文件'; Group = '应用与包'; Risk = @('敏感') }
        @{ Path = '%APPDATA%\qBittorrent\qBittorrent-data.ini'; Stage = 'M05 BT'; Unit = '单文件'; Group = '应用与包'; Risk = @('敏感') }
        @{ Path = '%APPDATA%\uTorrent'; Stage = 'M05 BT'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%APPDATA%\BitTorrent'; Stage = 'M05 BT'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
    )
    'M06' = @(
        @{ Path = '%APPDATA%\Snipaste'; Stage = 'M06 Screenshot'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%APPDATA%\ShareX'; Stage = 'M06 Screenshot'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%APPDATA%\Everything\Everything.ini'; Stage = 'M06 Everything'; Unit = '单文件'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%LOCALAPPDATA%\Everything'; Stage = 'M06 Everything'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%APPDATA%\Listary'; Stage = 'M06 Listary'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%LOCALAPPDATA%\Listary'; Stage = 'M06 Listary'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
    )
    'M07' = @(
        @{ Path = '%LOCALAPPDATA%\Microsoft\Edge\User Data'; Stage = 'M07 Edge'; Unit = '整目录'; Group = '浏览器'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\Google\Chrome\User Data'; Stage = 'M07 Chrome'; Unit = '整目录'; Group = '浏览器'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\Mozilla\Firefox\Profiles'; Stage = 'M07 Firefox'; Unit = '整目录'; Group = '浏览器'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\BraveSoftware\Brave-Browser\User Data'; Stage = 'M07 Brave'; Unit = '整目录'; Group = '浏览器'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\Opera Software\Opera Stable'; Stage = 'M07 Opera'; Unit = '整目录'; Group = '浏览器'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\Vivaldi\User Data'; Stage = 'M07 Vivaldi'; Unit = '整目录'; Group = '浏览器'; Risk = @('敏感', '不可恢复') }
        @{ Kind = 'registry'; Path = 'HKCU:\Software\Microsoft\Edge\Profiles'; Stage = 'M07 Edge'; Unit = '注册表键'; Group = '浏览器'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\Microsoft\Edge\User Data - Recreate'; Stage = 'M07 Edge'; Unit = '整目录'; Group = '浏览器'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\Mozilla\Firefox\profiles.ini'; Stage = 'M07 Firefox'; Unit = '单文件'; Group = '浏览器'; Risk = @('敏感', '不可恢复') }
    )
    'M08' = @(
        @{ Path = '%USERPROFILE%\Documents\Tencent Files'; Stage = 'M08 QQ'; Unit = '整目录'; Group = '应用与包'; Risk = @('不可恢复') }
        @{ Path = '%APPDATA%\Tencent\QQ'; Stage = 'M08 QQ'; Unit = '整目录'; Group = '应用与包'; Risk = @('不可恢复') }
        @{ Path = '%LOCALAPPDATA%\Tencent\QQ'; Stage = 'M08 QQ'; Unit = '整目录'; Group = '应用与包'; Risk = @('不可恢复') }
        @{ Path = '%USERPROFILE%\Documents\WeChat Files'; Stage = 'M08 WeChat'; Unit = '整目录'; Group = '应用与包'; Risk = @('不可恢复') }
        @{ Path = '%APPDATA%\Tencent\WeChat'; Stage = 'M08 WeChat'; Unit = '整目录'; Group = '应用与包'; Risk = @('不可恢复') }
        @{ Path = '%LOCALAPPDATA%\Tencent\WeChat'; Stage = 'M08 WeChat'; Unit = '整目录'; Group = '应用与包'; Risk = @('不可恢复') }
        @{ Path = '%USERPROFILE%\Documents\WXWork'; Stage = 'M08 WXWork'; Unit = '整目录'; Group = '应用与包'; Risk = @('不可恢复') }
        @{ Path = '%APPDATA%\Tencent\WXWork'; Stage = 'M08 WXWork'; Unit = '整目录'; Group = '应用与包'; Risk = @('不可恢复') }
        @{ Path = '%APPDATA%\Telegram Desktop'; Stage = 'M08 Telegram'; Unit = '整目录'; Group = '应用与包'; Risk = @('不可恢复') }
        @{ Path = '%LOCALAPPDATA%\Telegram Desktop'; Stage = 'M08 Telegram'; Unit = '整目录'; Group = '应用与包'; Risk = @('不可恢复') }
        @{ Path = '%APPDATA%\discord'; Stage = 'M08 Discord'; Unit = '整目录'; Group = '应用与包'; Risk = @('不可恢复') }
        @{ Path = '%LOCALAPPDATA%\discord'; Stage = 'M08 Discord'; Unit = '整目录'; Group = '应用与包'; Risk = @('不可恢复') }
        @{ Path = '%APPDATA%\Slack'; Stage = 'M08 Slack'; Unit = '整目录'; Group = '应用与包'; Risk = @('不可恢复') }
        @{ Path = '%LOCALAPPDATA%\Slack'; Stage = 'M08 Slack'; Unit = '整目录'; Group = '应用与包'; Risk = @('不可恢复') }
        @{ Path = '%APPDATA%\DingTalk'; Stage = 'M08 WorkIM'; Unit = '整目录'; Group = '应用与包'; Risk = @('不可恢复') }
        @{ Path = '%LOCALAPPDATA%\DingTalk'; Stage = 'M08 WorkIM'; Unit = '整目录'; Group = '应用与包'; Risk = @('不可恢复') }
        @{ Path = '%APPDATA%\Lark'; Stage = 'M08 WorkIM'; Unit = '整目录'; Group = '应用与包'; Risk = @('不可恢复') }
        @{ Path = '%LOCALAPPDATA%\Lark'; Stage = 'M08 WorkIM'; Unit = '整目录'; Group = '应用与包'; Risk = @('不可恢复') }
        @{ Path = '%APPDATA%\Feishu'; Stage = 'M08 WorkIM'; Unit = '整目录'; Group = '应用与包'; Risk = @('不可恢复') }
    )
    'M09' = @(
        @{ Path = '%LOCALAPPDATA%\Microsoft\Outlook'; Stage = 'M09 Outlook'; Unit = '整目录'; Group = '应用与包'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\Microsoft\Outlook'; Stage = 'M09 Outlook'; Unit = '整目录'; Group = '应用与包'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\Thunderbird\Profiles'; Stage = 'M09 Thunderbird'; Unit = '整目录'; Group = '应用与包'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\Thunderbird\profiles.ini'; Stage = 'M09 Thunderbird'; Unit = '单文件'; Group = '应用与包'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\Thunderbird\registry.dat'; Stage = 'M09 Thunderbird'; Unit = '单文件'; Group = '应用与包'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\Tencent\Foxmail'; Stage = 'M09 Foxmail'; Unit = '整目录'; Group = '应用与包'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\Tencent\Foxmail'; Stage = 'M09 Foxmail'; Unit = '整目录'; Group = '应用与包'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\NetEase\MailMaster'; Stage = 'M09 NetEaseMail'; Unit = '整目录'; Group = '应用与包'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\NetEase\MailMaster'; Stage = 'M09 NetEaseMail'; Unit = '整目录'; Group = '应用与包'; Risk = @('敏感', '不可恢复') }
    )
    'M10' = @(
        @{ Path = '%USERPROFILE%\Documents\BaiduNetdiskDownload'; Stage = 'M10 Baidu'; Unit = '整目录'; Group = '应用与包'; Risk = @('敏感') }
        @{ Path = '%APPDATA%\baidu\BaiduNetdisk'; Stage = 'M10 Baidu'; Unit = '整目录'; Group = '应用与包'; Risk = @('敏感') }
        @{ Path = '%LOCALAPPDATA%\BaiduNetdisk'; Stage = 'M10 Baidu'; Unit = '整目录'; Group = '应用与包'; Risk = @('敏感') }
        @{ Path = '%LOCALAPPDATA%\Nutstore'; Stage = 'M10 Nutstore'; Unit = '整目录'; Group = '应用与包'; Risk = @('敏感') }
        @{ Path = '%APPDATA%\Nutstore'; Stage = 'M10 Nutstore'; Unit = '整目录'; Group = '应用与包'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\Documents\Nutstore Files'; Stage = 'M10 Nutstore'; Unit = '整目录'; Group = '应用与包'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\Dropbox'; Stage = 'M10 Dropbox'; Unit = '整目录'; Group = '应用与包'; Risk = @('敏感') }
        @{ Path = '%APPDATA%\Dropbox'; Stage = 'M10 Dropbox'; Unit = '整目录'; Group = '应用与包'; Risk = @('敏感') }
        @{ Path = '%LOCALAPPDATA%\Dropbox'; Stage = 'M10 Dropbox'; Unit = '整目录'; Group = '应用与包'; Risk = @('敏感') }
        @{ Path = '%APPDATA%\alibaba'; Stage = 'M10 Aliyun'; Unit = '整目录'; Group = '应用与包'; Risk = @('敏感') }
        @{ Path = '%LOCALAPPDATA%\AliyunDrive'; Stage = 'M10 Aliyun'; Unit = '整目录'; Group = '应用与包'; Risk = @('敏感') }
        @{ Path = '%LOCALAPPDATA%\aDrive'; Stage = 'M10 Aliyun'; Unit = '整目录'; Group = '应用与包'; Risk = @('敏感') }
    )
    'M11' = @(
        @{ Path = '%APPDATA%\Zoom'; Stage = 'M11 Zoom'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%LOCALAPPDATA%\Zoom'; Stage = 'M11 Zoom'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%APPDATA%\Microsoft\Teams\Cache'; Stage = 'M11 Teams'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%APPDATA%\Microsoft\Teams\GPUCache'; Stage = 'M11 Teams'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%APPDATA%\Microsoft\Teams\Local Storage'; Stage = 'M11 Teams'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Kind = 'wildcard'; Path = '%LOCALAPPDATA%\Packages\MSTeams_*\LocalCache\Microsoft\Teams'; Stage = 'M11 MSTeams'; Unit = '通配符'; Group = '应用与包'; Risk = @('常规') }
        @{ Kind = 'wildcard'; Path = '%LOCALAPPDATA%\Packages\MSTeams_*\LocalCache\LBStorage'; Stage = 'M11 MSTeams'; Unit = '通配符'; Group = '应用与包'; Risk = @('常规') }
        @{ Kind = 'wildcard'; Path = '%LOCALAPPDATA%\Packages\MSTeams_*\AC'; Stage = 'M11 MSTeams'; Unit = '通配符'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%APPDATA%\Tencent\WeMeet'; Stage = 'M11 WeMeet'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%LOCALAPPDATA%\Tencent\WeMeet'; Stage = 'M11 WeMeet'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%APPDATA%\Cisco\WebEx'; Stage = 'M11 WebEx'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%LOCALAPPDATA%\Cisco\WebEx'; Stage = 'M11 WebEx'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%APPDATA%\obs-studio'; Stage = 'M11 OBS'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%APPDATA%\OBS'; Stage = 'M11 OBS'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
    )
    'M12' = @(
        @{ Path = '%APPDATA%\obsidian'; Stage = 'M12 Obsidian'; Unit = '整目录'; Group = '应用与包'; Risk = @('不可恢复') }
        @{ Path = '%APPDATA%\Obsidian'; Stage = 'M12 Obsidian'; Unit = '整目录'; Group = '应用与包'; Risk = @('不可恢复') }
        @{ Path = '%APPDATA%\Notion'; Stage = 'M12 Notion'; Unit = '整目录'; Group = '应用与包'; Risk = @('不可恢复') }
        @{ Path = '%LOCALAPPDATA%\Notion'; Stage = 'M12 Notion'; Unit = '整目录'; Group = '应用与包'; Risk = @('不可恢复') }
        @{ Path = '%APPDATA%\Evernote'; Stage = 'M12 Evernote'; Unit = '整目录'; Group = '应用与包'; Risk = @('不可恢复') }
        @{ Path = '%LOCALAPPDATA%\Evernote'; Stage = 'M12 Evernote'; Unit = '整目录'; Group = '应用与包'; Risk = @('不可恢复') }
        @{ Path = '%USERPROFILE%\Documents\Evernote'; Stage = 'M12 Evernote'; Unit = '整目录'; Group = '应用与包'; Risk = @('不可恢复') }
        @{ Path = '%APPDATA%\WizNote'; Stage = 'M12 WizNote'; Unit = '整目录'; Group = '应用与包'; Risk = @('不可恢复') }
        @{ Path = '%LOCALAPPDATA%\WizNote'; Stage = 'M12 WizNote'; Unit = '整目录'; Group = '应用与包'; Risk = @('不可恢复') }
    )
    'M13' = @(
        @{ Path = '%APPDATA%\Lamantine\Sticky Password'; Stage = 'M13 StickyPwd'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\Lamantine\Sticky Password'; Stage = 'M13 StickyPwd'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\Sticky Password'; Stage = 'M13 StickyPwd'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\Sticky Password'; Stage = 'M13 StickyPwd'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Kind = 'registry'; Path = 'HKCU:\Software\Lamantine'; Stage = 'M13 StickyPwd'; Unit = '注册表键'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\1Password'; Stage = 'M13 1Password'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\1Password'; Stage = 'M13 1Password'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Kind = 'wildcard'; Path = '%LOCALAPPDATA%\Packages\AgileBits.1Password_*'; Stage = 'M13 1Password'; Unit = '通配符'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\Bitwarden'; Stage = 'M13 Bitwarden'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\Bitwarden'; Stage = 'M13 Bitwarden'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\KeePass'; Stage = 'M13 KeePass'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\KeePassXC'; Stage = 'M13 KeePass'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\KeePassXC'; Stage = 'M13 KeePass'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\LastPass'; Stage = 'M13 LastPass'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
    )
    'M14' = @(
        @{ Kind = 'registry'; Path = 'HKCU:\Software\PremiumSoft\NaviCat'; Stage = 'M14 Navicat'; Unit = '注册表键'; Group = '开发工具'; Risk = @('敏感', '不可恢复') }
        @{ Kind = 'registry'; Path = 'HKCU:\Software\PremiumSoft\NavicatPremium'; Stage = 'M14 Navicat'; Unit = '注册表键'; Group = '开发工具'; Risk = @('敏感', '不可恢复') }
        @{ Kind = 'registry'; Path = 'HKCU:\Software\PremiumSoft\Navicat'; Stage = 'M14 Navicat'; Unit = '注册表键'; Group = '开发工具'; Risk = @('敏感', '不可恢复') }
        @{ Kind = 'children'; Path = '%APPDATA%\PremiumSoft'; Stage = 'M14 Navicat'; Unit = '逐项'; Group = '开发工具'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\DBeaverData\workspace6\General\.dbeaver'; Stage = 'M14 DBeaver'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\DBeaverData\workspace6\General\.dbeaver-credentials.json'; Stage = 'M14 DBeaver'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\DBeaverData\credentials-config.json'; Stage = 'M14 DBeaver'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\DBeaverData\workspace6\.metadata'; Stage = 'M14 DBeaver'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\Microsoft\SQL Server Management Studio'; Stage = 'M14 SSMS'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感', '不可恢复') }
        @{ Kind = 'dynamic'; Path = 'HKCU:\Software\Microsoft\SQL Server Management Studio\*\*'; Action = 'DeleteRegistryKey'; Stage = 'M14 SSMS'; Detail = '按 Server/Connection 子键只读枚举'; Unit = '注册表键'; Group = '开发工具'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\MySQL\Workbench'; Stage = 'M14 MySQLWB'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\Redis Desktop Manager'; Stage = 'M14 NoSQL'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\RedisInsight'; Stage = 'M14 NoSQL'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%USERPROFILE%\.redisinsight'; Stage = 'M14 NoSQL'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\3T Software Labs'; Stage = 'M14 NoSQL'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\Robomongo'; Stage = 'M14 NoSQL'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\Robomongo'; Stage = 'M14 NoSQL'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感', '不可恢复') }
    )
    'M15' = @(
        @{ Kind = 'children'; Path = '%USERPROFILE%\.ssh'; Stage = 'M15 SSH'; Unit = '逐项'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Kind = 'registry'; Path = 'HKCU:\Software\SimonTatham\PuTTY\Sessions'; Stage = 'M15 PuTTY'; Unit = '注册表键'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Kind = 'registry'; Path = 'HKCU:\Software\SimonTatham\PuTTY\SshHostKeys'; Stage = 'M15 PuTTY'; Unit = '注册表键'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Kind = 'registry'; Path = 'HKCU:\Software\SimonTatham\PuTTYJumper\Sessions'; Stage = 'M15 PuTTY'; Unit = '注册表键'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\WinSCP.ini'; Stage = 'M15 WinSCP'; Unit = '单文件'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\WinSCP\WinSCP.ini'; Stage = 'M15 WinSCP'; Unit = '单文件'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Kind = 'registry'; Path = 'HKCU:\Software\Martin Prikryl\WinSCP 2'; Stage = 'M15 WinSCP'; Unit = '注册表键'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%USERPROFILE%\Documents\MobaXterm\MobaXterm.ini'; Stage = 'M15 MobaXterm'; Unit = '单文件'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%USERPROFILE%\Documents\MobaXterm\MxtSessions.ini'; Stage = 'M15 MobaXterm'; Unit = '单文件'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\MobaXterm'; Stage = 'M15 MobaXterm'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Kind = 'registry'; Path = 'HKCU:\Software\Microsoft\Terminal Server Client\Default'; Stage = 'M15 RDP'; Unit = '注册表键'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Kind = 'registry'; Path = 'HKCU:\Software\Microsoft\Terminal Server Client\Servers'; Stage = 'M15 RDP'; Unit = '注册表键'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\TeamViewer'; Stage = 'M15 TV'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\TeamViewer'; Stage = 'M15 TV'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Kind = 'registry'; Path = 'HKCU:\Software\TeamViewer'; Stage = 'M15 TV'; Unit = '注册表键'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Kind = 'registry'; Path = 'HKCU:\Software\Wow6432Node\TeamViewer'; Stage = 'M15 TV'; Unit = '注册表键'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\AnyDesk'; Stage = 'M15 AnyDesk'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\AnyDesk'; Stage = 'M15 AnyDesk'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%ProgramData%\AnyDesk'; Stage = 'M15 AnyDesk'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复', '需管理员') }
        @{ Path = '%APPDATA%\Oray\SunloginClient'; Stage = 'M15 Sunlogin'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\Oray\SunloginClient'; Stage = 'M15 Sunlogin'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%ProgramData%\Oray\SunloginClient'; Stage = 'M15 Sunlogin'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复', '需管理员') }
        @{ Path = '%APPDATA%\ToDesk'; Stage = 'M15 ToDesk'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\ToDesk'; Stage = 'M15 ToDesk'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%ProgramData%\ToDesk'; Stage = 'M15 ToDesk'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复', '需管理员') }
        @{ Path = '%APPDATA%\RustDesk'; Stage = 'M15 RustDesk'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\RustDesk'; Stage = 'M15 RustDesk'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%ProgramData%\RustDesk'; Stage = 'M15 RustDesk'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复', '需管理员') }
        @{ Path = '%APPDATA%\FileZilla\recentservers.xml'; Stage = 'M15 FileZilla'; Unit = '单文件'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\FileZilla\sitemanager.xml'; Stage = 'M15 FileZilla'; Unit = '单文件'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\FileZilla\filezilla.xml'; Stage = 'M15 FileZilla'; Unit = '单文件'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
    )
    'M16' = @(
        @{ Path = '%APPDATA%\UnityHub'; Stage = 'M16 Unity'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%APPDATA%\UnityHub-Secondary'; Stage = 'M16 Unity'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%USERPROFILE%\.unity'; Stage = 'M16 Unity'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%LOCALAPPDATA%\Unity'; Stage = 'M16 Unity'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%ProgramData%\Unity'; Stage = 'M16 Unity'; Unit = '整目录'; Group = '应用与包'; Risk = @('需管理员') }
        @{ Kind = 'registry'; Path = 'HKCU:\Software\Unity Technologies'; Stage = 'M16 Unity'; Unit = '注册表键'; Group = '应用与包'; Risk = @('不可恢复') }
        @{ Path = '%APPDATA%\Steam'; Stage = 'M16 Steam'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%LOCALAPPDATA%\Steam'; Stage = 'M16 Steam'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Kind = 'dynamic'; Resolve = 'steampath'; Path = '<SteamPath>\config'; Action = 'DeletePath'; Stage = 'M16 Steam'; Detail = 'SteamPath 来自 HKCU\Software\Valve\Steam（只读）'; Unit = '整目录'; Group = '应用与包'; Risk = @('敏感') }
        @{ Kind = 'dynamic'; Resolve = 'steampath'; Path = '<SteamPath>\steamapps\loginusers.vdf'; Action = 'DeletePath'; Stage = 'M16 Steam'; Detail = 'Steam 登录账户文件'; Unit = '单文件'; Group = '应用与包'; Risk = @('敏感') }
        @{ Kind = 'dynamic'; Resolve = 'steampath'; Path = '<SteamPath>\ssfn*'; Action = 'DeletePathWildcard'; Stage = 'M16 Steam'; Detail = 'Steam 令牌文件（通配符）'; Unit = '通配符'; Group = '应用与包'; Risk = @('敏感') }
        @{ Path = '%LOCALAPPDATA%\EpicGames\EpicGamesLauncher\Saved\Config'; Stage = 'M16 Epic'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%LOCALAPPDATA%\EpicGames\EpicGamesLauncher\Saved\Logs'; Stage = 'M16 Epic'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%LOCALAPPDATA%\EpicGames\EpicGamesLauncher\Saved\webengine'; Stage = 'M16 Epic'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%APPDATA%\Battle.net'; Stage = 'M16 GamePlatform'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%LOCALAPPDATA%\Battle.net'; Stage = 'M16 GamePlatform'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%ProgramData%\Electronic Arts'; Stage = 'M16 GamePlatform'; Unit = '整目录'; Group = '应用与包'; Risk = @('需管理员') }
        @{ Path = '%LOCALAPPDATA%\Electronic Arts'; Stage = 'M16 GamePlatform'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%LOCALAPPDATA%\Ubisoft Game Launcher\save'; Stage = 'M16 GamePlatform'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%LOCALAPPDATA%\Ubisoft Game Launcher\logs'; Stage = 'M16 GamePlatform'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%APPDATA%\Riot Client'; Stage = 'M16 GamePlatform'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%LOCALAPPDATA%\Riot Client'; Stage = 'M16 GamePlatform'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%ProgramData%\GOG.com'; Stage = 'M16 GamePlatform'; Unit = '整目录'; Group = '应用与包'; Risk = @('需管理员') }
        @{ Path = '%APPDATA%\Adobe'; Stage = 'M16 Adobe'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%LOCALAPPDATA%\Adobe'; Stage = 'M16 Adobe'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%USERPROFILE%\.adobe'; Stage = 'M16 Adobe'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Kind = 'registry'; Path = 'HKCU:\Software\Adobe\Adobe\Common'; Stage = 'M16 Adobe'; Unit = '注册表键'; Group = '应用与包'; Risk = @('不可恢复') }
        @{ Path = '%APPDATA%\Figma'; Stage = 'M16 Figma'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%LOCALAPPDATA%\Figma'; Stage = 'M16 Figma'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%APPDATA%\.minecraft\launcher_accounts.json'; Stage = 'M16 MC'; Unit = '单文件'; Group = '应用与包'; Risk = @('敏感') }
        @{ Path = '%APPDATA%\.minecraft\launcher_profiles.json'; Stage = 'M16 MC'; Unit = '单文件'; Group = '应用与包'; Risk = @('敏感') }
        @{ Path = '%APPDATA%\.minecraft\servers.dat'; Stage = 'M16 MC'; Unit = '单文件'; Group = '应用与包'; Risk = @('常规') }
        @{ Path = '%APPDATA%\.minecraft\logs'; Stage = 'M16 MC'; Unit = '整目录'; Group = '应用与包'; Risk = @('常规') }
    )
    'M17' = @(
        @{ Path = '%USERPROFILE%\OpenVPN'; Stage = 'M17 OpenVPN'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%ProgramFiles%\OpenVPN\config'; Stage = 'M17 OpenVPN'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复', '需管理员') }
        @{ Path = '%ProgramFiles(x86)%\OpenVPN\config'; Stage = 'M17 OpenVPN'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复', '需管理员') }
        @{ Path = '%APPDATA%\WireGuard'; Stage = 'M17 WG'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%USERPROFILE%\.config\clash'; Stage = 'M17 Clash'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\clash'; Stage = 'M17 Clash'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\io.github.clash-verge-rev.clash-verge-rev'; Stage = 'M17 Clash'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\clash-verge'; Stage = 'M17 Clash'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\Clash for Windows'; Stage = 'M17 Clash'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%USERPROFILE%\.config\nekoray'; Stage = 'M17 V2Ray'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\v2rayN'; Stage = 'M17 V2Ray'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\v2rayN'; Stage = 'M17 V2Ray'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\NordVPN'; Stage = 'M17 Commercial'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\NordVPN'; Stage = 'M17 Commercial'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\ExpressVPN'; Stage = 'M17 Commercial'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\ExpressVPN'; Stage = 'M17 Commercial'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\Atlas VPN'; Stage = 'M17 Commercial'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\Atlas VPN'; Stage = 'M17 Commercial'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\Tailscale'; Stage = 'M17 Tailscale'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\Tailscale'; Stage = 'M17 Tailscale'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%ProgramData%\Tailscale'; Stage = 'M17 Tailscale'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复', '需管理员') }
        @{ Path = '%ProgramData%\ZeroTier\One'; Stage = 'M17 ZeroTier'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复', '需管理员') }
        @{ Path = '%LOCALAPPDATA%\ZeroTier'; Stage = 'M17 ZeroTier'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%USERPROFILE%\.config\sing-box'; Stage = 'M17 SingBox'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\sing-box'; Stage = 'M17 SingBox'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
    )
    'M18' = @(
        @{ Path = '%USERPROFILE%\.git-credentials'; Stage = 'M18 Git'; Unit = '单文件'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%USERPROFILE%\.gitconfig'; Stage = 'M18 Git'; Unit = '单文件'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%USERPROFILE%\.config\git\credentials'; Stage = 'M18 Git'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\GitCredentials'; Stage = 'M18 Git'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Kind = 'registry'; Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Git-Credential-Manager'; Stage = 'M18 Git'; Unit = '注册表键'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\Git-Credential-Manager-for-Windows'; Stage = 'M18 Git'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\Git-Credential-Manager'; Stage = 'M18 Git'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\Programs\GitCredentialManager'; Stage = 'M18 Git'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\Subversion\auth'; Stage = 'M18 SVN'; Unit = '整目录'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%USERPROFILE%\.hgrc'; Stage = 'M18 Hg'; Unit = '单文件'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%USERPROFILE%\Mercurial.ini'; Stage = 'M18 Hg'; Unit = '单文件'; Group = '远程与凭据'; Risk = @('敏感', '不可恢复') }
    )
    'M19' = @(
        @{ Path = '%APPDATA%\Code\User\settings.json'; Stage = 'M19 VSCode'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%APPDATA%\Code\User\keybindings.json'; Stage = 'M19 VSCode'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%APPDATA%\Code\User\globalStorage'; Stage = 'M19 VSCode'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%APPDATA%\Code\User\workspaceStorage'; Stage = 'M19 VSCode'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%APPDATA%\Code\CachedData'; Stage = 'M19 VSCode'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%APPDATA%\Code\CachedExtensions'; Stage = 'M19 VSCode'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%APPDATA%\Code\logs'; Stage = 'M19 VSCode'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%APPDATA%\Code\storage'; Stage = 'M19 VSCode'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%APPDATA%\Code - Insiders\User'; Stage = 'M19 VSCode'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%APPDATA%\Cursor\User\globalStorage'; Stage = 'M19 Cursor'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%APPDATA%\Cursor\User\workspaceStorage'; Stage = 'M19 Cursor'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%APPDATA%\Cursor\storage'; Stage = 'M19 Cursor'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感') }
        @{ Kind = 'dynamic'; Path = '%APPDATA%\JetBrains\*\options\*.xml'; Stage = 'M19 JetBrains'; Detail = '只读枚举 other/security/github/gist/proxy.settings 配置'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%LOCALAPPDATA%\Microsoft\VisualStudio'; Stage = 'M19 VSPro'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%LOCALAPPDATA%\Microsoft\VSCommon'; Stage = 'M19 VSPro'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%APPDATA%\Microsoft\VisualStudio\OnlineSettingsCache'; Stage = 'M19 VSPro'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%LOCALAPPDATA%\Microsoft\IdentityService'; Stage = 'M19 VSPro'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.aws\credentials'; Stage = 'M19 Cloud'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.aws\config'; Stage = 'M19 Cloud'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.azure\accessTokens.json'; Stage = 'M19 Cloud'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.azure\azureProfile.json'; Stage = 'M19 Cloud'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.azure\msal_token_cache.json'; Stage = 'M19 Cloud'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.azure\msal_http_cache.json'; Stage = 'M19 Cloud'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.config\gcloud\credentials.db'; Stage = 'M19 Cloud'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.config\gcloud\legacy_credentials'; Stage = 'M19 Cloud'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%APPDATA%\gcloud\credentials.db'; Stage = 'M19 Cloud'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.kube\config'; Stage = 'M19 Cloud'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.kube\cache'; Stage = 'M19 Cloud'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.npmrc'; Stage = 'M19 PkgMgr'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.yarnrc'; Stage = 'M19 PkgMgr'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.yarnrc.yml'; Stage = 'M19 PkgMgr'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%APPDATA%\npm\.npmrc'; Stage = 'M19 PkgMgr'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.pypirc'; Stage = 'M19 PkgMgr'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%APPDATA%\pip\pip.ini'; Stage = 'M19 PkgMgr'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%LOCALAPPDATA%\pip\pip.conf'; Stage = 'M19 PkgMgr'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.nuget\NuGet\NuGet.Config'; Stage = 'M19 PkgMgr'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%APPDATA%\NuGet\NuGet.Config'; Stage = 'M19 PkgMgr'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.vimrc'; Stage = 'M19 Editor'; Unit = '单文件'; Group = '开发工具'; Risk = @('常规') }
        @{ Path = '%USERPROFILE%\.vim'; Stage = 'M19 Editor'; Unit = '整目录'; Group = '开发工具'; Risk = @('常规') }
        @{ Path = '%USERPROFILE%\.config\nvim'; Stage = 'M19 Editor'; Unit = '整目录'; Group = '开发工具'; Risk = @('常规') }
        @{ Path = '%USERPROFILE%\.emacs'; Stage = 'M19 Editor'; Unit = '整目录'; Group = '开发工具'; Risk = @('常规') }
        @{ Path = '%USERPROFILE%\.emacs.d'; Stage = 'M19 Editor'; Unit = '整目录'; Group = '开发工具'; Risk = @('常规') }
        @{ Path = '%APPDATA%\Sublime Text'; Stage = 'M19 Editor'; Unit = '整目录'; Group = '开发工具'; Risk = @('常规') }
        @{ Path = '%APPDATA%\Sublime Text 3'; Stage = 'M19 Editor'; Unit = '整目录'; Group = '开发工具'; Risk = @('常规') }
        @{ Path = '%USERPROFILE%\.docker'; Stage = 'M19 VM'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.config\containers'; Stage = 'M19 VM'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.minikube'; Stage = 'M19 VM'; Unit = '整目录'; Group = '开发工具'; Risk = @('常规') }
        @{ Path = '%USERPROFILE%\.VirtualBox'; Stage = 'M19 VM'; Unit = '整目录'; Group = '开发工具'; Risk = @('常规') }
        @{ Path = '%APPDATA%\VMware'; Stage = 'M19 VM'; Unit = '整目录'; Group = '开发工具'; Risk = @('常规') }
        @{ Path = '%USERPROFILE%\.android'; Stage = 'M19 Android'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%USERPROFILE%\.gradle\gradle.properties'; Stage = 'M19 Android'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.m2\settings.xml'; Stage = 'M19 Maven'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.java\.userPrefs'; Stage = 'M19 Maven'; Unit = '整目录'; Group = '开发工具'; Risk = @('常规') }
        @{ Path = '%USERPROFILE%\.cargo\credentials'; Stage = 'M19 Cargo'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.cargo\credentials.toml'; Stage = 'M19 Cargo'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%APPDATA%\helm\repositories.yaml'; Stage = 'M19 Helm'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%APPDATA%\helm\registry.json'; Stage = 'M19 Helm'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.terraform.d\credentials.tfrc.json'; Stage = 'M19 Terraform'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.terraform.d\terraform.rc'; Stage = 'M19 Terraform'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.vagrant.d'; Stage = 'M19 Vagrant'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.condarc'; Stage = 'M19 Conda'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.continuum'; Stage = 'M19 Conda'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.jupyter\jupyter_notebook_config.json'; Stage = 'M19 Conda'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.jupyter\jupyter_lab_config.py'; Stage = 'M19 Conda'; Unit = '单文件'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.jupyter\nbconfig'; Stage = 'M19 Conda'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.config\go\telemetry'; Stage = 'M19 Go'; Unit = '整目录'; Group = '开发工具'; Risk = @('常规') }
        @{ Path = '%APPDATA%\go-env'; Stage = 'M19 Go'; Unit = '整目录'; Group = '开发工具'; Risk = @('常规') }
        @{ Path = '%APPDATA%\Postman'; Stage = 'M19 Postman'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%LOCALAPPDATA%\Postman'; Stage = 'M19 Postman'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%APPDATA%\Insomnia'; Stage = 'M19 Insomnia'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%LOCALAPPDATA%\Insomnia'; Stage = 'M19 Insomnia'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.cache\huggingface\token'; Stage = 'M19 AI'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感') }
        @{ Path = '%USERPROFILE%\.openai'; Stage = 'M19 AI'; Unit = '整目录'; Group = '开发工具'; Risk = @('敏感') }
    )
    'M20' = @(
        @{ Path = '%USERPROFILE%\OneDrive'; Stage = 'M20.1 OneDrive'; Unit = '整目录'; Group = '系统与日志'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\Microsoft\OneDrive\settings'; Stage = 'M20.1 OneDrive'; Unit = '整目录'; Group = '系统与日志'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\Microsoft\OneDrive'; Stage = 'M20.1 OneDrive'; Unit = '整目录'; Group = '系统与日志'; Risk = @('敏感', '不可恢复') }
        @{ Kind = 'registry'; Path = 'HKCU:\Software\Microsoft\Office\16.0\Common\Identity'; Stage = 'M20.2 Office'; Unit = '注册表键'; Group = '系统与日志'; Risk = @('敏感', '不可恢复') }
        @{ Kind = 'registry'; Path = 'HKCU:\Software\Microsoft\Office\15.0\Common\Identity'; Stage = 'M20.2 Office'; Unit = '注册表键'; Group = '系统与日志'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\Microsoft\Office\16.0\Licensing'; Stage = 'M20.2 Office'; Unit = '整目录'; Group = '系统与日志'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\Microsoft\Office\15.0\Licensing'; Stage = 'M20.2 Office'; Unit = '整目录'; Group = '系统与日志'; Risk = @('敏感', '不可恢复') }
        @{ Kind = 'wildcard'; Path = '%LOCALAPPDATA%\Packages\Microsoft.AAD.BrokerPlugin*'; Stage = 'M20.3 AAD'; Unit = '通配符'; Group = '系统与日志'; Risk = @('敏感', '不可恢复') }
        @{ Kind = 'wildcard'; Path = '%LOCALAPPDATA%\Packages\Microsoft.AccountsControl*'; Stage = 'M20.3 AAD'; Unit = '通配符'; Group = '系统与日志'; Risk = @('敏感', '不可恢复') }
        @{ Kind = 'command'; Resolve = 'appx'; Path = '当前用户 Appx（预配应用重置）'; Action = 'ResetAppx'; Stage = 'M20.4 Appx'; Detail = '先保存清单再重注册；排除 Edge Stable；禁止 -AllUsers'; Unit = '命令'; Group = '系统与日志'; Risk = @('敏感', '不可恢复') }
        @{ Kind = 'service'; Path = 'TokenBroker'; Action = 'StopService'; Stage = 'M20.5 Reg'; Detail = '停止后按原状态恢复'; Unit = '服务'; Group = '系统与日志'; Risk = @('敏感', '不可恢复', '需管理员') }
        @{ Kind = 'service'; Path = 'wlidsvc'; Action = 'StopService'; Stage = 'M20.5 Reg'; Detail = '停止后按原状态恢复'; Unit = '服务'; Group = '系统与日志'; Risk = @('敏感', '不可恢复', '需管理员') }
        @{ Kind = 'registry'; Path = 'HKCU:\Software\Microsoft\IdentityCRL'; Stage = 'M20.5 Reg'; Unit = '注册表键'; Group = '系统与日志'; Risk = @('敏感', '不可恢复') }
        @{ Kind = 'registry'; Path = 'HKCU:\Software\Microsoft\IdentityStore'; Stage = 'M20.5 Reg'; Unit = '注册表键'; Group = '系统与日志'; Risk = @('敏感', '不可恢复') }
        @{ Kind = 'registry'; Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ProtectedStorage'; Stage = 'M20.5 Reg'; Unit = '注册表键'; Group = '系统与日志'; Risk = @('敏感', '不可恢复') }
        @{ Kind = 'registryValue'; Path = 'HKCU:\Software\Microsoft\Internet Explorer\Main'; ValueName = 'Identity'; Action = 'DeleteRegistryValue'; Stage = 'M20.5 Reg'; Detail = '删除 Identity 注册表值（非子键）'; Unit = '注册表值'; Group = '系统与日志'; Risk = @('敏感', '不可恢复') }
        @{ Kind = 'registry'; Path = 'HKU\.DEFAULT\Software\Microsoft\IdentityCRL'; Stage = 'M20.5 Reg'; Detail = '需 -AllUsers'; Unit = '注册表键'; Group = '系统与日志'; Risk = @('敏感', '不可恢复', '需管理员') }
        @{ Kind = 'dynamic'; Resolve = 'hku-sids'; Path = 'HKU\S-1-5-21-*\Software\Microsoft\IdentityCRL'; Action = 'DeleteRegistryKey'; Stage = 'M20.5 HKU'; Detail = '只读枚举已加载的其他用户配置单元'; Unit = '注册表键'; Group = '系统与日志'; Risk = @('敏感', '不可恢复', '需管理员') }
        @{ Kind = 'command'; Path = '凭据管理器条目（Target 脱敏）'; Action = 'DeleteCredential'; Stage = 'M20.6 Cred'; Unit = '命令'; Group = '系统与日志'; Risk = @('敏感', '不可恢复') }
        @{ Kind = 'command'; Path = 'PasswordVault 凭据'; Action = 'ClearPasswordVault'; Stage = 'M20.6 Cred'; Unit = '命令'; Group = '系统与日志'; Risk = @('敏感', '不可恢复') }
        @{ Kind = 'dynamic'; Path = '%APPDATA%\Microsoft\Protect\{SID}'; Stage = 'M20.7 DPAPI'; Detail = '仅当前用户 SID 的 DPAPI 主密钥'; Unit = '整目录'; Group = '系统与日志'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\Microsoft\Credentials'; Stage = 'M20.7 CredRoam'; Unit = '整目录'; Group = '系统与日志'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%APPDATA%\Microsoft\Credentials'; Stage = 'M20.7 CredRoam'; Unit = '整目录'; Group = '系统与日志'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\Low\Microsoft\CryptnetUrlCache'; Stage = 'M20.7 CryptNet'; Unit = '整目录'; Group = '系统与日志'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\Microsoft\CryptnetUrlCache'; Stage = 'M20.7 CryptNet'; Unit = '整目录'; Group = '系统与日志'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\Microsoft\Windows\WinBio'; Stage = 'M20.7 WinHello'; Unit = '整目录'; Group = '系统与日志'; Risk = @('敏感', '不可恢复') }
        @{ Path = '%LOCALAPPDATA%\Microsoft\Windows\AccountPictures'; Stage = 'M20.7 WinHello'; Unit = '整目录'; Group = '系统与日志'; Risk = @('敏感', '不可恢复') }
        @{ Kind = 'service'; Path = 'NgcSvc'; Action = 'StopService'; Stage = 'M20.7 NGC'; Detail = '停止后按原状态恢复'; Unit = '服务'; Group = '系统与日志'; Risk = @('敏感', '不可恢复', '需管理员') }
        @{ Path = '%LOCALAPPDATA%\Microsoft\Ngc'; Stage = 'M20.7 NGC'; Unit = '整目录'; Group = '系统与日志'; Risk = @('敏感', '不可恢复') }
        @{ Kind = 'command'; Path = '系统事件日志（Application/Security/System 等）'; Action = 'ClearEventLog'; Stage = 'M20.8'; Unit = '命令'; Group = '系统与日志'; Risk = @('敏感', '不可恢复', '需管理员') }
    )
    'M21' = @(
        @{ Kind = 'wsl'; Path = 'WSL 发行版'; Action = 'DeleteWslPath'; Stage = 'M21 WSL'; Unit = '命令'; Group = '开发工具'; Risk = @('敏感', '不可恢复') }
    )
}

# 确认页展示常量（v2.6.0）：稳定顺序，供分组与标签排序使用；不参与执行顺序
$script:WipePlanUnits = @('整目录', '逐项', '单文件', '注册表键', '注册表值', '服务', '命令', '通配符')
$script:WipePlanRiskOrder = @('敏感', '不可恢复', '需管理员', '链接', '作用域外', '受保护', '未枚举', '截断', '常规')
$script:WipePlanGroupOrder = @('临时文件', '浏览器', '远程与凭据', '开发工具', '系统与日志', '应用与包')

# 重置计划缓存（每次运行 / 每组测试前调用，避免跨运行复用旧枚举结果）
function Reset-WipePlanCache {
    $script:PlanCache = @{}
    $script:LastPlan = $null
    $script:PlanGenerationCount = 0
    $script:PlanEnumLimit = 0
}

# 只读目录枚举（带提前停止）：最多读取 Limit+1 条，超出即判定「其余未枚举」
# -AllowCache：同一次运行内同一目录只枚举一次，供确认页与 DryRun/TestMode 模块复用
function Get-WipeDirectoryListing {
    param(
        [string]$Path,
        [int]$Limit = 50,
        [switch]$FullPreview,
        [switch]$AllowCache
    )
    if ([string]::IsNullOrWhiteSpace($Path)) {
        return [pscustomobject]@{ Items = @(); Truncated = $false; Error = $null }
    }
    # Limit = 0 表示不限（扫描规模只由 -MaxScanEntries 显式限制，-PreviewLimit 不参与）
    if ($Limit -lt 0) { $Limit = 0 }
    if ($FullPreview) { $Limit = 0 }
    $cacheKey = $null
    if ($AllowCache) {
        $cacheKey = ('{0}|{1}' -f $Path.ToLowerInvariant(), $Limit)
        if ($script:PlanCache.ContainsKey($cacheKey)) { return $script:PlanCache[$cacheKey] }
    }
    $listing = [pscustomobject]@{ Items = @(); Truncated = $false; Error = $null }
    try {
        $raw = if ($Limit -eq 0) {
            @(Get-ChildItem -LiteralPath $Path -Force -ErrorAction Stop)
        } else {
            # 只取 Limit+1 条：满足 -First 后 PowerShell 会停止上游，不再枚举整个目录
            @(Get-ChildItem -LiteralPath $Path -Force -ErrorAction Stop | Select-Object -First ($Limit + 1))
        }
        $truncated = ($Limit -gt 0) -and ($raw.Count -gt $Limit)
        $items = if ($truncated) { @($raw | Select-Object -First $Limit) } else { $raw }
        $listing = [pscustomobject]@{ Items = [object[]]$items; Truncated = [bool]$truncated; Error = $null }
    } catch {
        $listing = [pscustomobject]@{ Items = @(); Truncated = $false; Error = $_.Exception.Message }
    }
    if ($cacheKey) { $script:PlanCache[$cacheKey] = $listing }
    return $listing
}

# 模块侧目录枚举：DryRun / TestMode 复用确认页的同一份枚举结果（不再二次全量枚举）；
# 真实运行始终完整枚举，删除集合与顺序完全不变（预览不参与删除决策）。
function Get-WipeModuleChildItem {
    param(
        [string]$Path,
        # 真实运行的枚举参数必须与 v2.4.0 完全一致（是否包含隐藏项由调用方决定），
        # 否则会改变实际删除集合
        [switch]$Force
    )
    if ([string]::IsNullOrWhiteSpace($Path)) { return @() }
    if ($script:DryRun -or $script:TestMode) {
        # DryRun / TestMode 默认完整枚举：-PreviewLimit 只影响显示，不截断目标集合；
        # 只有显式 -MaxScanEntries 才会限制扫描规模，并标记 PlanHash 不可对账。
        $limit = if ($script:MaxScanEntries -gt 0) { $script:MaxScanEntries } else { 0 }
        $listing = Get-WipeDirectoryListing -Path $Path -Limit $limit -FullPreview:$script:FullPreview -AllowCache
        if ($listing.Error) { return @() }
        if ($listing.Truncated) {
            $script:ScanTruncated = $true
            $script:ScanUnenumerated++
        }
        return [object[]]$listing.Items
    }
    if ($Force) {
        return @(Get-ChildItem -LiteralPath $Path -Force -ErrorAction SilentlyContinue)
    }
    return @(Get-ChildItem -LiteralPath $Path -ErrorAction SilentlyContinue)
}

# 展开计划占位符（纯函数）：自己处理 %VAR%（含 ProgramFiles(x86) 这类带括号的变量名）
function Expand-WipePlanPath {
    param(
        [string]$Path,
        [string]$CurrentUserSid = $script:CurrentUserSid
    )
    if ([string]::IsNullOrWhiteSpace($Path)) { return $Path }
    $evaluator = [System.Text.RegularExpressions.MatchEvaluator] {
        param($match)
        $name = $match.Groups[1].Value
        $value = [Environment]::GetEnvironmentVariable($name)
        if ($null -eq $value) { return $match.Value }
        return $value
    }
    $expanded = [regex]::Replace($Path, '%([^%]+)%', $evaluator)
    if ($CurrentUserSid) { $expanded = $expanded.Replace('{SID}', $CurrentUserSid) }
    return $expanded
}

# 字节数格式化（纯函数）
function Format-WipePlanSize {
    param([long]$Bytes)
    if ($Bytes -lt 0) { $Bytes = 0 }
    $culture = [Globalization.CultureInfo]::InvariantCulture
    if ($Bytes -lt 1024) { return ("{0} B" -f $Bytes) }
    if ($Bytes -lt 1048576) { return ([string]::Format($culture, '{0:0.0} KB', ($Bytes / 1024.0))) }
    if ($Bytes -lt 1073741824) { return ([string]::Format($culture, '{0:0.0} MB', ($Bytes / 1048576.0))) }
    return ([string]::Format($culture, '{0:0.0} GB', ($Bytes / 1073741824.0)))
}

function New-WipePlanDescriptor {
    param(
        [string]$Module,
        [string]$Stage,
        [string]$Path,
        [string]$Action,
        [string]$Kind,
        [string]$Detail = '',
        [string]$ValueName = '',
        [string]$Unit = '',
        [string]$Group = '',
        [object]$Risk = @()
    )
    return [pscustomobject]@{
        Module    = $Module
        Stage     = $Stage
        Path      = $Path
        Action    = $Action
        Kind      = $Kind
        Detail    = $Detail
        ValueName = $ValueName
        Unit      = $Unit
        Group     = $Group
        Risk      = @($Risk)
    }
}

# 给一组描述符补齐展示元数据（只影响确认页，不参与删除决策）
function Set-WipePlanDescriptorMetadata {
    param(
        [object[]]$Items = @(),
        [string]$Unit = '',
        [string]$Group = '',
        [object]$Risk = @()
    )
    foreach ($item in @($Items)) {
        if (-not $item) { continue }
        $item.Unit = $Unit
        $item.Group = $Group
        $item.Risk = @($Risk)
    }
}

# 把目录条目展开成目标描述（只读）
function Get-WipePlanEntryTargets {
    param(
        [object]$Module,
        [hashtable]$Entry,
        [int]$Limit = 50,
        [int]$EnumLimit = 0,
        [switch]$FullPreview
    )
    $moduleId = [string]$Module.Id
    # EnumLimit=0：完整枚举；只有显式 -MaxScanEntries 才截断扫描。
    # -FullPreview 只解除显示上限，不改变扫描范围。
    $enumUnlimited = ($EnumLimit -le 0)
    $enumTake = if ($enumUnlimited) { 0 } else { $EnumLimit }
    $kind = if ($Entry.Kind) { [string]$Entry.Kind } else { 'path' }
    if ($Entry.Action) { $action = [string]$Entry.Action }
    elseif ($kind -eq 'registry') { $action = 'DeleteRegistryKey' }
    elseif ($kind -eq 'service') { $action = 'StopService' }
    else { $action = 'DeletePath' }
    $stage = [string]$Entry.Stage
    $detail = if ($Entry.Detail) { [string]$Entry.Detail } else { '' }
    $path = Expand-WipePlanPath -Path ([string]$Entry.Path)
    # 展示元数据来自目录条目（不是按路径字符串猜测）；缺失时退回保守默认值
    $unit = if ($Entry.Unit) { [string]$Entry.Unit } else { '整目录' }
    $group = if ($Entry.Group) { [string]$Entry.Group } else { '' }
    $risk = if ($Entry.Risk) { @($Entry.Risk) } else { @() }
    $items = New-Object System.Collections.Generic.List[object]
    $total = 0
    $unenumerated = $false
    # 动态目标解析（只读）：把确认页里原本只有一行的占位符展开成实际目标，避免漏报
    if ($Entry.Resolve -eq 'appx') {
        if ($script:Options.AllUsers) {
            [void]$items.Add((New-WipePlanDescriptor -Module $moduleId -Stage $stage -Path $path -Action 'ResetAppx' -Kind 'appx' `
                -Detail 'blocked-by-design：-AllUsers 下不重置 Appx（会破坏其他账户的包注册）'))
        } else {
            $apps = @()
            $lookupError = $null
            try {
                $apps = @(Get-AppxPackage -ErrorAction Stop | Where-Object { Test-AppxPackageTargeted -Name $_.Name })
            } catch {
                $lookupError = $_.Exception.Message
            }
            if ($lookupError) {
                [void]$items.Add((New-WipePlanDescriptor -Module $moduleId -Stage $stage -Path $path -Action 'ResetAppx' -Kind 'appx' `
                    -Detail "Appx 枚举失败: $lookupError"))
            } elseif ($apps.Count -eq 0) {
                [void]$items.Add((New-WipePlanDescriptor -Module $moduleId -Stage $stage -Path $path -Action 'ResetAppx' -Kind 'appx' `
                    -Detail '未发现需要重置的预装应用'))
            } else {
                foreach ($app in $apps) {
                    [void]$items.Add((New-WipePlanDescriptor -Module $moduleId -Stage $stage -Path ([string]$app.Name) -Action 'ResetAppx' -Kind 'appx' `
                        -Detail '先保存清单再重注册；清单保存失败则跳过删除（fail-closed）'))
                }
            }
        }
        $total = [int]$items.Count
        Set-WipePlanDescriptorMetadata -Items $items -Unit $unit -Group $group -Risk $risk
        return [pscustomobject]@{ Items = [object[]]$items; Total = $total; Unenumerated = $false }
    }
    if ($Entry.Resolve -eq 'hku-sids') {
        $sidKeys = @()
        $enumError = $null
        try {
            $sidKeys = @(Get-ChildItem -LiteralPath 'Registry::HKEY_USERS' -Force -ErrorAction Stop |
                Where-Object { $_.PSChildName -match '^S-1-5-21-' })
        } catch {
            $enumError = $_.Exception.Message
        }
        if ($enumError) {
            [void]$items.Add((New-WipePlanDescriptor -Module $moduleId -Stage $stage -Path $path -Action 'DeleteRegistryKey' -Kind 'registry' `
                -Detail "HKU 枚举失败: $enumError"))
        } elseif ($sidKeys.Count -eq 0) {
            [void]$items.Add((New-WipePlanDescriptor -Module $moduleId -Stage $stage -Path $path -Action 'DeleteRegistryKey' -Kind 'registry' `
                -Detail '未枚举到已加载的其他用户配置单元（其他用户需已登录）'))
        } else {
            foreach ($sidKey in $sidKeys) {
                $sidName = [string]$sidKey.PSChildName
                $sidPath = "Registry::HKEY_USERS\{0}\Software\Microsoft\IdentityCRL" -f $sidName
                $sidDetail = if ($script:CurrentUserSid -and $sidName -eq $script:CurrentUserSid) { '当前用户' } else { '其他用户（需 -AllUsers）' }
                [void]$items.Add((New-WipePlanDescriptor -Module $moduleId -Stage $stage -Path $sidPath -Action 'DeleteRegistryKey' -Kind 'registry' -Detail $sidDetail))
            }
        }
        $total = [int]$items.Count
        Set-WipePlanDescriptorMetadata -Items $items -Unit $unit -Group $group -Risk $risk
        return [pscustomobject]@{ Items = [object[]]$items; Total = $total; Unenumerated = $false }
    }
    if ($Entry.Resolve -eq 'steampath') {
        $steamRoot = $null
        try {
            $steamProperty = Get-ItemProperty -Path 'HKCU:\Software\Valve\Steam' -Name 'SteamPath' -ErrorAction Stop
            if ($steamProperty -and $steamProperty.SteamPath) {
                $steamRoot = Get-NormalizedTargetPath -Path ([string]$steamProperty.SteamPath)
            }
        } catch {
            $steamRoot = $null
        }
        if (-not $steamRoot) {
            [void]$items.Add((New-WipePlanDescriptor -Module $moduleId -Stage $stage -Path $path -Action $action -Kind 'dynamic' `
                -Detail 'SteamPath 不可用（HKCU 未配置或不是绝对路径）'))
            Set-WipePlanDescriptorMetadata -Items $items -Unit $unit -Group $group -Risk $risk
            return [pscustomobject]@{ Items = [object[]]$items; Total = 1; Unenumerated = $false }
        }
        $relative = ([string]$Entry.Path) -replace '^<SteamPath>\\?', ''
        $resolvedPath = $steamRoot.TrimEnd('\') + '\' + $relative.TrimStart('\')
        if ([string]$Entry.Action -eq 'DeletePathWildcard') {
            $matches = @()
            $lookupError = $null
            try { $matches = @(Get-Item -Path $resolvedPath -Force -ErrorAction Stop | Where-Object { $_ }) } catch { $lookupError = $_.Exception.Message }
            if ($matches.Count -eq 0) {
                $missingDetail = if ($lookupError -and $lookupError -notmatch '(?i)(does not exist|cannot find|找不到|不存在)') {
                    "通配符枚举失败: $lookupError"
                } else {
                    '无匹配项'
                }
                [void]$items.Add((New-WipePlanDescriptor -Module $moduleId -Stage $stage -Path $resolvedPath -Action 'DeletePathWildcard' -Kind 'wildcard' `
                    -Detail $missingDetail))
            } else {
                $unenumerated = (-not $enumUnlimited) -and ($matches.Count -gt $enumTake)
                $take = if ($enumUnlimited) { $matches } else { @($matches | Select-Object -First $enumTake) }
                if ($unenumerated) { $script:ScanTruncated = $true; $script:ScanUnenumerated++ }
                foreach ($match in $take) {
                    [void]$items.Add((New-WipePlanDescriptor -Module $moduleId -Stage $stage -Path ([string]$match.FullName) -Action 'DeletePathWildcard' -Kind 'path' -Detail $detail))
                }
            }
        } else {
            [void]$items.Add((New-WipePlanDescriptor -Module $moduleId -Stage $stage -Path $resolvedPath -Action 'DeletePath' -Kind 'path' -Detail $detail))
        }
        $total = [int]$items.Count
        Set-WipePlanDescriptorMetadata -Items $items -Unit $unit -Group $group -Risk $risk
        return [pscustomobject]@{ Items = [object[]]$items; Total = $total; Unenumerated = $unenumerated }
    }
    switch ($kind) {
        'path' {
            [void]$items.Add((New-WipePlanDescriptor -Module $moduleId -Stage $stage -Path $path -Action $action -Kind 'path' -Detail $detail))
            $total = 1
        }
        'registry' {
            [void]$items.Add((New-WipePlanDescriptor -Module $moduleId -Stage $stage -Path $path -Action $action -Kind 'registry' -Detail $detail))
            $total = 1
        }
        'registryValue' {
            $valueName = [string]$Entry.ValueName
            [void]$items.Add((New-WipePlanDescriptor -Module $moduleId -Stage $stage -Path $path -Action 'DeleteRegistryValue' -Kind 'registryValue' `
                -Detail $detail -ValueName $valueName))
            $total = 1
        }
        'service' {
            [void]$items.Add((New-WipePlanDescriptor -Module $moduleId -Stage $stage -Path $path -Action $action -Kind 'service' -Detail $detail))
            $total = 1
        }
        'command' {
            [void]$items.Add((New-WipePlanDescriptor -Module $moduleId -Stage $stage -Path $path -Action $action -Kind 'command' -Detail $detail))
            $total = 1
        }
        'dynamic' {
            [void]$items.Add((New-WipePlanDescriptor -Module $moduleId -Stage $stage -Path $path -Action $action -Kind 'dynamic' -Detail $detail))
            $total = 1
        }
        'wildcard' {
            $wildcardMatches = @()
            $lookupError = $null
            try {
                $wildcardMatches = @(Get-Item -Path $path -Force -ErrorAction Stop | Where-Object { $_ })
            } catch {
                $lookupError = $_.Exception.Message
            }
            if ($wildcardMatches.Count -eq 0) {
                $missingDetail = if ($lookupError -and $lookupError -notmatch '(?i)(does not exist|cannot find|找不到|不存在)') {
                    "通配符枚举失败: $lookupError"
                } else {
                    '无匹配项'
                }
                [void]$items.Add((New-WipePlanDescriptor -Module $moduleId -Stage $stage -Path $path -Action $action -Kind 'wildcard' -Detail $missingDetail))
                $total = 1
            } else {
                $unenumerated = (-not $enumUnlimited) -and ($wildcardMatches.Count -gt $enumTake)
                $take = if ($enumUnlimited) { $wildcardMatches } else { @($wildcardMatches | Select-Object -First $enumTake) }
                if ($unenumerated) { $script:ScanTruncated = $true; $script:ScanUnenumerated++ }
                foreach ($match in $take) {
                    [void]$items.Add((New-WipePlanDescriptor -Module $moduleId -Stage $stage -Path ([string]$match.FullName) -Action $action -Kind 'path' -Detail $detail))
                }
                $total = [int]$items.Count
            }
        }
        'children' {
            $exists = $false
            try { $exists = Test-Path -LiteralPath $path } catch { $exists = $false }
            if (-not $exists) {
                [void]$items.Add((New-WipePlanDescriptor -Module $moduleId -Stage $stage -Path $path -Action $action -Kind 'path' -Detail '目录不存在或为空'))
                $total = 1
            } else {
                # 扫描规模只由 -MaxScanEntries 限制（0=不限）；-PreviewLimit 只控制显示行数
                $listing = Get-WipeDirectoryListing -Path $path -Limit $enumTake -AllowCache
                if ($listing.Error) {
                    # 把拒绝访问等枚举失败显式暴露为 [ERROR]，不伪装成“空目录”
                    [void]$items.Add((New-WipePlanDescriptor -Module $moduleId -Stage $stage -Path $path -Action $action -Kind 'path' -Detail "目录枚举失败: $($listing.Error)"))
                    $total = 1
                } elseif ($listing.Items.Count -eq 0) {
                    [void]$items.Add((New-WipePlanDescriptor -Module $moduleId -Stage $stage -Path $path -Action $action -Kind 'path' -Detail '目录不存在或为空'))
                    $total = 1
                } else {
                    foreach ($child in @($listing.Items)) {
                        [void]$items.Add((New-WipePlanDescriptor -Module $moduleId -Stage $stage -Path ([string]$child.FullName) -Action $action -Kind 'path' -Detail $detail))
                    }
                    $total = [int]$items.Count
                    $unenumerated = [bool]$listing.Truncated
                    if ($unenumerated) { $script:ScanTruncated = $true; $script:ScanUnenumerated++ }
                }
            }
        }
        'wsl' {
            $distros = @()
            try {
                $lxssRoot = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss'
                if (Test-Path -LiteralPath $lxssRoot) {
                    $distros = @(Get-ChildItem -LiteralPath $lxssRoot -ErrorAction SilentlyContinue | ForEach-Object {
                        $props = Get-ItemProperty -LiteralPath $_.PSPath -Name 'DistributionName' -ErrorAction SilentlyContinue
                        if ($props) { [string]$props.DistributionName }
                    } | Where-Object { $_ })
                }
            } catch {
                $distros = @()
            }
            $wslTargets = @(
                '.ssh', '.aws', '.config/gcloud', '.kube', '.docker', '.git-credentials', '.netrc',
                '.bash_history', '.zsh_history', '.python_history', '.lesshst', '.viminfo',
                '.local/share/jupyter', '.config/gh/hosts.yml', '.cache/huggingface/token'
            )
            if ($distros.Count -eq 0) {
                [void]$items.Add((New-WipePlanDescriptor -Module $moduleId -Stage $stage -Path 'WSL 发行版' -Action 'EnumerateWSL' -Kind 'command' -Detail '注册表未枚举到发行版（只读，不调用 wsl.exe）'))
                $total = 1
            } else {
                $all = New-Object System.Collections.Generic.List[object]
                foreach ($distro in $distros) {
                    foreach ($target in $wslTargets) {
                        [void]$all.Add((New-WipePlanDescriptor -Module $moduleId -Stage $stage -Path ("{0}:~/{1}" -f $distro, $target) -Action 'DeleteWslPath' -Kind 'command' -Detail ''))
                    }
                    [void]$all.Add((New-WipePlanDescriptor -Module $moduleId -Stage $stage -Path ("{0}:git-config" -f $distro) -Action 'ClearWslGitConfig' -Kind 'command' -Detail '清理 credential.helper / user.email / user.name'))
                }
                $unenumerated = (-not $enumUnlimited) -and ($all.Count -gt $enumTake)
                $take = if ($enumUnlimited) { $all } else { @($all | Select-Object -First $enumTake) }
                if ($unenumerated) { $script:ScanTruncated = $true; $script:ScanUnenumerated++ }
                foreach ($wslEntry in $take) { [void]$items.Add($wslEntry) }
                $total = if ($unenumerated) { [int]$items.Count } else { [int]$all.Count }
            }
        }
        default {
            [void]$items.Add((New-WipePlanDescriptor -Module $moduleId -Stage $stage -Path $path -Action $action -Kind 'command' -Detail $detail))
            $total = 1
        }
    }
    Set-WipePlanDescriptorMetadata -Items $items -Unit $unit -Group $group -Risk $risk
    return [pscustomobject]@{ Items = [object[]]$items; Total = [int]$total; Unenumerated = [bool]$unenumerated }
}

# 读取目录顶层条目（只读）：名称、类型、大小 / 子目录条目数
function Get-WipePlanChildEntries {
    param(
        [string]$Path,
        [int]$Limit = 50,
        [switch]$FullPreview
    )
    $result = New-Object System.Collections.Generic.List[object]
    # 提前停止：非 -FullPreview 时只读 Limit+1 条，超出即判定「其余未枚举」
    $listing = Get-WipeDirectoryListing -Path $Path -Limit $Limit -FullPreview:$FullPreview -AllowCache
    if ($listing.Error) {
        return [pscustomobject]@{ Children = @(); Omitted = 0; Truncated = $false; Total = $null; Error = $listing.Error }
    }
    foreach ($child in @($listing.Items)) {
        $entry = [pscustomobject]@{
            Name                 = [string]$child.Name
            Path                 = [string]$child.FullName
            Type                 = '文件'
            SizeBytes            = $null
            EntryCount           = $null
            EntryCountTruncated  = $false
            Link                 = $false
            Error                = $null
        }
        try {
            if (Test-IsReparsePoint -Item $child) {
                $entry.Type = '链接'
                $entry.Link = $true
            } elseif ($child.PSIsContainer -or ($child.Attributes -band [IO.FileAttributes]::Directory)) {
                $entry.Type = '目录'
                # 子目录条目数同样提前停止（不再为了 .Count 把整棵子树读进内存）
                $sub = Get-WipeDirectoryListing -Path $child.FullName -Limit $Limit -FullPreview:$FullPreview -AllowCache
                if ($sub.Error) {
                    $entry.Error = $sub.Error
                } else {
                    $entry.EntryCount = [int]$sub.Items.Count
                    $entry.EntryCountTruncated = [bool]$sub.Truncated
                }
            } else {
                $entry.SizeBytes = [long]$child.Length
            }
        } catch {
            $entry.Error = $_.Exception.Message
        }
        [void]$result.Add($entry)
    }
    $total = if ($listing.Truncated) { $null } else { [int]$result.Count }
    return [pscustomobject]@{
        Children  = [object[]]$result
        Omitted   = 0
        Truncated = [bool]$listing.Truncated
        Total     = $total
        Error     = $null
    }
}

# 单个目标的只读探测（不删除/不写入/不停服务）
function Get-WipePlanItem {
    param(
        [object]$Descriptor,
        [switch]$ExpandChildren,
        [switch]$ListChildren,
        [int]$ChildLimit = 50,
        [switch]$FullPreview
    )
    $item = [pscustomobject]@{
        Module           = [string]$Descriptor.Module
        Stage            = [string]$Descriptor.Stage
        Path             = [string]$Descriptor.Path
        Action           = [string]$Descriptor.Action
        Kind             = [string]$Descriptor.Kind
        Type             = '命令'
        Status           = 'would-delete'
        Marker           = '[PLAN]'
        Detail           = [string]$Descriptor.Detail
        ValueName        = [string]$Descriptor.ValueName
        Unit             = [string]$Descriptor.Unit
        Group            = [string]$Descriptor.Group
        Risk             = @($Descriptor.Risk)
        SizeBytes        = $null
        EntryCount       = $null
        EntryCountTruncated = $false
        Children         = @()
        OmittedChildren  = 0
        ChildrenTruncated = $false
    }
    try {
        switch ($item.Kind) {
            'registry' {
                $item.Type = '注册表'
                $verdict = Test-RegistryPathAllowed -Path $item.Path -AllUsers:$script:Options.AllUsers -CurrentUserSid $script:CurrentUserSid
                if (-not $verdict.Allowed) {
                    if ([string]$verdict.Reason -like 'Scope:*') {
                        $item.Status = 'scope-excluded'
                        $item.Marker = '[SCOPE]'
                    } else {
                        $item.Status = 'error'
                        $item.Marker = '[ERROR]'
                    }
                    $item.Detail = [string]$verdict.Message
                    break
                }
                $item.Path = [string]$verdict.FullPath
                $exists = $false
                try { $exists = Test-Path -LiteralPath $item.Path } catch { $exists = $false }
                if (-not $exists) {
                    $item.Status = 'missing'
                    $item.Marker = '[MISSING]'
                    $item.Detail = '注册表键不存在'
                    break
                }
                if (-not $script:IsAdministrator -and $item.Path -match '(?i)(HKEY_USERS|^HKU[:\\])' -and
                    (-not $script:CurrentUserSid -or ($item.Path -notmatch [regex]::Escape($script:CurrentUserSid)))) {
                    $item.Status = 'requires-admin'
                    $item.Marker = '[ADMIN]'
                    $item.Detail = '写入其他用户注册表需要管理员权限'
                }
            }
            'registryValue' {
                $item.Type = '注册表'
                $verdict = Test-RegistryPathAllowed -Path $item.Path -AllUsers:$script:Options.AllUsers -CurrentUserSid $script:CurrentUserSid
                if (-not $verdict.Allowed) {
                    if ([string]$verdict.Reason -like 'Scope:*') {
                        $item.Status = 'scope-excluded'
                        $item.Marker = '[SCOPE]'
                    } else {
                        $item.Status = 'error'
                        $item.Marker = '[ERROR]'
                    }
                    $item.Detail = [string]$verdict.Message
                    break
                }
                $item.Path = [string]$verdict.FullPath
                $exists = $false
                try { $exists = Test-Path -LiteralPath $item.Path } catch { $exists = $false }
                if (-not $exists) {
                    $item.Status = 'missing'
                    $item.Marker = '[MISSING]'
                    $item.Detail = '注册表键不存在'
                    break
                }
                $value = $null
                try { $value = Get-ItemProperty -LiteralPath $item.Path -Name $item.ValueName -ErrorAction Stop } catch { $value = $null }
                if ($null -eq $value) {
                    $item.Status = 'missing'
                    $item.Marker = '[MISSING]'
                    $item.Detail = "注册表值 $($item.ValueName) 不存在"
                }
            }
            'appx' {
                $item.Type = 'Appx'
                if ($item.Detail -like 'Appx 枚举失败*') {
                    $item.Status = 'error'
                    $item.Marker = '[ERROR]'
                } elseif ($item.Detail -like '未发现*') {
                    $item.Status = 'missing'
                    $item.Marker = '[MISSING]'
                } elseif ($script:Options.AllUsers) {
                    $item.Status = 'scope-excluded'
                    $item.Marker = '[SCOPE]'
                    $item.Detail = 'blocked-by-design：-AllUsers 下不重置 Appx'
                }
            }
            'service' {
                $item.Type = '服务'
                $service = $null
                try { $service = Get-Service -Name $item.Path -ErrorAction Stop } catch { $service = $null }
                if (-not $service) {
                    $item.Status = 'missing'
                    $item.Marker = '[MISSING]'
                    $item.Detail = '服务不存在'
                    break
                }
                if (-not $script:IsAdministrator) {
                    $item.Status = 'requires-admin'
                    $item.Marker = '[ADMIN]'
                    $item.Detail = '停止服务需要管理员权限'
                } elseif (-not $item.Detail) {
                    $item.Detail = '停止后按原状态恢复'
                }
            }
            'command' {
                $item.Type = '命令'
                if ($item.Action -eq 'ClearEventLog' -and -not $script:IsAdministrator) {
                    $item.Status = 'requires-admin'
                    $item.Marker = '[ADMIN]'
                    $item.Detail = '清空事件日志需要管理员权限'
                }
            }
            'dynamic' {
                $item.Type = '动态'
                if ([string]$item.Detail -like 'SteamPath 不可用*') {
                    $item.Status = 'missing'
                    $item.Marker = '[MISSING]'
                } elseif (-not $item.Detail) {
                    $item.Detail = '按实际磁盘 / 系统状态只读枚举'
                }
            }
            'wildcard' {
                $item.Type = '动态'
                if ([string]$item.Detail -like '通配符枚举失败*') {
                    $item.Status = 'error'
                    $item.Marker = '[ERROR]'
                } else {
                    $item.Status = 'missing'
                    $item.Marker = '[MISSING]'
                    if (-not $item.Detail) { $item.Detail = '无匹配项' }
                }
            }
            default {
                # 目录 / 通配符枚举失败已在描述中标注，必须显示为 [ERROR]，不能伪装成可删除目标
                if ([string]$item.Detail -match '^(目录枚举失败|通配符枚举失败|HKU 枚举失败|Appx 枚举失败)') {
                    $item.Type = '路径'
                    $item.Status = 'error'
                    $item.Marker = '[ERROR]'
                    break
                }
                $full = Get-NormalizedTargetPath -Path $item.Path
                if (-not $full) {
                    $item.Type = '路径'
                    $item.Status = 'error'
                    $item.Marker = '[ERROR]'
                    $item.Detail = '路径不是合法的绝对路径'
                    break
                }
                $verdict = Test-TargetPathAllowed -Path $full -AllowedRoots $script:AllowedPathRoots -MachineRoots $script:DisabledMachineRoots
                if (-not $verdict.Allowed) {
                    $item.Type = '路径'
                    if ([string]$verdict.Reason -like 'Scope:*') {
                        $item.Status = 'scope-excluded'
                        $item.Marker = '[SCOPE]'
                    } else {
                        $item.Status = 'error'
                        $item.Marker = '[ERROR]'
                    }
                    $item.Detail = [string]$verdict.Message
                    break
                }
                $full = [string]$verdict.FullPath
                $item.Path = $full
                if (Test-ProtectedWipeArtifact -Path $full) {
                    $item.Type = '路径'
                    $item.Status = 'protect'
                    $item.Marker = '[PROTECT]'
                    $item.Detail = '当前日志 / 报告所在路径，不参与删除'
                    break
                }
                $fsItem = $null
                try { $fsItem = Get-Item -LiteralPath $full -Force -ErrorAction Stop } catch { $fsItem = $null }
                if (-not $fsItem) {
                    $exists = $false
                    try { $exists = Test-Path -LiteralPath $full } catch { $exists = $false }
                    $item.Type = '路径'
                    if (-not $exists) {
                        $item.Status = 'missing'
                        $item.Marker = '[MISSING]'
                        $item.Detail = '路径不存在'
                    } else {
                        $item.Status = 'error'
                        $item.Marker = '[ERROR]'
                        $item.Detail = '路径存在但无法读取属性'
                    }
                    break
                }
                $isLink = $false
                try { $isLink = Test-IsReparsePoint -Item $fsItem } catch { $isLink = $false }
                if ($isLink) {
                    $item.Type = '链接'
                    $item.Marker = '[LINK]'
                    $item.Status = 'would-delete'
                    $item.Detail = '只删除链接本身，不跟随链接目标'
                    break
                }
                $isDirectory = [bool]$fsItem.PSIsContainer
                if (-not $isDirectory -and ($fsItem.Attributes -band [IO.FileAttributes]::Directory)) { $isDirectory = $true }
                # 祖先目录链含 junction / 符号链接：实际删除会拒绝，预览也必须提前暴露
                $ancestorLink = Get-WipeAncestorReparsePoint -Path $full
                if ($ancestorLink) {
                    $item.Type = if ($isDirectory) { '目录' } else { '文件' }
                    $item.Status = 'error'
                    $item.Marker = '[ERROR]'
                    $item.Detail = '祖先路径包含 junction/符号链接，实际会拒绝删除'
                    break
                }
                if ($isDirectory) {
                    $item.Type = '目录'
                    if ($ListChildren) {
                        # 只在展开模式下列举子项；条数来自同一份枚举结果，不再额外全量计数
                        $listing = Get-WipePlanChildEntries -Path $full -Limit $ChildLimit -FullPreview:$FullPreview
                        $item.Children = @($listing.Children)
                        $item.OmittedChildren = [int]$listing.Omitted
                        $item.ChildrenTruncated = [bool]$listing.Truncated
                        if ($listing.Error) {
                            $item.Status = 'error'
                            $item.Marker = '[ERROR]'
                            $item.Detail = "目录枚举失败: $($listing.Error)"
                        } elseif ($null -ne $listing.Total) {
                            $item.EntryCount = [int]$listing.Total
                        } else {
                            $item.EntryCount = [int]$item.Children.Count
                            $item.EntryCountTruncated = $true
                        }
                    } elseif ($ExpandChildren) {
                        # 只给顶层条目数（同样提前停止），用于「目录（N 项）」这类元信息
                        $listing = Get-WipeDirectoryListing -Path $full -Limit $ChildLimit -FullPreview:$FullPreview -AllowCache
                        if ($listing.Error) {
                            $item.Status = 'error'
                            $item.Marker = '[ERROR]'
                            $item.Detail = "目录枚举失败: $($listing.Error)"
                        } else {
                            $item.EntryCount = [int]$listing.Items.Count
                            $item.EntryCountTruncated = [bool]$listing.Truncated
                        }
                    } else {
                        # -Yes / -NonInteractive 汇总模式：不展开、不计子目录条目数（内容未展开）
                        $item.EntryCount = $null
                    }
                } else {
                    $item.Type = '文件'
                    if ($null -ne $fsItem.Length) { $item.SizeBytes = [long]$fsItem.Length }
                }
                if (-not $script:IsAdministrator -and $full -match '(?i)\\\$Recycle\.Bin\\' -and
                    $script:CurrentUserSid -and ($full -notmatch [regex]::Escape($script:CurrentUserSid))) {
                    $item.Status = 'requires-admin'
                    $item.Marker = '[ADMIN]'
                }
            }
        }
    } catch {
        $item.Status = 'error'
        $item.Marker = '[ERROR]'
        if (-not $item.Type) { $item.Type = '路径' }
        $item.Detail = "枚举失败: $($_.Exception.Message)"
    }
    return $item
}

# 构建完整计划（纯只读）：按模块顺序、目录顺序枚举，不改变实际删除路径或顺序
# 口径：Total = 计划项（受 -PreviewLimit 提前停止影响时是下限），Expanded = 已展开并探测的项，
#       Omitted = Total - Expanded，Unenumerated = 存在「其余未枚举」的目录条目
function Get-WipePlan {
    param(
        [object[]]$Modules = @(),
        [int]$PreviewLimit = 50,
        [int]$MaxScanEntries = 0,
        [switch]$FullPreview,
        [switch]$ExpandChildren
    )
    if ($PreviewLimit -lt 1) { $PreviewLimit = 1 }
    if ($MaxScanEntries -lt 0) { $MaxScanEntries = 0 }
    # 枚举上限与显示上限解耦：只有 -MaxScanEntries 显式限制扫描；-PreviewLimit 只控制打印行数
    $script:PlanEnumLimit = $MaxScanEntries
    $expandModules = @('M07', 'M19')
    $moduleRows = New-Object System.Collections.Generic.List[object]
    $allItems = New-Object System.Collections.Generic.List[object]
    foreach ($module in @($Modules)) {
        if (-not $module) { continue }
        $moduleId = [string]$module.Id
        $entries = @()
        if ($script:WipePlanCatalog.Contains($moduleId)) { $entries = @($script:WipePlanCatalog[$moduleId]) }
        # 模块的 Stage 分组与风险标签来自目录元数据（只影响展示）
        $moduleGroups = New-Object System.Collections.Generic.List[string]
        $moduleRisks = New-Object System.Collections.Generic.List[string]
        foreach ($entry in $entries) {
            $entryGroup = [string]$entry.Group
            if ($entryGroup -and -not $moduleGroups.Contains($entryGroup)) { [void]$moduleGroups.Add($entryGroup) }
            foreach ($entryRisk in @($entry.Risk)) {
                $riskText = [string]$entryRisk
                if ($riskText -and -not $moduleRisks.Contains($riskText)) { [void]$moduleRisks.Add($riskText) }
            }
        }
        $moduleGroup = if ($moduleGroups.Count -gt 0) { $moduleGroups[0] } else { '未分组' }
        $total = 0
        $unenumerated = $false
        $items = New-Object System.Collections.Generic.List[object]
        foreach ($entry in $entries) {
            $expanded = Get-WipePlanEntryTargets -Module $module -Entry $entry -Limit $PreviewLimit `
                -EnumLimit $MaxScanEntries -FullPreview:$FullPreview
            $total += [int]$expanded.Total
            if ($expanded.Unenumerated) { $unenumerated = $true }
            $expandThis = $ExpandChildren
            $listThis = $ExpandChildren -and ($expandModules -contains $moduleId)
            foreach ($descriptor in @($expanded.Items)) {
                if (-not $FullPreview -and $items.Count -ge $PreviewLimit) { break }
                [void]$items.Add((Get-WipePlanItem -Descriptor $descriptor `
                    -ExpandChildren:$expandThis -ListChildren:$listThis -ChildLimit $PreviewLimit -FullPreview:$FullPreview))
            }
        }
        $row = [pscustomobject]@{
            Id           = $moduleId
            Name         = [string]$module.Name
            Group        = $moduleGroup
            Risks        = [string[]]$moduleRisks.ToArray()
            Total        = [int]$total
            Expanded     = [int]$items.Count
            Omitted      = [int][math]::Max(0, $total - $items.Count)
            Unenumerated = [bool]$unenumerated
            Items        = [object[]]$items
            Counts       = (Get-WipePlanSummary -Items ([object[]]$items))
        }
        [void]$moduleRows.Add($row)
        foreach ($item in $items) { [void]$allItems.Add($item) }
    }
    $script:PlanGenerationCount++
    $moduleArray = [object[]]$moduleRows
    # Stage 顺序：先按固定展示顺序，未登记的分组按出现顺序追加
    $stages = New-Object System.Collections.Generic.List[string]
    foreach ($stageName in $script:WipePlanGroupOrder) {
        if (@($moduleArray | Where-Object { [string]$_.Group -eq $stageName }).Count -gt 0) { [void]$stages.Add($stageName) }
    }
    foreach ($row in $moduleArray) {
        $rowGroup = [string]$row.Group
        if ($rowGroup -and -not $stages.Contains($rowGroup)) { [void]$stages.Add($rowGroup) }
    }
    $sensitiveTargets = @($allItems | Where-Object { @($_.Risk) -contains '敏感' }).Count
    return [pscustomobject]@{
        Modules          = $moduleArray
        Items            = [object[]]$allItems
        Stages           = [string[]]$stages.ToArray()
        StageCount       = [int]$stages.Count
        ModuleCount      = [int]$moduleArray.Count
        SensitiveTargets = [int]$sensitiveTargets
        Total            = [int](($moduleArray | Measure-Object -Property Total -Sum).Sum)
        Expanded         = [int]$allItems.Count
        Omitted          = [int][math]::Max(0, [int](($moduleArray | Measure-Object -Property Total -Sum).Sum) - $allItems.Count)
        Unenumerated     = [bool](@($moduleArray | Where-Object { $_.Unenumerated }).Count -gt 0)
        Counts           = (Get-WipePlanSummary -Items ([object[]]$allItems))
    }
}

# 计划统计（纯函数，按已展开项统计）
function Get-WipePlanSummary {
    param([object[]]$Items = @())
    $summary = [pscustomobject]@{
        Total         = 0
        WouldDelete   = 0
        Missing       = 0
        Link          = 0
        ScopeExcluded = 0
        RequiresAdmin = 0
        Protect       = 0
        Error         = 0
        Files         = 0
        Directories   = 0
        Links         = 0
        Registries    = 0
        Services      = 0
        Commands      = 0
        FileBytes     = [long]0
    }
    foreach ($item in @($Items)) {
        if (-not $item) { continue }
        $summary.Total++
        switch ([string]$item.Status) {
            'missing' { $summary.Missing++ }
            'scope-excluded' { $summary.ScopeExcluded++ }
            'requires-admin' { $summary.RequiresAdmin++ }
            'protect' { $summary.Protect++ }
            'error' { $summary.Error++ }
            default { $summary.WouldDelete++ }
        }
        if ($item.Marker -eq '[LINK]') { $summary.Link++ }
        switch ([string]$item.Type) {
            '目录' { $summary.Directories++ }
            '文件' {
                $summary.Files++
                if ($null -ne $item.SizeBytes) { $summary.FileBytes += [long]$item.SizeBytes }
            }
            '链接' { $summary.Links++ }
            '注册表' { $summary.Registries++ }
            '服务' { $summary.Services++ }
            default { $summary.Commands++ }
        }
    }
    return $summary
}

# 风险标签（纯函数）：静态 Risk 来自目录元数据；链接/作用域外/受保护/需管理员由计划项状态推导
function Get-WipePlanRiskTags {
    param(
        [object]$Item,
        [switch]$IncludeNormal,
        [switch]$IncludeRuntime
    )
    $tags = New-Object System.Collections.Generic.List[string]
    foreach ($risk in @($Item.Risk)) {
        $text = [string]$risk
        if ($text -and -not $tags.Contains($text)) { [void]$tags.Add($text) }
    }
    if ($IncludeRuntime) {
        $runtimeTag = switch ([string]$Item.Marker) {
            '[LINK]'    { '链接' }
            '[SCOPE]'   { '作用域外' }
            '[PROTECT]' { '受保护' }
            '[ADMIN]'   { '需管理员' }
            default     { '' }
        }
        if ($runtimeTag -and -not $tags.Contains($runtimeTag)) { [void]$tags.Add($runtimeTag) }
        if (($Item.EntryCountTruncated -or $Item.ChildrenTruncated) -and -not $tags.Contains('未枚举')) { [void]$tags.Add('未枚举') }
        if ([int]$Item.OmittedChildren -gt 0 -and -not $tags.Contains('截断')) { [void]$tags.Add('截断') }
    }
    $special = @($tags | Where-Object { $_ -ne '常规' })
    if ($special.Count -gt 0) { $tags = @($special) }
    elseif (-not $IncludeNormal) { $tags = @() }
    $ordered = New-Object System.Collections.Generic.List[string]
    foreach ($known in $script:WipePlanRiskOrder) {
        if ($tags -contains $known) { [void]$ordered.Add($known) }
    }
    foreach ($tag in @($tags)) {
        if ($tag -and -not $ordered.Contains($tag)) { [void]$ordered.Add($tag) }
    }
    return [string[]]$ordered.ToArray()
}

# 单条目标行（纯函数）
function Format-WipePlanTargetLine {
    param(
        [object]$Item,
        [switch]$FullPreview,
        [int]$Index = 0
    )
    $displayPath = [string]$Item.Path
    if ([string]$Item.Kind -eq 'registryValue' -and $Item.ValueName) {
        $displayPath = $displayPath.TrimEnd('\') + '\' + [string]$Item.ValueName
    }
    $pathText = if ($FullPreview) { $displayPath } else { Protect-WipeText -Text $displayPath }
    $metaParts = @()
    if ($Item.Marker -eq '[LINK]') {
        $metaParts += '仅删链接本身，不跟随'
    } elseif ([string]$Item.Type -eq '文件' -and $null -ne $Item.SizeBytes) {
        $metaParts += (Format-WipePlanSize -Bytes ([long]$Item.SizeBytes))
    } elseif ([string]$Item.Type -eq '目录' -and $null -ne $Item.EntryCount) {
        if ($Item.EntryCountTruncated) {
            $metaParts += ('顶层 ≥{0} 项（其余未枚举）' -f $Item.EntryCount)
        } else {
            $metaParts += ('顶层 {0} 项' -f $Item.EntryCount)
        }
    } elseif ([string]$Item.Type -eq '目录') {
        $metaParts += '内容未展开'
    }
    if ($Item.Detail) {
        $detailText = if ($FullPreview) { [string]$Item.Detail } else { Protect-WipeText -Text ([string]$Item.Detail) }
        $metaParts += $detailText
    }
    $meta = if ($metaParts.Count -gt 0) { '（' + ($metaParts -join '；') + '）' } else { '' }
    $indexText = if ($Index -gt 0) { ('#{0} ' -f $Index) } else { '' }
    $unitText = if ($Item.Unit) { ('[{0}] ' -f [string]$Item.Unit) } else { '' }
    $riskTags = @(Get-WipePlanRiskTags -Item $Item -IncludeRuntime)
    $riskText = if ($riskTags.Count -gt 0) { ' ' + (($riskTags | ForEach-Object { '[{0}]' -f $_ }) -join '') } else { '' }
    return ('  {0} {1}{2}{3}  {4}{5}{6}' -f $Item.Marker, $indexText, $unitText, $Item.Type, $pathText, $meta, $riskText)
}

# 单条子项行（纯函数）：文件显示大小，子目录显示条目数，链接不展开
function Format-WipePlanChildLine {
    param(
        [object]$Child,
        [switch]$FullPreview
    )
    $nameText = if ($FullPreview) { [string]$Child.Name } else { Protect-WipeText -Text ([string]$Child.Name) }
    $marker = ''
    if ($Child.Link) { $marker = '[LINK] ' }
    elseif ($Child.Error) { $marker = '[ERROR] ' }
    $metaParts = @()
    if ($Child.Link) { $metaParts += '不跟随' }
    elseif ([string]$Child.Type -eq '文件' -and $null -ne $Child.SizeBytes) { $metaParts += (Format-WipePlanSize -Bytes ([long]$Child.SizeBytes)) }
    elseif ([string]$Child.Type -eq '目录' -and $null -ne $Child.EntryCount) {
        if ($Child.EntryCountTruncated) { $metaParts += ('≥{0} 项（其余未枚举）' -f $Child.EntryCount) }
        else { $metaParts += ('{0} 项' -f $Child.EntryCount) }
    }
    if ($Child.Error) { $metaParts += (Protect-WipeText -Text ([string]$Child.Error)) }
    $meta = if ($metaParts.Count -gt 0) { '（' + ($metaParts -join '；') + '）' } else { '' }
    return ('{0}{1}  {2}{3}' -f $marker, $Child.Type, $nameText, $meta)
}

# 渲染确认页（纯函数，便于测试；不写日志、不删除）
# -FullPreview：完整枚举 + 原始路径（兼容旧语义）
# -RevealPaths：只切换原始路径显示，保持 -PreviewLimit 枚举/打印上限（R 键使用）
function Format-WipePlanPreview {
    param(
        [object]$Plan,
        [int]$PreviewLimit = 50,
        [switch]$FullPreview,
        [switch]$RevealPaths,
        [switch]$Compact
    )
    if (-not $Plan) { return @() }
    $showRaw = $FullPreview -or $RevealPaths
    $lines = New-Object System.Collections.Generic.List[string]
    $counts = $Plan.Counts
    $modules = @($Plan.Modules)
    # Stage 分组：固定顺序优先，未登记分组按出现顺序追加；组内保持模块原顺序
    $groupOrder = New-Object System.Collections.Generic.List[string]
    foreach ($stageName in $script:WipePlanGroupOrder) {
        if (@($modules | Where-Object { [string]$_.Group -eq $stageName }).Count -gt 0) { [void]$groupOrder.Add($stageName) }
    }
    foreach ($module in $modules) {
        $moduleGroup = if ($module.Group) { [string]$module.Group } else { '未分组' }
        if (-not $groupOrder.Contains($moduleGroup)) { [void]$groupOrder.Add($moduleGroup) }
    }
    $grouped = @{}
    foreach ($module in $modules) {
        $moduleGroup = if ($module.Group) { [string]$module.Group } else { '未分组' }
        if (-not $grouped.ContainsKey($moduleGroup)) { $grouped[$moduleGroup] = New-Object System.Collections.Generic.List[object] }
        [void]$grouped[$moduleGroup].Add($module)
    }
    # 展示顺序内的目标序号（R/V 只影响当前屏幕，序号也按展示顺序）
    $indexByItem = @{}
    $runningIndex = 0
    foreach ($stageName in $groupOrder) {
        foreach ($module in $grouped[$stageName]) {
            foreach ($item in @($module.Items)) {
                $runningIndex++
                $indexByItem[$item] = $runningIndex
            }
        }
    }
    $stageCount = if ($null -ne $Plan.StageCount) { [int]$Plan.StageCount } else { $groupOrder.Count }
    $moduleCount = if ($null -ne $Plan.ModuleCount) { [int]$Plan.ModuleCount } else { $modules.Count }
    $sensitiveCount = if ($null -ne $Plan.SensitiveTargets) {
        [int]$Plan.SensitiveTargets
    } else {
        @($Plan.Items | Where-Object { @($_.Risk) -contains '敏感' }).Count
    }
    $planLabel = if ($Plan.Unenumerated) { '至少 {0} 项' -f $Plan.Total } else { '{0} 项' -f $Plan.Total }
    $lines.Add('')
    $lines.Add('========== 确认页：本次将处理的内容（按 Stage 分组）==========')
    $lines.Add(('  总览：{0} 个 Stage · {1} 个模块 · {2} · 敏感项 {3} 项' -f `
        $stageCount, $moduleCount, $planLabel, $sensitiveCount))
    $lines.Add(('  计划：{0} / 已展开 {1} 项 / {2}' -f $planLabel, $Plan.Expanded, `
        $(if ($Plan.Unenumerated) { '其余未枚举' } else { '未展开 {0} 项' -f $Plan.Omitted })))
    $lines.Add(('  按已展开 {0} 项统计：目录 {1} · 文件 {2} · 链接 {3} · 注册表 {4} · 服务 {5} · 命令/动态 {6}' -f `
        $Plan.Expanded, $counts.Directories, $counts.Files, $counts.Links, $counts.Registries, $counts.Services, $counts.Commands))
    $lines.Add('  标记：[PLAN] 计划处理  [LINK] 仅删链接本身  [SCOPE] 作用域外  [PROTECT] 受保护  [ADMIN] 需管理员  [MISSING] 不存在  [ERROR] 枚举失败')
    $lines.Add('  删除单位：[整目录] 目录递归删除  [逐项] 只删子项、父目录保留  [单文件]  [注册表键]  [注册表值]  [服务]  [命令]  [通配符]')
    $lines.Add('  风险标签：[敏感] 凭据/私钥/浏览器密码  [不可恢复]  [需管理员]  [链接]  [作用域外]  [受保护]  [未枚举]  [截断]  [常规]')
    if ($FullPreview) {
        $lines.Add('  ⚠️ -FullPreview：显示原始路径（含用户名 / 机器名），请勿外发或截图分享')
    } elseif ($RevealPaths) {
        $lines.Add('  ⚠️ R：当前屏幕显示原始路径（含用户名 / 机器名），仅当前屏幕，不写入报告/日志')
    } else {
        $lines.Add('  路径按日志口径脱敏（%USERPROFILE% / <USER> / <SID> / <HOST>）；需要原始路径请加 -FullPreview，或在 Y/N 提示处按 R 切换')
    }
    $printedTargetsTotal = 0
    $stageNumber = 0
    foreach ($stageName in $groupOrder) {
        $stageNumber++
        $stageModules = $grouped[$stageName].ToArray()
        $lines.Add('')
        $lines.Add(('  ── Stage {0}/{1}：{2}（{3} 个模块）──' -f $stageNumber, $stageCount, $stageName, $stageModules.Count))
        foreach ($module in $stageModules) {
            $moduleCounts = $module.Counts
            $moduleLabel = if ($module.Unenumerated) { '至少 {0} 项' -f $module.Total } else { '{0} 项' -f $module.Total }
            $moduleTail = if ($module.Unenumerated) { '其余未枚举' } else { '未展开 {0} 项' -f $module.Omitted }
            $moduleRiskTags = @(Get-WipePlanRiskTags -Item ([pscustomobject]@{ Risk = @($module.Risks) }) -IncludeNormal)
            if ($moduleRiskTags.Count -eq 0) { $moduleRiskTags = @('常规') }
            $moduleRiskText = ' ' + (($moduleRiskTags | ForEach-Object { '[{0}]' -f $_ }) -join '')
            $moduleFlags = ''
            if ($module.Unenumerated) { $moduleFlags += '[未枚举]' }
            if ([int]$module.Omitted -gt 0) { $moduleFlags += '[截断]' }
            if ($moduleFlags) { $moduleFlags = ' ' + $moduleFlags }
            if ($Compact) {
                $lines.Add(('[{0}] {1}{2}{3}：计划：{4} / 已展开 {5} 项 / {6}' -f $module.Id, $module.Name, $moduleRiskText, $moduleFlags, $moduleLabel, $module.Expanded, $moduleTail))
                $lines.Add(('      类型（按已展开 {0} 项）：目录 {1} · 文件 {2} · 链接 {3} · 注册表 {4} · 服务 {5} · 命令/动态 {6}' -f `
                    $module.Expanded, $moduleCounts.Directories, $moduleCounts.Files, $moduleCounts.Links, $moduleCounts.Registries, $moduleCounts.Services, $moduleCounts.Commands))
                $lines.Add(('      状态（按已展开 {0} 项）：可处理 {1} · 缺失 {2} · 需管理员 {3} · 作用域外 {4} · 受保护 {5} · 失败 {6}' -f `
                    $module.Expanded, $moduleCounts.WouldDelete, $moduleCounts.Missing, $moduleCounts.RequiresAdmin, $moduleCounts.ScopeExcluded, $moduleCounts.Protect, $moduleCounts.Error))
                $lines.Add(('      风险/单位：{0}；内容未展开：只显示计划路径与条数（加 -FullPreview 可展开逐项明细）' -f (($moduleRiskTags | ForEach-Object { '[{0}]' -f $_ }) -join '')))
                continue
            }
            $lines.Add(('[{0}] {1}{2}{3}（计划：{4} / 已展开 {5} 项 / {6}）' -f $module.Id, $module.Name, $moduleRiskText, $moduleFlags, $moduleLabel, $module.Expanded, $moduleTail))
            $budget = if ($FullPreview) { [int]::MaxValue } else { [math]::Max(1, $PreviewLimit) }
            $used = 0
            $printedTargets = 0
            foreach ($item in @($module.Items)) {
                if ($used -ge $budget) { break }
                $itemIndex = if ($indexByItem.ContainsKey($item)) { [int]$indexByItem[$item] } else { 0 }
                $lines.Add((Format-WipePlanTargetLine -Item $item -FullPreview:$showRaw -Index $itemIndex))
                $used++
                $printedTargets++
                $printedTargetsTotal++
                $childEntries = @($item.Children)
                if ($childEntries.Count -gt 0) {
                    $shown = 0
                    foreach ($child in $childEntries) {
                        if ($used -ge $budget) { break }
                        $lines.Add('      ' + (Format-WipePlanChildLine -Child $child -FullPreview:$showRaw))
                        $used++
                        $shown++
                    }
                    if ($item.ChildrenTruncated) {
                        # 提前停止：剩余条目没有被枚举，不能给出精确条数
                        $lines.Add('      … [未枚举] 其余未枚举（-FullPreview 完整枚举）')
                    } else {
                        $hiddenChildren = ($childEntries.Count - $shown) + [int]$item.OmittedChildren
                        if ($hiddenChildren -gt 0 -and $used -lt $budget) {
                            $lines.Add(('      … [截断] 其余 {0} 项，使用 -FullPreview 查看' -f $hiddenChildren))
                        }
                    }
                }
            }
            # 截断区里已检查出的异常项必须显式可见，不能被「其余 N 项」一并折叠
            $hiddenItems = @($module.Items | Select-Object -Skip $printedTargets)
            $extraPrinted = 0
            foreach ($hidden in @($hiddenItems | Where-Object { $_.Marker -eq '[ERROR]' -or $_.Marker -eq '[ADMIN]' })) {
                $hiddenIndex = if ($indexByItem.ContainsKey($hidden)) { [int]$indexByItem[$hidden] } else { 0 }
                $lines.Add((Format-WipePlanTargetLine -Item $hidden -FullPreview:$showRaw -Index $hiddenIndex))
                $extraPrinted++
                $printedTargetsTotal++
            }
            if ($extraPrinted -gt 0) {
                $lines.Add(('  ↑ 以上 {0} 项位于截断区，但属于失败/需管理员项，已强制显示' -f $extraPrinted))
            }
            $remainingTargets = [int][math]::Max(0, [int]$module.Expanded - $printedTargets - $extraPrinted)
            if ($module.Omitted -gt 0) { $remainingTargets += [int]$module.Omitted }
            if ($remainingTargets -gt 0 -or $module.Unenumerated) {
                $hiddenError = @($hiddenItems | Where-Object { $_.Marker -eq '[ERROR]' }).Count
                $hiddenScope = @($hiddenItems | Where-Object { $_.Marker -eq '[SCOPE]' }).Count
                $hiddenAdmin = @($hiddenItems | Where-Object { $_.Marker -eq '[ADMIN]' }).Count
                $hiddenProtect = @($hiddenItems | Where-Object { $_.Marker -eq '[PROTECT]' }).Count
                $hiddenMissing = @($hiddenItems | Where-Object { $_.Marker -eq '[MISSING]' }).Count
                $statusNote = ''
                $notes = @()
                if ($hiddenError -gt 0) { $notes += ('失败 {0}' -f $hiddenError) }
                if ($hiddenScope -gt 0) { $notes += ('作用域外 {0}' -f $hiddenScope) }
                if ($hiddenAdmin -gt 0) { $notes += ('需管理员 {0}' -f $hiddenAdmin) }
                if ($hiddenProtect -gt 0) { $notes += ('受保护 {0}' -f $hiddenProtect) }
                if ($hiddenMissing -gt 0) { $notes += ('缺失 {0}' -f $hiddenMissing) }
                if ($notes.Count -gt 0) { $statusNote = '（已检查项中：' + ($notes -join ' · ') + '）' }
                if ($module.Omitted -gt 0) {
                    $statusNote += ('；另有 {0} 项未做存在性检查' -f $module.Omitted)
                }
                if ($module.Unenumerated) {
                    $lines.Add(('  [未枚举] 其余未枚举：本模块存在只读 Limit 提前停止的目录（已展开 {0} 项），-FullPreview 可完整枚举{1}' -f $module.Expanded, $statusNote))
                } else {
                    $lines.Add(('  [截断] 其余 {0} 项已省略，仍会一并删除（-FullPreview 查看）{1}' -f $remainingTargets, $statusNote))
                }
            }
        }
    }
    $lines.Add('')
    $notListed = [int][math]::Max(0, [int]$Plan.Total - $printedTargetsTotal)
    $notListedText = if ($Plan.Unenumerated) { '至少 {0} 项' -f $notListed } else { '{0} 项' -f $notListed }
    $lines.Add(('  对账：本页列出 {0} 项目标，未列出的 {1}也会一并删除（整目录按目录递归、逐项只删子项）' -f $printedTargetsTotal, $notListedText))
    $lines.Add(('  预览统计（按已展开 {0} 项）：可处理 {1} · 缺失 {2} · 需管理员 {3} · 作用域外 {4} · 受保护 {5} · 失败 {6}' -f `
        $Plan.Expanded, $counts.WouldDelete, $counts.Missing, $counts.RequiresAdmin, $counts.ScopeExcluded, $counts.Protect, $counts.Error))
    $lines.Add(('  文件合计 {0}（不含未展开/未枚举项）' -f (Format-WipePlanSize -Bytes $counts.FileBytes)))
    return @($lines)
}

# 按确认页展示顺序返回目标项（Stage 固定顺序 + 组内模块原顺序），供 V <序号> 使用
function Get-WipePlanDisplayItems {
    param([object]$Plan)
    $result = New-Object System.Collections.Generic.List[object]
    if (-not $Plan) { return [object[]]@() }
    $modules = @($Plan.Modules)
    $groupOrder = New-Object System.Collections.Generic.List[string]
    foreach ($stageName in $script:WipePlanGroupOrder) {
        if (@($modules | Where-Object { [string]$_.Group -eq $stageName }).Count -gt 0) { [void]$groupOrder.Add($stageName) }
    }
    foreach ($module in $modules) {
        $moduleGroup = if ($module.Group) { [string]$module.Group } else { '未分组' }
        if (-not $groupOrder.Contains($moduleGroup)) { [void]$groupOrder.Add($moduleGroup) }
    }
    $grouped = @{}
    foreach ($module in $modules) {
        $moduleGroup = if ($module.Group) { [string]$module.Group } else { '未分组' }
        if (-not $grouped.ContainsKey($moduleGroup)) { $grouped[$moduleGroup] = New-Object System.Collections.Generic.List[object] }
        [void]$grouped[$moduleGroup].Add($module)
    }
    foreach ($stageName in $groupOrder) {
        foreach ($module in $grouped[$stageName]) {
            foreach ($item in @($module.Items)) { [void]$result.Add($item) }
        }
    }
    return [object[]]$result
}

# 打印确认页并返回计划对象（只读；可被 Invoke-WipeMain 与测试调用）
# 计划只生成一次：结果缓存到 $script:LastPlan，DryRun 汇总/报告复用同一对象
function Show-WipeConfirmationPreview {
    [CmdletBinding()]
    param(
        [object[]]$Modules = @(),
        [int]$PreviewLimit = 50,
        [int]$MaxScanEntries = 0,
        [switch]$FullPreview,
        [switch]$RevealPaths,
        [switch]$Compact,
        [switch]$ExpandChildren = $true
    )
    $plan = Get-WipePlan -Modules $Modules -PreviewLimit $PreviewLimit -MaxScanEntries $MaxScanEntries `
        -FullPreview:$FullPreview -ExpandChildren:$ExpandChildren
    $script:LastPlan = $plan
    $lines = Format-WipePlanPreview -Plan $plan -PreviewLimit $PreviewLimit -FullPreview:$FullPreview -RevealPaths:$RevealPaths -Compact:$Compact
    foreach ($line in @($lines)) { Write-Host $line }
    return $plan
}

# ========== 辅助：日志输出 ==========
function Write-Log {
    param([string]$Message, [string]$Level = "Info")
    $color = switch ($Level) {
        "Info"    { "Gray" }
        "Step"    { "Yellow" }
        "Success" { "Green" }
        "Warning" { "Yellow" }
        "Error"   { "Red" }
        default   { "White" }
    }
    # Start-Transcript 会捕获宿主输出，因此在写屏前统一脱敏
    Write-Host (Protect-WipeText -Text $Message) -ForegroundColor $color
}

# ========== 辅助：模块进度头 ==========
function Write-ModuleHeader {
    param([int]$Current, [int]$Total, [string]$Id, [string]$Name)
    $percent = if ($Total -gt 0) { [math]::Round($Current / $Total * 100) } else { 0 }
    Write-Host ""
    Write-Host "============================================" -ForegroundColor Cyan
    Write-Host "  [$Current/$Total] $Id - $Name  ($percent%)" -ForegroundColor Cyan
    Write-Host "============================================" -ForegroundColor Cyan
}

# ========== 辅助：原生命令统一包装（复位并校验退出码）==========
# -TimeoutSeconds 默认 0 = 不限制（保持既有行为）；>0 时在后台作业中运行，
# 超时后停止作业并返回 Code = -2，避免 wevtutil / wsl / cmdkey 卡死整轮清理。
function Invoke-NativeCommand {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string[]]$Arguments = @(),
        [int[]]$SuccessExitCodes = @(0),
        [int]$TimeoutSeconds = 0,
        # 可选：把这次原生命令调用作为「目标」写入逐目标结果。
        # 查询类调用（cmdkey /list、wevtutil el、wsl --list、探测命令）不要传 -Record，保持静默。
        [switch]$Record,
        [string]$RecordUnit = 'command',
        [string]$RecordPath,
        [string]$RecordStage = '',
        [string]$RecordSuccessStatus = 'deleted',
        [string]$RecordFailureStatus = 'failed'
    )
    $nativeStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $result = $null
    if ($TimeoutSeconds -gt 0) {
        $job = $null
        try {
            $job = Start-Job -ScriptBlock {
                param($CommandPath, $CommandArgs)
                $global:LASTEXITCODE = 0
                $out = @(& $CommandPath @CommandArgs 2>&1)
                [pscustomobject]@{ Code = $global:LASTEXITCODE; Output = $out }
            } -ArgumentList $FilePath, $Arguments
            if (-not (Wait-Job -Job $job -Timeout $TimeoutSeconds)) {
                Stop-Job -Job $job -ErrorAction SilentlyContinue
                $result = [pscustomobject]@{
                    Ok     = $false
                    Code   = -2
                    Output = @("命令超时（${TimeoutSeconds}s）: $FilePath")
                }
            } else {
                $received = @(Receive-Job -Job $job)
                if ($received.Count -eq 0) {
                    $result = [pscustomobject]@{ Ok = $false; Code = -1; Output = @('命令未返回结果') }
                } else {
                    $code = [int]$received[-1].Code
                    $result = [pscustomobject]@{
                        Ok     = ($SuccessExitCodes -contains $code)
                        Code   = $code
                        Output = @($received[-1].Output)
                    }
                }
            }
        } catch {
            $result = [pscustomobject]@{ Ok = $false; Code = -1; Output = @("$($_.Exception.Message)") }
        } finally {
            if ($job) { Remove-Job -Job $job -Force -ErrorAction SilentlyContinue }
        }
    } else {
        $global:LASTEXITCODE = 0
        try {
            $output = @(& $FilePath @Arguments 2>&1)
            $code = $LASTEXITCODE
            $result = [pscustomobject]@{
                Ok     = ($SuccessExitCodes -contains $code)
                Code   = $code
                Output = $output
            }
        } catch {
            $result = [pscustomobject]@{ Ok = $false; Code = -1; Output = @("$($_.Exception.Message)") }
        }
    }
    if ($Record) {
        $recordPath = if ([string]::IsNullOrWhiteSpace($RecordPath)) {
            ('{0} {1}' -f $FilePath, (@($Arguments) -join ' ')).Trim()
        } else {
            $RecordPath
        }
        if ($result.Ok) {
            $status = $RecordSuccessStatus
            $reason = 'ok'
            $errorCode = ''
        } else {
            $status = $RecordFailureStatus
            $reason = ('exit-code: {0}' -f $result.Code)
            $errorCode = 'command-failed'
        }
        Add-WipeTargetResult -Path $recordPath -Unit $RecordUnit -Status $status -Stage $RecordStage `
            -Reason $reason -ErrorCode $errorCode -DurationMs $nativeStopwatch.ElapsedMilliseconds | Out-Null
    }
    return $result
}

# ========== 辅助：进程关闭并等待（测试模式 / 安全开关保护）==========
function Stop-ProcessAndWait {
    param(
        [string[]]$ProcessNames,
        [int]$TimeoutSeconds = 10,
        [int]$PollIntervalMs = 500
    )
    if (-not $ProcessNames -or $ProcessNames.Count -eq 0) { return $true }
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    if ($script:DryRun) {
        # DryRun 额外做只读进程枚举，报告里区分“会终止”和“未运行”
        foreach ($name in $ProcessNames) {
            if (Get-Process -Name $name -ErrorAction SilentlyContinue) {
                Add-DryRunTarget -Target $name -Action 'StopProcess' -Status 'would-delete' -Stage 'Process'
            } else {
                Add-DryRunTarget -Target $name -Action 'StopProcess' -Status 'skipped' -Detail 'not-running' -Stage 'Process'
            }
        }
        return $null
    }
    if ($script:TestMode) {
        Write-Log "  [TEST] 将终止进程: $($ProcessNames -join ', ')（测试模式不执行）" -Level "Warning"
        foreach ($name in $ProcessNames) {
            Add-WipeTargetResult -Path $name -Unit 'process' -Status 'planned' -Stage 'Process' `
                -Action 'process-stop' -Reason 'test-mode' -DurationMs $stopwatch.ElapsedMilliseconds | Out-Null
        }
        return $null
    }
    if (-not $script:Options.ContainsKey('AllowProcessStop') -or -not $script:Options.AllowProcessStop) {
        # 未显式开启进程终止能力时保持只读
        Write-Log "  [SKIP] 进程终止未启用: $($ProcessNames -join ', ')" -Level "Warning"
        foreach ($name in $ProcessNames) {
            Add-WipeTargetResult -Path $name -Unit 'process' -Status 'skipped' -Stage 'Process' `
                -Action 'process-stop' -Reason 'process-stop-disabled' -ErrorCode 'process-disabled' | Out-Null
        }
        return $null
    }
    $running = @()
    foreach ($name in $ProcessNames) {
        if (Get-Process -Name $name -ErrorAction SilentlyContinue) { $running += $name }
    }
    if ($running.Count -eq 0) {
        Write-Log "  进程未运行: $($ProcessNames -join ', ')" -Level "Info"
        foreach ($name in $ProcessNames) {
            Add-WipeTargetResult -Path $name -Unit 'process' -Status 'not-found' -Stage 'Process' `
                -Action 'process-stop' -Reason 'not-running' -ErrorCode 'not-found' | Out-Null
        }
        return $true
    }
    foreach ($name in $running) {
        try {
            Stop-Process -Name $name -Force -ErrorAction Stop
            $script:Stats.ProcessesKilled++
            Write-Log "  已终止进程: $name" -Level "Success"
            Add-WipeTargetResult -Path $name -Unit 'process' -Status 'deleted' -Stage 'Process' `
                -Action 'process-stop' -Reason 'terminated' -DurationMs $stopwatch.ElapsedMilliseconds | Out-Null
        } catch {
            Write-Log "  终止进程失败: $name - $($_.Exception.Message)" -Level "Warning"
            # 不在此处单独记 failed：下方轮询结束会按最终状态记 blocked（一条目标一行）
        }
    }
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        $stillRunning = @()
        foreach ($name in $running) {
            if (Get-Process -Name $name -ErrorAction SilentlyContinue) { $stillRunning += $name }
        }
        if ($stillRunning.Count -eq 0) { return $true }
        Start-Sleep -Milliseconds $PollIntervalMs
    }
    $remaining = @()
    foreach ($name in $running) {
        if (Get-Process -Name $name -ErrorAction SilentlyContinue) { $remaining += $name }
    }
    Write-Log "  [WARN] 进程在 ${TimeoutSeconds}s 内未退出: $($remaining -join ', ')，本模块后续删除将 fail-closed 跳过" -Level "Warning"
    foreach ($name in $remaining) {
        Add-WipeTargetResult -Path $name -Unit 'process' -Status 'blocked' -Stage 'Process' `
            -Action 'process-stop' -Reason "进程未在 ${TimeoutSeconds}s 内退出" -ErrorCode 'process-not-exited' `
            -DurationMs $stopwatch.ElapsedMilliseconds | Out-Null
    }
    $script:ProcessBlocked = $true
    return $false
}

# ========== 辅助：reparse point / junction 识别与"只删链接" ==========
function Test-IsReparsePoint {
    param($Item)
    if (-not $Item) { return $false }
    try {
        return [bool]($Item.Attributes -band [IO.FileAttributes]::ReparsePoint)
    } catch {
        return $false
    }
}

# 检查目标的祖先目录链（不含目标本身）是否含 reparse point。
# 即使目标本身不是链接，父目录若是 junction，递归删除仍会穿透到链接目标，
# 因此删除前必须逐级检查；返回第一个命中的祖先路径，未命中返回 $null。
function Get-WipeAncestorReparsePoint {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    $full = $null
    try { $full = [IO.Path]::GetFullPath($Path) } catch { return $null }
    $parent = $null
    try { $parent = [IO.Path]::GetDirectoryName($full) } catch { $parent = $null }
    while (-not [string]::IsNullOrWhiteSpace($parent)) {
        $item = $null
        try { $item = Get-Item -LiteralPath $parent -Force -ErrorAction Stop } catch { $item = $null }
        if ($item -and (Test-IsReparsePoint -Item $item)) { return $parent }
        $next = $null
        try { $next = [IO.Path]::GetDirectoryName($parent) } catch { $next = $null }
        if ([string]::IsNullOrWhiteSpace($next) -or $next -eq $parent) { break }
        $parent = $next
    }
    return $null
}

# 只删除链接本身（不递归到目标），用于 junction / 符号链接
function Remove-LinkOnly {
    param(
        [string]$Path,
        $Item = $null
    )
    $isContainer = $false
    if ($Item) {
        try { $isContainer = [bool]$Item.PSIsContainer } catch { $isContainer = $false }
    } else {
        try { $isContainer = Test-Path -LiteralPath $Path -PathType Container } catch { $isContainer = $false }
    }
    if ($isContainer) {
        # 非递归删除：只移除重解析点本身，绝不进入链接目标
        [IO.Directory]::Delete($Path, $false)
    } else {
        [IO.File]::Delete($Path)
    }
}

# 安全递归删除（有副作用）：逐层读取属性，遇到 reparse point 只删链接本身。
# 不使用 Remove-Item -Recurse，避免 Windows PowerShell 5.1 跟随嵌套 junction 删除链接目标。
# 返回 @{ LinksRemoved; FilesDeleted; DirectoriesDeleted }
function Remove-TreeSafe {
    param([string]$Path)
    $linksRemoved = 0
    $filesDeleted = 0
    $directories = New-Object System.Collections.ArrayList
    $stack = New-Object System.Collections.Stack
    $stack.Push([pscustomobject]@{ Path = $Path; Depth = 0 })
    while ($stack.Count -gt 0) {
        $node = $stack.Pop()
        $currentPath = [string]$node.Path
        $depth = [int]$node.Depth
        $attributes = [IO.File]::GetAttributes($currentPath)
        if ($attributes -band [IO.FileAttributes]::ReparsePoint) {
            Remove-LinkOnly -Path $currentPath
            $linksRemoved++
            continue
        }
        if ($attributes -band [IO.FileAttributes]::Directory) {
            [void]$directories.Add([pscustomobject]@{ Path = $currentPath; Depth = $depth })
            foreach ($child in [IO.Directory]::GetFileSystemEntries($currentPath)) {
                $stack.Push([pscustomobject]@{ Path = $child; Depth = $depth + 1 })
            }
            continue
        }
        if ($attributes -band [IO.FileAttributes]::ReadOnly) {
            try { [IO.File]::SetAttributes($currentPath, [IO.FileAttributes]($attributes -band (-bnot [IO.FileAttributes]::ReadOnly))) } catch { }
        }
        [IO.File]::Delete($currentPath)
        $filesDeleted++
    }
    # 目录必须自底向上删除（先子后父），只删除已清空的目录
    foreach ($dir in @($directories | Sort-Object -Property Depth -Descending)) {
        $dirAttributes = [IO.File]::GetAttributes($dir.Path)
        if ($dirAttributes -band [IO.FileAttributes]::ReadOnly) {
            try { [IO.File]::SetAttributes($dir.Path, [IO.FileAttributes]($dirAttributes -band (-bnot [IO.FileAttributes]::ReadOnly))) } catch { }
        }
        [IO.Directory]::Delete($dir.Path, $false)
    }
    return [pscustomobject]@{
        LinksRemoved       = $linksRemoved
        FilesDeleted       = $filesDeleted
        DirectoriesDeleted = $directories.Count
    }
}

# ========== 辅助：安全删除路径（路径边界断言 + 重试 + 逐层 junction 防护）==========
function Remove-PathSafe {
    param(
        [string]$Path,
        [int]$Retries = 3,
        [string]$Stage = "Unknown",
        [string[]]$AllowedRoots,
        [string[]]$MachineRoots
    )
    # 逐目标结果计时（不改变删除语义；DryRun 下只计时不记录）
    $targetStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    # 空路径不递增 OpCounter，避免日志序号跳号
    if ([string]::IsNullOrWhiteSpace($Path)) {
        Add-DryRunTarget -Target '<empty>' -Action 'DeletePath' -Status 'skipped' -Detail 'empty-path'
        $script:Stats.Skipped++
        Add-WipeTargetResult -Path $Path -Unit 'path' -Status 'skipped' -Stage $Stage `
            -Reason 'empty-path' -ErrorCode 'empty-path' -DurationMs $targetStopwatch.ElapsedMilliseconds | Out-Null
        return $false
    }
    # fail-closed：本模块已有进程未退出，后续删除一律跳过并标 blocked，绝不继续删
    if ($script:ProcessBlocked) {
        Add-DryRunTarget -Target $Path -Action 'DeletePath' -Status 'skipped' -Detail 'blocked:process-not-exited'
        Add-WipeTargetResult -Path $Path -Unit 'path' -Status 'blocked' -Stage $Stage `
            -Action 'delete' -Reason '进程未退出，已跳过删除（fail-closed）' -ErrorCode 'process-blocked' `
            -DurationMs $targetStopwatch.ElapsedMilliseconds | Out-Null
        return $false
    }
    if (-not $AllowedRoots) { $AllowedRoots = $script:AllowedPathRoots }
    if (-not $MachineRoots) { $MachineRoots = $script:DisabledMachineRoots }
    $verdict = Test-TargetPathAllowed -Path $Path -AllowedRoots $AllowedRoots -MachineRoots $MachineRoots
    $script:OpCounter++
    $opId = "[#{0,4:D4}]" -f $script:OpCounter
    if (-not $verdict.Allowed) {
        if ($verdict.Reason -like 'Scope:*') {
            Write-Log "  $opId [SCOPE] $($verdict.Message): $Path" -Level "Warning"
            Add-DryRunTarget -Target $Path -Action 'DeletePath' -Status 'scope-excluded' -Detail $verdict.Message
            $script:Stats.Skipped++
            Add-WipeTargetResult -Path $Path -Unit 'path' -Status 'out-of-scope' -Stage $Stage `
                -Reason $verdict.Message -ErrorCode 'scope-excluded' -DurationMs $targetStopwatch.ElapsedMilliseconds | Out-Null
        } else {
            Write-Log "  $opId [REJECT] $($verdict.Message): $Path" -Level "Error"
            Add-DryRunTarget -Target $Path -Action 'DeletePath' -Status 'skipped' -Detail $verdict.Message
            Add-WipeTargetResult -Path $Path -Unit 'path' -Status 'failed' -Stage $Stage `
                -Action 'delete' -Reason $verdict.Message -ErrorCode 'path-invalid' -DurationMs $targetStopwatch.ElapsedMilliseconds | Out-Null
        }
        return $false
    }
    $Path = $verdict.FullPath
    if (Test-ProtectedWipeArtifact -Path $Path) {
        Write-Log "  $opId [PROTECT] 跳过当前日志/报告所在路径: $Path" -Level "Warning"
        Add-DryRunTarget -Target $Path -Action 'DeletePath' -Status 'skipped' -Detail 'protected-log-or-report'
        $script:Stats.Skipped++
        Add-WipeTargetResult -Path $Path -Unit 'path' -Status 'protected' -Stage $Stage `
            -Reason 'protected-log-or-report' -ErrorCode 'protected' -DurationMs $targetStopwatch.ElapsedMilliseconds | Out-Null
        return $false
    }
    $targetStatus = 'would-delete'
    if (-not $script:IsAdministrator -and $Path -match '(?i)\\\$Recycle\.Bin\\' -and
        $script:CurrentUserSid -and ($Path -notmatch [regex]::Escape($script:CurrentUserSid))) {
        $targetStatus = 'requires-admin'
    }
    # 先取属性再判存在性：断链 junction / 符号链接的 Test-Path 可能为 false，
    # 但那仍然是需要删除的链接本身，不能当作“路径不存在”跳过
    $item = $null
    try { $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop } catch { }
    if (-not $item -and -not (Test-Path -LiteralPath $Path)) {
        Write-Log "  $opId [SKIP] 路径不存在: $Path" -Level "Info"
        Add-DryRunTarget -Target $Path -Action 'DeletePath' -Status 'skipped' -Detail 'not-found'
        $script:Stats.Skipped++
        Add-WipeTargetResult -Path $Path -Unit 'path' -Status 'not-found' -Stage $Stage `
            -Reason 'not-found' -ErrorCode 'not-found' -DurationMs $targetStopwatch.ElapsedMilliseconds | Out-Null
        return $false
    }
    $targetBytes = 0
    if ($item -and -not $item.PSIsContainer) {
        try { $targetBytes = [long]$item.Length } catch { $targetBytes = 0 }
    }
    # reparse point / junction：只允许删除链接本身，绝不递归到链接目标
    $isLink = Test-IsReparsePoint -Item $item
    if ($isLink) {
        if ($script:TestMode) {
            Write-Log "  $opId [TEST][LINK] $Path（junction/符号链接，仅删链接本身）" -Level "Warning"
            Add-DryRunTarget -Target $Path -Action 'DeleteLink' -Status $targetStatus -Detail 'junction/symlink'
            $script:Stats.Planned++
            $script:Stats.LinksSkipped++
            Add-WipeTargetResult -Path $Path -Unit 'link' -Status 'planned' -Stage $Stage `
                -Reason 'junction/symlink' -DurationMs $targetStopwatch.ElapsedMilliseconds | Out-Null
            return $true
        }
        try {
            Remove-LinkOnly -Path $Path -Item $item
            Write-Log "  $opId [LINK] $Path（仅删除链接，未递归目标）" -Level "Success"
            $script:Stats.Deleted++
            $script:Stats.LinksSkipped++
            Add-WipeTargetResult -Path $Path -Unit 'link' -Status 'deleted' -Stage $Stage `
                -Reason 'link-only' -Bytes $targetBytes -DurationMs $targetStopwatch.ElapsedMilliseconds | Out-Null
            return $true
        } catch {
            Write-Log "  $opId [FAIL] 链接删除失败: $Path - $($_.Exception.Message)" -Level "Error"
            Add-WipeTargetResult -Path $Path -Unit 'link' -Status 'failed' -Stage $Stage `
                -Action 'delete-link' -Reason $_.Exception.Message -ErrorCode (Get-WipeResultErrorCode -Message $_.Exception.Message -Default 'link-delete-failed') `
                -DurationMs $targetStopwatch.ElapsedMilliseconds | Out-Null
            return $false
        }
    }
    # 祖先目录链含 junction / 符号链接：删除子项会穿透到链接目标，直接拒绝（fail-closed）
    $ancestorLink = Get-WipeAncestorReparsePoint -Path $Path
    if ($ancestorLink) {
        Write-Log "  $opId [REJECT] 祖先路径包含 junction/符号链接，已拒绝删除以避免穿透: $ancestorLink" -Level "Error"
        Add-DryRunTarget -Target $Path -Action 'DeletePath' -Status 'skipped' -Detail "ancestor-junction: $ancestorLink"
        Add-WipeTargetResult -Path $Path -Unit 'path' -Status 'failed' -Stage $Stage `
            -Action 'delete' -Reason "ancestor-junction: $ancestorLink" -ErrorCode 'ancestor-junction' `
            -DurationMs $targetStopwatch.ElapsedMilliseconds | Out-Null
        return $false
    }
    # 测试模式：只报告不删除
    if ($script:TestMode) {
        Write-Log "  $opId [TEST][FOUND] $Path" -Level "Warning"
        Add-DryRunTarget -Target $Path -Action 'DeletePath' -Status $targetStatus
        $script:Stats.Planned++
        Add-WipeTargetResult -Path $Path -Unit 'path' -Status 'planned' -Stage $Stage `
            -Reason $targetStatus -Bytes $targetBytes -DurationMs $targetStopwatch.ElapsedMilliseconds | Out-Null
        return $true
    }
    for ($i = 1; $i -le $Retries; $i++) {
        try {
            $removal = Remove-TreeSafe -Path $Path
            if ($removal.LinksRemoved -gt 0) {
                Write-Log "  $opId [DEL] $Path（含 $($removal.LinksRemoved) 个链接，仅删链接本身）" -Level "Success"
                $script:Stats.LinksSkipped += $removal.LinksRemoved
            } else {
                Write-Log "  $opId [DEL] $Path" -Level "Success"
            }
            $script:Stats.Deleted++
            Add-WipeTargetResult -Path $Path -Unit 'path' -Status 'deleted' -Stage $Stage `
                -Reason 'deleted' -Bytes $targetBytes -Attempt $i -DurationMs $targetStopwatch.ElapsedMilliseconds | Out-Null
            return $true
        } catch {
            if ($i -lt $Retries) {
                Start-Sleep -Milliseconds $script:DeleteRetryDelayMs
            } else {
                Write-Log "  $opId [FAIL x$Retries] $Path - $($_.Exception.Message)" -Level "Error"
                Add-WipeTargetResult -Path $Path -Unit 'path' -Status 'failed' -Stage $Stage `
                    -Action 'delete' -Reason $_.Exception.Message -ErrorCode (Get-WipeResultErrorCode -Message $_.Exception.Message -Default 'delete-failed') `
                    -Attempt $i -DurationMs $targetStopwatch.ElapsedMilliseconds | Out-Null
                return $false
            }
        }
    }
}

# ========== 辅助：清除注册表键 ==========
function Remove-RegistryKey {
    param([string]$Path, [string]$Stage = "Unknown")
    $targetStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    if ([string]::IsNullOrWhiteSpace($Path)) {
        Add-DryRunTarget -Target '<empty>' -Action 'DeleteRegistryKey' -Status 'skipped' -Detail 'empty-path'
        $script:Stats.Skipped++
        Add-WipeTargetResult -Path $Path -Unit 'registry-key' -Status 'skipped' -Stage $Stage `
            -Action 'delete-registry' -Reason 'empty-path' -ErrorCode 'empty-path' -DurationMs $targetStopwatch.ElapsedMilliseconds | Out-Null
        return
    }
    if ($script:ProcessBlocked) {
        Add-DryRunTarget -Target $Path -Action 'DeleteRegistryKey' -Status 'skipped' -Detail 'blocked:process-not-exited'
        Add-WipeTargetResult -Path $Path -Unit 'registry-key' -Status 'blocked' -Stage $Stage `
            -Action 'delete-registry' -Reason '进程未退出，已跳过删除（fail-closed）' -ErrorCode 'process-blocked' `
            -DurationMs $targetStopwatch.ElapsedMilliseconds | Out-Null
        return
    }
    $verdict = Test-RegistryPathAllowed -Path $Path -AllUsers:$script:Options.AllUsers -CurrentUserSid $script:CurrentUserSid
    $script:OpCounter++
    $opId = "[#{0,4:D4}]" -f $script:OpCounter
    if (-not $verdict.Allowed) {
        if ($verdict.Reason -like 'Scope:*') {
            Write-Log "  $opId [SCOPE] $($verdict.Message): $Path" -Level "Warning"
            Add-DryRunTarget -Target $Path -Action 'DeleteRegistryKey' -Status 'scope-excluded' -Detail $verdict.Message
            $script:Stats.Skipped++
            Add-WipeTargetResult -Path $Path -Unit 'registry-key' -Status 'out-of-scope' -Stage $Stage `
                -Reason $verdict.Message -ErrorCode 'scope-excluded' -DurationMs $targetStopwatch.ElapsedMilliseconds | Out-Null
        } else {
            Write-Log "  $opId [REJECT] $($verdict.Message): $Path" -Level "Error"
            Add-DryRunTarget -Target $Path -Action 'DeleteRegistryKey' -Status 'skipped' -Detail $verdict.Message
            Add-WipeTargetResult -Path $Path -Unit 'registry-key' -Status 'failed' -Stage $Stage `
                -Action 'delete-registry' -Reason $verdict.Message -ErrorCode 'path-invalid' -DurationMs $targetStopwatch.ElapsedMilliseconds | Out-Null
        }
        return
    }
    $Path = $verdict.FullPath
    $targetStatus = 'would-delete'
    if (-not $script:IsAdministrator -and $Path -match '(?i)(HKEY_USERS|^HKU[:\\])' -and
        $script:CurrentUserSid -and ($Path -notmatch [regex]::Escape($script:CurrentUserSid))) {
        $targetStatus = 'requires-admin'
    }
    if (-not (Test-Path -LiteralPath $Path)) {
        Write-Log "  $opId [SKIP] 注册表不存在: $Path" -Level "Info"
        Add-DryRunTarget -Target $Path -Action 'DeleteRegistryKey' -Status 'skipped' -Detail 'not-found'
        $script:Stats.Skipped++
        Add-WipeTargetResult -Path $Path -Unit 'registry-key' -Status 'not-found' -Stage $Stage `
            -Reason 'not-found' -ErrorCode 'not-found' -DurationMs $targetStopwatch.ElapsedMilliseconds | Out-Null
        return
    }
    if ($script:TestMode) {
        Write-Log "  $opId [TEST][REGFOUND] $Path" -Level "Warning"
        Add-DryRunTarget -Target $Path -Action 'DeleteRegistryKey' -Status $targetStatus
        $script:Stats.Planned++
        Add-WipeTargetResult -Path $Path -Unit 'registry-key' -Status 'planned' -Stage $Stage `
            -Reason $targetStatus -DurationMs $targetStopwatch.ElapsedMilliseconds | Out-Null
        return
    }
    try {
        Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
        Write-Log "  $opId [REGDEL] $Path" -Level "Success"
        $script:Stats.Deleted++
        Add-WipeTargetResult -Path $Path -Unit 'registry-key' -Status 'deleted' -Stage $Stage `
            -Reason 'deleted' -DurationMs $targetStopwatch.ElapsedMilliseconds | Out-Null
    } catch {
        Write-Log "  $opId [REGFAIL] $Path - $($_.Exception.Message)" -Level "Error"
        Add-WipeTargetResult -Path $Path -Unit 'registry-key' -Status 'failed' -Stage $Stage `
            -Action 'delete-registry' -Reason $_.Exception.Message -ErrorCode (Get-WipeResultErrorCode -Message $_.Exception.Message -Default 'registry-delete-failed') `
            -DurationMs $targetStopwatch.ElapsedMilliseconds | Out-Null
    }
}

# ========== 辅助：通配符删除（用于 ssfn* 等模式匹配）==========
function Remove-PathWildcard {
    param([string]$Pattern, [string]$Stage = "Unknown")
    $targetStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    if ([string]::IsNullOrWhiteSpace($Pattern)) {
        Add-DryRunTarget -Target '<empty>' -Action 'DeletePathWildcard' -Status 'skipped' -Detail 'empty-path'
        $script:Stats.Skipped++
        Add-WipeTargetResult -Path $Pattern -Unit 'wildcard' -Status 'skipped' -Stage $Stage `
            -Action 'delete-wildcard' -Reason 'empty-path' -ErrorCode 'empty-path' -DurationMs $targetStopwatch.ElapsedMilliseconds | Out-Null
        return
    }
    if ($script:ProcessBlocked) {
        Add-DryRunTarget -Target $Pattern -Action 'DeletePathWildcard' -Status 'skipped' -Detail 'blocked:process-not-exited'
        Add-WipeTargetResult -Path $Pattern -Unit 'wildcard' -Status 'blocked' -Stage $Stage `
            -Action 'delete-wildcard' -Reason '进程未退出，已跳过删除（fail-closed）' -ErrorCode 'process-blocked' `
            -DurationMs $targetStopwatch.ElapsedMilliseconds | Out-Null
        return
    }
    $parent = Split-Path $Pattern -Parent
    $leaf = Split-Path $Pattern -Leaf
    if (-not $parent -or -not $leaf -or $leaf -match '\\') {
        $script:OpCounter++
        $opId = "[#{0,4:D4}]" -f $script:OpCounter
        Write-Log "  $opId [REJECT] 通配符模式非法: $Pattern" -Level "Error"
        Add-DryRunTarget -Target $Pattern -Action 'DeletePathWildcard' -Status 'skipped' -Detail 'invalid-pattern'
        Add-WipeTargetResult -Path $Pattern -Unit 'wildcard' -Status 'failed' -Stage $Stage `
            -Action 'delete-wildcard' -Reason 'invalid-pattern' -ErrorCode 'invalid-pattern' -DurationMs $targetStopwatch.ElapsedMilliseconds | Out-Null
        return
    }
    $parentVerdict = Test-TargetPathAllowed -Path $parent -AllowedRoots $script:AllowedPathRoots -MachineRoots $script:DisabledMachineRoots
    if (-not $parentVerdict.Allowed) {
        $script:OpCounter++
        $opId = "[#{0,4:D4}]" -f $script:OpCounter
        if ($parentVerdict.Reason -like 'Scope:*') {
            Write-Log "  $opId [SCOPE] $($parentVerdict.Message): $parent" -Level "Warning"
            Add-DryRunTarget -Target $Pattern -Action 'DeletePathWildcard' -Status 'scope-excluded' -Detail $parentVerdict.Message
            $script:Stats.Skipped++
            Add-WipeTargetResult -Path $Pattern -Unit 'wildcard' -Status 'out-of-scope' -Stage $Stage `
                -Reason $parentVerdict.Message -ErrorCode 'scope-excluded' -DurationMs $targetStopwatch.ElapsedMilliseconds | Out-Null
        } else {
            Write-Log "  $opId [REJECT] $($parentVerdict.Message): $parent" -Level "Error"
            Add-DryRunTarget -Target $Pattern -Action 'DeletePathWildcard' -Status 'skipped' -Detail $parentVerdict.Message
            Add-WipeTargetResult -Path $Pattern -Unit 'wildcard' -Status 'failed' -Stage $Stage `
                -Action 'delete-wildcard' -Reason $parentVerdict.Message -ErrorCode 'path-invalid' -DurationMs $targetStopwatch.ElapsedMilliseconds | Out-Null
        }
        return
    }
    $parent = $parentVerdict.FullPath
    if (-not (Test-Path -LiteralPath $parent)) {
        $script:OpCounter++
        $opId = "[#{0,4:D4}]" -f $script:OpCounter
        Write-Log "  $opId [SKIP] 父目录不存在: $parent" -Level "Info"
        Add-DryRunTarget -Target $Pattern -Action 'DeletePathWildcard' -Status 'skipped' -Detail 'parent-not-found'
        $script:Stats.Skipped++
        Add-WipeTargetResult -Path $Pattern -Unit 'wildcard' -Status 'not-found' -Stage $Stage `
            -Reason 'parent-not-found' -ErrorCode 'not-found' -DurationMs $targetStopwatch.ElapsedMilliseconds | Out-Null
        return
    }
    $items = @()
    try {
        $items = @(Get-ChildItem -LiteralPath $parent -Filter $leaf -Force -ErrorAction Stop)
    } catch {
        $script:OpCounter++
        $opId = "[#{0,4:D4}]" -f $script:OpCounter
        Write-Log "  $opId [FAIL] 通配符枚举失败（无法判断是否存在匹配项）: $Pattern - $($_.Exception.Message)" -Level "Error"
        Add-DryRunTarget -Target $Pattern -Action 'DeletePathWildcard' -Status 'skipped' -Detail 'enumeration-failed'
        Add-WipeTargetResult -Path $Pattern -Unit 'wildcard' -Status 'failed' -Stage $Stage `
            -Action 'delete-wildcard' -Reason $_.Exception.Message -ErrorCode 'enumeration-failed' -DurationMs $targetStopwatch.ElapsedMilliseconds | Out-Null
        return
    }
    if ($items.Count -eq 0) {
        $script:OpCounter++
        $opId = "[#{0,4:D4}]" -f $script:OpCounter
        Write-Log "  $opId [SKIP] 无匹配: $Pattern" -Level "Info"
        Add-DryRunTarget -Target $Pattern -Action 'DeletePathWildcard' -Status 'skipped' -Detail 'no-match'
        $script:Stats.Skipped++
        Add-WipeTargetResult -Path $Pattern -Unit 'wildcard' -Status 'not-found' -Stage $Stage `
            -Reason 'no-match' -ErrorCode 'not-found' -DurationMs $targetStopwatch.ElapsedMilliseconds | Out-Null
        return
    }
    foreach ($item in $items) {
        Remove-PathSafe -Path $item.FullName -Stage $Stage
    }
}

# ========== 辅助：服务状态快照 / 恢复（M20.5 / M20.7）==========
# 停止前记录原始状态（Status / StartType），结束后由 Restore-ServiceState 按原状态恢复。
function Stop-ServiceTracked {
    param(
        [string[]]$Names,
        [string]$Stage = 'M20.5 Reg'
    )
    $snapshots = @()
    foreach ($name in $Names) {
        $svc = Get-Service -Name $name -ErrorAction SilentlyContinue
        if (-not $svc) {
            Add-WipeTargetResult -Path $name -Unit 'service' -Status 'not-found' -Stage $Stage `
                -Action 'service' -Reason 'service-not-found' -ErrorCode 'not-found' | Out-Null
            continue
        }
        $snapshot = [pscustomobject]@{
            Name      = $name
            Status    = $svc.Status
            StartType = $svc.StartType
            StopOk    = $false
            StopError = ''
        }
        try {
            Stop-Service -Name $name -Force -ErrorAction Stop
            $snapshot.StopOk = $true
            Write-Log "  已停止服务: $name"
        } catch {
            $snapshot.StopError = $_.Exception.Message
            Write-Log "  [WARN] 停止服务失败: $name - $($_.Exception.Message)" -Level "Warning"
        }
        # 以最终状态为准：抛错但服务已停止时不算失败，避免假失败
        $after = Get-Service -Name $name -ErrorAction SilentlyContinue
        if (-not $after -or $after.Status -eq 'Stopped') { $snapshot.StopOk = $true }
        $snapshots += $snapshot
    }
    return $snapshots
}

function Restore-ServiceState {
    param(
        $Snapshots,
        [string]$Stage = 'M20.5 Reg'
    )
    foreach ($snap in @($Snapshots)) {
        if (-not $snap) { continue }
        # 服务停止 + 恢复记一条目标（Action=service），不重复记 deleted
        if (-not $snap.StopOk) {
            Write-Log "  [FAIL] 服务未停止: $($snap.Name) - $($snap.StopError)" -Level "Error"
            Add-WipeTargetResult -Path $snap.Name -Unit 'service' -Status 'failed' -Stage $Stage `
                -Action 'service' -Reason $snap.StopError -ErrorCode 'service-stop-failed' | Out-Null
            continue
        }
        if ($snap.Status -ne 'Running') {
            Write-Log "  服务 $($snap.Name) 原本为 $($snap.Status)，保持原状态不启动" -Level "Info"
            Add-WipeTargetResult -Path $snap.Name -Unit 'service' -Status 'skipped' -Stage $Stage `
                -Action 'service' -Reason ("already-" + [string]$snap.Status) -ErrorCode 'not-running' | Out-Null
            continue
        }
        try {
            Start-Service -Name $snap.Name -ErrorAction Stop
            Write-Log "  已恢复服务: $($snap.Name)"
            Add-WipeTargetResult -Path $snap.Name -Unit 'service' -Status 'deleted' -Stage $Stage `
                -Action 'service' -Reason 'service-stopped-then-restored' | Out-Null
        } catch {
            Write-Log "  [WARN] 恢复服务失败: $($snap.Name) - $($_.Exception.Message)" -Level "Error"
            Add-WipeTargetResult -Path $snap.Name -Unit 'service' -Status 'failed' -Stage $Stage `
                -Action 'service' -Reason $_.Exception.Message -ErrorCode 'service-restore-failed' | Out-Null
        }
    }
}

function Test-ServiceStopped {
    param([string[]]$Names)
    $notStopped = @()
    foreach ($name in $Names) {
        $svc = Get-Service -Name $name -ErrorAction SilentlyContinue
        if ($svc -and $svc.Status -ne 'Stopped') { $notStopped += $name }
    }
    return $notStopped
}


# ============================================================
# 模块函数定义（按从简单到困难排序）
# ============================================================
# ---------- M01: 临时文件与缓存 ----------
function Invoke-M01Temp {
    Write-Log "[M01] 清理临时文件与缓存..." "Step"
    # 清理 TEMP 与 INetCache 下的子项（Sort-Object -Unique 防止二者恰好相同时重复扫描）
    $tempPaths = @("$env:TEMP", "$env:LOCALAPPDATA\Microsoft\Windows\INetCache") | Sort-Object -Unique
    foreach ($tp in $tempPaths) {
        if ($tp -and (Test-Path -LiteralPath $tp)) {
            # DryRun/TestMode 复用确认页的同一份枚举（提前停止）；真实运行完整枚举
            Get-WipeModuleChildItem -Path $tp -Force | ForEach-Object {
                Remove-PathSafe -Path $_.FullName -Stage "M01 Temp"
            }
        }
    }
    # 缩略图与图标缓存（实际为 Explorer 目录下的 thumbcache_*.db / iconcache_*.db 散落文件）
    Remove-PathWildcard -Pattern "$env:LOCALAPPDATA\Microsoft\Windows\Explorer\thumbcache_*.db" -Stage "M01 Temp"
    Remove-PathWildcard -Pattern "$env:LOCALAPPDATA\Microsoft\Windows\Explorer\iconcache_*.db" -Stage "M01 Temp"
    Remove-PathSafe -Path "$env:LOCALAPPDATA\IconCache.db" -Stage "M01 Temp"
    Write-Log "[M01] 完成" "Success"
}

# ---------- M02: 回收站清空 ----------
# 实际枚举/删除逻辑独立成函数，便于在测试中 mock 整段并验证失败路径。
# -Shell 仅用于测试注入假的 Shell.Application（默认 $null → 真实 COM 对象）。
function Clear-WipeRecycleBin {
    param($Shell = $null)
    $shell = $Shell
    try {
        # 当前用户回收站（Shell 命名空间只暴露当前用户的项）
        if (-not $shell) { $shell = New-Object -ComObject Shell.Application }
        $recycleBins = $shell.Namespace($script:RecycleBinNamespace)
        if ($recycleBins) {
            $items = @($recycleBins.Items())
            foreach ($item in $items) {
                Remove-PathSafe -Path $item.Path -Stage "M02 RecycleBin"
            }
        }
        # 兜底：清理 $Recycle.Bin 下属于当前用户的 SID 目录（-AllUsers 时清理全部）
        # 范围：系统盘默认；其他本地盘需 -IncludeOtherDrives；可移动盘需 -IncludeRemovable
        $disks = @(Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DriveType=2 or DriveType=3" -ErrorAction SilentlyContinue)
        foreach ($disk in $disks) {
            $deviceId = $disk.DeviceID
            if (-not $deviceId) { continue }
            $isSystemDrive = ($env:SystemDrive -and ($deviceId -eq $env:SystemDrive))
            $rbPath = Join-Path $deviceId '$Recycle.Bin'
            if (-not $isSystemDrive) {
                if ($disk.DriveType -eq 2 -and -not $script:Options.IncludeRemovable) {
                    Write-Log "  [SCOPE] 跳过可移动盘回收站 $deviceId（需 -IncludeRemovable）" -Level "Warning"
                    Add-DryRunTarget -Target $rbPath -Action 'ClearRecycleBin' -Status 'scope-excluded' -Detail 'removable-drive（需 -IncludeRemovable）'
                    Add-WipeTargetResult -Path $rbPath -Unit 'recycle-bin' -Status 'out-of-scope' -Stage 'M02 RecycleBin' `
                        -Action 'clear-recycle-bin' -Reason 'removable-drive（需 -IncludeRemovable）' -ErrorCode 'scope-excluded' | Out-Null
                    continue
                }
                if ($disk.DriveType -eq 3 -and -not $script:Options.IncludeOtherDrives) {
                    Write-Log "  [SCOPE] 跳过非系统盘回收站 $deviceId（需 -IncludeOtherDrives）" -Level "Warning"
                    Add-DryRunTarget -Target $rbPath -Action 'ClearRecycleBin' -Status 'scope-excluded' -Detail 'other-drive（需 -IncludeOtherDrives）'
                    Add-WipeTargetResult -Path $rbPath -Unit 'recycle-bin' -Status 'out-of-scope' -Stage 'M02 RecycleBin' `
                        -Action 'clear-recycle-bin' -Reason 'other-drive（需 -IncludeOtherDrives）' -ErrorCode 'scope-excluded' | Out-Null
                    continue
                }
            }
            if (-not (Test-Path -LiteralPath $rbPath)) { continue }
            $sidDirs = @()
            if ($script:Options.AllUsers) {
                $sidDirs = @(Get-ChildItem -LiteralPath $rbPath -Force -ErrorAction SilentlyContinue)
            } elseif ($script:CurrentUserSid) {
                $sidDirs = @(Get-ChildItem -LiteralPath $rbPath -Force -ErrorAction SilentlyContinue |
                    Where-Object { $_.PSChildName -eq $script:CurrentUserSid })
            } else {
                Write-Log "  [SKIP] 无法确定当前用户 SID，跳过 $rbPath" -Level "Warning"
                Add-DryRunTarget -Target $rbPath -Action 'ClearRecycleBin' -Status 'skipped' -Detail 'current-user-sid-unknown'
                $script:Stats.Skipped++
                Add-WipeTargetResult -Path $rbPath -Unit 'recycle-bin' -Status 'skipped' -Stage 'M02 RecycleBin' `
                    -Action 'clear-recycle-bin' -Reason 'current-user-sid-unknown' -ErrorCode 'sid-unknown' | Out-Null
            }
            foreach ($sidDir in $sidDirs) {
                if ($sidDir.PSChildName -eq 'desktop.ini') { continue }
                Remove-PathSafe -Path $sidDir.FullName -Stage "M02 RecycleBin"
            }
        }
    } finally {
        if ($shell) { try { [System.Runtime.InteropServices.Marshal]::ReleaseComObject($shell) | Out-Null } catch { } }
    }
}

function Invoke-M02RecycleBin {
    param($Shell = $null)
    Write-Log "[M02] 清空回收站..." "Step"
    try {
        Clear-WipeRecycleBin -Shell $Shell | Out-Null
        if ($script:TestMode) {
            Write-Log "  回收站扫描完成（测试模式未实际删除）"
        } else {
            Write-Log "  回收站已清空"
        }
        Write-Log "[M02] 完成" "Success"
    } catch {
        # 整段失败时不得打印“已清空”，并计入 Failed（退出码 2）
        Write-Log "  [FAIL] 回收站清理未完成: $($_.Exception.Message)" -Level "Error"
        Add-ErrorItem -Stage "M02" -Message "回收站清理失败: $($_.Exception.Message)"
        Write-Log "[M02] 未完成（存在失败项）" "Error"
    }
}

# ---------- M03: 系统使用痕迹 ----------
function Invoke-M03Traces {
    Write-Log "[M03] 清理系统使用痕迹..." "Step"
    # 资源管理器 Recent（AutomaticDestinations / CustomDestinations 为标准 Jumplist 子目录）
    @(
        "$env:APPDATA\Microsoft\Windows\Recent",
        "$env:APPDATA\Microsoft\Windows\Recent\AutomaticDestinations",
        "$env:APPDATA\Microsoft\Windows\Recent\CustomDestinations"
    ) | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M03 Recent" }
    # INetCache / History
    @(
        "$env:LOCALAPPDATA\Microsoft\Windows\INetCache",
        "$env:LOCALAPPDATA\Microsoft\Windows\History"
    ) | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M03 Cache" }
    # 剪贴板历史
    Remove-PathSafe -Path "$env:LOCALAPPDATA\Microsoft\Windows\Clipboard" -Stage "M03 Clipboard"
    if (-not $script:TestMode) {
        try {
            Set-Clipboard -Value "" -ErrorAction Stop
            Write-Log "  已清空剪贴板" -Level "Success"
            Add-WipeTargetResult -Path 'Clipboard' -Unit 'command' -Status 'deleted' -Stage 'M03 Clipboard' `
                -Action 'clipboard' -Reason 'cleared' | Out-Null
        } catch {
            Write-Log "  [WARN] 清空剪贴板失败: $($_.Exception.Message)" -Level "Warning"
            Add-WipeTargetResult -Path 'Clipboard' -Unit 'command' -Status 'failed' -Stage 'M03 Clipboard' `
                -Action 'clipboard' -Reason $_.Exception.Message -ErrorCode 'clipboard-failed' | Out-Null
        }
    } else {
        Write-Log "  [TEST] 将清空剪贴板" -Level "Warning"
        Add-DryRunTarget -Target 'Clipboard' -Action 'ClearClipboard' -Status 'would-delete' -Stage 'M03 Clipboard'
        Add-WipeTargetResult -Path 'Clipboard' -Unit 'command' -Status 'planned' -Stage 'M03 Clipboard' `
            -Action 'clipboard' -Reason 'test-mode' | Out-Null
    }
    # Office 最近文档
    @("16.0", "15.0") | ForEach-Object {
        Remove-RegistryKey -Path "HKCU:\Software\Microsoft\Office\$_\Word\File MRU" -Stage "M03 Office"
        Remove-RegistryKey -Path "HKCU:\Software\Microsoft\Office\$_\Excel\File MRU" -Stage "M03 Office"
        Remove-RegistryKey -Path "HKCU:\Software\Microsoft\Office\$_\PowerPoint\File MRU" -Stage "M03 Office"
    }
    # 自动补全
    Remove-RegistryKey -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\AutoComplete" -Stage "M03 AutoC"
    Write-Log "[M03] 完成" "Success"
}

# ---------- M04: 命令行历史与 PROFILE ----------
function Invoke-M04CmdHistory {
    Write-Log "[M04] 清理命令行历史与 PROFILE..." "Step"
    # PSReadLine 在会话内存中保留完整历史，退出时会写回 ConsoleHost_history.txt。
    # 若只删文件，关闭窗口后历史会重新出现（含本次执行命令）。真实运行前先切换为
    # SaveNothing，阻止当前会话退出时写回；测试 / 计划模式绝不修改会话选项。
    if (-not $script:TestMode) {
        try {
            Set-PSReadLineOption -HistorySaveStyle SaveNothing -ErrorAction Stop
            Write-Log "  已切换 PSReadLine 为 SaveNothing（本次会话退出时不再写回历史）" -Level "Info"
        } catch {
            Write-Log "  [WARN] 无法设置 PSReadLine SaveNothing，历史可能在会话退出时写回: $($_.Exception.Message)" -Level "Warning"
        }
    }
    # PowerShell PSReadLine 历史（Windows PowerShell 5.1 与 PowerShell 7 路径不同，均需清理）
    Remove-PathSafe -Path "$env:APPDATA\Microsoft\Windows\PowerShell\PSReadLine\ConsoleHost_history.txt" -Stage "M04 PSReadLine"
    Remove-PathSafe -Path "$env:APPDATA\Microsoft\PowerShell\PSReadLine\ConsoleHost_history.txt" -Stage "M04 PSReadLine"
    # VSCode 集成终端历史：5.1 与 7 的 host 文件各有一份，均需清理
    Remove-PathSafe -Path "$env:APPDATA\Microsoft\Windows\PowerShell\PSReadLine\Visual Studio Code_host_history.txt" -Stage "M04 PSReadLine"
    Remove-PathSafe -Path "$env:APPDATA\Microsoft\PowerShell\PSReadLine\Visual Studio Code_host_history.txt" -Stage "M04 PSReadLine"
    # CMD 历史（注册表）
    Remove-RegistryKey -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\RunMRU" -Stage "M04 RunMRU"
    # Windows Terminal 配置（正式版与预览版统一删除整个 LocalState，含 settings.json 与 state.json 等会话痕迹）
    @(
        "$env:LOCALAPPDATA\Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState",
        "$env:LOCALAPPDATA\Packages\Microsoft.WindowsTerminalPreview_8wekyb3d8bbwe\LocalState"
    ) | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M04 WinTerm" }
    # Snip & Sketch
    Remove-PathSafe -Path "$env:LOCALAPPDATA\Packages\Microsoft.ScreenSketch_8wekyb3d8bbwe\LocalState" -Stage "M04 SnipSketch"
    # PowerShell / Python PROFILE
    @(
        "$env:USERPROFILE\Documents\WindowsPowerShell\profile.ps1",
        "$env:USERPROFILE\Documents\PowerShell\profile.ps1",
        "$env:USERPROFILE\Documents\WindowsPowerShell\Microsoft.PowerShell_profile.ps1",
        "$env:USERPROFILE\Documents\PowerShell\Microsoft.PowerShell_profile.ps1",
        "$env:USERPROFILE\.python_history"
    ) | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M04 Profile" }
    Write-Log "[M04] 完成" "Success"
}

# ---------- M05: 下载工具配置 ----------
function Invoke-M05Downloads {
    Write-Log "[M05] 清理下载工具配置..." "Step"
    # IDM
    Stop-ProcessAndWait -ProcessNames @("IDMan", "IEMonitor") -TimeoutSeconds 8 | Out-Null
    Remove-RegistryKey -Path "HKCU:\Software\DownloadManager" -Stage "M05 IDM"
    # 迅雷
    Stop-ProcessAndWait -ProcessNames @("Thunder", "XLEngine", "ThunderPlatform") -TimeoutSeconds 8 | Out-Null
    @(
        "$env:APPDATA\Thunder",
        "$env:APPDATA\Thunder Network",
        "$env:LOCALAPPDATA\Thunder",
        "$env:ProgramData\Thunder Network"
    ) | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M05 Thunder" }
    # qBittorrent / uTorrent
    Stop-ProcessAndWait -ProcessNames @("qbittorrent", "uTorrent") -TimeoutSeconds 8 | Out-Null
    @(
        "$env:APPDATA\qBittorrent\qBittorrent.ini",
        "$env:APPDATA\qBittorrent\qBittorrent-data.ini",
        "$env:APPDATA\uTorrent",
        "$env:APPDATA\BitTorrent"
    ) | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M05 BT" }
    Write-Log "[M05] 完成" "Success"
}

# ---------- M06: 截图与搜索工具历史 ----------
function Invoke-M06Screenshot {
    Write-Log "[M06] 清理截图与搜索工具历史..." "Step"
    Stop-ProcessAndWait -ProcessNames @("Snipaste", "ShareX") -TimeoutSeconds 8 | Out-Null
    @(
        "$env:APPDATA\Snipaste",
        "$env:APPDATA\ShareX"
    ) | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M06 Screenshot" }
    # Everything 搜索历史
    Stop-ProcessAndWait -ProcessNames @("Everything") -TimeoutSeconds 5 | Out-Null
    @(
        "$env:APPDATA\Everything\Everything.ini",
        "$env:LOCALAPPDATA\Everything"
    ) | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M06 Everything" }
    # Listary 搜索历史与配置
    Stop-ProcessAndWait -ProcessNames @("Listary", "ListaryUserAssistant") -TimeoutSeconds 5 | Out-Null
    @(
        "$env:APPDATA\Listary",
        "$env:LOCALAPPDATA\Listary"
    ) | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M06 Listary" }
    Write-Log "[M06] 完成" "Success"
}

# ---------- M07: 浏览器数据 ----------
function Invoke-M07Browsers {
    Write-Log "[M07] 清理浏览器数据..." "Step"
    $browsers = @(
        @{ Name = "Edge";   Path = "$env:LOCALAPPDATA\Microsoft\Edge\User Data";   Procs = @("msedge", "msedgewebview2") }
        @{ Name = "Chrome"; Path = "$env:LOCALAPPDATA\Google\Chrome\User Data";   Procs = @("chrome") }
        @{ Name = "Firefox";Path = "$env:APPDATA\Mozilla\Firefox\Profiles";       Procs = @("firefox") }
        @{ Name = "Brave";  Path = "$env:LOCALAPPDATA\BraveSoftware\Brave-Browser\User Data"; Procs = @("brave") }
        @{ Name = "Opera";  Path = "$env:APPDATA\Opera Software\Opera Stable";    Procs = @("opera") }
        @{ Name = "Vivaldi";Path = "$env:LOCALAPPDATA\Vivaldi\User Data";          Procs = @("vivaldi") }
    )
    foreach ($b in $browsers) {
        if (Test-Path -LiteralPath $b.Path) {
            Write-Log "  清理 $($b.Name)..." "Step"
            Stop-ProcessAndWait -ProcessNames $b.Procs -TimeoutSeconds 10 | Out-Null
            Remove-PathSafe -Path $b.Path -Stage "M07 $($b.Name)"
        }
    }
    # Edge 账户信息除 User Data 外还缓存在注册表 Profiles 子键，仅删目录重启后 Edge 会从注册表恢复账户显示
    Remove-RegistryKey -Path "HKCU:\Software\Microsoft\Edge\Profiles" -Stage "M07 Edge"
    # Edge 异常关闭时的恢复备份目录，同样含账户与浏览数据
    Remove-PathSafe -Path "$env:LOCALAPPDATA\Microsoft\Edge\User Data - Recreate" -Stage "M07 Edge"
    # Firefox 全局配置
    Remove-PathSafe -Path "$env:APPDATA\Mozilla\Firefox\profiles.ini" -Stage "M07 Firefox"
    Write-Log "[M07] 完成" "Success"
}

# ---------- M08: 通讯软件 ----------
function Invoke-M08IM {
    Write-Log "[M08] 清理通讯软件..." "Step"
    # QQ
    Stop-ProcessAndWait -ProcessNames @("QQ") -TimeoutSeconds 8 | Out-Null
    @("$env:USERPROFILE\Documents\Tencent Files", "$env:APPDATA\Tencent\QQ", "$env:LOCALAPPDATA\Tencent\QQ") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M08 QQ" }
    # 微信
    Stop-ProcessAndWait -ProcessNames @("WeChat", "WeChatAppEx") -TimeoutSeconds 8 | Out-Null
    @("$env:USERPROFILE\Documents\WeChat Files", "$env:APPDATA\Tencent\WeChat", "$env:LOCALAPPDATA\Tencent\WeChat") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M08 WeChat" }
    # 企业微信
    Stop-ProcessAndWait -ProcessNames @("WXWork") -TimeoutSeconds 8 | Out-Null
    @("$env:USERPROFILE\Documents\WXWork", "$env:APPDATA\Tencent\WXWork") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M08 WXWork" }
    # Telegram
    Stop-ProcessAndWait -ProcessNames @("Telegram", "tdesktop") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\Telegram Desktop", "$env:LOCALAPPDATA\Telegram Desktop") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M08 Telegram" }
    # Discord
    Stop-ProcessAndWait -ProcessNames @("Discord") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\discord", "$env:LOCALAPPDATA\discord") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M08 Discord" }
    # Slack
    Stop-ProcessAndWait -ProcessNames @("slack") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\Slack", "$env:LOCALAPPDATA\Slack") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M08 Slack" }
    # 钉钉 / 飞书
    Stop-ProcessAndWait -ProcessNames @("DingTalk", "Lark", "Feishu") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\DingTalk", "$env:LOCALAPPDATA\DingTalk", "$env:APPDATA\Lark", "$env:LOCALAPPDATA\Lark", "$env:APPDATA\Feishu") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M08 WorkIM" }
    Write-Log "[M08] 完成" "Success"
}

# ---------- M09: 邮件客户端 ----------
function Invoke-M09Mail {
    Write-Log "[M09] 清理邮件客户端..." "Step"
    # Outlook（OST/IMAP 缓存含全部邮件/联系人/日历，是重大个人数据）
    Stop-ProcessAndWait -ProcessNames @("OUTLOOK") -TimeoutSeconds 8 | Out-Null
    @("$env:LOCALAPPDATA\Microsoft\Outlook", "$env:APPDATA\Microsoft\Outlook") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M09 Outlook" }
    # Thunderbird
    Stop-ProcessAndWait -ProcessNames @("thunderbird") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\Thunderbird\Profiles", "$env:APPDATA\Thunderbird\profiles.ini", "$env:APPDATA\Thunderbird\registry.dat") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M09 Thunderbird" }
    # Foxmail
    Stop-ProcessAndWait -ProcessNames @("Foxmail") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\Tencent\Foxmail", "$env:LOCALAPPDATA\Tencent\Foxmail") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M09 Foxmail" }
    # 网易邮箱大师
    Stop-ProcessAndWait -ProcessNames @("MailMaster") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\NetEase\MailMaster", "$env:LOCALAPPDATA\NetEase\MailMaster") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M09 NetEaseMail" }
    Write-Log "[M09] 完成" "Success"
}

# ---------- M10: 网盘客户端 ----------
function Invoke-M10CloudDrives {
    Write-Log "[M10] 清理网盘客户端..." "Step"
    # 百度网盘
    Stop-ProcessAndWait -ProcessNames @("BaiduNetdisk") -TimeoutSeconds 8 | Out-Null
    @("$env:USERPROFILE\Documents\BaiduNetdiskDownload", "$env:APPDATA\baidu\BaiduNetdisk", "$env:LOCALAPPDATA\BaiduNetdisk") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M10 Baidu" }
    # 坚果云
    Stop-ProcessAndWait -ProcessNames @("Nutstore") -TimeoutSeconds 8 | Out-Null
    @("$env:LOCALAPPDATA\Nutstore", "$env:APPDATA\Nutstore", "$env:USERPROFILE\Documents\Nutstore Files") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M10 Nutstore" }
    # Dropbox
    Stop-ProcessAndWait -ProcessNames @("Dropbox") -TimeoutSeconds 8 | Out-Null
    @("$env:USERPROFILE\Dropbox", "$env:APPDATA\Dropbox", "$env:LOCALAPPDATA\Dropbox") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M10 Dropbox" }
    # 阿里云盘
    Stop-ProcessAndWait -ProcessNames @("AliyunDrive", "aDrive") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\alibaba", "$env:LOCALAPPDATA\AliyunDrive", "$env:LOCALAPPDATA\aDrive") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M10 Aliyun" }
    Write-Log "[M10] 完成" "Success"
}

# ---------- M11: 远程会议与录屏 ----------
function Invoke-M11Meeting {
    Write-Log "[M11] 清理远程会议与录屏..." "Step"
    # Zoom
    Stop-ProcessAndWait -ProcessNames @("Zoom") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\Zoom", "$env:LOCALAPPDATA\Zoom") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M11 Zoom" }
    # Teams（账户部分已在 M20 处理，这里清缓存；含旧版 Teams 与新版 MSTeams）
    Stop-ProcessAndWait -ProcessNames @("Teams", "ms-teams") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\Microsoft\Teams\Cache", "$env:APPDATA\Microsoft\Teams\GPUCache", "$env:APPDATA\Microsoft\Teams\Local Storage") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M11 Teams" }
    # 新版 Teams (MSTeams) 为 MSIX 应用，包目录名形如 MSTeams_8wekyb3d8bbwe，需先展开通配符
    Get-Item -Path "$env:LOCALAPPDATA\Packages\MSTeams_*" -ErrorAction SilentlyContinue | ForEach-Object {
        @("$($_.FullName)\LocalCache\Microsoft\Teams", "$($_.FullName)\LocalCache\LBStorage", "$($_.FullName)\AC") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M11 MSTeams" }
    }
    # 腾讯会议
    Stop-ProcessAndWait -ProcessNames @("wemeetapp") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\Tencent\WeMeet", "$env:LOCALAPPDATA\Tencent\WeMeet") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M11 WeMeet" }
    # WebEx
    Stop-ProcessAndWait -ProcessNames @("webex") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\Cisco\WebEx", "$env:LOCALAPPDATA\Cisco\WebEx") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M11 WebEx" }
    # OBS Studio（录屏软件配置）
    Stop-ProcessAndWait -ProcessNames @("obs64", "obs32") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\obs-studio", "$env:APPDATA\OBS") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M11 OBS" }
    Write-Log "[M11] 完成" "Success"
}

# ---------- M12: 笔记与知识库 ----------
function Invoke-M12Notes {
    Write-Log "[M12] 清理笔记与知识库..." "Step"
    # Obsidian（含 sync token）
    Stop-ProcessAndWait -ProcessNames @("Obsidian") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\obsidian", "$env:APPDATA\Obsidian") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M12 Obsidian" }
    # Notion
    Stop-ProcessAndWait -ProcessNames @("Notion") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\Notion", "$env:LOCALAPPDATA\Notion") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M12 Notion" }
    # 印象笔记 / Evernote
    Stop-ProcessAndWait -ProcessNames @("Evernote", "印象笔记") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\Evernote", "$env:LOCALAPPDATA\Evernote", "$env:USERPROFILE\Documents\Evernote") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M12 Evernote" }
    # 为知笔记
    Stop-ProcessAndWait -ProcessNames @("WizNote") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\WizNote", "$env:LOCALAPPDATA\WizNote") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M12 WizNote" }
    Write-Log "[M12] 完成" "Success"
}

# ---------- M13: 密码管理器 ----------
function Invoke-M13PasswordMgr {
    Write-Log "[M13] 清理密码管理器..." "Step"
    # Sticky Password（用户指定）
    Stop-ProcessAndWait -ProcessNames @("spnt", "Sticky Password") -TimeoutSeconds 8 | Out-Null
    @(
        "$env:APPDATA\Lamantine\Sticky Password",
        "$env:LOCALAPPDATA\Lamantine\Sticky Password",
        "$env:APPDATA\Sticky Password",
        "$env:LOCALAPPDATA\Sticky Password"
    ) | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M13 StickyPwd" }
    Remove-RegistryKey -Path "HKCU:\Software\Lamantine" -Stage "M13 StickyPwd"
    # 1Password
    Stop-ProcessAndWait -ProcessNames @("1Password", "1Password-BrowserSupport") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\1Password", "$env:LOCALAPPDATA\1Password") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M13 1Password" }
    # 1Password UWP 包目录名形如 AgileBits.1Password_8wekyb3d8bbwe，需先展开通配符再删（Remove-PathSafe 用 -LiteralPath 不支持通配）
    Get-Item -Path "$env:LOCALAPPDATA\Packages\AgileBits.1Password_*" -ErrorAction SilentlyContinue | ForEach-Object { Remove-PathSafe -Path $_.FullName -Stage "M13 1Password" }
    # Bitwarden
    Stop-ProcessAndWait -ProcessNames @("Bitwarden") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\Bitwarden", "$env:LOCALAPPDATA\Bitwarden") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M13 Bitwarden" }
    # KeePass（数据库文件，可能含密码）
    Stop-ProcessAndWait -ProcessNames @("KeePass", "KeePassXC") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\KeePass", "$env:APPDATA\KeePassXC", "$env:LOCALAPPDATA\KeePassXC") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M13 KeePass" }
    # LastPass
    Stop-ProcessAndWait -ProcessNames @("LastPass") -TimeoutSeconds 8 | Out-Null
    @("$env:LOCALAPPDATA\LastPass") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M13 LastPass" }
    Write-Log "[M13] 完成" "Success"
}

# ---------- M14: 数据库工具 ----------
function Invoke-M14DbTools {
    Write-Log "[M14] 清理数据库工具..." "Step"
    # Navicat
    Stop-ProcessAndWait -ProcessNames @("navicat", "navicat15", "navicat16", "navicat17") -TimeoutSeconds 8 | Out-Null
    @("HKCU:\Software\PremiumSoft\NaviCat", "HKCU:\Software\PremiumSoft\NavicatPremium", "HKCU:\Software\PremiumSoft\Navicat") | ForEach-Object { Remove-RegistryKey -Path $_ -Stage "M14 Navicat" }
    Get-WipeModuleChildItem -Path "$env:APPDATA\PremiumSoft" | ForEach-Object { Remove-PathSafe -Path $_.FullName -Stage "M14 Navicat" }
    # DBeaver
    Stop-ProcessAndWait -ProcessNames @("dbeaver") -TimeoutSeconds 8 | Out-Null
    @(
        "$env:APPDATA\DBeaverData\workspace6\General\.dbeaver",
        "$env:APPDATA\DBeaverData\workspace6\General\.dbeaver-credentials.json",
        "$env:APPDATA\DBeaverData\credentials-config.json",
        "$env:APPDATA\DBeaverData\workspace6\.metadata"
    ) | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M14 DBeaver" }
    # SSMS（Stop-Process -Name 大小写不敏感，Ssms 与 ssms 等价，仅需其一）
    Stop-ProcessAndWait -ProcessNames @("Ssms") -TimeoutSeconds 8 | Out-Null
    Remove-PathSafe -Path "$env:APPDATA\Microsoft\SQL Server Management Studio" -Stage "M14 SSMS"
    Get-ChildItem -LiteralPath "HKCU:\Software\Microsoft\SQL Server Management Studio" -ErrorAction SilentlyContinue | ForEach-Object {
        Get-ChildItem -LiteralPath $_.PSPath -ErrorAction SilentlyContinue | ForEach-Object {
            Get-ChildItem -LiteralPath $_.PSPath -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match "Server|Connection" } | ForEach-Object {
                Remove-RegistryKey -Path $_.PSPath -Stage "M14 SSMS"
            }
        }
    }
    # MySQL Workbench（删除整个 Workbench 目录即包含 connections.xml，无需单独列出）
    Stop-ProcessAndWait -ProcessNames @("MySQLWorkbench") -TimeoutSeconds 8 | Out-Null
    Remove-PathSafe -Path "$env:APPDATA\MySQL\Workbench" -Stage "M14 MySQLWB"
    # Redis / Mongo 工具
    @("$env:APPDATA\Redis Desktop Manager", "$env:APPDATA\RedisInsight", "$env:USERPROFILE\.redisinsight", "$env:APPDATA\3T Software Labs", "$env:APPDATA\Robomongo", "$env:LOCALAPPDATA\Robomongo") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M14 NoSQL" }
    Write-Log "[M14] 完成" "Success"
}

# ---------- M15: 远程连接（SSH + 远程控制合并）----------
function Invoke-M15Remote {
    Write-Log "[M15] 清理远程连接..." "Step"
    # OpenSSH
    $sshDir = "$env:USERPROFILE\.ssh"
    if (Test-Path -LiteralPath $sshDir) {
        Get-WipeModuleChildItem -Path $sshDir -Force | ForEach-Object {
            Remove-PathSafe -Path $_.FullName -Stage "M15 SSH"
        }
    }
    # PuTTY
    @("HKCU:\Software\SimonTatham\PuTTY\Sessions", "HKCU:\Software\SimonTatham\PuTTY\SshHostKeys", "HKCU:\Software\SimonTatham\PuTTYJumper\Sessions") | ForEach-Object { Remove-RegistryKey -Path $_ -Stage "M15 PuTTY" }
    # WinSCP
    @("$env:APPDATA\WinSCP.ini", "$env:APPDATA\WinSCP\WinSCP.ini") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M15 WinSCP" }
    Remove-RegistryKey -Path "HKCU:\Software\Martin Prikryl\WinSCP 2" -Stage "M15 WinSCP"
    # MobaXterm
    @("$env:USERPROFILE\Documents\MobaXterm\MobaXterm.ini", "$env:USERPROFILE\Documents\MobaXterm\MxtSessions.ini", "$env:APPDATA\MobaXterm") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M15 MobaXterm" }
    # RDP
    Remove-RegistryKey -Path "HKCU:\Software\Microsoft\Terminal Server Client\Default" -Stage "M15 RDP"
    Remove-RegistryKey -Path "HKCU:\Software\Microsoft\Terminal Server Client\Servers" -Stage "M15 RDP"
    # TeamViewer
    Stop-ProcessAndWait -ProcessNames @("TeamViewer", "tv_w32", "tv_w64") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\TeamViewer", "$env:LOCALAPPDATA\TeamViewer") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M15 TV" }
    @("HKCU:\Software\TeamViewer", "HKCU:\Software\Wow6432Node\TeamViewer") | ForEach-Object { Remove-RegistryKey -Path $_ -Stage "M15 TV" }
    # AnyDesk
    Stop-ProcessAndWait -ProcessNames @("AnyDesk") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\AnyDesk", "$env:LOCALAPPDATA\AnyDesk", "$env:ProgramData\AnyDesk") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M15 AnyDesk" }
    # 向日葵
    Stop-ProcessAndWait -ProcessNames @("SunloginClient", "SunloginRemote") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\Oray\SunloginClient", "$env:LOCALAPPDATA\Oray\SunloginClient", "$env:ProgramData\Oray\SunloginClient") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M15 Sunlogin" }
    # ToDesk
    Stop-ProcessAndWait -ProcessNames @("ToDesk") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\ToDesk", "$env:LOCALAPPDATA\ToDesk", "$env:ProgramData\ToDesk") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M15 ToDesk" }
    # RustDesk
    Stop-ProcessAndWait -ProcessNames @("RustDesk") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\RustDesk", "$env:LOCALAPPDATA\RustDesk", "$env:ProgramData\RustDesk") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M15 RustDesk" }
    # FileZilla（明文密码！）
    Stop-ProcessAndWait -ProcessNames @("filezilla") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\FileZilla\recentservers.xml", "$env:APPDATA\FileZilla\sitemanager.xml", "$env:APPDATA\FileZilla\filezilla.xml") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M15 FileZilla" }
    Write-Log "[M15] 完成" "Success"
}

# ---------- M16: 游戏与创意软件 ----------
function Invoke-M16GameCreative {
    Write-Log "[M16] 清理游戏与创意软件..." "Step"
    # Unity Hub
    Stop-ProcessAndWait -ProcessNames @("Unity Hub", "Unity") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\UnityHub", "$env:APPDATA\UnityHub-Secondary", "$env:USERPROFILE\.unity", "$env:LOCALAPPDATA\Unity", "$env:ProgramData\Unity") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M16 Unity" }
    Remove-RegistryKey -Path "HKCU:\Software\Unity Technologies" -Stage "M16 Unity"
    # Steam
    Stop-ProcessAndWait -ProcessNames @("steam", "steamwebhelper") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\Steam", "$env:LOCALAPPDATA\Steam") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M16 Steam" }
    $steamInstall = Get-ItemProperty -Path "HKCU:\Software\Valve\Steam" -Name "SteamPath" -ErrorAction SilentlyContinue
    if ($steamInstall -and $steamInstall.SteamPath) {
        # SteamPath 来自 HKCU（普通用户可写），必须校验为绝对路径后再拼接，
        # 否则相对路径会按 $PWD（管理员默认 C:\Windows\System32）解析，形成越权删除通道
        $steamRoot = Get-NormalizedTargetPath -Path ([string]$steamInstall.SteamPath)
        if (-not $steamRoot) {
            Write-Log "  [REJECT] SteamPath 不是合法的绝对路径，已跳过: $($steamInstall.SteamPath)" -Level "Error"
            Add-ErrorItem -Stage "M16 Steam" -Message "SteamPath 非法（非绝对路径/含 ..），已跳过: $($steamInstall.SteamPath)"
        } elseif ((Get-TargetPathDepth -FullPath $steamRoot) -lt 1) {
            Write-Log "  [REJECT] SteamPath 指向盘符根，已跳过: $steamRoot" -Level "Error"
            Add-ErrorItem -Stage "M16 Steam" -Message "SteamPath 指向盘符根，已跳过: $steamRoot"
        } else {
            Remove-PathSafe -Path (Join-Path $steamRoot "config") -Stage "M16 Steam"
            Remove-PathSafe -Path (Join-Path $steamRoot "steamapps\loginusers.vdf") -Stage "M16 Steam"
            Remove-PathWildcard -Pattern (Join-Path $steamRoot "ssfn*") -Stage "M16 Steam"
        }
    }
    # Epic
    Stop-ProcessAndWait -ProcessNames @("EpicGamesLauncher") -TimeoutSeconds 8 | Out-Null
    @("$env:LOCALAPPDATA\EpicGames\EpicGamesLauncher\Saved\Config", "$env:LOCALAPPDATA\EpicGames\EpicGamesLauncher\Saved\Logs", "$env:LOCALAPPDATA\EpicGames\EpicGamesLauncher\Saved\webengine") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M16 Epic" }
    # Battle.net / EA / Ubisoft / Riot / GOG
    Stop-ProcessAndWait -ProcessNames @("Battle.net", "EADesktop", "UbisoftConnect", "UbisoftGameLauncher", "RiotClient", "GOG Galaxy") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\Battle.net", "$env:LOCALAPPDATA\Battle.net", "$env:ProgramData\Electronic Arts", "$env:LOCALAPPDATA\Electronic Arts", "$env:LOCALAPPDATA\Ubisoft Game Launcher\save", "$env:LOCALAPPDATA\Ubisoft Game Launcher\logs", "$env:APPDATA\Riot Client", "$env:LOCALAPPDATA\Riot Client", "$env:ProgramData\GOG.com") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M16 GamePlatform" }
    # Adobe Creative Cloud
    Stop-ProcessAndWait -ProcessNames @("Creative Cloud", "Adobe CEF Helper", "Creative-Cloud-Installer") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\Adobe", "$env:LOCALAPPDATA\Adobe", "$env:USERPROFILE\.adobe") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M16 Adobe" }
    Remove-RegistryKey -Path "HKCU:\Software\Adobe\Adobe\Common" -Stage "M16 Adobe"
    # Figma
    Stop-ProcessAndWait -ProcessNames @("Figma") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\Figma", "$env:LOCALAPPDATA\Figma") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M16 Figma" }
    # Minecraft
    Stop-ProcessAndWait -ProcessNames @("MinecraftLauncher", "Minecraft") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\.minecraft\launcher_accounts.json", "$env:APPDATA\.minecraft\launcher_profiles.json", "$env:APPDATA\.minecraft\servers.dat", "$env:APPDATA\.minecraft\logs") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M16 MC" }
    Write-Log "[M16] 完成" "Success"
}

# ---------- M17: 网络隧道工具 ----------
function Invoke-M17NetworkTunnel {
    Write-Log "[M17] 清理网络隧道工具..." "Step"
    # OpenVPN（可能装在 Program Files 或 Program Files (x86)）
    Stop-ProcessAndWait -ProcessNames @("openvpn", "openvpn-gui") -TimeoutSeconds 8 | Out-Null
    @(
        "$env:USERPROFILE\OpenVPN",
        "$env:ProgramFiles\OpenVPN\config",
        "${env:ProgramFiles(x86)}\OpenVPN\config"
    ) | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M17 OpenVPN" }
    # WireGuard
    Stop-ProcessAndWait -ProcessNames @("wireguard") -TimeoutSeconds 8 | Out-Null
    Remove-PathSafe -Path "$env:APPDATA\WireGuard" -Stage "M17 WG"
    # Clash 系（含 Clash Verge / Clash for Windows）
    Stop-ProcessAndWait -ProcessNames @("clash", "clash-verge", "Clash for Windows", "mihomo") -TimeoutSeconds 8 | Out-Null
    @("$env:USERPROFILE\.config\clash", "$env:APPDATA\clash", "$env:APPDATA\io.github.clash-verge-rev.clash-verge-rev", "$env:APPDATA\clash-verge", "$env:APPDATA\Clash for Windows") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M17 Clash" }
    # V2Ray / Nekoray / NekoBox
    Stop-ProcessAndWait -ProcessNames @("v2rayN", "nekoray", "nekoray_core") -TimeoutSeconds 8 | Out-Null
    @("$env:USERPROFILE\.config\nekoray", "$env:APPDATA\v2rayN", "$env:LOCALAPPDATA\v2rayN") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M17 V2Ray" }
    # 商业牌（N/E/A）
    @("$env:APPDATA\NordVPN", "$env:LOCALAPPDATA\NordVPN", "$env:APPDATA\ExpressVPN", "$env:LOCALAPPDATA\ExpressVPN", "$env:APPDATA\Atlas VPN", "$env:LOCALAPPDATA\Atlas VPN") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M17 Commercial" }
    # Tailscale / ZeroTier（Mesh 组网）
    Stop-ProcessAndWait -ProcessNames @("tailscaled", "tailscale-ipn", "Tailscale") -TimeoutSeconds 8 | Out-Null
    @("$env:LOCALAPPDATA\Tailscale", "$env:APPDATA\Tailscale", "$env:ProgramData\Tailscale") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M17 Tailscale" }
    Stop-ProcessAndWait -ProcessNames @("zerotier-one", "ZeroTierOne") -TimeoutSeconds 8 | Out-Null
    @("$env:ProgramData\ZeroTier\One", "$env:LOCALAPPDATA\ZeroTier") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M17 ZeroTier" }
    # Sing-box
    Stop-ProcessAndWait -ProcessNames @("sing-box") -TimeoutSeconds 5 | Out-Null
    @("$env:USERPROFILE\.config\sing-box", "$env:APPDATA\sing-box") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M17 SingBox" }
    Write-Log "[M17] 完成" "Success"
}

# ---------- M18: 版本控制凭证 ----------
function Invoke-M18VCS {
    Write-Log "[M18] 清理版本控制凭证..." "Step"
    # Git
    @(
        "$env:USERPROFILE\.git-credentials",
        "$env:USERPROFILE\.gitconfig",
        "$env:USERPROFILE\.config\git\credentials",
        "$env:LOCALAPPDATA\GitCredentials"
    ) | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M18 Git" }
    Remove-RegistryKey -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Git-Credential-Manager" -Stage "M18 Git"
    @("$env:APPDATA\Git-Credential-Manager-for-Windows", "$env:LOCALAPPDATA\Git-Credential-Manager", "$env:LOCALAPPDATA\Programs\GitCredentialManager") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M18 Git" }
    # SVN（删除 auth 即包含 svn.simple / svn.username 子目录，无需单独列出）
    Remove-PathSafe -Path "$env:APPDATA\Subversion\auth" -Stage "M18 SVN"
    # Mercurial
    @("$env:USERPROFILE\.hgrc", "$env:USERPROFILE\Mercurial.ini") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M18 Hg" }
    Write-Log "[M18] 完成" "Success"
}

# ---------- M19: 开发工具 token ----------
function Invoke-M19DevTools {
    Write-Log "[M19] 清理开发工具 token..." "Step"
    # VS Code
    Stop-ProcessAndWait -ProcessNames @("Code", "Code-Insiders") -TimeoutSeconds 8 | Out-Null
    @(
        "$env:APPDATA\Code\User\settings.json",
        "$env:APPDATA\Code\User\keybindings.json",
        "$env:APPDATA\Code\User\globalStorage",
        "$env:APPDATA\Code\User\workspaceStorage",
        "$env:APPDATA\Code\CachedData",
        "$env:APPDATA\Code\CachedExtensions",
        "$env:APPDATA\Code\logs",
        "$env:APPDATA\Code\storage",
        "$env:APPDATA\Code - Insiders\User"
    ) | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M19 VSCode" }
    # Cursor
    Stop-ProcessAndWait -ProcessNames @("Cursor") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\Cursor\User\globalStorage", "$env:APPDATA\Cursor\User\workspaceStorage", "$env:APPDATA\Cursor\storage") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M19 Cursor" }
    # JetBrains
    Get-ChildItem -LiteralPath "$env:APPDATA\JetBrains" -ErrorAction SilentlyContinue | ForEach-Object {
        $optionsDir = Join-Path $_.FullName "options"
        if (Test-Path $optionsDir) {
            Get-ChildItem $optionsDir -Filter "*.xml" -ErrorAction SilentlyContinue | Where-Object {
                $_.Name -match '(other\.xml|security\.xml|github\.xml|gist\.xml|proxy\.settings)'
            } | ForEach-Object { Remove-PathSafe -Path $_.FullName -Stage "M19 JetBrains" }
        }
    }
    # Visual Studio Pro
    Stop-ProcessAndWait -ProcessNames @("devenv") -TimeoutSeconds 8 | Out-Null
    @("$env:LOCALAPPDATA\Microsoft\VisualStudio", "$env:LOCALAPPDATA\Microsoft\VSCommon", "$env:APPDATA\Microsoft\VisualStudio\OnlineSettingsCache", "$env:LOCALAPPDATA\Microsoft\IdentityService") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M19 VSPro" }
    # 注意：.nuget\packages 是构建产物缓存（不含个人数据/凭证，可重新下载），不再删除以避免下次构建重新下载数 GB
    # Docker：.docker 整目录在下方 VM 段统一删除（含 config.json 的 auths 凭证），无需单独处理
    # 云 CLI
    @(
        "$env:USERPROFILE\.aws\credentials",
        "$env:USERPROFILE\.aws\config",
        "$env:USERPROFILE\.azure\accessTokens.json",
        "$env:USERPROFILE\.azure\azureProfile.json",
        "$env:USERPROFILE\.azure\msal_token_cache.json",
        "$env:USERPROFILE\.azure\msal_http_cache.json",
        "$env:USERPROFILE\.config\gcloud\credentials.db",
        "$env:USERPROFILE\.config\gcloud\legacy_credentials",
        "$env:APPDATA\gcloud\credentials.db",
        "$env:USERPROFILE\.kube\config",
        "$env:USERPROFILE\.kube\cache"
    ) | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M19 Cloud" }
    # 包管理器
    @(
        "$env:USERPROFILE\.npmrc",
        "$env:USERPROFILE\.yarnrc",
        "$env:USERPROFILE\.yarnrc.yml",
        "$env:APPDATA\npm\.npmrc",
        "$env:USERPROFILE\.pypirc",
        "$env:APPDATA\pip\pip.ini",
        "$env:LOCALAPPDATA\pip\pip.conf",
        "$env:USERPROFILE\.nuget\NuGet\NuGet.Config",
        "$env:APPDATA\NuGet\NuGet.Config"
    ) | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M19 PkgMgr" }
    # 编辑器配置（Vim/Emacs/Sublime）
    @(
        "$env:USERPROFILE\.vimrc",
        "$env:USERPROFILE\.vim",
        "$env:USERPROFILE\.config\nvim",
        "$env:USERPROFILE\.emacs",
        "$env:USERPROFILE\.emacs.d",
        "$env:APPDATA\Sublime Text",
        "$env:APPDATA\Sublime Text 3"
    ) | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M19 Editor" }
    # 容器/虚拟化配置（含 VM 配置）
    @(
        "$env:USERPROFILE\.docker",
        "$env:USERPROFILE\.config\containers",
        "$env:USERPROFILE\.minikube",
        "$env:USERPROFILE\.VirtualBox",
        "$env:APPDATA\VMware"
    ) | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M19 VM" }
    # Android 开发（含签名 keystore！注意：.gradle\caches 与 daemon 是构建产物，不含凭证，不再删除）
    Stop-ProcessAndWait -ProcessNames @("studio64", "android") -TimeoutSeconds 8 | Out-Null
    @(
        "$env:USERPROFILE\.android",
        "$env:USERPROFILE\.gradle\gradle.properties"
    ) | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M19 Android" }
    # Java/Maven（注意：.m2\repository 是构建产物缓存，不含凭证，保留；仅删 settings.xml 与 .java\.userPrefs）
    @(
        "$env:USERPROFILE\.m2\settings.xml",
        "$env:USERPROFILE\.java\.userPrefs"
    ) | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M19 Maven" }
    # Rust / Cargo（crates.io token）
    @(
        "$env:USERPROFILE\.cargo\credentials",
        "$env:USERPROFILE\.cargo\credentials.toml"
    ) | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M19 Cargo" }
    # Helm（仓库凭据）
    @("$env:APPDATA\helm\repositories.yaml", "$env:APPDATA\helm\registry.json") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M19 Helm" }
    # Terraform（Cloud token）
    @("$env:USERPROFILE\.terraform.d\credentials.tfrc.json", "$env:USERPROFILE\.terraform.d\terraform.rc") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M19 Terraform" }
    # Vagrant（boxes + insecure key）
    Remove-PathSafe -Path "$env:USERPROFILE\.vagrant.d" -Stage "M19 Vagrant"
    # Conda / Jupyter（可能含 token）
    @(
        "$env:USERPROFILE\.condarc",
        "$env:USERPROFILE\.continuum",
        "$env:USERPROFILE\.jupyter\jupyter_notebook_config.json",
        "$env:USERPROFILE\.jupyter\jupyter_lab_config.py",
        "$env:USERPROFILE\.jupyter\nbconfig"
    ) | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M19 Conda" }
    # Go telemetry / Go env
    @("$env:USERPROFILE\.config\go\telemetry", "$env:APPDATA\go-env") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M19 Go" }
    # Postman / Insomnia（API 测试工具 token）
    Stop-ProcessAndWait -ProcessNames @("Postman") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\Postman", "$env:LOCALAPPDATA\Postman") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M19 Postman" }
    Stop-ProcessAndWait -ProcessNames @("Insomnia") -TimeoutSeconds 8 | Out-Null
    @("$env:APPDATA\Insomnia", "$env:LOCALAPPDATA\Insomnia") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M19 Insomnia" }
    # Hugging Face / OpenAI token
    @("$env:USERPROFILE\.cache\huggingface\token", "$env:USERPROFILE\.openai") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M19 AI" }
    Write-Log "[M19] 完成" "Success"
}

# ---------- M20: 微软账户 + 凭据管理器 + DPAPI + 系统日志 ----------
# 重置单个当前用户 Appx：删除前保存 AppxManifest.xml 副本，移除后用清单重新注册。
# 返回 @{ Status = planned|skipped|registered|removal-failed|register-failed; Message; UsedManifest }
function Reset-WipeAppxPackage {
    param(
        $App,
        [string]$StagingRoot,
        [switch]$TestMode
    )
    $result = [pscustomobject]@{ Status = 'skipped'; Message = ''; UsedManifest = $null }
    if (-not $App) {
        $result.Message = 'Appx 对象为空'
        return $result
    }
    $installLocation = [string]$App.InstallLocation
    $sourceManifest = $null
    if ($installLocation) { $sourceManifest = Join-Path $installLocation 'AppxManifest.xml' }
    if (-not $sourceManifest -or -not (Test-Path -LiteralPath $sourceManifest)) {
        $result.Message = 'AppxManifest.xml 不可读'
        return $result
    }
    if ($TestMode) {
        $result.Status = 'planned'
        $result.Message = $sourceManifest
        return $result
    }
    # fail-closed：删除前必须确认清单副本已成功落盘。若无法保存，
    # Remove-AppxPackage 可能连安装目录一起删除，导致该包再也无法重注册。
    if ([string]::IsNullOrWhiteSpace($StagingRoot)) {
        $result.Status = 'manifest-unavailable'
        $result.Message = '没有可用的清单暂存目录，已放弃删除（fail-closed）'
        return $result
    }
    $savedManifest = $null
    $stageError = $null
    try {
        $packageStage = Join-Path $StagingRoot ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $packageStage -Force -ErrorAction Stop | Out-Null
        $savedManifest = Join-Path $packageStage 'AppxManifest.xml'
        Copy-Item -LiteralPath $sourceManifest -Destination $savedManifest -Force -ErrorAction Stop
        if ((Get-Item -LiteralPath $savedManifest -Force -ErrorAction Stop).Length -le 0) {
            throw '保存的 AppxManifest.xml 为空'
        }
    } catch {
        $stageError = $_.Exception.Message
        $savedManifest = $null
    }
    if (-not $savedManifest -or -not (Test-Path -LiteralPath $savedManifest)) {
        $result.Status = 'manifest-unavailable'
        $result.Message = "删除前保存 AppxManifest.xml 失败，已放弃删除（fail-closed）: $stageError"
        return $result
    }
    try {
        Remove-AppxPackage -Package $App.PackageFullName -ErrorAction Stop
    } catch {
        $result.Status = 'removal-failed'
        $result.Message = $_.Exception.Message
        return $result
    }
    # 重注册只能用清单：优先仍存在的原安装目录清单，否则用删除前保存的副本
    $registerManifest = $null
    if ($installLocation) {
        $currentManifest = Join-Path $installLocation 'AppxManifest.xml'
        if (Test-Path -LiteralPath $currentManifest) { $registerManifest = $currentManifest }
    }
    if (-not $registerManifest -and $savedManifest -and (Test-Path -LiteralPath $savedManifest)) {
        $registerManifest = $savedManifest
    }
    $registerError = $null
    if (-not $registerManifest) {
        $registerError = '删除后找不到可用的 AppxManifest.xml（原安装目录与删除前保存的清单副本均不可用）'
    } else {
        try {
            Add-AppxPackage -DisableDevelopmentMode -Register $registerManifest -ErrorAction Stop
        } catch {
            $registerError = $_.Exception.Message
        }
    }
    $verify = @(Get-AppxPackage -Name $App.Name -ErrorAction SilentlyContinue)
    if ($verify.Count -gt 0) {
        $result.Status = 'registered'
        $result.UsedManifest = $registerManifest
        return $result
    }
    $result.Status = 'register-failed'
    $result.UsedManifest = $registerManifest
    if ($registerError) { $result.Message = $registerError } else { $result.Message = '重新注册后仍未检测到该包' }
    return $result
}

function Invoke-M20MicrosoftUltimate {
    Write-Log "[M20] 终极清理：微软账户+凭据+DPAPI+日志..." "Step"
    # 1. OneDrive
    Write-Log "[M20.1] 断开 OneDrive..." "Step"
    if ($script:TestMode) {
        if (Get-Process -Name "OneDrive" -ErrorAction SilentlyContinue) {
            Write-Log "  [TEST] 将终止 OneDrive 相关进程（测试模式不执行）" -Level "Warning"
            Add-DryRunTarget -Target 'OneDrive' -Action 'StopProcess' -Status 'would-delete'
        } else {
            Add-DryRunTarget -Target 'OneDrive' -Action 'StopProcess' -Status 'skipped' -Detail 'not-running'
        }
    } elseif (Get-Process -Name "OneDrive" -ErrorAction SilentlyContinue) {
        $oneDriveStopped = Stop-ProcessAndWait -ProcessNames @("OneDrive", "OneDriveStandaloneUpdater", "FileCoAuth") -TimeoutSeconds 8
        if ($oneDriveStopped -eq $false) {
            # Stop-ProcessAndWait 已写入错误记录并计入 Failed，这里只补充上下文，避免重复计数
            Write-Log "  [WARN] OneDrive 相关进程未在超时内退出，后续删除可能失败" -Level "Warning"
        }
    }
    @("$env:USERPROFILE\OneDrive", "$env:LOCALAPPDATA\Microsoft\OneDrive\settings", "$env:APPDATA\Microsoft\OneDrive") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M20.1 OneDrive" }
    # 2. Office
    Write-Log "[M20.2] 清除 Office..." "Step"
    $officeProcs = @("WINWORD","EXCEL","POWERPNT","OUTLOOK","ONENOTE","MSACCESS","ONENOTEM")
    if ($script:TestMode) {
        Write-Log "  [TEST] 将关闭 Office 进程: $($officeProcs -join ', ')（测试模式不执行 CloseMainWindow）" -Level "Warning"
        if ($script:DryRun) {
            foreach ($procName in $officeProcs) {
                if (Get-Process -Name $procName -ErrorAction SilentlyContinue) {
                    Add-DryRunTarget -Target $procName -Action 'CloseProcessWindow' -Status 'would-delete'
                } else {
                    Add-DryRunTarget -Target $procName -Action 'CloseProcessWindow' -Status 'skipped' -Detail 'not-running'
                }
            }
        }
    } else {
        $runningOffice = @()
        foreach ($procName in $officeProcs) {
            # 过滤空值：Get-Process 在某些宿主/代理下可能返回单个 $null
            $procs = @(Get-Process -Name $procName -ErrorAction SilentlyContinue | Where-Object { $_ })
            if ($procs.Count -gt 0) {
                $runningOffice += $procName
                foreach ($proc in $procs) { $proc.CloseMainWindow() | Out-Null }
            }
        }
        # 只在确实有 Office 进程时才等待
        if ($runningOffice.Count -gt 0) { Start-Sleep -Seconds 2 }
        Stop-ProcessAndWait -ProcessNames @("WINWORD","EXCEL","POWERPNT","OUTLOOK","ONENOTE","MSACCESS") -TimeoutSeconds 8 | Out-Null
    }
    @("16.0", "15.0") | ForEach-Object { Remove-RegistryKey -Path "HKCU:\Software\Microsoft\Office\$_\Common\Identity" -Stage "M20.2 Office" }
    @("$env:LOCALAPPDATA\Microsoft\Office\16.0\Licensing", "$env:LOCALAPPDATA\Microsoft\Office\15.0\Licensing") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M20.2 Office" }
    # 3. AAD Broker
    Write-Log "[M20.3] 清除 AAD Broker..." "Step"
    @("$env:LOCALAPPDATA\Packages\Microsoft.AAD.BrokerPlugin*", "$env:LOCALAPPDATA\Packages\Microsoft.AccountsControl*") | ForEach-Object {
        Get-Item -Path $_ -ErrorAction SilentlyContinue | ForEach-Object { Remove-PathSafe -Path $_.FullName -Stage "M20.3 AAD" }
    }
    # 4. 预配应用（严格仅当前用户；-AllUsers 会让其他账户永久丢包，明确阻止）
    Write-Log "[M20.4] 重置预配应用（仅当前用户）..." "Step"
    if ($script:Options.AllUsers) {
        Write-Log "  [SKIP] 已阻止 Appx 的 -AllUsers 路径：带 -AllUsers 的 Remove-AppxPackage 后无法为其他账户重新注册" -Level "Warning"
        Add-DryRunTarget -Target 'Appx(-AllUsers)' -Action 'ResetAppx' -Status 'scope-excluded' -Detail 'blocked-by-design：会破坏其他账户包注册'
        Add-ErrorItem -Stage "M20.4 Appx" -Message "已阻止 -AllUsers 的 Appx 重置（会破坏其他账户的包注册）"
    }
    $userApps = @()
    try {
        # 只枚举当前用户（不传 -AllUsers），与真实运行保持一致
        # 显式排除 Microsoft.MicrosoftEdge.Stable：该包通常拒绝移除，且移除后无法可靠重注册
        $userApps = @(Get-AppxPackage -ErrorAction Stop | Where-Object { Test-AppxPackageTargeted -Name $_.Name })
    } catch {
        Add-ErrorItem -Stage "M20.4 Appx" -Message "枚举 Appx 失败: $($_.Exception.Message)"
    }
    if ($userApps.Count -eq 0) {
        Write-Log "  当前用户无可重置的预配应用" -Level "Info"
    }
    $appxStageRoot = $null
    $appxCanReset = $true
    try {
        if (-not $script:TestMode -and $userApps.Count -gt 0) {
            $appxStageRoot = Join-Path ([IO.Path]::GetTempPath()) ("PersonalDataWipe_appx_{0}" -f [guid]::NewGuid().ToString('N'))
            try {
                New-Item -ItemType Directory -Path $appxStageRoot -Force -ErrorAction Stop | Out-Null
            } catch {
                # fail-closed：无法保存清单就不删除任何包，避免包被移除后无法重注册
                $appxCanReset = $false
                $appxStageRoot = $null
                Write-Log "  [FAIL] 无法创建 Appx 清单暂存目录，本次跳过所有 Appx 重置（fail-closed）: $($_.Exception.Message)" -Level "Error"
                Add-ErrorItem -Stage "M20.4 Appx" -Message "无法创建清单暂存目录，已跳过 Appx 重置（fail-closed）: $($_.Exception.Message)"
            }
        }
        foreach ($app in @($userApps | Where-Object { $appxCanReset })) {
            if ($script:ProcessBlocked) {
                Add-WipeTargetResult -Path $app.Name -Unit 'appx' -Status 'blocked' -Stage "M20.4 Appx" `
                    -Action 'appx' -Reason '进程未退出，已跳过 Appx 重置（fail-closed）' -ErrorCode 'process-blocked' | Out-Null
                continue
            }
            $reset = Reset-WipeAppxPackage -App $app -StagingRoot $appxStageRoot -TestMode:$script:TestMode
            switch ($reset.Status) {
                'planned' {
                    Write-Log "  [TEST] 将重置（当前用户，删除前保存清单）: $($app.Name)" -Level "Warning"
                    Add-DryRunTarget -Target $app.Name -Action 'ResetAppx' -Status 'would-delete' -Detail 'current-user-only; manifest-saved'
                    $script:Stats.Planned++
                    Add-WipeTargetResult -Path $app.Name -Unit 'appx' -Status 'planned' -Stage "M20.4 Appx" `
                        -Reason 'current-user-only; manifest-saved' | Out-Null
                }
                'skipped' {
                    Write-Log "  [SKIP] $($app.Name)：$($reset.Message)，跳过重置" -Level "Info"
                    $script:Stats.Skipped++
                    Add-WipeTargetResult -Path $app.Name -Unit 'appx' -Status 'skipped' -Stage "M20.4 Appx" `
                        -Reason $reset.Message -ErrorCode 'manifest-unreadable' | Out-Null
                }
                'manifest-unavailable' {
                    Write-Log "  [FAIL] 未重置（清单不可用，fail-closed）: $($app.Name) - $($reset.Message)" -Level "Error"
                    Add-WipeTargetResult -Path $app.Name -Unit 'appx' -Status 'failed' -Stage "M20.4 Appx" `
                        -Action 'appx' -Reason $reset.Message -ErrorCode 'manifest-unavailable' | Out-Null
                }
                'registered' {
                    Write-Log "  已重置: $($app.Name)（用清单重新注册）" -Level "Success"
                    $script:Stats.Deleted++
                    Add-WipeTargetResult -Path $app.Name -Unit 'appx' -Status 'deleted' -Stage "M20.4 Appx" `
                        -Reason 'reset-and-registered' | Out-Null
                }
                'removal-failed' {
                    Write-Log "  [FAIL] 移除失败（包仍保留）: $($app.Name) - $($reset.Message)" -Level "Error"
                    Add-WipeTargetResult -Path $app.Name -Unit 'appx' -Status 'failed' -Stage "M20.4 Appx" `
                        -Action 'appx' -Reason $reset.Message -ErrorCode 'removal-failed' | Out-Null
                }
                default {
                    # register-failed：包已移除但重注册失败，必须显式报错并计入 Failed，不能静默丢包
                    Write-Log "  [FAIL] 已移除但重新注册失败: $($app.Name) - $($reset.Message)" -Level "Error"
                    Write-Log "         请在 Microsoft Store / winget 中重新安装该应用以恢复注册" -Level "Warning"
                    Add-WipeTargetResult -Path $app.Name -Unit 'appx' -Status 'failed' -Stage "M20.4 Appx" `
                        -Action 'appx' -Reason $reset.Message -ErrorCode 'register-failed' | Out-Null
                }
            }
        }
    } finally {
        if ($appxStageRoot -and (Test-Path -LiteralPath $appxStageRoot)) {
            try { Remove-TreeSafe -Path $appxStageRoot | Out-Null } catch { }
        }
    }
    # 5. 微软注册表（WAM 账户缓存）
    Write-Log "[M20.5] 清理微软账户注册表..." "Step"
    # WAM Token Broker 与 wlidsvc 服务会实时重建账户缓存，删除期间必须先停服务，否则删了也会被秒写回
    $wamServices = @("TokenBroker", "wlidsvc")
    $serviceSnapshots = @()
    $servicesStopped = $true
    if ($script:TestMode) {
        Write-Log "  [TEST] 将停止服务: $($wamServices -join ', ')（测试模式不执行）" -Level "Warning"
        $serviceStatus = if ($script:IsAdministrator) { 'would-delete' } else { 'requires-admin' }
        foreach ($serviceName in $wamServices) {
            Add-DryRunTarget -Target $serviceName -Action 'StopService' -Status $serviceStatus -Stage 'M20.5 Reg'
            Add-WipeTargetResult -Path $serviceName -Unit 'service' -Status $(if ($serviceStatus -eq 'requires-admin') { 'skipped' } else { 'planned' }) -Stage 'M20.5 Reg' `
                -Action 'service' -Reason $(if ($serviceStatus -eq 'requires-admin') { 'requires-admin' } else { 'test-mode' }) `
                -ErrorCode $(if ($serviceStatus -eq 'requires-admin') { 'requires-admin' } else { '' }) | Out-Null
        }
        if (-not $script:IsAdministrator) {
            Write-Log "  [TEST][NEEDS-ADMIN] 停止服务与写入 HKU 需要管理员权限，真实运行前请提权" -Level "Warning"
        }
        $hkuDefaultPath = 'HKU\.DEFAULT\Software\Microsoft\IdentityCRL'
        $hkuDefaultExists = $false
        try { $hkuDefaultExists = Test-Path -LiteralPath 'Registry::HKEY_USERS\.DEFAULT\Software\Microsoft\IdentityCRL' } catch { $hkuDefaultExists = $false }
        $hkuDefaultStatus = Get-WipeHkuDefaultStatus -AllUsers:([bool]$script:Options.AllUsers) `
            -Administrator:([bool]$script:IsAdministrator) -Exists:$hkuDefaultExists
        $hkuDefaultDetail = switch ($hkuDefaultStatus) {
            'scope-excluded' { '需 -AllUsers' }
            'skipped'        { 'not-found' }
            'requires-admin' { '需要管理员权限' }
            default          { '' }
        }
        Add-DryRunTarget -Target $hkuDefaultPath -Action 'DeleteRegistryKey' -Status $hkuDefaultStatus -Detail $hkuDefaultDetail -Stage 'M20.5 Reg'
        Add-WipeTargetResult -Path $hkuDefaultPath -Unit 'registry-key' -Status $(if ($hkuDefaultStatus -eq 'requires-admin') { 'skipped' } else { 'planned' }) -Stage 'M20.5 Reg' `
            -Action 'delete-registry' -Reason $(if ($hkuDefaultStatus -eq 'requires-admin') { 'requires-admin' } else { 'test-mode' }) `
            -ErrorCode $(if ($hkuDefaultStatus -eq 'requires-admin') { 'requires-admin' } else { '' }) | Out-Null
        # IE Main\Identity：真实运行走 Remove-ItemProperty，测试/计划模式必须出现在同一目标集合里
        $ieMainPath = 'HKCU:\Software\Microsoft\Internet Explorer\Main'
        $ieIdentityPath = "$ieMainPath\Identity"
        $ieMainExists = $false
        try { $ieMainExists = Test-Path -LiteralPath $ieMainPath } catch { $ieMainExists = $false }
        $ieStatus = if ($ieMainExists) { 'would-delete' } else { 'skipped' }
        $ieDetail = if ($ieMainExists) { '' } else { 'not-found' }
        Add-DryRunTarget -Target $ieIdentityPath -Action 'DeleteRegistryValue' -Status $ieStatus -Detail $ieDetail -Stage 'M20.5 Reg'
        Add-WipeTargetResult -Path $ieIdentityPath -Unit 'registry-value' -Stage 'M20.5 Reg' -Action 'registry-value' `
            -Status $(if ($ieMainExists) { 'planned' } else { 'not-found' }) -Reason $(if ($ieMainExists) { 'test-mode' } else { 'not-found' }) `
            -ErrorCode $(if ($ieMainExists) { '' } else { 'not-found' }) | Out-Null
        # 测试模式同样做只读枚举，保证测试目标集与真实运行一致
        try {
            $sidPaths = @(Get-ChildItem "Registry::HKEY_USERS" -ErrorAction Stop |
                Where-Object { $_.PSChildName -match "^S-1-5-21-" })
            if ($sidPaths.Count -eq 0) {
                Write-Log "  [TEST] HKU 下未枚举到 S-1-5-21-* 配置单元（其他用户需已登录才加载）" -Level "Warning"
            }
            foreach ($sidPath in $sidPaths) {
                $isCurrent = ($script:CurrentUserSid -and $sidPath.PSChildName -eq $script:CurrentUserSid)
                $identityPath = "$($sidPath.PSPath)\Software\Microsoft\IdentityCRL"
                if ($isCurrent) {
                    Write-Log "  [TEST][REGFOUND] $identityPath（当前用户）" -Level "Warning"
                    Add-DryRunTarget -Target $identityPath -Action 'DeleteRegistryKey' -Status 'would-delete' -Stage 'M20.5 HKU'
                } elseif ($script:Options.AllUsers) {
                    Write-Log "  [TEST][REGFOUND] $identityPath" -Level "Warning"
                    $otherUserStatus = if ($script:IsAdministrator) { 'would-delete' } else { 'requires-admin' }
                    Add-DryRunTarget -Target $identityPath -Action 'DeleteRegistryKey' -Status $otherUserStatus -Stage 'M20.5 HKU'
                } else {
                    Write-Log "  [TEST][SCOPE] 其他用户 $($sidPath.PSChildName) 的 IdentityCRL（需 -AllUsers）" -Level "Warning"
                    Add-DryRunTarget -Target $identityPath -Action 'DeleteRegistryKey' -Status 'scope-excluded' -Detail '需 -AllUsers' -Stage 'M20.5 HKU'
                }
                $script:Stats.Planned++
                Add-WipeTargetResult -Path $identityPath -Unit 'registry-key' -Status 'planned' -Stage 'M20.5 HKU' `
                    -Action 'delete-registry' -Reason 'test-mode' | Out-Null
            }
        } catch {
            Add-ErrorItem -Stage "M20.5 Reg" -Message "测试模式枚举 HKU 失败: $($_.Exception.Message)"
        }
    } else {
        # 停服务前记录原始状态，finally 按快照恢复（原本已停止的服务不会被启动）
        $serviceSnapshots = @(Stop-ServiceTracked -Names $wamServices)
        if ($wamServices.Count -gt 0) { Start-Sleep -Milliseconds 800 }
        $notStopped = @(Test-ServiceStopped -Names $wamServices)
        if ($notStopped.Count -gt 0) {
            $servicesStopped = $false
            Write-Log "  [ERROR] 服务未停止: $($notStopped -join ', ')；WAM 会实时重建账户缓存，本次跳过相关注册表删除" -Level "Error"
        }
    }
    # 删除过程用 try/finally 包裹：异常时也会按快照恢复 WAM 服务，避免系统登录功能遗留瘫痪
    try {
        if (-not $script:TestMode -and -not $servicesStopped) {
            Write-Log "  [SKIP] 服务未停止，跳过 M20.5 注册表删除（避免假成功）" -Level "Warning"
        } elseif (-not $script:TestMode) {
            # IdentityStore 含 Cache/Privileged 子键（账户列表缓存）；ProtectedStorage 为账户映射；IdentityCRL 为登录态
            @(
                "HKCU:\Software\Microsoft\IdentityCRL",
                "HKCU:\Software\Microsoft\IdentityStore",
                "HKCU:\Software\Microsoft\Windows\CurrentVersion\ProtectedStorage"
            ) | ForEach-Object { Remove-RegistryKey -Path $_ -Stage "M20.5 Reg" }
            # IE Main\Identity 通常是 DWORD 值而非子键，Test-Path 对值返回 false 会静默跳过，需用 Remove-ItemProperty
            $ieMainPath = "HKCU:\Software\Microsoft\Internet Explorer\Main"
            $ieIdentityPath = "$ieMainPath\Identity"
            if ($script:ProcessBlocked) {
                Add-WipeTargetResult -Path $ieIdentityPath -Unit 'registry-value' -Status 'blocked' -Stage "M20.5 Reg" `
                    -Action 'registry-value' -Reason '进程未退出，已跳过删除（fail-closed）' -ErrorCode 'process-blocked' | Out-Null
            } elseif (Test-Path -LiteralPath $ieMainPath) {
                try {
                    Remove-ItemProperty -Path $ieMainPath -Name "Identity" -ErrorAction Stop
                    Write-Log "  [REGDELVAL] $ieMainPath\Identity" -Level "Success"
                    $script:Stats.Deleted++
                    Add-WipeTargetResult -Path $ieIdentityPath -Unit 'registry-value' -Status 'deleted' -Stage "M20.5 Reg" `
                        -Action 'registry-value' -Reason 'deleted' | Out-Null
                } catch {
                    Write-Log "  [REGVALSKIP] $ieMainPath\Identity 不存在或无法删除" -Level "Info"
                    $script:Stats.Skipped++
                    Add-WipeTargetResult -Path $ieIdentityPath -Unit 'registry-value' -Status 'not-found' -Stage "M20.5 Reg" `
                        -Action 'registry-value' -Reason 'identity-value-not-found' -ErrorCode 'not-found' | Out-Null
                }
            } else {
                Add-WipeTargetResult -Path $ieIdentityPath -Unit 'registry-value' -Status 'not-found' -Stage "M20.5 Reg" `
                    -Action 'registry-value' -Reason 'ie-main-not-found' -ErrorCode 'not-found' | Out-Null
            }
            # HKU\.DEFAULT 属于机器级默认配置单元，默认不处理
            if (-not $script:Options.AllUsers) {
                Write-Log "  [SCOPE] 跳过 HKU\.DEFAULT 的 IdentityCRL（需 -AllUsers）" -Level "Warning"
            } else {
                $hkuDefaultRegPath = 'HKU\.DEFAULT\Software\Microsoft\IdentityCRL'
                $hkuDefaultExists = $false
                if (-not $script:IsAdministrator) {
                    Write-Log "  [ADMIN] $hkuDefaultRegPath 需要管理员权限，已跳过（未删除）" -Level "Warning"
                    Add-ErrorItem -Stage "M20.5 Reg" -Message "HKU\.DEFAULT IdentityCRL 需要管理员权限，未删除"
                } else {
                    try { $hkuDefaultExists = Test-Path -LiteralPath 'Registry::HKEY_USERS\.DEFAULT\Software\Microsoft\IdentityCRL' } catch { $hkuDefaultExists = $false }
                    if (-not $hkuDefaultExists) {
                        Write-Log "  [SKIP] $hkuDefaultRegPath 不存在" -Level "Info"
                        $script:Stats.Skipped++
                    } else {
                        $regResult = Invoke-NativeCommand -FilePath "reg.exe" -Arguments @("delete", $hkuDefaultRegPath, "/f") -SuccessExitCodes @(0, 1)
                        if ($regResult.Code -eq 0) {
                            Write-Log "  [REGDEL] $hkuDefaultRegPath" -Level "Success"
                            $script:Stats.Deleted++
                            Add-WipeTargetResult -Path $hkuDefaultRegPath -Unit 'registry-key' -Status 'deleted' -Stage "M20.5 Reg" `
                                -Reason 'deleted' | Out-Null
                        } elseif ($regResult.Code -eq 1) {
                            Write-Log "  [SKIP] $hkuDefaultRegPath 不存在（reg 退出码 1）" -Level "Info"
                            $script:Stats.Skipped++
                            Add-WipeTargetResult -Path $hkuDefaultRegPath -Unit 'registry-key' -Status 'not-found' -Stage "M20.5 Reg" `
                                -Reason 'reg-exit-1-not-found' -ErrorCode 'not-found' | Out-Null
                        } else {
                            Add-ErrorItem -Stage "M20.5 Reg" -Message "HKU\.DEFAULT IdentityCRL: reg 退出码 $($regResult.Code)"
                            Add-WipeTargetResult -Path $hkuDefaultRegPath -Unit 'registry-key' -Status 'failed' -Stage "M20.5 Reg" `
                                -Reason ('reg.exe 退出码 {0}' -f $regResult.Code) -ErrorCode 'command-failed' | Out-Null
                        }
                    }
                }
            }
            try {
                $sidPaths = @(Get-ChildItem "Registry::HKEY_USERS" -ErrorAction Stop |
                    Where-Object { $_.PSChildName -match "^S-1-5-21-" })
                foreach ($sidPath in $sidPaths) {
                    $identityCRLPath = Join-Path $sidPath.PSPath "Software\Microsoft\IdentityCRL"
                    if ($script:CurrentUserSid -and $sidPath.PSChildName -eq $script:CurrentUserSid) {
                        Remove-RegistryKey -Path $identityCRLPath -Stage "M20.5 HKU"
                    } elseif ($script:Options.AllUsers) {
                        Remove-RegistryKey -Path $identityCRLPath -Stage "M20.5 HKU"
                    } else {
                        Write-Log "  [SCOPE] 跳过其他用户 IdentityCRL（需 -AllUsers）: $($sidPath.PSChildName)" -Level "Warning"
                        $script:Stats.Skipped++
                    }
                }
            } catch { Add-ErrorItem -Stage "M20.5 Reg" -Message "HKU 清理: $($_.Exception.Message)" }
        }
    } finally {
        if (-not $script:TestMode -and $serviceSnapshots.Count -gt 0) {
            Restore-ServiceState -Snapshots $serviceSnapshots
        }
    }
    # 6. 凭据管理器全清
    Write-Log "[M20.6] 清空凭据管理器..." "Step"
    # cmdkey.exe 是原生程序：统一经 Invoke-NativeCommand 复位并校验退出码
    $credListResult = Invoke-NativeCommand -FilePath "cmdkey.exe" -Arguments @("/list")
    $credTargets = @()
    foreach ($line in @($credListResult.Output)) {
        $text = "$line"
        if ($text -match '^\s*(Target|目标)\s*:\s*(.+)$') {
            $target = $Matches[2].Trim()
            if ($target) { $credTargets += $target }
        }
    }
    if ($credTargets.Count -eq 0) {
        Write-Log "  未解析到凭据条目（若系统语言非中英文，请人工核对 cmdkey /list）" -Level "Warning"
        $script:Stats.Skipped++
    }
    if ($script:TestMode) {
        Write-Log "  [TEST] 将清空凭据管理器（约 $($credTargets.Count) 条，Target 已脱敏，测试模式不执行删除）" -Level "Warning"
        $credStatus = if ($credTargets.Count -gt 0) { 'would-delete' } else { 'skipped' }
        Add-DryRunTarget -Target '<CREDENTIAL_TARGETS>' -Action 'DeleteCredential' -Status $credStatus -Detail ("{0} 条（Target 已脱敏）" -f $credTargets.Count)
        $script:Stats.Planned += $credTargets.Count
    } else {
        $credIndex = 0
        foreach ($target in $credTargets) {
            $credIndex++
            $deleteResult = Invoke-NativeCommand -FilePath "cmdkey.exe" -Arguments @("/delete:$target") `
                -Record -RecordUnit 'credential' -RecordPath ('<CREDENTIAL_TARGETS>#{0}' -f $credIndex) -RecordStage "M20.6 Cred"
            if ($deleteResult.Ok) {
                Write-Log "  已删除凭据条目 #$credIndex（Target 已脱敏）"
                $script:Stats.Deleted++
            } else {
                Write-Log "  [FAIL] 凭据条目 #$credIndex 删除失败（Target 已脱敏，退出码 $($deleteResult.Code)）" -Level "Error"
            }
        }
    }
    # PasswordVault（WinRT 类型在 Win10+ 自动加载，无需 Add-Type）
    # 注意：RetrieveAll 只读安全，但 Remove 会真实删除凭据，测试模式必须跳过 Remove
    try {
        $vaultType = [Windows.Security.Credentials.PasswordVault, Windows.Security.Credentials, ContentType = WindowsRuntime]
        $vault = [Activator]::CreateInstance($vaultType)
        $all = @($vault.RetrieveAll())
        if ($script:TestMode) {
            Write-Log "  [TEST] 将清空 PasswordVault（$($all.Count) 条）" -Level "Warning"
            $vaultStatus = if ($all.Count -gt 0) { 'would-delete' } else { 'skipped' }
            Add-DryRunTarget -Target '<PASSWORDVAULT>' -Action 'ClearPasswordVault' -Status $vaultStatus -Detail ("{0} 条" -f $all.Count) -Stage 'M20.6 Vault'
            Add-WipeTargetResult -Path '<PASSWORDVAULT>' -Unit 'vault' -Status $(if ($all.Count -gt 0) { 'planned' } else { 'not-found' }) `
                -Stage 'M20.6 Vault' -Action 'vault' -Reason $(if ($all.Count -gt 0) { 'test-mode' } else { 'empty' }) `
                -ErrorCode $(if ($all.Count -gt 0) { '' } else { 'not-found' }) | Out-Null
        } elseif ($script:ProcessBlocked) {
            Write-Log "  [BLOCKED] 进程未退出，跳过 PasswordVault 清理（fail-closed）" -Level "Warning"
            Add-WipeTargetResult -Path '<PASSWORDVAULT>' -Unit 'vault' -Status 'blocked' -Stage 'M20.6 Vault' `
                -Action 'vault' -Reason '进程未退出，已跳过删除（fail-closed）' -ErrorCode 'process-blocked' | Out-Null
        } elseif ($all.Count -gt 0) {
            $removed = 0
            $failed = 0
            foreach ($c in $all) {
                try { $vault.Remove($c); $removed++ } catch { $failed++ }
            }
            if ($failed -gt 0) {
                Write-Log "  [FAIL] PasswordVault 清理未完成（成功 $removed / 失败 $failed）" -Level "Error"
                Add-WipeTargetResult -Path '<PASSWORDVAULT>' -Unit 'vault' -Status 'failed' -Stage 'M20.6 Vault' `
                    -Action 'vault' -Reason ("cleared:{0}; failed:{1}" -f $removed, $failed) -ErrorCode 'vault-clear-failed' | Out-Null
            } else {
                Write-Log "  PasswordVault 已清空（$removed 条）"
                Add-WipeTargetResult -Path '<PASSWORDVAULT>' -Unit 'vault' -Status 'deleted' -Stage 'M20.6 Vault' `
                    -Action 'vault' -Reason ("cleared:{0}" -f $removed) | Out-Null
            }
        } else {
            Write-Log "  PasswordVault 无凭据"
            Add-WipeTargetResult -Path '<PASSWORDVAULT>' -Unit 'vault' -Status 'not-found' -Stage 'M20.6 Vault' `
                -Action 'vault' -Reason 'empty' -ErrorCode 'not-found' | Out-Null
        }
    } catch {
        Write-Log "  PasswordVault 不可用，跳过: $($_.Exception.Message)" -Level "Warning"
        Add-DryRunTarget -Target '<PASSWORDVAULT>' -Action 'ClearPasswordVault' -Status 'skipped' -Detail 'vault-unavailable' -Stage 'M20.6 Vault'
        Add-WipeTargetResult -Path '<PASSWORDVAULT>' -Unit 'vault' -Status 'skipped' -Stage 'M20.6 Vault' `
            -Action 'vault' -Reason ("unavailable: " + $_.Exception.Message) -ErrorCode 'vault-unavailable' | Out-Null
    }
    # 7. DPAPI Master Key（仅当前用户 SID 的容器，保留 S-1-5-18 等其他容器）
    Write-Log "[M20.7] 删除当前用户 DPAPI Master Key..." "Step"
    $protectPath = "$env:APPDATA\Microsoft\Protect"
    if (Test-Path -LiteralPath $protectPath) {
        if ($script:CurrentUserSid) {
            Remove-PathSafe -Path (Join-Path $protectPath $script:CurrentUserSid) -Stage "M20.7 DPAPI"
        } else {
            Write-Log "  [SKIP] 无法确定当前用户 SID，跳过 DPAPI 主密钥删除" -Level "Warning"
            $script:Stats.Skipped++
        }
    }
    Remove-PathSafe -Path "$env:LOCALAPPDATA\Microsoft\Credentials" -Stage "M20.7 CredRoam"
    Remove-PathSafe -Path "$env:APPDATA\Microsoft\Credentials" -Stage "M20.7 CredRoam"
    @("$env:LOCALAPPDATA\Low\Microsoft\CryptnetUrlCache", "$env:LOCALAPPDATA\Microsoft\CryptnetUrlCache") | ForEach-Object { Remove-PathSafe -Path $_ -Stage "M20.7 CryptNet" }
    # Windows Hello
    Remove-PathSafe -Path "$env:LOCALAPPDATA\Microsoft\Windows\WinBio" -Stage "M20.7 WinHello"
    Remove-PathSafe -Path "$env:LOCALAPPDATA\Microsoft\Windows\AccountPictures" -Stage "M20.7 WinHello"
    # NGC：与 M20.5 一致——停服务前记录原状态，校验确实停止后再删容器，结束后按原状态恢复
    try {
        $ngcPath = "$env:LOCALAPPDATA\Microsoft\Ngc"
        if (Test-Path -LiteralPath $ngcPath) {
            if ($script:TestMode) {
                Write-Log "  [TEST] 将停止 NgcSvc 并删除 NGC 容器" -Level "Warning"
                $ngcStatus = if ($script:IsAdministrator) { 'would-delete' } else { 'requires-admin' }
                Add-DryRunTarget -Target 'NgcSvc' -Action 'StopService' -Status $ngcStatus -Stage 'M20.7 NGC'
                Add-WipeTargetResult -Path 'NgcSvc' -Unit 'service' -Status $(if ($ngcStatus -eq 'requires-admin') { 'skipped' } else { 'planned' }) -Stage 'M20.7 NGC' `
                    -Action 'service' -Reason $(if ($ngcStatus -eq 'requires-admin') { 'requires-admin' } else { 'test-mode' }) `
                    -ErrorCode $(if ($ngcStatus -eq 'requires-admin') { 'requires-admin' } else { '' }) | Out-Null
                Add-DryRunTarget -Target $ngcPath -Action 'DeletePath' -Status $ngcStatus -Detail 'NGC 容器' -Stage 'M20.7 NGC'
            } else {
                $ngcSnapshots = @(Stop-ServiceTracked -Names @('NgcSvc') -Stage 'M20.7 NGC')
                try {
                    $ngcNotStopped = @(Test-ServiceStopped -Names @('NgcSvc'))
                    if ($ngcNotStopped.Count -gt 0) {
                        Write-Log "  [ERROR] NgcSvc 未停止，已跳过 NGC 容器删除（避免删了又被重建）" -Level "Error"
                    } else {
                        Remove-PathSafe -Path $ngcPath -Stage "M20.7 NGC"
                    }
                } finally {
                    # 原本 Stopped/Disabled 的服务不会被启动
                    Restore-ServiceState -Snapshots $ngcSnapshots -Stage 'M20.7 NGC'
                }
            }
        }
    } catch { Add-ErrorItem -Stage "M20.7 NGC" -Message $_.Exception.Message }
    # 事件日志（M20.8）已抽为收尾步骤：在所有模块与可选擦除之后执行，
    # 避免清理后又被 M21 / cipher / vssadmin 写入新事件。
    Write-Log "[M20] 完成" "Success"
}

# ---------- 收尾：系统事件日志（必须在所有模块与可选步骤之后）----------
# 事件日志清除动作本身会写入 1102/104 事件，属已知限制。
function Invoke-WipeEventLogCleanup {
    Write-Log "[M20.8] 清理系统事件日志（收尾步骤）..." "Step"
    $logs = @("Application", "Security", "System", "Setup", "ForwardedEvents", "Microsoft-Windows-PowerShell/Operational", "Microsoft-Windows-TerminalServices-LocalSessionManager/Operational", "Microsoft-Windows-TerminalServices-RemoteConnectionManager/Operational", "Windows PowerShell")
    if ($script:TestMode) {
        Write-Log "  [TEST] 将清理系统事件日志（测试模式不执行）" -Level "Warning"
        if (-not $script:IsAdministrator) {
            Write-Log "  [TEST][NEEDS-ADMIN] 清理事件日志需要管理员权限" -Level "Warning"
        }
        $eventLogStatus = if ($script:IsAdministrator) { 'would-delete' } else { 'requires-admin' }
        foreach ($logName in $logs) {
            Add-DryRunTarget -Target $logName -Action 'ClearEventLog' -Status $eventLogStatus -Stage 'M20.8 EventLog'
            $script:Stats.Planned++
            Add-WipeTargetResult -Path $logName -Unit 'event-log' -Status $(if ($eventLogStatus -eq 'requires-admin') { 'skipped' } else { 'planned' }) -Stage 'M20.8 EventLog' `
                -Action 'event-log' -Reason $(if ($eventLogStatus -eq 'requires-admin') { 'requires-admin' } else { 'test-mode' }) `
                -ErrorCode $(if ($eventLogStatus -eq 'requires-admin') { 'requires-admin' } else { '' }) | Out-Null
        }
        return
    }
    foreach ($logName in $logs) {
        # WevtUtil 是原生程序：Invoke-NativeCommand 会先复位再读取 $LASTEXITCODE
        $clearResult = Invoke-NativeCommand -FilePath "wevtutil.exe" -Arguments @("cl", $logName)
        if ($clearResult.Ok) {
            Write-Log "  已清空 $logName"
            $script:Stats.Deleted++
            Add-WipeTargetResult -Path $logName -Unit 'event-log' -Status 'deleted' -Stage 'M20.8 EventLog' `
                -Action 'event-log' -Reason 'cleared' | Out-Null
        } else {
            Write-Log "  [FAIL] 清空 $logName 失败（退出码 $($clearResult.Code)）" -Level "Error"
            Add-WipeTargetResult -Path $logName -Unit 'event-log' -Status 'failed' -Stage 'M20.8 EventLog' `
                -Action 'event-log' -Reason ('wevtutil 退出码 {0}' -f $clearResult.Code) -ErrorCode 'event-log-clear-failed' | Out-Null
        }
    }
    # 额外枚举（限制数量避免耗时过长）：跳过已清理的固定日志，失败计入统计
    try {
        $listResult = Invoke-NativeCommand -FilePath "wevtutil.exe" -Arguments @("el")
        $extraLogs = @($listResult.Output | Where-Object {
            $name = "$_"
            $name -match "^(Microsoft-Windows|Security|System|Application)" -and
            $name -notmatch "/Debug$" -and
            ($logs -notcontains $name)
        } | Select-Object -Unique)
        $cleared = 0
        $failed = 0
        $maxExtra = 200
        $notCleared = @()
        foreach ($log in $extraLogs) {
            if ($cleared -ge $maxExtra) {
                $notCleared += "$log"
                Add-WipeTargetResult -Path "$log" -Unit 'event-log' -Status 'skipped' -Stage 'M20.8 ExtraLogs' `
                    -Action 'event-log' -Reason ('extra-log-limit:' + $maxExtra) -ErrorCode 'extra-log-limit' | Out-Null
                continue
            }
            $extraResult = Invoke-NativeCommand -FilePath "wevtutil.exe" -Arguments @("cl", "$log")
            if ($extraResult.Ok) {
                $cleared++
                $script:Stats.Deleted++
                Add-WipeTargetResult -Path "$log" -Unit 'event-log' -Status 'deleted' -Stage 'M20.8 ExtraLogs' `
                    -Action 'event-log' -Reason 'cleared' | Out-Null
            } else {
                $failed++
                Write-Log "  [FAIL] 额外日志 $log 清理失败（退出码 $($extraResult.Code)）" -Level "Error"
                Add-WipeTargetResult -Path "$log" -Unit 'event-log' -Status 'failed' -Stage 'M20.8 ExtraLogs' `
                    -Action 'event-log' -Reason ('wevtutil 退出码 {0}' -f $extraResult.Code) -ErrorCode 'event-log-clear-failed' | Out-Null
            }
        }
        Write-Log "  额外清理 $cleared 个运营日志（失败 $failed）"
        if ($notCleared.Count -gt 0) {
            Write-Log "  达到上限 $maxExtra，未清理日志 $($notCleared.Count) 个（已按 skipped 写入结果）" -Level "Warning"
        }
    } catch { Add-ErrorItem -Stage "M20.8 ExtraLogs" -Message $_.Exception.Message }
}

# ---------- M21: WSL 发行版内个人数据 ----------
function Invoke-M21WSL {
    Write-Log "[M21] 清理 WSL 发行版内个人数据..." "Step"
    # 检查 WSL 是否安装
    $wslExe = Get-Command wsl.exe -ErrorAction SilentlyContinue
    if (-not $wslExe) {
        Write-Log "  WSL 未安装，跳过"
        $script:Stats.Skipped++
        Add-WipeTargetResult -Path '<WSL>' -Unit 'wsl' -Status 'skipped' -Stage 'M21' `
            -Action 'wsl' -Reason 'wsl-not-installed' -ErrorCode 'not-installed' | Out-Null
        return
    }
    # 枚举发行版：优先读注册表（只读，不启动发行版）
    $distros = @()
    $lxssRoot = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss"
    try {
        if (Test-Path -LiteralPath $lxssRoot) {
            $distros = @(Get-ChildItem -LiteralPath $lxssRoot -ErrorAction SilentlyContinue | ForEach-Object {
                $props = Get-ItemProperty -LiteralPath $_.PSPath -Name "DistributionName" -ErrorAction SilentlyContinue
                if ($props) { $props.DistributionName }
            } | Where-Object { $_ })
        }
    } catch { }
    if ($distros.Count -eq 0) {
        if ($script:TestMode) {
            # 测试 / 计划模式不调用 wsl（即使 --list 也可能触发 LxssManager），避免任何副作用
            Write-Log "  [TEST] 注册表未枚举到 WSL 发行版；测试模式不调用 wsl.exe --list" -Level "Warning"
            Add-DryRunTarget -Target 'wsl-distributions' -Action 'EnumerateWSL' -Status 'skipped' -Detail 'registry-empty-and-readonly-mode'
        } else {
            # 回退：解析 wsl --list --quiet（UTF-16LE 输出，含 NUL 字符）
            $listResult = Invoke-NativeCommand -FilePath "wsl.exe" -Arguments @("--list", "--quiet")
            if ($listResult.Ok) {
                $distros = @($listResult.Output | ForEach-Object {
                    ($_ -replace "`0", '' -replace "\uFEFF", '').Trim()
                } | Where-Object { $_ -and $_.Length -gt 0 -and $_ -notmatch '^(NAME|名称)' -and $_ -notmatch 'distribution|发行版' })
            } else {
                Add-ErrorItem -Stage "M21" -Message "枚举 WSL 发行版失败（wsl --list 退出码 $($listResult.Code)）"
            }
        }
    }

    if ($distros.Count -eq 0) {
        Write-Log "  无 WSL 发行版，跳过"
        $script:Stats.Skipped++
        Add-WipeTargetResult -Path '<WSL>' -Unit 'wsl' -Status 'skipped' -Stage 'M21' `
            -Action 'wsl' -Reason 'no-distributions' -ErrorCode 'no-distributions' | Out-Null
        return
    }

    # 在每个发行版内清理个人数据
    $targets = @(
        ".ssh",
        ".aws",
        ".config/gcloud",
        ".kube",
        ".docker",
        ".git-credentials",
        ".netrc",
        ".bash_history",
        ".zsh_history",
        ".python_history",
        ".lesshst",
        ".viminfo",
        ".local/share/jupyter",
        ".config/gh/hosts.yml",
        ".cache/huggingface/token"
    )

    foreach ($distro in $distros) {
        Write-Log "  清理发行版: $distro" "Step"
        if ($script:TestMode) {
            # 测试模式不调用 wsl（会启动发行版），只输出计划
            foreach ($t in $targets) {
                Write-Log "    [TEST] 将删除: ~/$t" -Level "Warning"
                Add-DryRunTarget -Target ("{0}:~/{1}" -f $distro, $t) -Action 'DeleteWslPath' -Status 'would-delete'
                $script:Stats.Planned++
                Add-WipeTargetResult -Path ("{0}:~/{1}" -f $distro, $t) -Unit 'wsl' -Status 'planned' `
                    -Stage "M21 $distro" -Reason 'test-mode' | Out-Null
            }
            Add-DryRunTarget -Target ("{0}:git-config" -f $distro) -Action 'ClearWslGitConfig' -Status 'would-delete' -Stage "M21 $distro"
            Add-WipeTargetResult -Path ("{0}:git-config" -f $distro) -Unit 'wsl-git-config' -Status 'planned' `
                -Stage "M21 $distro" -Action 'wsl-git-config' -Reason 'test-mode' | Out-Null
            Write-Log "    [TEST] 将清理 git 全局凭证配置" -Level "Warning"
            continue
        }
        foreach ($t in $targets) {
            $wslTargetPath = "{0}:~/{1}" -f $distro, $t
            $probe = Invoke-NativeCommand -FilePath "wsl.exe" -Arguments @("-d", $distro, "--", "bash", "-c", "if [ -e ~/$t ]; then echo EXISTS; fi")
            $probeText = (@($probe.Output) -join "`n")
            if (-not $probe.Ok) {
                Write-Log "    [FAIL] 探测失败: ~/$t（退出码 $($probe.Code)；可能无 bash 或发行版不可用）" -Level "Error"
                Add-WipeTargetResult -Path $wslTargetPath -Unit 'wsl' -Status 'failed' -Stage "M21 $distro" `
                    -Action 'wsl' -Reason ('探测失败，退出码 {0}' -f $probe.Code) -ErrorCode 'probe-failed' | Out-Null
                continue
            }
            if ($probeText -match "EXISTS") {
                $rmResult = Invoke-NativeCommand -FilePath "wsl.exe" -Arguments @("-d", $distro, "--", "bash", "-c", "rm -rf ~/$t")
                if (-not $rmResult.Ok) {
                    Write-Log "    [FAIL] 删除失败: ~/$t（退出码 $($rmResult.Code)）" -Level "Error"
                    Add-WipeTargetResult -Path $wslTargetPath -Unit 'wsl' -Status 'failed' -Stage "M21 $distro" `
                        -Action 'wsl' -Reason ('rm 退出码 {0}' -f $rmResult.Code) -ErrorCode 'wsl-delete-failed' | Out-Null
                    continue
                }
                # 后置校验：确认真的消失，避免"假成功"
                $verify = Invoke-NativeCommand -FilePath "wsl.exe" -Arguments @("-d", $distro, "--", "bash", "-c", "if [ -e ~/$t ]; then echo EXISTS; fi")
                $verifyText = (@($verify.Output) -join "`n")
                if ($verify.Ok -and $verifyText -notmatch "EXISTS") {
                    Write-Log "    已删除: ~/$t"
                    $script:Stats.Deleted++
                    Add-WipeTargetResult -Path $wslTargetPath -Unit 'wsl' -Status 'deleted' -Stage "M21 $distro" `
                        -Reason 'deleted' | Out-Null
                } else {
                    Write-Log "    [FAIL] 删除后仍存在: ~/$t" -Level "Error"
                    Add-WipeTargetResult -Path $wslTargetPath -Unit 'wsl' -Status 'failed' -Stage "M21 $distro" `
                        -Action 'wsl' -Reason '删除后仍存在' -ErrorCode 'still-exists' | Out-Null
                }
            } else {
                Write-Log "    [SKIP] 不存在: ~/$t" -Level "Info"
                $script:Stats.Skipped++
                Add-WipeTargetResult -Path $wslTargetPath -Unit 'wsl' -Status 'not-found' -Stage "M21 $distro" `
                    -Reason 'not-found' -ErrorCode 'not-found' | Out-Null
            }
        }
        # 清理 git 配置中的凭证辅助器设置（保留其他配置）；退出码 5 = 键不存在
        $gitResult = Invoke-NativeCommand -FilePath "wsl.exe" -Arguments @("-d", $distro, "--", "bash", "-c", "git config --global --unset credential.helper 2>/dev/null; git config --global --unset user.email 2>/dev/null; git config --global --unset user.name 2>/dev/null") -SuccessExitCodes @(0, 5)
        if ($gitResult.Ok) {
            Write-Log "    已清理 git 全局凭证配置"
            Add-WipeTargetResult -Path ("{0}:git-config" -f $distro) -Unit 'wsl-git-config' -Status 'deleted' `
                -Stage "M21 $distro" -Reason 'cleared' | Out-Null
        } else {
            Write-Log "    [FAIL] git 全局配置清理失败（退出码 $($gitResult.Code)）" -Level "Error"
            Add-WipeTargetResult -Path ("{0}:git-config" -f $distro) -Unit 'wsl-git-config' -Status 'failed' `
                -Stage "M21 $distro" -Action 'wsl-git-config' -Reason ('git config 退出码 {0}' -f $gitResult.Code) -ErrorCode 'wsl-git-config-failed' | Out-Null
        }
    }
    Write-Log "[M21] 完成" "Success"
}

# ============================================================
# 模块注册表（Id → 函数）
# ============================================================
$script:ModuleMap = @{
    "M01" = { Invoke-M01Temp }
    "M02" = { Invoke-M02RecycleBin }
    "M03" = { Invoke-M03Traces }
    "M04" = { Invoke-M04CmdHistory }
    "M05" = { Invoke-M05Downloads }
    "M06" = { Invoke-M06Screenshot }
    "M07" = { Invoke-M07Browsers }
    "M08" = { Invoke-M08IM }
    "M09" = { Invoke-M09Mail }
    "M10" = { Invoke-M10CloudDrives }
    "M11" = { Invoke-M11Meeting }
    "M12" = { Invoke-M12Notes }
    "M13" = { Invoke-M13PasswordMgr }
    "M14" = { Invoke-M14DbTools }
    "M15" = { Invoke-M15Remote }
    "M16" = { Invoke-M16GameCreative }
    "M17" = { Invoke-M17NetworkTunnel }
    "M18" = { Invoke-M18VCS }
    "M19" = { Invoke-M19DevTools }
    "M20" = { Invoke-M20MicrosoftUltimate }
    "M21" = { Invoke-M21WSL }
}

function Get-WipeModuleList {
    return @(
        [PSCustomObject]@{ Id = "M01"; Name = "临时文件与缓存（Temp/ThumbCache）" }
        [PSCustomObject]@{ Id = "M02"; Name = "回收站清空" }
        [PSCustomObject]@{ Id = "M03"; Name = "系统使用痕迹（Recent/Jumplist/剪贴板）" }
        [PSCustomObject]@{ Id = "M04"; Name = "命令行历史与 PROFILE（PSReadLine/CMD）" }
        [PSCustomObject]@{ Id = "M05"; Name = "下载工具配置（IDM/迅雷/BT）" }
        [PSCustomObject]@{ Id = "M06"; Name = "截图与搜索工具历史（Snipaste/ShareX/Everything）" }
        [PSCustomObject]@{ Id = "M07"; Name = "浏览器数据（Edge/Chrome/Firefox 含密码）" }
        [PSCustomObject]@{ Id = "M08"; Name = "通讯软件（QQ/微信/Telegram/Discord/钉钉/飞书）" }
        [PSCustomObject]@{ Id = "M09"; Name = "邮件客户端（Outlook/Thunderbird/Foxmail/网易邮箱大师）" }
        [PSCustomObject]@{ Id = "M10"; Name = "网盘客户端（百度/坚果云/Dropbox/阿里）" }
        [PSCustomObject]@{ Id = "M11"; Name = "远程会议与录屏（Zoom/Teams/腾讯会议/OBS）" }
        [PSCustomObject]@{ Id = "M12"; Name = "笔记与知识库（Obsidian/Notion/印象/为知）" }
        [PSCustomObject]@{ Id = "M13"; Name = "密码管理器（Sticky Password/1P/Bitwarden/KeePass）" }
        [PSCustomObject]@{ Id = "M14"; Name = "数据库工具（Navicat/DBeaver/SSMS/MySQL WB）" }
        [PSCustomObject]@{ Id = "M15"; Name = "远程连接（SSH/PuTTY/WinSCP/TeamViewer/FileZilla）" }
        [PSCustomObject]@{ Id = "M16"; Name = "游戏与创意软件（Unity/Steam/Epic/Adobe/Figma）" }
        [PSCustomObject]@{ Id = "M17"; Name = "网络隧道工具（OpenVPN/WG/Clash 等）" }
        [PSCustomObject]@{ Id = "M18"; Name = "版本控制凭证（Git/SVN/Mercurial）" }
        [PSCustomObject]@{ Id = "M19"; Name = "开发工具 token（VSCode/VS/Docker/Cloud/VM/Android/Rust/Helm/Terraform/Maven/Conda/Postman）" }
        [PSCustomObject]@{ Id = "M20"; Name = "微软账户+凭据管理器+DPAPI+系统日志（终极）" }
        [PSCustomObject]@{ Id = "M21"; Name = "WSL 发行版内个人数据（.ssh/.aws/git-credentials/history）" }
    )
}

# ============================================================
# 可选：空闲空间擦除（cipher /w，best-effort）
# ============================================================
function Invoke-SecureErase {
    Write-Log "[SecureErase] 空闲空间擦除（best-effort；SSD 因 TRIM/磨损均衡不保证）..." "Step"
    # 盘符作用域：系统盘始终参与；其他固定盘只由 -IncludeOtherDrives 扩展；可移动盘只由 -IncludeRemovable 扩展。
    # 单独使用 -IncludeRemovable 绝不会把其他固定盘带进 cipher /w。
    $logicalDisks = @()
    $diskFilters = @()
    if ($script:Options.IncludeOtherDrives) { $diskFilters += 'DriveType=3' }
    if ($script:Options.IncludeRemovable) { $diskFilters += 'DriveType=2' }
    if ($diskFilters.Count -gt 0) {
        $filter = $diskFilters -join ' or '
        try {
            $logicalDisks = @(Get-CimInstance -ClassName Win32_LogicalDisk -Filter $filter -ErrorAction SilentlyContinue)
        } catch {
            $logicalDisks = @()
        }
    }
    $drives = @(Get-WipeSecureEraseDrives -SystemDrive $env:SystemDrive `
        -IncludeOtherDrives:$script:Options.IncludeOtherDrives `
        -IncludeRemovable:$script:Options.IncludeRemovable `
        -LogicalDisks $logicalDisks)
    Write-Log ("  目标盘符: {0}" -f ($drives -join ' ')) -Level "Info"
    foreach ($drive in $drives) {
        if (-not $drive) { continue }
        if ($script:TestMode) {
            Write-Log "  [TEST] 将执行 cipher /w:$drive" -Level "Warning"
            $cipherStatus = if ($script:IsAdministrator) { 'would-delete' } else { 'requires-admin' }
            Add-DryRunTarget -Target $drive -Action 'WipeFreeSpace' -Status $cipherStatus -Detail 'cipher /w' -Stage 'SecureErase'
            Add-WipeTargetResult -Path $drive -Unit 'secure-erase' -Status $(if ($cipherStatus -eq 'requires-admin') { 'skipped' } else { 'planned' }) -Stage 'SecureErase' `
                -Action 'secure-erase' -Reason $(if ($cipherStatus -eq 'requires-admin') { 'requires-admin' } else { 'test-mode' }) `
                -ErrorCode $(if ($cipherStatus -eq 'requires-admin') { 'requires-admin' } else { '' }) | Out-Null
            continue
        }
        $result = Invoke-NativeCommand -FilePath "cipher.exe" -Arguments @("/w:$drive") `
            -Record -RecordUnit 'secure-erase' -RecordPath $drive -RecordStage 'SecureErase'
        if ($result.Ok) {
            Write-Log "  cipher /w:$drive 完成（仅空闲空间，已删除文件不保证不可恢复）" -Level "Success"
        } else {
            Write-Log "  [FAIL] cipher /w:$drive 退出码 $($result.Code)" -Level "Error"
        }
    }
}

# ============================================================
# 可选：删除卷影副本（需二次确认）
# ============================================================
function Invoke-VolumeShadowCleanup {
    Write-Log "[VSS] 删除卷影副本..." "Step"
    if ($script:TestMode) {
        Write-Log "  [TEST] 将删除卷影副本（测试模式跳过）" -Level "Warning"
        $vssStatus = if ($script:IsAdministrator) { 'would-delete' } else { 'requires-admin' }
        Add-DryRunTarget -Target $env:SystemDrive -Action 'DeleteShadowCopies' -Status $vssStatus -Detail 'vssadmin delete shadows' -Stage 'VSS'
        Add-WipeTargetResult -Path $env:SystemDrive -Unit 'vss' -Status $(if ($vssStatus -eq 'requires-admin') { 'skipped' } else { 'planned' }) -Stage 'VSS' `
            -Action 'vss' -Reason $(if ($vssStatus -eq 'requires-admin') { 'requires-admin' } else { 'test-mode' }) `
            -ErrorCode $(if ($vssStatus -eq 'requires-admin') { 'requires-admin' } else { '' }) | Out-Null
        return
    }
    if ($script:Options.NonInteractive) {
        Write-Log "  [SKIP] -IncludeVss 需要交互式二次确认；-NonInteractive 下已跳过" -Level "Warning"
        Add-WipeTargetResult -Path $env:SystemDrive -Unit 'vss' -Status 'skipped' -Stage 'VSS' `
            -Action 'vss' -Reason 'non-interactive-skipped' -ErrorCode 'vss-confirm-required' | Out-Null
        return
    }
    Write-Host "⚠️ 即将删除本机所有卷影副本（系统还原点 / 文件历史快照）。此操作不可逆。" -ForegroundColor Red
    $answer = $null
    try {
        $answer = Read-Host "确认删除卷影副本？请输入 DELETE-VSS 继续，其他任意输入取消"
    } catch {
        # stdin EOF / 宿主不支持 Read-Host：不抛裸异常，按取消处理
        $answer = $null
    }
    if ([string]::IsNullOrWhiteSpace([string]$answer) -or $answer -ne "DELETE-VSS") {
        Write-Log "  已取消卷影副本删除（未获得 DELETE-VSS 确认）" -Level "Warning"
        Add-WipeTargetResult -Path $env:SystemDrive -Unit 'vss' -Status 'skipped' -Stage 'VSS' `
            -Action 'vss' -Reason 'cancelled-by-user' -ErrorCode 'cancelled' | Out-Null
        return
    }
    $targets = @($env:SystemDrive)
    if ($script:Options.IncludeOtherDrives) {
        try {
            $enumerated = @(Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DriveType=3" -ErrorAction SilentlyContinue |
                ForEach-Object { $_.DeviceID })
            if ($enumerated.Count -gt 0) { $targets = $enumerated }
        } catch { }
    }
    foreach ($drive in $targets) {
        if (-not $drive) { continue }
        $result = Invoke-NativeCommand -FilePath "vssadmin.exe" -Arguments @("delete", "shadows", "/for=$drive", "/all", "/quiet") `
            -Record -RecordUnit 'vss' -RecordPath $drive -RecordStage 'VSS'
        if ($result.Ok) {
            Write-Log "  已删除 $drive 卷影副本" -Level "Success"
        } else {
            Write-Log "  [FAIL] vssadmin $drive 退出码 $($result.Code)" -Level "Error"
        }
    }
}

# ============================================================
# 主入口（dot-source 时不会执行）
# ============================================================
# 外层包装：任何未处理的终止错误都收敛到退出码 2，保证 0/2/3/4 契约
function Start-PersonalDataWipe {
    [CmdletBinding()]
    param(
        [switch]$AllUsers,
        [switch]$IncludeOtherDrives,
        [switch]$IncludeRemovable,
        [switch]$SystemWide,
        [switch]$SecureErase,
        [switch]$IncludeVss,
        [switch]$NonInteractive,
        [switch]$Yes,
        [switch]$TestMode,
        [switch]$DryRun,
        [switch]$Doctor,
        [string]$ReportPath,
        [string[]]$Modules,
        [string[]]$Exclude,
        [switch]$Transcript,
        [switch]$NoTranscript,
        [switch]$FullReport,
        [int]$MaxReportTargets = 5000,
        [int]$PreviewLimit = 50,
        [int]$MaxScanEntries = 0,
        [switch]$FullPreview,
        [string]$LogPath,
        [string]$ResultPath
    )

    try {
        return (Invoke-WipeMain @PSBoundParameters)
    } catch {
        try { Add-ErrorItem -Stage 'Fatal' -Message "未处理的终止错误: $($_.Exception.Message)" } catch { }
        try {
            Write-Host ("[FATAL] 未处理的终止错误: {0}" -f $_.Exception.Message) -ForegroundColor Red
            Write-Host "        本次运行未正常结束（退出码 2），请保留日志并提交 Issue" -ForegroundColor Yellow
        } catch { }
        return 2
    }
}

function Invoke-WipeMain {
    [CmdletBinding()]
    param(
        [switch]$AllUsers,
        [switch]$IncludeOtherDrives,
        [switch]$IncludeRemovable,
        [switch]$SystemWide,
        [switch]$SecureErase,
        [switch]$IncludeVss,
        [switch]$NonInteractive,
        [switch]$Yes,
        [switch]$TestMode,
        [switch]$DryRun,
        [switch]$Doctor,
        [string]$ReportPath,
        [string[]]$Modules,
        [string[]]$Exclude,
        [switch]$Transcript,
        [switch]$NoTranscript,
        [switch]$FullReport,
        [int]$MaxReportTargets = 5000,
        [int]$PreviewLimit = 50,
        [int]$MaxScanEntries = 0,
        [switch]$FullPreview,
        [string]$LogPath,
        [string]$ResultPath
    )

    # ---------- 参数组合校验 ----------
    if ($ReportPath -and -not $DryRun -and -not $Doctor) {
        Write-Host "[ERROR] -ReportPath 仅与 -DryRun 或 -Doctor 配合使用（实际清理不生成计划/体检报告）" -ForegroundColor Red
        return (Get-WipeExitCode -PrerequisiteFailed)
    }
    # -FullReport 现在同时作用于 DryRun 计划报告与逐目标结果文件（真实运行也写 *.results.json），
    # 因此不再限制「仅 -DryRun」；-Doctor 不写结果文件，与 -FullReport 组合没有意义。
    if ($FullReport -and $Doctor) {
        Write-Host "[ERROR] -FullReport 仅用于 -DryRun 计划报告与 *.results.json；-Doctor 不生成结果文件" -ForegroundColor Red
        return (Get-WipeExitCode -PrerequisiteFailed)
    }
    if ($ResultPath) {
        if ($Doctor) {
            Write-Host "[ERROR] -ResultPath 仅用于 -DryRun 与真实清理（-Doctor 不生成逐目标结果）" -ForegroundColor Red
            return (Get-WipeExitCode -PrerequisiteFailed)
        }
        if ($ResultPath -notmatch '(?i)\.json$') {
            Write-Host "[ERROR] -ResultPath 必须是 .json 文件（逐目标结果固定为 JSON）" -ForegroundColor Red
            return (Get-WipeExitCode -PrerequisiteFailed)
        }
    }
    if ($MaxReportTargets -lt 0) {
        Write-Host "[ERROR] -MaxReportTargets 必须是 >= 0 的整数（0 = 不限）" -ForegroundColor Red
        return (Get-WipeExitCode -PrerequisiteFailed)
    }
    if ($PreviewLimit -lt 1) {
        Write-Host "[ERROR] -PreviewLimit 必须是 >= 1 的整数（确认页每个模块最多打印的行数）" -ForegroundColor Red
        return (Get-WipeExitCode -PrerequisiteFailed)
    }
    if ($MaxScanEntries -lt 0) {
        Write-Host "[ERROR] -MaxScanEntries 必须是 >= 0 的整数（0 = 不限）" -ForegroundColor Red
        return (Get-WipeExitCode -PrerequisiteFailed)
    }
    if ($Transcript -and $NoTranscript) {
        Write-Host "[ERROR] -Transcript 与 -NoTranscript 不能同时使用" -ForegroundColor Red
        return (Get-WipeExitCode -PrerequisiteFailed)
    }

    # ---------- -LogPath 归一化与边界校验 ----------
    # 必须在使用前归一化：相对路径会让 Test-ProtectedWipeArtifact 失效，
    # 提权后 $PWD 常为 C:\Windows\System32，transcript 会落到系统目录。
    $logPathInput = Resolve-WipeLogPathInput -Path $LogPath -PathResolver {
        param($candidate)
        $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($candidate)
    }
    if (-not $logPathInput.Ok) {
        Write-Host ("[ERROR] -LogPath 无效：{0}（{1}）" -f $LogPath, $logPathInput.Message) -ForegroundColor Red
        return (Get-WipeExitCode -PrerequisiteFailed)
    }
    if ($logPathInput.Path -and (Test-Path -LiteralPath $logPathInput.Path -PathType Container)) {
        Write-Host ("[ERROR] -LogPath 指向目录：{0}；请指定日志文件路径" -f $logPathInput.Path) -ForegroundColor Red
        return (Get-WipeExitCode -PrerequisiteFailed)
    }

    # ---------- 测试 / 计划模式解析（fail-safe） ----------
    $resolution = Resolve-WipeTestMode -EnvironmentValue $env:WIPE_TEST_MODE -ForceTestMode:$TestMode
    if ($DryRun) {
        # DryRun 始终只读；不因 WIPE_TEST_MODE 的旧取值给出“将进入真实清理”的误导警告
        $resolution.Enabled = $true
        $resolution.Warning = $null
    }
    $testModeExplicit = [bool]$TestMode -or ((-not $DryRun) -and [bool]$resolution.Enabled)
    $script:LogPathOverride = $logPathInput.Path
    # -ResultPath 归一化：相对路径会在提权后的 C:\Windows\System32 下解析，必须先转绝对路径
    $resultPathInput = $null
    if ($ResultPath) {
        $resultPathInput = $ResultPath
        try { $resultPathInput = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ResultPath) } catch { }
        if ($resultPathInput -and (Test-Path -LiteralPath $resultPathInput -PathType Container)) {
            Write-Host ("[ERROR] -ResultPath 指向目录：{0}；请指定 .json 文件路径" -f $resultPathInput) -ForegroundColor Red
            return (Get-WipeExitCode -PrerequisiteFailed)
        }
    }
    $options = New-WipeOptions -AllUsers:$AllUsers -IncludeOtherDrives:$IncludeOtherDrives `
        -IncludeRemovable:$IncludeRemovable -SystemWide:$SystemWide -SecureErase:$SecureErase `
        -IncludeVss:$IncludeVss -NonInteractive:$NonInteractive -Yes:$Yes `
        -DryRun:$DryRun -Doctor:$Doctor -Transcript:$Transcript -NoTranscript:$NoTranscript `
        -FullReport:$FullReport -MaxReportTargets $MaxReportTargets -ReportPath $ReportPath `
        -PreviewLimit $PreviewLimit -MaxScanEntries $MaxScanEntries -FullPreview:$FullPreview -ResultPath $resultPathInput `
        -TestModeEnabled:$resolution.Enabled
    Initialize-WipeState -Options $options -TestModeEnabled $resolution.Enabled
    $script:TestModeExplicit = $testModeExplicit

    # ---------- 模块选择（默认全部；非法名称 / 空值在确认前中止） ----------
    $allModules = Get-WipeModuleList
    $modulesSpecified = $PSBoundParameters.ContainsKey('Modules')
    $selection = Resolve-WipeModuleSelection -AllModules $allModules -Include $Modules -Exclude $Exclude -IncludeSpecified:$modulesSpecified
    if ($selection.Invalid.Count -gt 0 -or $selection.EmptySelection) {
        if ($selection.EmptySelection) {
            Write-Host "[ERROR] -Modules 解析后为空（传入空字符串或空数组）；为避免静默执行全量清理，已中止" -ForegroundColor Red
        }
        if ($selection.Invalid.Count -gt 0) {
            Write-Host ("[ERROR] 未识别的模块名称/ID: {0}" -f ($selection.Invalid -join ', ')) -ForegroundColor Red
        }
        Write-Host "可用模块：" -ForegroundColor Yellow
        foreach ($module in $allModules) {
            Write-Host ("  {0}  {1}" -f $module.Id, $module.Name) -ForegroundColor Yellow
        }
        return (Get-WipeExitCode -PrerequisiteFailed)
    }
    # 注意：变量名不能叫 $modules —— PowerShell 变量不区分大小写，会与 [string[]]$Modules 参数冲突并被强制转成字符串数组
    $selectedModules = @($selection.Selected)
    if ($selectedModules.Count -eq 0) {
        Write-Host "[ERROR] -Modules / -Exclude 过滤后没有可执行的模块" -ForegroundColor Red
        return (Get-WipeExitCode -PrerequisiteFailed)
    }

    # ---------- Doctor 只读体检（不进入删除流程） ----------
    # -Doctor 单独使用时：体检后立即返回；-Doctor -DryRun 时：先体检，再继续 DryRun 计划摘要。
    # Doctor 不要求 -Yes、不弹删除确认、不写 transcript、不写日志，也不改变 DryRun 零副作用语义。
    $doctorResult = $null
    if ($Doctor) {
        $doctorReportPath = $ReportPath
        if ($doctorReportPath) {
            try { $doctorReportPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($doctorReportPath) }
            catch { }
        }
        if ($DryRun -and $doctorReportPath) {
            # 避免与 DryRun 计划报告互相覆盖：Doctor 报告写同名 .doctor 文件
            $doctorReportPath = Get-WipeDoctorCompanionReportPath -ReportPath $doctorReportPath
        }
        $doctorResult = Invoke-WipeDoctor -LogPath $logPathInput.Path -ReportPath $doctorReportPath -DryRun:$DryRun
        if ($DryRun -and $doctorResult.ReportPath) {
            Write-Host (Protect-WipeText -Text ('   [Doctor] Doctor 报告: {0}' -f $doctorResult.ReportPath)) -ForegroundColor DarkGray
        }
        if (-not $DryRun) {
            return [int]$doctorResult.ExitCode
        }
    }

    # ---------- 管理员校验 ----------
    if (-not $script:TestMode) {
        if (-not $script:IsAdministrator) {
            Write-Host "[ERROR] 实际清理模式需要管理员权限。请右键 PowerShell -> 以管理员身份运行" -ForegroundColor Red
            Write-Host "[HINT] 如需仅测试扫描（不删除），请设置环境变量：`$env:WIPE_TEST_MODE='1' 或使用 -TestMode" -ForegroundColor Yellow
            return (Get-WipeExitCode -PrerequisiteFailed)
        }
    } elseif (-not $script:IsAdministrator) {
        Write-Host "[READ-ONLY] 当前未提权：管理员专属目标（其他用户注册表、服务、事件日志等）将标记为 requires-admin，不会静默消失" -ForegroundColor Magenta
    }

    if ($resolution.Warning) {
        Write-Host "[WARN] $($resolution.Warning)" -ForegroundColor Red
    }

    # ---------- 日志路径解析（DryRun 不写 transcript / 真实日志） ----------
    if ($script:ReportPath) {
        try {
            $script:ReportPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($script:ReportPath)
        } catch { }
    }
    if (-not $script:DryRun) {
        $preferred = $script:LogFile
        $fileName = if ($preferred) { Split-Path -Leaf $preferred } else { "PersonalDataWipe_{0}.log" -f (Get-Date -Format 'yyyyMMdd_HHmmss') }
        # %PUBLIC% 是共享目录：只有它不在本次清理范围内时才作为回退候选；
        # 可写性由 Resolve-WipeWritableLogPath 逐个探测（失败自动回退到下一个候选）
        $safeCandidates = @(Get-WipeLogPathCandidatesSafe -Candidates (Get-WipeLogPathCandidates) `
            -Public $env:PUBLIC -ScopeRoots @($script:AllowedPathRoots))
        $script:LogFile = Resolve-WipeWritableLogPath -PreferredPath $preferred -FileName $fileName `
            -CandidateDirectories $safeCandidates
        if ($script:LogFile) {
            $script:SummaryFile = [IO.Path]::ChangeExtension($script:LogFile, '.summary.json')
        } else {
            Write-Host "[WARN] 日志目录不可写，本次不生成日志/摘要文件" -ForegroundColor Yellow
        }
    }

    # ---------- Ctrl+C 兜底关闭日志 ----------
    $null = Register-EngineEvent -SourceIdentifier PowerShell.Exiting -Action {
        try { Stop-Transcript -ErrorAction SilentlyContinue | Out-Null } catch { }
    } -SupportEvent
    $null = Register-ObjectEvent -InputObject ([System.Console]) -EventName CancelKeyPress -Action {
        try { Stop-Transcript -ErrorAction SilentlyContinue | Out-Null } catch { }
    } -SupportEvent -ErrorAction SilentlyContinue

    # ---------- 启动日志（默认不写 transcript；仅 -Transcript 且非 -DryRun 时开启） ----------
    if ($script:Options.TranscriptEnabled -and $script:LogFile) {
        try {
            Start-Transcript -Path $script:LogFile -Force -ErrorAction Stop | Out-Null
            $script:TranscriptActive = $true
        } catch {
            Write-Log "transcript 启动失败（继续执行；仍会写入脱敏摘要）: $($_.Exception.Message)" -Level "Warning"
        }
    } elseif (-not $script:DryRun) {
        if ($script:Options.NoTranscript) {
            Write-Log "[-NoTranscript] 未启用 transcript，将只写脱敏结构化摘要" -Level "Info"
        } else {
            Write-Log "[默认] 未启用 transcript（需要完整控制台记录请显式加 -Transcript），将写入脱敏结构化摘要" -Level "Info"
        }
    }

    $exitCode = 0
    try {
        # ---------- banner ----------
        Write-Host "========================================" -ForegroundColor Cyan
        Write-Host "  PersonalDataWipe" -ForegroundColor Cyan
        Write-Host ("  作者: Lendo527  |  版本: v{0}  |  日期: {1}" -f $script:Version, $script:BuildDate) -ForegroundColor Gray
        Write-Host "  本工具执行「逻辑删除」，不是防取证级擦除" -ForegroundColor Gray
        if ($script:DryRun) {
            Write-Host "  [DRY-RUN] 仅枚举与计划导出：不删除/不改注册表/不停服务/不杀进程/不启动 WSL/不写 transcript" -ForegroundColor Magenta
        } elseif ($script:TestMode) {
            Write-Host "  [TEST MODE] 仅只读枚举与计划输出，不删除/不改注册表/不停服务/不杀进程" -ForegroundColor Magenta
        }
        if ($script:Options.TranscriptEnabled) {
            Write-Host "  [-Transcript] 已启用 transcript（正常结束后会再次脱敏）" -ForegroundColor Magenta
        } elseif (-not $script:DryRun) {
            Write-Host "  [默认] 不写 transcript，仅保留脱敏结构化摘要（需要完整记录请加 -Transcript）" -ForegroundColor Magenta
        }
        Write-Host "========================================" -ForegroundColor Cyan
        Write-Host ""

        # ---------- 作用域说明 ----------
        Write-Host "📌 本次作用域：" -ForegroundColor Cyan
        Write-Host "   当前用户 profile + HKCU + 当前用户 Appx（默认）" -ForegroundColor White
        Write-Host ("   其他用户: {0} | 非系统盘: {1} | 可移动盘: {2} | 机器级目录: {3}" -f `
            (Get-ScopeText $script:Options.AllUsers "启用(-AllUsers)" "关闭"),
            (Get-ScopeText $script:Options.IncludeOtherDrives "启用(-IncludeOtherDrives)" "关闭"),
            (Get-ScopeText $script:Options.IncludeRemovable "启用(-IncludeRemovable)" "关闭"),
            (Get-ScopeText $script:Options.SystemWide "启用(-SystemWide)" "关闭")) -ForegroundColor White
        Write-Host ("   空闲空间擦除(cipher): {0} | 卷影副本删除: {1}" -f `
            (Get-ScopeText $script:Options.SecureErase "启用(-SecureErase)" "关闭"),
            (Get-ScopeText $script:Options.IncludeVss "启用(-IncludeVss)" "关闭")) -ForegroundColor White
        if ($script:Options.SecureErase) {
            # 明确列出 cipher /w 的作用盘：系统盘始终包含，其他盘必须显式开关
            $cipherScope = @("$env:SystemDrive\")
            if ($script:Options.IncludeOtherDrives) { $cipherScope += '所有固定盘(-IncludeOtherDrives)' }
            if ($script:Options.IncludeRemovable) { $cipherScope += '所有可移动盘(-IncludeRemovable)' }
            Write-Host ("   cipher 目标盘: {0}" -f ($cipherScope -join ' + ')) -ForegroundColor Yellow
        }
        Write-Host ("   计划模式: {0} | 日志: {1}" -f `
            (Get-ScopeText $script:DryRun "启用(-DryRun)" "关闭"),
            (Get-ScopeText $script:Options.TranscriptEnabled "transcript(-Transcript) + 脱敏摘要" "仅脱敏摘要（默认，不写 transcript）")) -ForegroundColor White
        Write-Host ""
        if (-not $script:TestMode) {
            Write-Host "⚠️ 逻辑删除声明：删除的数据在 SSD、云同步端、卷影副本、备份中可能仍可恢复" -ForegroundColor Red
            Write-Host "⚠️ 操作不可逆，请确认已备份所有需要保留的资料" -ForegroundColor Red
            Write-Host ""
        }

        # ---------- 模块清单 ----------
        Write-Host "========== 清理步骤（共 $($selectedModules.Count) 项，按从简单到困难顺序）==========" -ForegroundColor Cyan
        for ($i = 0; $i -lt $selectedModules.Count; $i++) {
            $num = "{0,2}" -f ($i + 1)
            Write-Host "  $num. $($selectedModules[$i].Id) - $($selectedModules[$i].Name)" -ForegroundColor White
        }
        Write-Host ""
        Write-Host "📌 执行时会显示实时进度：[当前步/总步数] Mxx - 模块名 (XX%)" -ForegroundColor Cyan
        Write-Host "📌 每个操作显示序号：[#0001] [DEL/TEST/SKIP/REJECT/SCOPE] 路径" -ForegroundColor Cyan
        Write-Host ""

        # ---------- 确认页：逐项列出将被删除的内容（只读；不删除/不写注册表/不停服务） ----------
        # 交互式默认展开；-Yes / -NonInteractive / -TestMode / -DryRun 只打印按模块汇总（内容未展开），
        # 加 -FullPreview 可强制展开。预览失败只告警，绝不阻断后续流程。
        # 计划只生成一次：结果存入 $script:LastPlan，DryRun 汇总/报告复用同一份数字。
        $previewExpanded = (-not ($script:DryRun -or $script:TestMode -or $script:Options.AutoConfirm -or $script:Options.NonInteractive)) -or $script:FullPreview
        try {
            # 计划对象存入 $script:LastPlan（DryRun 汇总复用），此处不再保留局部副本
            Show-WipeConfirmationPreview -Modules $selectedModules -PreviewLimit $script:PreviewLimit `
                -MaxScanEntries $script:MaxScanEntries -FullPreview:$script:FullPreview -Compact:(-not $previewExpanded) -ExpandChildren:$previewExpanded | Out-Null
            if ($script:DryRun) {
                Write-Host "  以上为静态计划（预览口径）；DryRun 随后只读枚举的目标汇总见下方，两者口径分别标注" -ForegroundColor DarkGray
            }
        } catch {
            Write-Log "[WARN] 确认页预览生成失败（继续执行，不影响清理逻辑）: $($_.Exception.Message)" -Level "Warning"
        }

        # ---------- 确认 ----------
        if ($script:DryRun) {
            Write-Host "[DRY-RUN] 跳过确认，开始只读枚举与计划生成..." -ForegroundColor Magenta
        } elseif ($script:TestMode) {
            Write-Host "[TEST MODE] 跳过确认，直接开始只读扫描..." -ForegroundColor Magenta
        } elseif ($script:Options.AutoConfirm) {
            Write-Host "[-Yes] 已跳过确认，开始执行..." -ForegroundColor Yellow
        }
        $confirmation = Resolve-WipeConfirmation -DryRun:$script:DryRun -TestMode:$script:TestMode `
            -AutoConfirm:$script:Options.AutoConfirm -NonInteractive:$script:Options.NonInteractive `
            -Plan $script:LastPlan -PreviewLimit $script:PreviewLimit -FullPreview:$script:FullPreview
        switch ($confirmation) {
            'non-interactive-no-confirm' {
                Write-Log "[ERROR] -NonInteractive 必须同时指定 -Yes 才能执行" -Level "Error"
                return (Get-WipeExitCode -PrerequisiteFailed)
            }
            'eof' {
                Write-Log "未获得确认（输入为空 / stdin 已关闭或 EOF），已取消" -Level "Warning"
                return (Get-WipeExitCode -Cancelled)
            }
            'cancelled' {
                Write-Log "已取消" -Level "Warning"
                return (Get-WipeExitCode -Cancelled)
            }
        }

        # ---------- 执行 ----------
        $startTime = Get-Date
        $currentStep = 0
        $totalSteps = $selectedModules.Count
        foreach ($mod in $selectedModules) {
            $currentStep++
            $script:CurrentModule = $mod.Id
            # 进程 fail-closed 只作用于当前模块；下一模块开始前复位
            $script:ProcessBlocked = $false
            Write-ModuleHeader -Current $currentStep -Total $totalSteps -Id $mod.Id -Name $mod.Name
            $modStart = Get-Date
            $beforeDeleted = $script:Stats.Deleted
            $beforePlanned = $script:Stats.Planned
            $beforeFailed = $script:Stats.Failed
            $beforeSkipped = $script:Stats.Skipped
            try {
                & $script:ModuleMap[$mod.Id] | Out-Null
            } catch {
                Add-ErrorItem -Stage $mod.Id -Message "模块执行异常: $($_.Exception.Message)"
                Write-Log "  模块异常: $($_.Exception.Message)" -Level "Error"
            }
            $modElapsed = (Get-Date) - $modStart
            $modDeleted = $script:Stats.Deleted - $beforeDeleted
            $modPlanned = $script:Stats.Planned - $beforePlanned
            $modFailed = $script:Stats.Failed - $beforeFailed
            $modSkipped = $script:Stats.Skipped - $beforeSkipped
            $script:ModuleStats[$mod.Id] = @{
                Deleted = $modDeleted
                Planned = $modPlanned
                Failed  = $modFailed
                Skipped = $modSkipped
                Seconds = [math]::Round($modElapsed.TotalSeconds, 1)
            }
            if ($script:TestMode) {
                Write-Log "  模块耗时 $([math]::Round($modElapsed.TotalSeconds, 1))s | 增量: 计划$modPlanned 失败$modFailed 跳过$modSkipped" "Info"
            } else {
                Write-Log "  模块耗时 $([math]::Round($modElapsed.TotalSeconds, 1))s | 增量: 删$modDeleted 失败$modFailed 跳过$modSkipped" "Info"
            }
            if ($currentStep -lt $totalSteps) {
                $avgPerStep = ((Get-Date) - $startTime).TotalSeconds / $currentStep
                $remaining = ($totalSteps - $currentStep) * $avgPerStep
                Write-Log "  预计剩余: $([math]::Round($remaining, 0))s（共 $totalSteps 步，已完成 $currentStep 步）" "Info"
            }
        }

        # ---------- 可选擦除步骤（DryRun 目标归到 OPT，避免记到最后一个模块） ----------
        $script:CurrentModule = 'OPT'
        $script:ProcessBlocked = $false
        $optStart = Get-Date
        $beforeOptDeleted = $script:Stats.Deleted
        $beforeOptPlanned = $script:Stats.Planned
        $beforeOptFailed = $script:Stats.Failed
        $beforeOptSkipped = $script:Stats.Skipped
        if ($script:Options.SecureErase) {
            Invoke-SecureErase | Out-Null
        }
        if ($script:Options.IncludeVss) {
            Invoke-VolumeShadowCleanup | Out-Null
        }
        # 可选步骤同样进汇总表：否则 cipher / vssadmin 的删除与失败在表里“消失”
        if ($script:Options.SecureErase -or $script:Options.IncludeVss) {
            $script:ModuleStats['OPT'] = @{
                Deleted = $script:Stats.Deleted - $beforeOptDeleted
                Planned = $script:Stats.Planned - $beforeOptPlanned
                Failed  = $script:Stats.Failed - $beforeOptFailed
                Skipped = $script:Stats.Skipped - $beforeOptSkipped
                Seconds = [math]::Round(((Get-Date) - $optStart).TotalSeconds, 1)
            }
        }

        # ---------- 收尾步骤：事件日志必须在所有模块与可选擦除之后 ----------
        # 否则 cipher / vssadmin / wsl 等步骤会在“清空事件日志”之后写入新事件。
        # 仅当 M20 被选中时执行，保持 -Modules / -Exclude 的语义不变。
        $eventLogSelected = @($selectedModules | Where-Object { $_.Id -eq 'M20' }).Count -gt 0
        if ($eventLogSelected) {
            $script:CurrentModule = 'M20.8'
            $script:ProcessBlocked = $false
            $eventLogStart = Get-Date
            $beforeEventDeleted = $script:Stats.Deleted
            $beforeEventPlanned = $script:Stats.Planned
            $beforeEventFailed = $script:Stats.Failed
            $beforeEventSkipped = $script:Stats.Skipped
            try {
                Invoke-WipeEventLogCleanup | Out-Null
            } catch {
                Add-ErrorItem -Stage 'M20.8' -Message "事件日志清理异常: $($_.Exception.Message)"
            }
            $script:ModuleStats['M20.8'] = @{
                Deleted = $script:Stats.Deleted - $beforeEventDeleted
                Planned = $script:Stats.Planned - $beforeEventPlanned
                Failed  = $script:Stats.Failed - $beforeEventFailed
                Skipped = $script:Stats.Skipped - $beforeEventSkipped
                Seconds = [math]::Round(((Get-Date) - $eventLogStart).TotalSeconds, 1)
            }
        }

        # ---------- 单一计数源：Stats 由逐目标结果派生（Summary / LegacyStats / 退出码同源） ----------
        $script:CurrentModule = $null
        $script:ResultRowsCache = if ($script:DryRun) {
            @(Get-WipeResultRowsFromPlanTargets -Targets $script:DryRunTargets)
        } else {
            @(ConvertTo-WipeResultArray $script:ResultTargets)
        }
        Update-WipeStatsFromResultRows -Rows $script:ResultRowsCache

        # ---------- DryRun：按模块聚合 + 脱敏样例 + 报告导出 ----------
        # 口径分两行标注，不混用两套数字：
        #   计划（预览口径，来自缓存的一次性计划） vs 实际只读枚举（模块口径，复用同一份枚举结果）
        if ($script:DryRun) {
            $planSummary = Get-DryRunSummary -Targets $script:DryRunTargets
            $planned = $script:LastPlan
            Write-Host ""
            if ($planned) {
                $planTotalText = if ($planned.Unenumerated) { '至少 {0} 项' -f $planned.Total } else { '{0} 项' -f $planned.Total }
                Write-Host ("📋 计划（预览口径）：{0} / 已展开 {1} 项 / {2}" -f $planTotalText, $planned.Expanded, `
                    $(if ($planned.Unenumerated) { '其余未枚举' } else { '未展开 {0} 项' -f $planned.Omitted })) -ForegroundColor Cyan
                if (-not $script:FullPreview) {
                    Write-Host "   预览按 -PreviewLimit 只限制显示行数；目标枚举默认完整（-MaxScanEntries 可显式限制扫描）" -ForegroundColor DarkGray
                }
                if ($script:ScanTruncated) {
                    Write-Host ("   ⚠️ 扫描被 -MaxScanEntries 截断：共 {0} 处未枚举完，PlanHash 不可对账（Comparable=false）" -f $script:ScanUnenumerated) -ForegroundColor Yellow
                }
            }
            Write-Host ("📋 实际只读枚举（模块口径，共 {0} 项；控制台按模块聚合，明细见报告）" -f $planSummary.Total) -ForegroundColor Cyan
            $rows = @()
            if ($planSummary.Total -gt 0) {
                $rows = @(Get-DryRunModuleSummary -Targets $script:DryRunTargets -Modules $selectedModules -FullReport:$script:DryRunFullReport)
                $rows | Format-Table Id, Total, WouldDelete, Skipped, RequiresAdmin, ScopeExcluded -AutoSize | Out-Host
                foreach ($row in $rows) {
                    if (@($row.Samples).Count -gt 0) {
                        Write-Host ("   {0} 样例: {1}" -f $row.Id, (@($row.Samples) -join ' ; ')) -ForegroundColor Gray
                    }
                }
                if (-not $script:DryRunFullReport) {
                    Write-Host "   目标路径已脱敏（-FullReport 可保留原始路径，请勿外发）" -ForegroundColor Yellow
                }
                if ($script:ReportPath) {
                    Write-Host "   完整目标清单请查看报告（超过 -MaxReportTargets 会截断并标记）" -ForegroundColor Yellow
                }
            } else {
                Write-Host "   当前作用域未枚举到任何目标" -ForegroundColor White
            }
            Write-Host ("📊 实际只读枚举汇总：would-delete {0} | skipped {1} | requires-admin {2} | scope-excluded {3}" -f `
                $planSummary.WouldDelete, $planSummary.Skipped, $planSummary.RequiresAdmin, $planSummary.ScopeExcluded) -ForegroundColor Cyan
            if ($script:ReportPath) {
                try {
                    $reportFile = Export-WipeDryRunReport -Path $script:ReportPath -Targets $script:DryRunTargets `
                        -Modules $selectedModules -FullReport:$script:DryRunFullReport -MaxTargets $script:DryRunMaxTargets `
                        -Summary $planSummary -ModuleRows $rows
                    Write-Host "📄 计划报告已导出: $reportFile" -ForegroundColor Green
                    if ($script:DryRunFullReport) {
                        Write-Host "   注意：报告含原始个人数据（用户名/机器名/绝对路径），请勿外发" -ForegroundColor Red
                    } else {
                        Write-Host "   报告已按日志口径脱敏（用户名/SID/用户目录/机器名）" -ForegroundColor Yellow
                    }
                } catch {
                    Write-Log "[ERROR] 计划报告导出失败: $($_.Exception.Message)" -Level "Error"
                    Add-ErrorItem -Stage "DryRun Report" -Message "计划报告导出失败: $($_.Exception.Message)"
                }
            }
            Write-Host ""
        }

        # ---------- 汇总 ----------
        $elapsed = (Get-Date) - $startTime
        Write-Host ""
        Write-Host "========================================" -ForegroundColor Green
        if ($script:Stats.Failed -gt 0) {
            Write-Host "  清理结束（存在失败项，请查看错误详情）" -ForegroundColor Yellow
        } elseif ($script:DryRun) {
            Write-Host "  DryRun 计划生成完成（未做任何修改）" -ForegroundColor Green
        } elseif ($script:TestMode) {
            Write-Host "  测试模式扫描完成（未做任何修改）" -ForegroundColor Green
        } else {
            Write-Host "  清理流程已执行完毕" -ForegroundColor Green
        }
        Write-Host "========================================" -ForegroundColor Green
        Write-Host ""
        Write-Host "⏱️ 总耗时: $([math]::Round($elapsed.TotalSeconds, 1)) 秒" -ForegroundColor Cyan
        Write-Host ""
        Write-Host "📊 执行统计：" -ForegroundColor Cyan
        if ($script:DryRun) {
            Write-Host ("   实际只读枚举 would-delete: {0}  失败: {1}  跳过/排除: {2}  （DryRun 未实际删除）" -f `
                $planSummary.WouldDelete, $script:Stats.Failed, ($planSummary.Skipped + $planSummary.ScopeExcluded)) -ForegroundColor White
        } elseif ($script:TestMode) {
            Write-Host "   计划删除: $($script:Stats.Planned)  失败: $($script:Stats.Failed)  跳过: $($script:Stats.Skipped)  （测试模式，实际删除 0）" -ForegroundColor White
        } else {
            Write-Host "   已删除: $($script:Stats.Deleted)  失败: $($script:Stats.Failed)  跳过: $($script:Stats.Skipped)  终止进程: $($script:Stats.ProcessesKilled)" -ForegroundColor White
        }
        Write-Host ""

        if ($script:ModuleStats.Count -gt 0) {
            Write-Host "📊 各模块明细：" -ForegroundColor Cyan
            $moduleRows = @()
            foreach ($mod in @($selectedModules)) {
                if ($script:ModuleStats.ContainsKey($mod.Id)) {
                    $s = $script:ModuleStats[$mod.Id]
                    if ($script:TestMode) {
                        $moduleRows += [PSCustomObject]@{ 模块 = $mod.Id; 计划 = $s.Planned; 失败 = $s.Failed; 跳过 = $s.Skipped; 耗时s = $s.Seconds }
                    } else {
                        $moduleRows += [PSCustomObject]@{ 模块 = $mod.Id; 删除 = $s.Deleted; 失败 = $s.Failed; 跳过 = $s.Skipped; 耗时s = $s.Seconds }
                    }
                }
            }
            # 收尾的事件日志（M20.8）与可选擦除（OPT）各单独一行，避免从汇总表里消失
            foreach ($extraId in @('M20.8', 'OPT')) {
                if (-not $script:ModuleStats.ContainsKey($extraId)) { continue }
                $s = $script:ModuleStats[$extraId]
                if ($script:TestMode) {
                    $moduleRows += [PSCustomObject]@{ 模块 = $extraId; 计划 = $s.Planned; 失败 = $s.Failed; 跳过 = $s.Skipped; 耗时s = $s.Seconds }
                } else {
                    $moduleRows += [PSCustomObject]@{ 模块 = $extraId; 删除 = $s.Deleted; 失败 = $s.Failed; 跳过 = $s.Skipped; 耗时s = $s.Seconds }
                }
            }
            $moduleRows | Format-Table -AutoSize | Out-Host
            Write-Host ""
        }
        # ---------- 逐目标结构化结果（personaldatawipe.results/v1）----------
        # 真实运行：来自删除原语的逐目标记录；DryRun：由计划目标推导（只含 planned 与只读观测状态）
        $resultRows = @($script:ResultRowsCache)
        $writtenResultPath = $null
        try {
            $targetResultPath = $script:ResultPath
            if (-not $targetResultPath) {
                if ($script:DryRun) {
                    # DryRun 默认不落盘：只有显式 -ResultPath 或 -ReportPath（同目录 <报告名>.results.json）才写
                    if ($script:ReportPath) {
                        $targetResultPath = [IO.Path]::ChangeExtension($script:ReportPath, '.results.json')
                    }
                } else {
                    $targetResultPath = Get-WipeDefaultResultPath
                }
            }
            if ($targetResultPath) {
                $writtenResultPath = Write-WipeResultsFile -Path $targetResultPath -Rows $resultRows `
                    -Modules $selectedModules -FullReport:$script:DryRunFullReport -MaxTargets $script:DryRunMaxTargets
            }
        } catch {
            Write-Log "[ERROR] 逐目标结果写入失败: $($_.Exception.Message)" -Level "Error"
            Add-ErrorItem -Stage 'Results' -Message "逐目标结果写入失败: $($_.Exception.Message)"
        }
        Write-Host ""
        Write-WipeResultsConsoleSummary -Rows $resultRows -Modules $selectedModules -Path $writtenResultPath `
            -FullReport:$script:DryRunFullReport
        Write-Host ""

        if ($script:ErrorRecords.Count -gt 0) {
            Write-Host "📌 错误/警告详情（详见日志）：" -ForegroundColor Yellow
            $script:ErrorRecords | Format-Table -AutoSize | Out-Host
            Write-Host ""
        } else {
            Write-Host "✅ 无错误/警告" -ForegroundColor Green
        }

        Write-Host "📌 后续步骤：" -ForegroundColor Cyan
        if ($script:DryRun) {
            Write-Host "  1. 核对上面的 DryRun 目标清单与报告" -ForegroundColor White
            Write-Host "  2. 确认无误后去掉 -DryRun（可保留 -Modules/-Exclude）再执行真实清理" -ForegroundColor White
        } elseif ($script:TestMode) {
            Write-Host "  1. 核对上面的 [TEST][FOUND] 清单是否符合预期" -ForegroundColor White
            Write-Host "  2. 确认无误后去掉测试模式再执行真实清理" -ForegroundColor White
        } else {
            Write-Host "  1. 重启电脑（强烈建议立即重启）" -ForegroundColor White
            Write-Host "  2. 重启后逐一确认各软件已退出登录" -ForegroundColor White
            Write-Host "  3. 浏览器首次启动会像新安装一样，需重新配置" -ForegroundColor White
            Write-Host "  4. 如需转让电脑，建议执行「重置此电脑」或重装系统" -ForegroundColor White
        }
        Write-Host ""
        Write-Host "📌 操作日志：" -ForegroundColor Cyan
        if ($script:DryRun) {
            if ($script:ReportPath) {
                Write-Host "   DryRun 不写 transcript；计划报告: $script:ReportPath" -ForegroundColor Gray
            } else {
                Write-Host "   DryRun 不写 transcript / 日志；如需留存请使用 -ReportPath" -ForegroundColor Gray
            }
        } elseif ($script:TranscriptActive) {
            Write-Host "   $script:LogFile" -ForegroundColor Gray
            Write-Host "   日志已脱敏（用户名/SID/用户目录），结构化摘要: $script:SummaryFile" -ForegroundColor Gray
            Write-Host "   注意：transcript 仍可能含目标路径，核查后请自行删除" -ForegroundColor Yellow
        } elseif ($script:SummaryFile) {
            Write-Host "   Transcript 未启用（默认行为或启动失败），仅保留脱敏摘要: $script:SummaryFile" -ForegroundColor Gray
            Write-Host "   逐目标结果: $(if ($script:ResultFile) { $script:ResultFile } else { '未生成' })" -ForegroundColor Gray
            Write-Host "   需要完整控制台记录请显式加 -Transcript" -ForegroundColor Gray
        } else {
            Write-Host "   ⚠️ 日志/摘要未生成（日志目录不可写），上述输出即为全部记录" -ForegroundColor Yellow
        }
        Write-Host ""

        $exitCode = Get-WipeExitCode -Failed $script:Stats.Failed
        # -Doctor -DryRun 组合：Doctor 存在 FAIL 时最终退出码仍为 2（不中断 DryRun 只读枚举）
        if ($doctorResult -and [int]$doctorResult.Summary.Fail -gt 0 -and $exitCode -eq 0) {
            Write-Host ("[DOCTOR] 存在 {0} 项 FAIL；本次退出码按 2 处理" -f $doctorResult.Summary.Fail) -ForegroundColor Yellow
            $exitCode = 2
        }
    } catch {
        # 任何终止错误都必须收敛到 0/2/3/4 契约（此处为 2），并留下错误记录
        Add-ErrorItem -Stage 'Fatal' -Message "未处理的终止错误: $($_.Exception.Message)"
        Write-Host ("[FATAL] 未处理的终止错误: {0}" -f $_.Exception.Message) -ForegroundColor Red
        $exitCode = Get-WipeExitCode -Failed $script:Stats.Failed
    } finally {
        if ($script:TranscriptActive) {
            try { Stop-Transcript -ErrorAction SilentlyContinue | Out-Null } catch { }
            Update-WipeTranscriptRedaction -Path $script:LogFile
            $script:TranscriptActive = $false
        }
        if (-not $script:DryRun -and $script:SummaryFile) {
            try {
                Write-WipeSummaryFile -Path $script:SummaryFile | Out-Null
            } catch {
                Write-Host "[WARN] 结构化摘要写入失败: $($_.Exception.Message)" -ForegroundColor Yellow
            }
        }
    }

    if (-not $script:Options.NonInteractive) {
        try { pause } catch { }
    }
    return $exitCode
}

# 便捷输出辅助：开关状态文本
function Get-ScopeText {
    param($Enabled, [string]$OnText, [string]$OffText)
    if ($Enabled) { return $OnText }
    return $OffText
}

# ============================================================
# 入口守卫：直接运行才启动；dot-source（. .\PersonalDataWipe.ps1）只定义函数
# ============================================================
if ($MyInvocation.InvocationName -ne '.') {
    # ISE 的 F5 / F8 / “运行选中内容”都不经 param() 绑定，$PSBoundParameters 为空，
    # 会按脚本默认参数触发全量真实清理。检测到 ISE 且无显式参数时直接拒绝（退出码 4）。
    $entryRefusal = Test-WipeEntryAllowed -HostName $Host.Name -BoundParameterCount $PSBoundParameters.Count `
        -InvocationName $MyInvocation.InvocationName
    if ($entryRefusal) {
        Write-Host ("[REFUSED] {0}" -f $entryRefusal) -ForegroundColor Red
        Write-Host "          请显式指定参数（如 -Doctor / -DryRun / -TestMode / -Modules M01），或在控制台中运行 -File。" -ForegroundColor Yellow
        exit (Get-WipeExitCode -PrerequisiteFailed)
    }
    exit (Start-PersonalDataWipe @PSBoundParameters)
}
