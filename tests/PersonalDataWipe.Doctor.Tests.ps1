# PersonalDataWipe Doctor 只读体检测试（Pester 5）
# 约束：只调用 Doctor 只读函数 / mock 采集；绝不执行真实删除、注册表写入、服务操作或进程终止。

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

    # 非 Windows 环境缺少服务相关 cmdlet；提供占位函数，保证 Pester 的 Mock 可拦截
    foreach ($stubName in @('Get-Service', 'Stop-Service', 'Start-Service')) {
        if (-not (Get-Command -Name $stubName -ErrorAction SilentlyContinue)) {
            $body = 'param([string]$Name, [switch]$Force)'
            Set-Item -Path "function:$stubName" -Value ([scriptblock]::Create($body))
        }
    }

    function Reset-DoctorState {
        $script:Stats = @{ Deleted = 0; Planned = 0; Failed = 0; Skipped = 0; ProcessesKilled = 0; LinksSkipped = 0 }
        $script:ErrorRecords = @()
        $script:ModuleStats = @{}
        $script:OpCounter = 0
        $script:AllowedPathRoots = @(
            'C:\Users\tester'
            'C:\Users\tester\AppData\Roaming'
            'C:\Users\tester\AppData\Local'
            'C:\Users\tester\AppData\Local\Temp'
        )
        $script:DisabledMachineRoots = @('C:\ProgramData', 'C:\Program Files', 'C:\Program Files (x86)')
        $script:Options = New-WipeOptions
        $script:TestMode = $false
        $script:TestModeExplicit = $false
        $script:DryRun = $false
        $script:DoctorMode = $false
        $script:DryRunTargets = @()
        $script:CurrentModule = 'Unknown'
        $script:CurrentUserSid = 'S-1-5-21-1111-2222-3333-1001'
        $script:IsAdministrator = $false
        $script:ReportPath = $null
        $script:SummaryFile = $null
        $script:LogFile = $null
        $script:LastPlan = $null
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

Describe 'Doctor 检查 1：PowerShell 版本 / edition' {
    It '5.1 Desktop => PASS' {
        $check = Test-WipeDoctorPowerShellVersion -PSVersion ([version]'5.1.22621.1') -Edition 'Desktop'
        $check.Id | Should -Be 'PSVersion'
        $check.Status | Should -Be 'PASS'
        $check.Actual | Should -Match '5\.1'
        $check.Blocking | Should -BeFalse
    }

    It '7.x Core => PASS 并提示 PasswordVault 限制' {
        $check = Test-WipeDoctorPowerShellVersion -PSVersion ([version]'7.4.6') -Edition 'Core'
        $check.Status | Should -Be 'PASS'
        $check.Suggestion | Should -Match 'PasswordVault'
    }

    It '6.x => WARN' {
        $check = Test-WipeDoctorPowerShellVersion -PSVersion ([version]'6.2.7') -Edition 'Core'
        $check.Status | Should -Be 'WARN'
    }

    It '低于 5.1 => FAIL 且阻断' {
        $check = Test-WipeDoctorPowerShellVersion -PSVersion ([version]'4.0') -Edition 'Desktop'
        $check.Status | Should -Be 'FAIL'
        $check.Blocking | Should -BeTrue
    }

    It 'edition 与主版本不匹配 => WARN' {
        $check = Test-WipeDoctorPowerShellVersion -PSVersion ([version]'5.1.22621.1') -Edition 'Core'
        $check.Status | Should -Be 'WARN'
    }
}

Describe 'Doctor 检查 2：管理员权限' {
    It '已提权 => PASS' {
        $check = Test-WipeDoctorAdministrator -IsAdministrator $true
        $check.Status | Should -Be 'PASS'
        $check.Blocking | Should -BeFalse
    }

    It '未提权 + DryRun => WARN 且非阻断' {
        $check = Test-WipeDoctorAdministrator -IsAdministrator $false -DryRun $true
        $check.Status | Should -Be 'WARN'
        $check.Blocking | Should -BeFalse
    }

    It '未提权（单独 Doctor）=> FAIL 且阻断' {
        $check = Test-WipeDoctorAdministrator -IsAdministrator $false -DryRun $false
        $check.Status | Should -Be 'FAIL'
        $check.Blocking | Should -BeTrue
    }
}

Describe 'Doctor 检查 3：执行策略与 MOTW' {
    It '策略允许且无 MOTW => PASS' {
        $check = Test-WipeDoctorExecutionPolicy -EffectivePolicy 'RemoteSigned'
        $check.Status | Should -Be 'PASS'
        $check.Blocking | Should -BeFalse
    }

    It '仅受限策略 => WARN' {
        $check = Test-WipeDoctorExecutionPolicy -EffectivePolicy 'Restricted'
        $check.Status | Should -Be 'WARN'
        $check.Suggestion | Should -Match '不会自动修改执行策略'
    }

    It '仅 MOTW => WARN' {
        $check = Test-WipeDoctorExecutionPolicy -EffectivePolicy 'RemoteSigned' -MotwPresent $true -ScriptPath 'C:\tools\PersonalDataWipe.ps1'
        $check.Status | Should -Be 'WARN'
        $check.Actual | Should -Match '存在'
        $check.Suggestion | Should -Match 'Unblock-File'
    }

    It 'MOTW + 受限策略 => FAIL' {
        $check = Test-WipeDoctorExecutionPolicy -EffectivePolicy 'Restricted' -MotwPresent $true
        $check.Status | Should -Be 'FAIL'
        $check.Blocking | Should -BeFalse
    }

    It '无法读取策略 => WARN' {
        $check = Test-WipeDoctorExecutionPolicy -EffectivePolicy ''
        $check.Status | Should -Be 'WARN'
    }
}

Describe 'Doctor 检查 4：日志 / 报告路径可写' {
    It '默认首选可写 => PASS' {
        $check = Test-WipeDoctorStoragePaths -CandidateDirectories @('C:\logs1', 'C:\logs2') -Probe { param($p) $true }
        $check.Status | Should -Be 'PASS'
        $check.Actual | Should -Match '可写'
    }

    It '首选不可写、第二可写 => WARN' {
        $check = Test-WipeDoctorStoragePaths -CandidateDirectories @('C:\blocked', 'C:\writable') `
            -Probe { param($p) $p -like '*writable*' }
        $check.Status | Should -Be 'WARN'
        $check.Actual | Should -Match '回退'
    }

    It '全部候选不可写 => FAIL' {
        $check = Test-WipeDoctorStoragePaths -CandidateDirectories @('C:\blocked1', 'C:\blocked2') -Probe { param($p) $false }
        $check.Status | Should -Be 'FAIL'
        $check.Actual | Should -Match '均不可写'
    }

    It '指定 -LogPath 可写 => PASS' {
        $check = Test-WipeDoctorStoragePaths -LogPath 'C:\logs\wipe.log' -Probe { param($p) $p -like '*C:\logs*' }
        $check.Status | Should -Be 'PASS'
        $check.Actual | Should -Match '指定 -LogPath 可写'
    }

    It '指定 -LogPath 不可写但候选可写 => WARN' {
        $check = Test-WipeDoctorStoragePaths -LogPath 'C:\blocked\wipe.log' -CandidateDirectories @('C:\writable') `
            -Probe { param($p) $p -like '*writable*' }
        $check.Status | Should -Be 'WARN'
        $check.Suggestion | Should -Match '父目录权限'
    }

    It '报告父目录不可写 => FAIL' {
        $check = Test-WipeDoctorStoragePaths -CandidateDirectories @('C:\writable') -ReportPath 'C:\blocked\doctor.json' `
            -Probe { param($p) $p -like '*writable*' }
        $check.Status | Should -Be 'FAIL'
        $check.Actual | Should -Match '报告父目录不可写'
    }

    It '真实探针：可写目录 PASS，文件冒充目录 FAIL，且不留下探针文件' {
        (Test-WipeDoctorDirectoryWritable -Path $TestDrive) | Should -BeTrue
        $fakeDir = Join-Path $TestDrive 'not-a-directory'
        Set-Content -LiteralPath $fakeDir -Value 'x'
        (Test-WipeDoctorDirectoryWritable -Path $fakeDir) | Should -BeFalse
        @(Get-ChildItem -LiteralPath $TestDrive -Filter '.wipe-doctor-*.tmp' -Force -ErrorAction SilentlyContinue).Count | Should -Be 0
    }
}

Describe 'Doctor 检查 5：磁盘剩余空间' {
    It '系统盘剩余充足 => PASS' {
        $check = Test-WipeDoctorDiskSpace -SystemDrive 'C:' -Drives @(
            [pscustomobject]@{ Name = 'C'; FreeBytes = [long]10GB; TotalBytes = [long]100GB }
        )
        $check.Status | Should -Be 'PASS'
        $check.Actual | Should -Match '剩余'
    }

    It '剩余 100 MB - 1 GB => WARN' {
        $check = Test-WipeDoctorDiskSpace -SystemDrive 'C:' -Drives @(
            [pscustomobject]@{ Name = 'C'; FreeBytes = [long]500MB; TotalBytes = [long]100GB }
        )
        $check.Status | Should -Be 'WARN'
        $check.Suggestion | Should -Match '1 GB'
    }

    It '剩余低于 100 MB => FAIL' {
        $check = Test-WipeDoctorDiskSpace -SystemDrive 'C:' -Drives @(
            [pscustomobject]@{ Name = 'C'; FreeBytes = [long]50MB; TotalBytes = [long]100GB }
        )
        $check.Status | Should -Be 'FAIL'
    }

    It '未获取到磁盘信息 => WARN' {
        $check = Test-WipeDoctorDiskSpace -SystemDrive 'C:' -Drives @()
        $check.Status | Should -Be 'WARN'
        $check.Actual | Should -Match '未获取'
    }
}

Describe 'Doctor 检查 6：用户目录 / Known Folder / junction' {
    It '目录一致且无链接 => PASS' {
        $check = Test-WipeDoctorUserPaths -UserProfile 'C:\Users\tester' -AppData 'C:\Users\tester\AppData\Roaming' `
            -LocalAppData 'C:\Users\tester\AppData\Local' -KnownUserProfile 'C:\Users\tester' `
            -KnownAppData 'C:\Users\tester\AppData\Roaming' -KnownLocalAppData 'C:\Users\tester\AppData\Local'
        $check.Status | Should -Be 'PASS'
        $check.Blocking | Should -BeFalse
    }

    It 'Known Folder 重定向 => WARN' {
        $check = Test-WipeDoctorUserPaths -UserProfile 'C:\Users\tester' -KnownUserProfile 'D:\Users\tester'
        $check.Status | Should -Be 'WARN'
        $check.Actual | Should -Match '重定向 1 项'
        $check.Suggestion | Should -Match 'IncludeOtherDrives'
    }

    It '目标根上存在 junction / 链接 => WARN' {
        $check = Test-WipeDoctorUserPaths -UserProfile 'C:\Users\tester' `
            -ReparsePaths @('C:\Users\tester\AppData\Local\Temp')
        $check.Status | Should -Be 'WARN'
        $check.Actual | Should -Match 'junction/链接 1 个'
        $check.Suggestion | Should -Match 'REJECT'
    }

    It 'USERPROFILE 为空 => FAIL 且阻断' {
        $check = Test-WipeDoctorUserPaths -UserProfile ''
        $check.Status | Should -Be 'FAIL'
        $check.Blocking | Should -BeTrue
    }
}

Describe 'Doctor 检查 7：相关服务状态（只读）' {
    It '全部运行 => PASS' {
        $check = Test-WipeDoctorServices -Services @(
            [pscustomobject]@{ Name = 'TokenBroker'; Status = 'Running' }
            [pscustomobject]@{ Name = 'wlidsvc'; Status = 'Running' }
            [pscustomobject]@{ Name = 'NgcSvc'; Status = 'Running' }
        )
        $check.Status | Should -Be 'PASS'
    }

    It '服务缺失 => WARN' {
        $check = Test-WipeDoctorServices -Services @(
            [pscustomobject]@{ Name = 'TokenBroker'; Status = 'Running' }
            [pscustomobject]@{ Name = 'wlidsvc'; Status = 'NotFound' }
        ) -RequiredNames @('TokenBroker', 'wlidsvc', 'NgcSvc')
        $check.Status | Should -Be 'WARN'
        $check.Actual | Should -Match 'NotFound'
    }

    It '服务未运行 => WARN' {
        $check = Test-WipeDoctorServices -RequiredNames @('TokenBroker') -Services @(
            [pscustomobject]@{ Name = 'TokenBroker'; Status = 'Stopped' }
        )
        $check.Status | Should -Be 'WARN'
        $check.Suggestion | Should -Match '不会启动/停止服务'
    }

    It '无法查询服务 => FAIL' {
        $check = Test-WipeDoctorServices -QueryFailed $true
        $check.Status | Should -Be 'FAIL'
        $check.Blocking | Should -BeFalse
    }
}

Describe 'Doctor 检查 8：OS build / 长路径' {
    It 'Win11 + LongPathsEnabled => PASS' {
        $check = Test-WipeDoctorOsBuild -WindowsHost $true -OSDescription 'Microsoft Windows 11' `
            -BuildNumber 22631 -LongPathsEnabled $true
        $check.Status | Should -Be 'PASS'
        $check.Actual | Should -Match '22631'
    }

    It '长路径未启用 => WARN' {
        $check = Test-WipeDoctorOsBuild -WindowsHost $true -OSDescription 'Microsoft Windows 10' `
            -BuildNumber 19045 -LongPathsEnabled $false
        $check.Status | Should -Be 'WARN'
        $check.Suggestion | Should -Match 'LongPathsEnabled'
    }

    It 'build 过旧 => WARN' {
        $check = Test-WipeDoctorOsBuild -WindowsHost $true -OSDescription 'Microsoft Windows 10' `
            -BuildNumber 17134 -LongPathsEnabled $true
        $check.Status | Should -Be 'WARN'
        $check.Suggestion | Should -Match '1809'
    }

    It '非 Windows => FAIL 且阻断' {
        $check = Test-WipeDoctorOsBuild -WindowsHost $false -OSDescription 'Debian GNU/Linux'
        $check.Status | Should -Be 'FAIL'
        $check.Blocking | Should -BeTrue
    }
}

Describe 'Doctor 汇总与退出码' {
    It '全 PASS/WARN => 退出码 0' {
        $checks = @(
            New-WipeDoctorCheck -Id 'A' -Name 'A' -Status 'PASS' -Actual 'ok' -Expected 'ok'
            New-WipeDoctorCheck -Id 'B' -Name 'B' -Status 'WARN' -Actual 'warn' -Expected 'ok'
        )
        $summary = Get-WipeDoctorSummary -Checks $checks
        $summary.Total | Should -Be 2
        $summary.Pass | Should -Be 1
        $summary.Warn | Should -Be 1
        $summary.Fail | Should -Be 0
        $summary.ExitCode | Should -Be 0
    }

    It '存在 FAIL => 退出码 2，并统计阻断项' {
        $checks = @(
            New-WipeDoctorCheck -Id 'A' -Name 'A' -Status 'FAIL' -Actual 'bad' -Expected 'ok' -Blocking $true
            New-WipeDoctorCheck -Id 'B' -Name 'B' -Status 'FAIL' -Actual 'bad' -Expected 'ok' -Blocking $false
        )
        $summary = Get-WipeDoctorSummary -Checks $checks
        $summary.Fail | Should -Be 2
        $summary.BlockingFail | Should -Be 1
        $summary.ExitCode | Should -Be 2
    }

    It '空结果 => 退出码 0' {
        $summary = Get-WipeDoctorSummary -Checks @()
        $summary.Total | Should -Be 0
        $summary.ExitCode | Should -Be 0
    }
}

Describe 'Doctor 控制台输出' {
    It '包含 PASS/WARN/FAIL、实际值、期望值、阻断与汇总' {
        $checks = @(
            New-WipeDoctorCheck -Id 'A' -Name '检查 A' -Status 'PASS' -Actual '实际 A' -Expected '期望 A'
            New-WipeDoctorCheck -Id 'B' -Name '检查 B' -Status 'WARN' -Actual '实际 B' -Expected '期望 B' -Suggestion '建议 B'
            New-WipeDoctorCheck -Id 'C' -Name '检查 C' -Status 'FAIL' -Actual '实际 C' -Expected '期望 C' -Blocking $true
        )
        $summary = Get-WipeDoctorSummary -Checks $checks
        $text = (Format-WipeDoctorConsole -Checks $checks -Summary $summary) -join "`n"
        $text | Should -Match 'PersonalDataWipe Doctor'
        $text | Should -Match '\[PASS\] 检查 A'
        $text | Should -Match '\[WARN\] 检查 B'
        $text | Should -Match '\[FAIL\] 检查 C'
        $text | Should -Match '实际: 实际 A'
        $text | Should -Match '期望: 期望 A'
        $text | Should -Match '阻断: 是'
        $text | Should -Match '建议: 建议 B'
        $text | Should -Match '汇总: PASS 1 \| WARN 1 \| FAIL 1'
        $text | Should -Match '退出码 2'
    }

    It '-Doctor -DryRun 提示继续生成计划摘要' {
        $checks = @(New-WipeDoctorCheck -Id 'A' -Name 'A' -Status 'PASS' -Actual 'ok' -Expected 'ok')
        $text = (Format-WipeDoctorConsole -Checks $checks -DryRun) -join "`n"
        $text | Should -Match 'doctor\+dry-run'
        $text | Should -Match '继续生成 DryRun'
    }
}

Describe 'Doctor 报告：JSON / 文本与脱敏' {
    It 'JSON 报告 Warning 首键、含 Summary/Checks/ExitCode，并默认脱敏' {
        $checks = @(
            New-WipeDoctorCheck -Id 'UserPaths' -Name '用户目录' -Status 'WARN' `
                -Actual 'C:\Users\tester\AppData\Local\Temp；SID S-1-5-21-1111-2222-3333-1001；PC-TEST；tester' `
                -Expected 'C:\Users\tester' -Suggestion '检查 C:\Users\tester' -Blocking $false
        )
        $path = Join-Path $TestDrive 'doctor.json'
        Export-WipeDoctorReport -Path $path -Checks $checks | Out-Null
        $json = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        $json.PSObject.Properties.Name[0] | Should -Be 'Warning'
        $json.Tool | Should -Be 'PersonalDataWipe'
        $json.Mode | Should -Be 'doctor'
        $json.Doctor.Summary.Total | Should -Be 1
        $json.Doctor.ExitCode | Should -Be 0
        @($json.Doctor.Checks).Count | Should -Be 1
        $actual = [string]$json.Doctor.Checks[0].Actual
        $actual | Should -Match '%USERPROFILE%'
        $actual | Should -Match '<SID>'
        $actual | Should -Match '<HOST>'
        $actual | Should -Not -Match 'tester'
        $json.Warning | Should -Match '已脱敏'
    }

    It '文本报告首行提示已脱敏，且不含用户名' {
        $checks = @(
            New-WipeDoctorCheck -Id 'Storage' -Name '日志路径' -Status 'PASS' `
                -Actual 'C:\Users\tester\AppData\Local\Temp\wipe.log' -Expected '可写' -Blocking $false
        )
        $path = Join-Path $TestDrive 'doctor.txt'
        Export-WipeDoctorReport -Path $path -Checks $checks | Out-Null
        $lines = @(Get-Content -LiteralPath $path)
        $lines[0] | Should -Match '已脱敏'
        $text = $lines -join "`n"
        $text | Should -Match '\[PASS\] Storage'
        $text | Should -Match '%USERPROFILE%'
        $text | Should -Not -Match 'tester'
    }
}

Describe 'Doctor 端到端：退出码 / 只读 / ISE / -Doctor -DryRun' {
    BeforeEach {
        Reset-DoctorState
        $script:SavedModuleMap = $script:ModuleMap
        $script:ModuleMap = @{ 'M01' = { } }
        Mock Register-EngineEvent { }
        Mock Register-ObjectEvent { }
        Mock Invoke-WipeEventLogCleanup { }
        Mock Remove-PathSafe { }
        Mock Remove-RegistryKey { }
        Mock Remove-TreeSafe { }
        Mock Stop-Service { }
        Mock Start-Service { }
        Mock Stop-Process { }
        Mock Start-Transcript { }
        Mock Invoke-NativeCommand { }
    }

    AfterEach {
        $script:ModuleMap = $script:SavedModuleMap
    }

    It '全部 PASS/WARN => 退出码 0，且不调用删除/服务/进程/transcript' {
        Mock Get-WipeDoctorChecks {
            @(
                New-WipeDoctorCheck -Id 'A' -Name 'A' -Status 'PASS' -Actual 'ok' -Expected 'ok'
                New-WipeDoctorCheck -Id 'B' -Name 'B' -Status 'WARN' -Actual 'warn' -Expected 'ok'
            )
        }
        $code = Start-PersonalDataWipe -Doctor -NonInteractive
        $code | Should -Be 0
        Should -Invoke Remove-PathSafe -Times 0 -Exactly
        Should -Invoke Remove-RegistryKey -Times 0 -Exactly
        Should -Invoke Remove-TreeSafe -Times 0 -Exactly
        Should -Invoke Stop-Service -Times 0 -Exactly
        Should -Invoke Start-Service -Times 0 -Exactly
        Should -Invoke Stop-Process -Times 0 -Exactly
        Should -Invoke Start-Transcript -Times 0 -Exactly
        Should -Invoke Invoke-NativeCommand -Times 0 -Exactly
        $script:TranscriptActive | Should -BeFalse
        $script:SummaryFile | Should -BeNullOrEmpty
    }

    It '存在 FAIL => 退出码 2' {
        Mock Get-WipeDoctorChecks {
            @(New-WipeDoctorCheck -Id 'A' -Name 'A' -Status 'FAIL' -Actual 'bad' -Expected 'ok' -Blocking $true)
        }
        $code = Start-PersonalDataWipe -Doctor -NonInteractive
        $code | Should -Be 2
    }

    It '-Doctor -Transcript 仍不写 transcript' {
        Mock Get-WipeDoctorChecks {
            @(New-WipeDoctorCheck -Id 'A' -Name 'A' -Status 'PASS' -Actual 'ok' -Expected 'ok')
        }
        $code = Start-PersonalDataWipe -Doctor -NonInteractive -Transcript
        $code | Should -Be 0
        Should -Invoke Start-Transcript -Times 0 -Exactly
    }

    It '-Doctor -ReportPath 导出脱敏 JSON，且不要求 -Yes' {
        Mock Get-WipeDoctorChecks {
            @(New-WipeDoctorCheck -Id 'A' -Name 'A' -Status 'WARN' `
                -Actual 'C:\Users\tester\AppData\Local\Temp' -Expected 'ok' -Blocking $false)
        }
        $report = Join-Path $TestDrive ('doctor-e2e-{0}.json' -f [guid]::NewGuid().ToString('N'))
        $code = Start-PersonalDataWipe -Doctor -NonInteractive -ReportPath $report
        $code | Should -Be 0
        (Test-Path -LiteralPath $report) | Should -BeTrue
        $json = Get-Content -LiteralPath $report -Raw | ConvertFrom-Json
        @($json.Doctor.Checks).Count | Should -Be 1
        ([string]$json.Doctor.Checks[0].Actual) | Should -Not -Match 'tester'
        ([string]$json.Doctor.Checks[0].Actual) | Should -Match '%USERPROFILE%'
    }

    It '参数错误 => 退出码 4（-PreviewLimit 0）' {
        $code = Start-PersonalDataWipe -Doctor -NonInteractive -PreviewLimit 0
        $code | Should -Be 4
    }

    It '-Doctor -DryRun：先 Doctor 后计划摘要，两份报告分开写' {
        Mock Get-WipeDoctorChecks {
            @(New-WipeDoctorCheck -Id 'A' -Name 'A' -Status 'PASS' -Actual 'ok' -Expected 'ok')
        }
        Mock Show-WipeConfirmationPreview {
            param($Modules, $PreviewLimit, [switch]$FullPreview, [switch]$Compact, [switch]$ExpandChildren)
            $script:LastPlan = [pscustomobject]@{
                Total = 0; Expanded = 0; Omitted = 0; Unenumerated = $false; Modules = @()
            }
            Write-Host '[[PLAN-SUMMARY]]'
        }
        $script:ConsoleLines = New-Object System.Collections.Generic.List[string]
        Mock Write-Host {
            param($Object, $ForegroundColor)
            [void]$script:ConsoleLines.Add([string]$Object)
        }

        $planReport = Join-Path $TestDrive ('dry-{0}.json' -f [guid]::NewGuid().ToString('N'))
        $doctorReport = Join-Path (Split-Path -Parent $planReport) `
            (([IO.Path]::GetFileNameWithoutExtension($planReport)) + '.doctor.json')

        $code = Start-PersonalDataWipe -Doctor -DryRun -Modules M01 -NonInteractive -PreviewLimit 5 -ReportPath $planReport
        $code | Should -Be 0
        (Test-Path -LiteralPath $planReport) | Should -BeTrue
        (Test-Path -LiteralPath $doctorReport) | Should -BeTrue

        $doctorIndex = -1
        $planIndex = -1
        for ($i = 0; $i -lt $script:ConsoleLines.Count; $i++) {
            if ($script:ConsoleLines[$i] -match 'PersonalDataWipe Doctor') { $doctorIndex = $i }
            if ($script:ConsoleLines[$i] -match '\[\[PLAN-SUMMARY\]\]') { $planIndex = $i }
        }
        $doctorIndex | Should -BeGreaterThan -1
        $planIndex | Should -BeGreaterThan $doctorIndex
        Should -Invoke Start-Transcript -Times 0 -Exactly
        Should -Invoke Remove-PathSafe -Times 0 -Exactly
    }

    It 'ISE 显式 -Doctor 放行；无参数仍拒绝' {
        (Test-WipeEntryAllowed -HostName 'Windows PowerShell ISE Host' -BoundParameterCount 1) | Should -BeNullOrEmpty
        (Test-WipeEntryAllowed -HostName 'Windows PowerShell ISE Host' -BoundParameterCount 0) | Should -Not -BeNullOrEmpty
        $script:SourceText | Should -Match '(?m)^\s*\[switch\]\$Doctor'
        $script:SourceText | Should -Match '如 -Doctor'
    }

    It 'Doctor 函数不调用删除 / 服务 / 进程 / transcript 命令（AST）' {
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:ScriptPath, [ref]$tokens, [ref]$errors)
        $errors.Count | Should -Be 0
        $doctorFunctions = @($ast.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -match 'Doctor'
        }, $true))
        $doctorFunctions.Count | Should -BeGreaterThan 0
        $forbidden = @(
            'Remove-PathSafe', 'Remove-RegistryKey', 'Remove-TreeSafe', 'Remove-Item',
            'Stop-Service', 'Start-Service', 'Stop-Process', 'Start-Transcript',
            'Set-ExecutionPolicy', 'Unblock-File', 'Remove-AppxPackage', 'Invoke-NativeCommand'
        )
        foreach ($function in $doctorFunctions) {
            $commands = @($function.FindAll({
                param($node)
                $node -is [System.Management.Automation.Language.CommandAst]
            }, $true) | ForEach-Object { $_.GetCommandName() } | Where-Object { $_ })
            foreach ($name in $commands) {
                ($forbidden -contains $name) | Should -BeFalse -Because "$($function.Name) 不应调用 $name"
            }
        }
    }
}
