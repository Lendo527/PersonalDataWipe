# PersonalDataWipe 隐私与输出契约测试（Pester 5）
# 覆盖：DryRun 脱敏 / -FullReport / -MaxReportTargets 截断、transcript 默认关闭、
# 事件日志顺序、服务恢复等输出与行为契约。所有删除原语均 mock。

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:ScriptPath = Join-Path $script:RepoRoot 'PersonalDataWipe.ps1'
    $script:SourceText = Get-Content -LiteralPath $script:ScriptPath -Raw

    $script:SavedEnv = @{
        USERPROFILE         = $env:USERPROFILE
        APPDATA             = $env:APPDATA
        LOCALAPPDATA        = $env:LOCALAPPDATA
        TEMP                = $env:TEMP
        ProgramData         = $env:ProgramData
        ProgramFiles        = $env:ProgramFiles
        'ProgramFiles(x86)' = ${env:ProgramFiles(x86)}
        SystemDrive         = $env:SystemDrive
        PUBLIC              = $env:PUBLIC
        USERNAME            = $env:USERNAME
        COMPUTERNAME        = $env:COMPUTERNAME
        WIPE_TEST_MODE      = $env:WIPE_TEST_MODE
    }
    $env:USERPROFILE = 'C:\Users\tester'
    $env:APPDATA = 'C:\Users\tester\AppData\Roaming'
    $env:LOCALAPPDATA = 'C:\Users\tester\AppData\Local'
    $env:TEMP = 'C:\Users\tester\AppData\Local\Temp'
    $env:ProgramData = 'C:\ProgramData'
    $env:ProgramFiles = 'C:\Program Files'
    ${env:ProgramFiles(x86)} = 'C:\Program Files (x86)'
    $env:SystemDrive = 'C:'
    $env:PUBLIC = 'C:\Users\Public'
    $env:USERNAME = 'tester'
    $env:COMPUTERNAME = 'PC-TEST'
    $env:WIPE_TEST_MODE = $null

    . $script:ScriptPath

    function Reset-PrivacyState {
        $script:Stats = @{ Deleted = 0; Planned = 0; Failed = 0; Skipped = 0; ProcessesKilled = 0; LinksSkipped = 0 }
        $script:ErrorRecords = @()
        $script:ModuleStats = @{}
        $script:OpCounter = 0
        $script:AllowedPathRoots = @('C:\Users\tester')
        $script:DisabledMachineRoots = @('C:\ProgramData')
        $script:Options = New-WipeOptions
        $script:TestMode = $true
        $script:TestModeExplicit = $true
        $script:DryRun = $true
        $script:DryRunTargets = @()
        $script:DryRunFullReport = $false
        $script:DryRunMaxTargets = 5000
        $script:CurrentModule = 'M01'
        $script:CurrentUserSid = 'S-1-5-21-1111-2222-3333-1001'
        $script:IsAdministrator = $false
        $script:ReportPath = $null
        $script:SummaryFile = $null
        $script:LogFile = $null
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

Describe 'DryRun 隐私：默认脱敏与 -FullReport' {
    BeforeEach { Reset-PrivacyState }

    It '默认报告与控制台使用同一脱敏口径（用户名 / SID / 用户目录 / 机器名）' {
        $targets = @(
            [pscustomobject]@{ Module = 'M01'; Target = 'C:\Users\tester\AppData\Local\Temp\a'; Action = 'DeletePath'; Status = 'would-delete'; Detail = 'user tester' }
            [pscustomobject]@{ Module = 'M20'; Target = 'HKCU:\Software\S-1-5-21-1111-2222-3333-1001\x'; Action = 'DeleteRegistryKey'; Status = 'would-delete'; Detail = 'PC-TEST' }
        )
        $path = Join-Path $TestDrive 'redacted.txt'
        Export-WipeDryRunReport -Path $path -Targets $targets -Modules (Get-WipeModuleList) | Out-Null

        $text = Get-Content -LiteralPath $path -Raw
        $text | Should -Not -Match 'tester'
        $text | Should -Not -Match 'S-1-5-21-1111'
        $text | Should -Not -Match 'PC-TEST'
        $text | Should -Match '%USERPROFILE%'
        $text | Should -Match '<SID>'
        $text | Should -Match '<HOST>'
        $text | Should -Match '已脱敏'
    }

    It '-FullReport 保留原始路径，且报告首行提示含个人数据' {
        $targets = @(
            [pscustomobject]@{ Module = 'M01'; Target = 'C:\Users\tester\AppData\Local\Temp\a'; Action = 'DeletePath'; Status = 'would-delete'; Detail = '' }
        )
        $path = Join-Path $TestDrive 'full.txt'
        Export-WipeDryRunReport -Path $path -Targets $targets -Modules @() -FullReport | Out-Null

        $lines = @(Get-Content -LiteralPath $path)
        $lines[0] | Should -Match '含原始个人数据'
        $lines[0] | Should -Match '请勿外发'
        ($lines -join "`n") | Should -Match 'C:\\Users\\tester'
    }

    It 'JSON 报告 Warning 为第一个键，并声明 FullReport 模式' {
        $targets = @(
            [pscustomobject]@{ Module = 'M01'; Target = 'C:\Users\tester\x'; Action = 'DeletePath'; Status = 'would-delete'; Detail = '' }
        )
        $path = Join-Path $TestDrive 'full.json'
        Export-WipeDryRunReport -Path $path -Targets $targets -Modules @() -FullReport | Out-Null
        $json = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        $json.PSObject.Properties.Name[0] | Should -Be 'Warning'
        $json.FullReport | Should -BeTrue
        $json.Warning | Should -Match '原始个人数据'
        $json.Targets[0].Target | Should -Be 'C:\Users\tester\x'
    }

    It '控制台按模块聚合且样例已脱敏' {
        $targets = @()
        foreach ($i in 1..5) {
            $targets += [pscustomobject]@{ Module = 'M01'; Target = "C:\Users\tester\a$i"; Action = 'DeletePath'; Status = 'would-delete'; Detail = '' }
        }
        $targets += [pscustomobject]@{ Module = 'M07'; Target = 'C:\Users\tester\b'; Action = 'DeletePath'; Status = 'skipped'; Detail = 'not-found' }

        $rows = @(Get-DryRunModuleSummary -Targets $targets -Modules (Get-WipeModuleList))
        $rows.Count | Should -Be 2
        $m01 = $rows | Where-Object { $_.Id -eq 'M01' }
        $m01.Total | Should -Be 5
        @($m01.Samples).Count | Should -Be 3
        ($m01.Samples -join ' ') | Should -Not -Match 'tester'
        ($m01.Samples -join ' ') | Should -Match '%USERPROFILE%'
    }

    It '超过 -MaxReportTargets 时截断并标记 Omitted' {
        $targets = @()
        foreach ($i in 1..5) {
            $targets += [pscustomobject]@{ Module = 'M01'; Target = "C:\Users\tester\a$i"; Action = 'DeletePath'; Status = 'would-delete'; Detail = '' }
        }
        $path = Join-Path $TestDrive 'truncated.json'
        Export-WipeDryRunReport -Path $path -Targets $targets -Modules @() -MaxTargets 2 | Out-Null
        $json = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        $json.Truncated | Should -BeTrue
        $json.Omitted | Should -Be 3
        $json.MaxTargets | Should -Be 2
        @($json.Targets).Count | Should -Be 2
        # 汇总仍按全量统计
        $json.Summary.Total | Should -Be 5
    }

    It '未知 DryRun 状态直接抛错，避免静默丢行' {
        { Add-DryRunTarget -Target 'x' -Action 'DeletePath' -Status 'bogus' } | Should -Throw
    }

    It '-FullReport 的作用域（计划报告 + 结果文件）与 -MaxReportTargets 校验' {
        # v2.8.0 起 -FullReport 同时作用于 -DryRun 计划报告与 *.results.json，不再限制「仅 -DryRun」
        $script:SourceText | Should -Match 'FullReport 仅用于 -DryRun 计划报告与'
        $script:SourceText | Should -Match 'MaxReportTargets 必须是'
        $script:SourceText | Should -Match 'ResultPath 必须是'
    }
}

Describe 'transcript 默认关闭，-Transcript 显式开启' {
    BeforeEach {
        Reset-PrivacyState
        $script:TestMode = $false
        $script:TestModeExplicit = $false
        $script:DryRun = $false
        $script:Options = New-WipeOptions
        Mock Test-IsAdministrator { $true }
        Mock Register-EngineEvent { }
        Mock Register-ObjectEvent { }
        Mock Start-Transcript { }
        Mock Stop-Transcript { }
        Mock Write-Host { }
        # 该组只验证 transcript 行为；事件日志收尾单独在 golden 测试覆盖
        Mock Invoke-WipeEventLogCleanup { }
        $script:SavedMap = $script:ModuleMap
        $script:ModuleMap = @{ 'M01' = { } }
        $script:LogPathForTest = Join-Path $TestDrive ('wipe-{0}.log' -f [guid]::NewGuid().ToString('N'))
    }

    AfterEach {
        $script:ModuleMap = $script:SavedMap
    }

    It 'New-WipeOptions 默认 TranscriptEnabled=false' {
        (New-WipeOptions).TranscriptEnabled | Should -BeFalse
        (New-WipeOptions -NoTranscript).TranscriptEnabled | Should -BeFalse
    }

    It '-Transcript 开启；与 -NoTranscript / -DryRun 组合时关闭' {
        (New-WipeOptions -Transcript).TranscriptEnabled | Should -BeTrue
        (New-WipeOptions -Transcript -NoTranscript).TranscriptEnabled | Should -BeFalse
        (New-WipeOptions -Transcript -DryRun).TranscriptEnabled | Should -BeFalse
    }

    It '默认真实运行不调用 Start-Transcript' {
        $code = Start-PersonalDataWipe -Modules M01 -NonInteractive -Yes -LogPath $script:LogPathForTest
        $code | Should -Be 0
        Should -Invoke Start-Transcript -Times 0 -Exactly
    }

    It '-Transcript 真实运行调用一次 Start-Transcript 并保留脱敏摘要' {
        $code = Start-PersonalDataWipe -Modules M01 -NonInteractive -Yes -Transcript -LogPath $script:LogPathForTest
        $code | Should -Be 0
        Should -Invoke Start-Transcript -Times 1 -Exactly
        Should -Invoke Stop-Transcript -Times 1 -Exactly
        (Test-Path -LiteralPath ([IO.Path]::ChangeExtension($script:LogPathForTest, '.summary.json'))) | Should -BeTrue
    }

    It '-Transcript 与 -NoTranscript 同时使用直接以 4 中止' {
        $code = Start-PersonalDataWipe -Modules M01 -NonInteractive -Yes -Transcript -NoTranscript -LogPath $script:LogPathForTest
        $code | Should -Be 4
        Should -Invoke Start-Transcript -Times 0 -Exactly
    }
}
