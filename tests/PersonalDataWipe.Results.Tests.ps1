# PersonalDataWipe 逐目标结果（personaldatawipe.results/v1）测试（Pester 5）
# 覆盖：稳定 TargetId / PlanHash 变化 / 状态全覆盖 / 结果文件脱敏与 -FullReport /
#       DryRun 只写 planned / 结果与计数一致 / 删除路径与顺序不变。
# 全部原语 mock 或只读，绝不执行真实删除、写注册表、停服务或杀进程。
BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:ScriptPath = Join-Path $script:RepoRoot 'PersonalDataWipe.ps1'
    $script:SourceText = Get-Content -LiteralPath $script:ScriptPath -Raw

    $script:SavedEnv = @{
        USERPROFILE    = $env:USERPROFILE
        APPDATA        = $env:APPDATA
        LOCALAPPDATA   = $env:LOCALAPPDATA
        TEMP           = $env:TEMP
        USERNAME       = $env:USERNAME
        COMPUTERNAME   = $env:COMPUTERNAME
        WIPE_TEST_MODE = $env:WIPE_TEST_MODE
    }
    $env:USERPROFILE = 'C:\Users\tester'
    $env:APPDATA = 'C:\Users\tester\AppData\Roaming'
    $env:LOCALAPPDATA = 'C:\Users\tester\AppData\Local'
    $env:TEMP = 'C:\Users\tester\AppData\Local\Temp'
    $env:USERNAME = 'tester'
    $env:COMPUTERNAME = 'PC-TEST'
    $env:WIPE_TEST_MODE = $null

    . $script:ScriptPath

    if (-not (Get-Command -Name 'Set-Clipboard' -ErrorAction SilentlyContinue)) {
        Set-Item -Path 'function:Set-Clipboard' -Value { param([string]$Value) }
    }
    # 非 Windows 上没有服务类命令：补占位函数，保证 Mock 可拦截（不会真的操作系统服务）
    $serviceStubs = @{
        'Get-Service'   = 'param([string]$Name)'
        'Stop-Service'  = 'param([string]$Name, [switch]$Force)'
        'Start-Service' = 'param([string]$Name)'
    }
    foreach ($name in $serviceStubs.Keys) {
        if (-not (Get-Command -Name $name -ErrorAction SilentlyContinue)) {
            Set-Item -Path "function:$name" -Value ([scriptblock]::Create($serviceStubs[$name]))
        }
    }

    function Reset-ResultTestState {
        $script:Stats = @{ Deleted = 0; Planned = 0; Failed = 0; Skipped = 0; ProcessesKilled = 0; LinksSkipped = 0 }
        $script:ErrorRecords = @()
        $script:ModuleStats = @{}
        $script:OpCounter = 0
        $script:AllowedPathRoots = @('C:\Users\tester')
        $script:DisabledMachineRoots = @('C:\ProgramData')
        $script:Options = New-WipeOptions
        $script:TestMode = $false
        $script:TestModeExplicit = $false
        $script:DryRun = $false
        $script:DryRunFullReport = $false
        $script:DryRunMaxTargets = 5000
        $script:MaxScanEntries = 0
        $script:ScanTruncated = $false
        $script:ScanUnenumerated = 0
        $script:ProcessBlocked = $false
        $script:CurrentModule = 'M01'
        $script:CurrentUserSid = 'S-1-5-21-1111-2222-3333-1001'
        $script:IsAdministrator = $false
        $script:DeleteRetries = 1
        $script:DeleteRetryDelayMs = 0
        $script:LogFile = $null
        $script:ReportPath = $null
        $script:SummaryFile = $null
        $script:ResultPath = $null
        $script:ResultFile = $null
        Reset-WipeResultTargets
        Reset-DryRunTargets
    }

    # 只读的假文件系统：Test-Path 命中 $script:FakeExists 里的路径，其余返回 false
    function Set-FakeExistingPath {
        param([string[]]$Paths)
        $script:FakeExists = @{}
        foreach ($p in @($Paths)) { $script:FakeExists[$p.TrimEnd('\')] = $true }
    }
}

AfterAll {
    foreach ($key in $script:SavedEnv.Keys) {
        if ($null -eq $script:SavedEnv[$key]) {
            Remove-Item -LiteralPath "Env:\$key" -ErrorAction SilentlyContinue
        } else {
            Set-Item -LiteralPath "Env:\$key" -Value $script:SavedEnv[$key] -ErrorAction SilentlyContinue
        }
    }
}

Describe 'TargetId：稳定、可重算、重复追加序号' {
    BeforeEach { Reset-ResultTestState }

    It 'module|unit|normalized_path 的 SHA256 前 12 位' {
        $first = New-WipeTargetId -Module 'M01' -Unit 'path' -Path 'C:\Users\Tester\AppData\Local\Temp\A.tmp' -Counters @{}
        $first | Should -Match '^[0-9a-f]{12}$'
        # 大小写 / 分隔符 / 尾部反斜杠差异不影响身份
        $second = New-WipeTargetId -Module 'm01' -Unit 'PATH' -Path 'c:/users/tester/appdata/local/temp/a.tmp/' -Counters @{}
        $second | Should -Be $first
        # 与算法定义一致
        $expected = Get-WipeSha256Hex -Text 'M01|path|c:\users\tester\appdata\local\temp\a.tmp' -Length 12
        $first | Should -Be $expected
    }

    It '模块或删除单位不同 → TargetId 不同' {
        $a = New-WipeTargetId -Module 'M01' -Unit 'path' -Path 'C:\Users\tester\x' -Counters @{}
        $b = New-WipeTargetId -Module 'M03' -Unit 'path' -Path 'C:\Users\tester\x' -Counters @{}
        $c = New-WipeTargetId -Module 'M01' -Unit 'registry-key' -Path 'C:\Users\tester\x' -Counters @{}
        $a | Should -Not -Be $b
        $a | Should -Not -Be $c
    }

    It '注册表提供程序前缀归一（Registry::HKEY_USERS ↔ HKU:）' {
        $a = Get-WipeTargetIdentity -Path 'Registry::HKEY_USERS\S-1-5-21-1\Software\X'
        $b = Get-WipeTargetIdentity -Path 'HKU:\S-1-5-21-1\Software\X'
        $a | Should -Be $b
    }

    It '同一次运行内重复身份追加 -2 / -3' {
        Reset-WipeResultTargets
        $id1 = Add-WipeTargetResult -Path 'C:\Users\tester\dup.txt' -Unit 'path' -Status 'deleted' -Module 'M01'
        $id2 = Add-WipeTargetResult -Path 'C:\Users\tester\dup.txt' -Unit 'path' -Status 'deleted' -Module 'M01'
        $id3 = Add-WipeTargetResult -Path 'C:\Users\tester\dup.txt' -Unit 'path' -Status 'deleted' -Module 'M01'
        $id1 | Should -Match '^[0-9a-f]{12}$'
        $id2 | Should -Be "$id1-2"
        $id3 | Should -Be "$id1-3"
    }

    It '未知状态 / 未知删除单位直接抛错（避免静默写错）' {
        { Add-WipeTargetResult -Path 'C:\x' -Unit 'path' -Status 'bogus' -Module 'M01' } | Should -Throw
        { Add-WipeTargetResult -Path 'C:\x' -Unit 'bogus-unit' -Status 'deleted' -Module 'M01' } | Should -Throw
    }
}

Describe 'PlanHash：版本 / 作用域 / 模块 / 目标集合任何变化都改变指纹' {
    BeforeAll {
        $script:BaseScope = @{
            AllUsers = $false; IncludeOtherDrives = $false; IncludeRemovable = $false
            SystemWide = $false; SecureErase = $false; IncludeVss = $false
        }
        $script:BaseIdentity = @('M01|path|c:\a', 'M03|path|c:\b')
    }

    It '同一计划 → 同一指纹，且为 16 位十六进制' {
        $a = Get-WipePlanHash -Version '2.8.0' -Scope $script:BaseScope -Modules @('M01', 'M03') -TargetIdentities $script:BaseIdentity
        $b = Get-WipePlanHash -Version '2.8.0' -Scope $script:BaseScope -Modules @('M03', 'M01') -TargetIdentities @('M03|path|c:\b', 'M01|path|c:\a')
        $a | Should -Match '^[0-9a-f]{16}$'
        $a | Should -Be $b
    }

    It '模块集合变化 → 指纹变化' {
        $a = Get-WipePlanHash -Version '2.8.0' -Scope $script:BaseScope -Modules @('M01') -TargetIdentities $script:BaseIdentity
        $b = Get-WipePlanHash -Version '2.8.0' -Scope $script:BaseScope -Modules @('M01', 'M03') -TargetIdentities $script:BaseIdentity
        $a | Should -Not -Be $b
    }

    It '作用域开关变化 → 指纹变化' {
        $a = Get-WipePlanHash -Version '2.8.0' -Scope $script:BaseScope -Modules @('M01') -TargetIdentities $script:BaseIdentity
        $other = @{}
        foreach ($key in $script:BaseScope.Keys) { $other[$key] = $script:BaseScope[$key] }
        $other.AllUsers = $true
        $b = Get-WipePlanHash -Version '2.8.0' -Scope $other -Modules @('M01') -TargetIdentities $script:BaseIdentity
        $a | Should -Not -Be $b
    }

    It '版本或目标集合变化 → 指纹变化' {
        $a = Get-WipePlanHash -Version '2.8.0' -Scope $script:BaseScope -Modules @('M01') -TargetIdentities $script:BaseIdentity
        $b = Get-WipePlanHash -Version '2.8.1' -Scope $script:BaseScope -Modules @('M01') -TargetIdentities $script:BaseIdentity
        $c = Get-WipePlanHash -Version '2.8.0' -Scope $script:BaseScope -Modules @('M01') -TargetIdentities @('M01|path|c:\a')
        $a | Should -Not -Be $b
        $a | Should -Not -Be $c
    }
}

Describe '状态覆盖：成功 / 跳过 / 失败 / 受保护 / 作用域外 / 不存在 / 计划' {
    BeforeEach {
        Reset-ResultTestState
        Mock Write-Log { param($Message, $Level) }
        Mock Set-Clipboard { }
        Mock Remove-Item { }
    }

    It 'deleted：目标存在且删除成功' {
        Set-FakeExistingPath @('C:\Users\tester\AppData\Local\Temp\a.tmp')
        Mock Test-Path { $true }
        Mock Get-Item { [pscustomobject]@{ PSIsContainer = $false; Attributes = [IO.FileAttributes]::Normal; Length = 128; FullName = 'C:\Users\tester\AppData\Local\Temp\a.tmp' } }
        Mock Remove-TreeSafe { [pscustomobject]@{ LinksRemoved = 0; FilesDeleted = 1; DirectoriesDeleted = 0 } }

        Remove-PathSafe -Path 'C:\Users\tester\AppData\Local\Temp\a.tmp' -Stage 'M01 Temp' | Should -BeTrue

        $rows = @(ConvertTo-WipeResultArray $script:ResultTargets)
        $rows.Count | Should -Be 1
        $rows[0].Status | Should -Be 'deleted'
        $rows[0].Unit | Should -Be 'path'
        $rows[0].Bytes | Should -Be 128
        $rows[0].Attempt | Should -Be 1
        $rows[0].TargetId | Should -Match '^[0-9a-f]{12}$'
    }

    It 'not-found：目标不存在' {
        Mock Test-Path { $false }
        Mock Get-Item { $null }

        Remove-PathSafe -Path 'C:\Users\tester\AppData\Local\Temp\missing.tmp' -Stage 'M01 Temp' | Should -BeFalse

        $rows = @(ConvertTo-WipeResultArray $script:ResultTargets)
        $rows[0].Status | Should -Be 'not-found'
        $rows[0].ErrorCode | Should -Be 'not-found'
    }

    It 'out-of-scope：超出作用域（其他盘）' {
        Mock Test-Path { $true }
        Mock Get-Item { [pscustomobject]@{ PSIsContainer = $false; Attributes = [IO.FileAttributes]::Normal; Length = 1 } }

        Remove-PathSafe -Path 'D:\Other\secret.txt' -Stage 'M01 Temp' | Should -BeFalse

        $rows = @(ConvertTo-WipeResultArray $script:ResultTargets)
        $rows[0].Status | Should -Be 'out-of-scope'
        $rows[0].ErrorCode | Should -Be 'scope-excluded'
    }

    It 'protected：目标是当前日志文件，拒绝删除' {
        $script:LogFile = 'C:\Users\tester\AppData\Local\Temp\wipe.log'
        Mock Test-Path { $true }
        Mock Get-Item { [pscustomobject]@{ PSIsContainer = $false; Attributes = [IO.FileAttributes]::Normal; Length = 1 } }

        Remove-PathSafe -Path 'C:\Users\tester\AppData\Local\Temp\wipe.log' -Stage 'M01 Temp' | Should -BeFalse

        $rows = @(ConvertTo-WipeResultArray $script:ResultTargets)
        $rows[0].Status | Should -Be 'protected'
        $rows[0].ErrorCode | Should -Be 'protected'
        $script:Stats.Deleted | Should -Be 0
    }

    It 'failed：删除抛错（占用）→ ErrorCode=in-use，且计入 Failed' {
        Mock Test-Path { $true }
        Mock Get-Item { [pscustomobject]@{ PSIsContainer = $false; Attributes = [IO.FileAttributes]::Normal; Length = 1 } }
        Mock Remove-TreeSafe { throw 'The file is being used by another process (in use)' }

        Remove-PathSafe -Path 'C:\Users\tester\AppData\Local\Temp\locked.tmp' -Stage 'M01 Temp' | Should -BeFalse

        $rows = @(ConvertTo-WipeResultArray $script:ResultTargets)
        $rows[0].Status | Should -Be 'failed'
        $rows[0].ErrorCode | Should -Be 'in-use'
        $script:Stats.Failed | Should -Be 1
    }

    It 'skipped：空路径' {
        Remove-PathSafe -Path '   ' -Stage 'M01 Temp' | Should -BeFalse
        $rows = @(ConvertTo-WipeResultArray $script:ResultTargets)
        $rows[0].Status | Should -Be 'skipped'
        $rows[0].ErrorCode | Should -Be 'empty-path'
    }

    It 'planned：测试模式只记录计划状态' {
        $script:TestMode = $true
        Mock Test-Path { $true }
        Mock Get-Item { [pscustomobject]@{ PSIsContainer = $false; Attributes = [IO.FileAttributes]::Normal; Length = 1 } }

        Remove-PathSafe -Path 'C:\Users\tester\AppData\Local\Temp\planned.tmp' -Stage 'M01 Temp' | Should -BeTrue

        $rows = @(ConvertTo-WipeResultArray $script:ResultTargets)
        $rows[0].Status | Should -Be 'planned'
        $script:Stats.Deleted | Should -Be 0
        $script:Stats.Planned | Should -Be 1
    }

    It '注册表键：deleted / not-found / out-of-scope 都有状态' {
        Mock Test-Path { $true }
        Remove-RegistryKey -Path 'HKCU:\Software\Microsoft\Test' -Stage 'M03 Office'
        $rows = @(ConvertTo-WipeResultArray $script:ResultTargets)
        $rows[0].Status | Should -Be 'deleted'
        $rows[0].Unit | Should -Be 'registry-key'

        Reset-WipeResultTargets
        Mock Test-Path { $false }
        Remove-RegistryKey -Path 'HKCU:\Software\Microsoft\Missing' -Stage 'M03 Office'
        $rows = @(ConvertTo-WipeResultArray $script:ResultTargets)
        $rows[0].Status | Should -Be 'not-found'

        Reset-WipeResultTargets
        Remove-RegistryKey -Path 'HKU:\S-1-5-21-9999-8888-7777-1002\Software\OtherUser' -Stage 'M03 Office'
        $rows = @(ConvertTo-WipeResultArray $script:ResultTargets)
        $rows[0].Status | Should -Be 'out-of-scope'
    }

    It '通配符：非法模式 / 无匹配 / 匹配项分别有状态' {
        Remove-PathWildcard -Pattern 'invalid*pattern\sub' -Stage 'M16 Steam'
        $rows = @(ConvertTo-WipeResultArray $script:ResultTargets)
        $rows[0].Status | Should -Be 'failed'
        $rows[0].Unit | Should -Be 'wildcard'

        Reset-WipeResultTargets
        Mock Split-Path { 'C:\Users\tester\AppData' } -ParameterFilter { $Parent }
        Mock Split-Path { 'ssfn*' } -ParameterFilter { $Leaf }
        Mock Test-Path { $true }
        Mock Get-ChildItem { @() }
        Remove-PathWildcard -Pattern 'C:\Users\tester\AppData\ssfn*' -Stage 'M16 Steam'
        $rows = @(ConvertTo-WipeResultArray $script:ResultTargets)
        $rows[0].Status | Should -Be 'not-found'
        $rows[0].Reason | Should -Be 'no-match'
    }

    It '服务停止 / 恢复只记一条目标（Action=service），状态不漂移' {
        Mock Get-Service { [pscustomobject]@{ Name = 'TokenBroker'; Status = 'Running'; StartType = 'Automatic' } }
        Mock Stop-Service { }
        Mock Start-Service { }

        $snapshots = @(Stop-ServiceTracked -Names @('TokenBroker') -Stage 'M20.5 Reg')
        $snapshots.Count | Should -Be 1
        @(ConvertTo-WipeResultArray $script:ResultTargets).Count | Should -Be 0

        Restore-ServiceState -Snapshots $snapshots -Stage 'M20.5 Reg'
        $rows = @(ConvertTo-WipeResultArray $script:ResultTargets)
        $rows.Count | Should -Be 1
        $rows[0].Status | Should -Be 'deleted'
        $rows[0].Action | Should -Be 'service'
        $rows[0].Reason | Should -Be 'service-stopped-then-restored'
    }
}

Describe '结果文件：schema、默认脱敏、-FullReport' {
    BeforeEach {
        Reset-ResultTestState
        Add-WipeTargetResult -Path 'C:\Users\tester\AppData\Local\Temp\secret.txt' -Unit 'path' -Status 'deleted' -Module 'M01' -Stage 'M01 Temp' -Reason 'deleted' -Bytes 42 | Out-Null
        Add-WipeTargetResult -Path 'C:\Users\tester\AppData\Local\Temp\locked.txt' -Unit 'path' -Status 'failed' -Module 'M01' -Stage 'M01 Temp' -Reason 'in use' -ErrorCode 'in-use' | Out-Null
        Add-WipeTargetResult -Path 'C:\Users\tester\AppData\Local\Temp\gone.txt' -Unit 'path' -Status 'not-found' -Module 'M01' -Stage 'M01 Temp' -Reason 'not-found' | Out-Null
        $script:Modules = @([pscustomobject]@{ Id = 'M01'; Name = '临时文件' })
    }

    It '写出 personaldatawipe.results/v1，Warning 为第一个键' {
        $path = Join-Path $TestDrive 'wipe.results.json'
        $written = Write-WipeResultsFile -Path $path -Rows (ConvertTo-WipeResultArray $script:ResultTargets) -Modules $script:Modules
        $written | Should -Be $path
        Test-Path -LiteralPath $path | Should -BeTrue

        $json = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        $json.PSObject.Properties.Name[0] | Should -Be 'Warning'
        $json.SchemaVersion | Should -Be 'personaldatawipe.results/v1'
        $json.Version | Should -Be $script:Version
        $json.PlanHash | Should -Match '^[0-9a-f]{16}$'
        @($json.Targets).Count | Should -Be 3
        foreach ($row in @($json.Targets)) {
            $row.PlanHash | Should -Be $json.PlanHash
            $row.TargetId | Should -Match '^[0-9a-f]{12}$'
            $row.PSObject.Properties.Name | Should -Contain 'DurationMs'
            $row.PSObject.Properties.Name | Should -Contain 'Sensitive'
        }
        $json.Summary.Total | Should -Be 3
        $json.Summary.Deleted | Should -Be 1
        $json.Summary.Failed | Should -Be 1
        $json.Summary.NotFound | Should -Be 1
        $json.LegacyStats | Should -Not -BeNullOrEmpty
    }

    It '默认脱敏：不含用户名，路径替换为 %USERPROFILE%' {
        $path = Join-Path $TestDrive 'wipe.redacted.json'
        Write-WipeResultsFile -Path $path -Rows (ConvertTo-WipeResultArray $script:ResultTargets) -Modules $script:Modules | Out-Null
        $raw = Get-Content -LiteralPath $path -Raw
        $raw | Should -Not -Match 'tester'
        $raw | Should -Match '%USERPROFILE%'
        $json = $raw | ConvertFrom-Json
        $json.FullReport | Should -BeFalse
        $json.Warning | Should -Match '已脱敏'
    }

    It '-FullReport：保留原始路径并提示含个人数据' {
        $path = Join-Path $TestDrive 'wipe.raw.json'
        Write-WipeResultsFile -Path $path -Rows (ConvertTo-WipeResultArray $script:ResultTargets) -Modules $script:Modules -FullReport | Out-Null
        $raw = Get-Content -LiteralPath $path -Raw
        $raw | Should -Match 'tester'
        $json = $raw | ConvertFrom-Json
        $json.FullReport | Should -BeTrue
        $json.Warning | Should -Match '原始个人数据'
        @($json.Targets)[0].Path | Should -Be 'C:\Users\tester\AppData\Local\Temp\secret.txt'
    }

    It '-MaxReportTargets 截断明细时优先保留失败行，只截断 deleted' {
        $path = Join-Path $TestDrive 'wipe.truncated.json'
        Write-WipeResultsFile -Path $path -Rows (ConvertTo-WipeResultArray $script:ResultTargets) -Modules $script:Modules -MaxTargets 1 | Out-Null
        $json = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        # 非 deleted 行共 2 条（failed / not-found）全部保留；预算已用尽，deleted 全被省略
        @($json.Targets).Count | Should -Be 2
        @($json.Targets | Where-Object { $_.Status -eq 'failed' }).Count | Should -Be 1
        $json.Truncated | Should -BeTrue
        $json.Omitted | Should -Be 1
        $json.OmittedByStatus.deleted | Should -Be 1
        $json.OmittedByModule.M01 | Should -Be 1
        $json.Summary.Total | Should -Be 3
    }

    It '-MaxReportTargets 0 表示不限，不产生截断' {
        $path = Join-Path $TestDrive 'wipe.unlimited.json'
        Write-WipeResultsFile -Path $path -Rows (ConvertTo-WipeResultArray $script:ResultTargets) -Modules $script:Modules -MaxTargets 0 | Out-Null
        $json = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        @($json.Targets).Count | Should -Be 3
        $json.Truncated | Should -BeFalse
        $json.Omitted | Should -Be 0
    }

    It 'Summary / LegacyStats / 退出码同源；非目标错误进入 Errors[]' {
        Add-ErrorItem -Stage 'M20.5 Reg' -Message 'module context failure'
        $path = Join-Path $TestDrive 'wipe.consistent.json'
        Write-WipeResultsFile -Path $path -Rows (ConvertTo-WipeResultArray $script:ResultTargets) -Modules $script:Modules | Out-Null
        $json = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        # 1 条 failed 行 + 1 条非目标错误 = 2
        $json.Summary.TargetFailed | Should -Be 1
        $json.Summary.Errors | Should -Be 1
        $json.Summary.Failed | Should -Be 2
        $json.LegacyStats.Failed | Should -Be $json.Summary.Failed
        @($json.Errors).Count | Should -Be 1
        (Get-WipeExitCode -Failed $json.LegacyStats.Failed) | Should -Be 2
    }

    It '扫描截断时 PlanHashTruncated=true / PlanHashComparable=false 并写 Unenumerated' {
        $script:ScanTruncated = $true
        $script:ScanUnenumerated = 3
        $path = Join-Path $TestDrive 'wipe.scantrunc.json'
        Write-WipeResultsFile -Path $path -Rows (ConvertTo-WipeResultArray $script:ResultTargets) -Modules $script:Modules | Out-Null
        $json = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        $json.PlanHash | Should -Match '^[0-9a-f]{16}$'
        $json.PlanHashTruncated | Should -BeTrue
        $json.PlanHashComparable | Should -BeFalse
        $json.Unenumerated | Should -Be 3
    }

    It '凭据类目标不写 Target 原文（占位）' {
        Reset-WipeResultTargets
        Add-WipeTargetResult -Path '<CREDENTIAL_TARGETS>#1' -Unit 'credential' -Status 'deleted' -Module 'M20' -Stage 'M20.6 Cred' | Out-Null
        $path = Join-Path $TestDrive 'wipe.cred.json'
        Write-WipeResultsFile -Path $path -Rows (ConvertTo-WipeResultArray $script:ResultTargets) -Modules @([pscustomobject]@{ Id = 'M20'; Name = '微软账户' }) | Out-Null
        $json = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        @($json.Targets)[0].Path | Should -Be '<CREDENTIAL_TARGETS>#1'
        @($json.Targets)[0].Sensitive | Should -BeTrue
    }
}

Describe 'DryRun：结果只含 planned 与只读观测状态' {
    BeforeEach {
        Reset-ResultTestState
        $script:DryRun = $true
        $script:TestMode = $true
        $script:CurrentModule = 'M01'
        Reset-DryRunTargets
        $script:DryRunTargets = @()
    }

    It 'would-delete → planned；skipped/not-found/受保护/作用域外/需管理员都有只读状态' {
        Add-DryRunTarget -Target 'C:\Users\tester\AppData\Local\Temp\will-go.tmp' -Action 'DeletePath' -Status 'would-delete'
        Add-DryRunTarget -Target 'C:\Users\tester\AppData\Local\Temp\gone.tmp' -Action 'DeletePath' -Status 'skipped' -Detail 'not-found'
        Add-DryRunTarget -Target 'C:\Users\tester\AppData\Local\Temp\wipe.log' -Action 'DeletePath' -Status 'skipped' -Detail 'protected-log-or-report'
        Add-DryRunTarget -Target 'D:\Other\x' -Action 'DeletePath' -Status 'scope-excluded' -Detail 'other-drive'
        Add-DryRunTarget -Target 'C:\Users\tester\AppData\Local\Temp\empty' -Action 'DeletePath' -Status 'skipped' -Detail 'empty-path'
        Add-DryRunTarget -Target 'NgcSvc' -Action 'StopService' -Status 'requires-admin'

        $rows = @(Get-WipeResultRowsFromPlanTargets -Targets $script:DryRunTargets)
        $rows.Count | Should -Be 6
        @($rows | Where-Object { $_.Status -eq 'planned' }).Count | Should -Be 1
        @($rows | Where-Object { $_.Status -eq 'not-found' }).Count | Should -Be 1
        @($rows | Where-Object { $_.Status -eq 'protected' }).Count | Should -Be 1
        @($rows | Where-Object { $_.Status -eq 'out-of-scope' }).Count | Should -Be 1
        @($rows | Where-Object { $_.Status -eq 'skipped' }).Count | Should -Be 2
        $adminRow = @($rows | Where-Object { $_.Path -eq 'NgcSvc' })[0]
        $adminRow.ErrorCode | Should -Be 'requires-admin'
        # DryRun 绝不产生实际删除状态
        @($rows | Where-Object { $_.Status -in @('deleted', 'failed', 'blocked') }).Count | Should -Be 0
        foreach ($row in $rows) { $row.TargetId | Should -Match '^[0-9a-f]{12}$' }
    }

    It '计划目标带 Stage：显式 Stage 优先，缺省回落到模块 ID' {
        Add-DryRunTarget -Target 'C:\Users\tester\AppData\Local\Temp\a.tmp' -Action 'DeletePath' -Status 'would-delete' -Stage 'M01 Temp'
        Add-DryRunTarget -Target 'C:\Users\tester\AppData\Local\Temp\b.tmp' -Action 'DeletePath' -Status 'would-delete'
        $rows = @(Get-WipeResultRowsFromPlanTargets -Targets $script:DryRunTargets)
        $rows[0].Stage | Should -Be 'M01 Temp'
        $rows[1].Stage | Should -Be 'M01'
    }

    It '-PreviewLimit 1 下 DryRun 仍完整枚举，PlanHashComparable=true' {
        $script:PreviewLimit = 1
        $script:MaxScanEntries = 0
        foreach ($i in 1..3) {
            Add-DryRunTarget -Target ("C:\Users\tester\AppData\Local\Temp\{0}.tmp" -f $i) -Action 'DeletePath' -Status 'would-delete' -Stage 'M01 Temp'
        }
        $rows = @(Get-WipeResultRowsFromPlanTargets -Targets $script:DryRunTargets)
        $rows.Count | Should -Be 3
        $path = Join-Path $TestDrive 'wipe.previewlimit.json'
        Write-WipeResultsFile -Path $path -Rows $rows -Modules @([pscustomobject]@{ Id = 'M01'; Name = '临时文件' }) | Out-Null
        $json = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        $json.PlanHashComparable | Should -BeTrue
        $json.PlanHashTruncated | Should -BeFalse
        $json.Unenumerated | Should -Be 0
        @($json.Targets).Count | Should -Be 3
    }

    It 'DryRun 下 Add-WipeTargetResult 不写入实际结果（由计划目标推导）' {
        Add-WipeTargetResult -Path 'C:\Users\tester\x.tmp' -Unit 'path' -Status 'deleted' -Module 'M01' | Should -BeNullOrEmpty
        @(ConvertTo-WipeResultArray $script:ResultTargets).Count | Should -Be 0
    }
}

Describe '结果与计数一致、删除顺序不变' {
    BeforeEach {
        Reset-ResultTestState
        Mock Write-Log { param($Message, $Level) }
        Mock Set-Clipboard { }
        Mock Remove-Item { }
        Mock Test-Path { $true }
        Mock Get-Item {
            [pscustomobject]@{
                PSIsContainer = $false
                Attributes    = [IO.FileAttributes]::Normal
                Length        = 16
            }
        }
    }

    It '每条结果与 Stats 增量一一对应（deleted / failed / skipped 桶）' {
        Mock Remove-TreeSafe { [pscustomobject]@{ LinksRemoved = 0; FilesDeleted = 1; DirectoriesDeleted = 0 } }
        Remove-PathSafe -Path 'C:\Users\tester\a.tmp' -Stage 'M01 Temp' | Out-Null
        Remove-PathSafe -Path 'C:\Users\tester\b.tmp' -Stage 'M01 Temp' | Out-Null

        Mock Remove-TreeSafe { throw 'in use' }
        Remove-PathSafe -Path 'C:\Users\tester\c.tmp' -Stage 'M01 Temp' | Out-Null

        Mock Test-Path { $false }
        Mock Get-Item { $null }
        Remove-PathSafe -Path 'C:\Users\tester\missing.tmp' -Stage 'M01 Temp' | Out-Null
        Remove-PathSafe -Path '' -Stage 'M01 Temp' | Out-Null

        $rows = @(ConvertTo-WipeResultArray $script:ResultTargets)
        @($rows | Where-Object { $_.Status -eq 'deleted' }).Count | Should -Be $script:Stats.Deleted
        @($rows | Where-Object { $_.Status -eq 'failed' }).Count | Should -Be $script:Stats.Failed
        $skippedBucket = @($rows | Where-Object { $_.Status -in @('skipped', 'not-found', 'protected', 'out-of-scope') }).Count
        $skippedBucket | Should -Be $script:Stats.Skipped
        $rows.Count | Should -Be ($script:Stats.Deleted + $script:Stats.Failed + $script:Stats.Skipped)
    }

    It 'M03 的删除顺序与结果顺序一致，且 TargetId 唯一' {
        Mock Remove-TreeSafe {
            param($Path)
            $script:RealDeleteOrder += $Path
            [pscustomobject]@{ LinksRemoved = 0; FilesDeleted = 1; DirectoriesDeleted = 0 }
        }
        $script:RealDeleteOrder = @()
        $script:CurrentModule = 'M03'

        Invoke-M03Traces

        $rows = @(ConvertTo-WipeResultArray $script:ResultTargets)
        $pathRows = @($rows | Where-Object { $_.Unit -eq 'path' })
        $pathRows.Count | Should -Be $script:RealDeleteOrder.Count
        (($pathRows | ForEach-Object { $_.Path }) -join '|') | Should -Be ($script:RealDeleteOrder -join '|')
        @($rows | ForEach-Object { $_.TargetId } | Sort-Object -Unique).Count | Should -Be $rows.Count
        # 注册表目标排在路径目标之后（与模块内调用顺序一致）
        $lastPathIndex = [array]::LastIndexOf([object[]]$rows.Status, 'deleted')
        @($rows | Where-Object { $_.Unit -eq 'registry-key' }).Count | Should -Be 7
        $rows[-1].Unit | Should -Be 'registry-key'
        $lastPathIndex | Should -BeGreaterThan -1
    }
}

Describe '参数：-ResultPath / -FullReport 的边界' {
    BeforeEach {
        Reset-ResultTestState
        Mock Test-IsAdministrator { $true }
        Mock Register-EngineEvent { }
        Mock Register-ObjectEvent { }
    }

    It '-ResultPath 非 .json → 退出码 4' {
        $code = Start-PersonalDataWipe -Modules M01 -NonInteractive -Yes -ResultPath (Join-Path $TestDrive 'wipe.txt')
        $code | Should -Be 4
    }

    It '-Doctor 与 -ResultPath 组合 → 退出码 4' {
        $code = Start-PersonalDataWipe -Doctor -NonInteractive -ResultPath (Join-Path $TestDrive 'wipe.json')
        $code | Should -Be 4
    }

    It '真实运行写出结果文件（默认路径由 -LogPath 派生）' {
        # 只验证结果文件契约：枚举与删除全部 mock，绝不触碰真实文件
        Mock Get-WipeModuleChildItem { @() }
        Mock Test-Path { $false }
        Mock Remove-PathSafe { $true }
        Mock Remove-PathWildcard { }
        $logPath = Join-Path $TestDrive 'wipe.log'
        $code = Start-PersonalDataWipe -Modules M01 -NonInteractive -Yes -LogPath $logPath
        $code | Should -Be 0
        $resultPath = [IO.Path]::ChangeExtension($logPath, '.results.json')
        # Test-Path 在本用例被 mock 为 false，这里直接用文件系统 API 断言
        [IO.File]::Exists($resultPath) | Should -BeTrue
        $json = Get-Content -LiteralPath $resultPath -Raw | ConvertFrom-Json
        $json.SchemaVersion | Should -Be 'personaldatawipe.results/v1'
        $json.Mode | Should -Be 'real'
    }

    It '源码层面：结果文件与摘要同目录、-FullReport 同时作用于计划报告与结果文件' {
        $script:SourceText | Should -Match 'summary\\\.json'
        $script:SourceText | Should -Match 'results\.json'
        $script:SourceText | Should -Match 'FullReport 仅用于 -DryRun 计划报告与'
    }
}
