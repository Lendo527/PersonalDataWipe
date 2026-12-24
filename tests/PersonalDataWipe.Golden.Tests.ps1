# PersonalDataWipe 模块执行 golden 测试（Pester 5）
# 目标：真正调用 21 个 Invoke-Mxx 与关键辅助函数，所有文件/注册表/服务/进程/Appx/WSL
# 原语全部 mock。绝不执行真实删除、注册表写入、服务操作或进程终止。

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

    # 非 Windows / 未安装对应模块时提供占位函数，保证 Mock 可拦截
    $stubDefinitions = @{
        'Get-AppxPackage'    = 'param([string]$Name, [switch]$AllUsers)'
        'Remove-AppxPackage' = 'param([string]$Package, [switch]$AllUsers)'
        'Add-AppxPackage'    = 'param([switch]$DisableDevelopmentMode, [string]$Register)'
        'Set-Clipboard'      = 'param([string]$Value)'
        'Get-CimInstance'    = 'param([string]$ClassName, [string]$Filter)'
        'Get-Service'        = 'param([string]$Name)'
        'Stop-Service'       = 'param([string]$Name, [switch]$Force)'
        'Start-Service'      = 'param([string]$Name)'
    }
    foreach ($name in $stubDefinitions.Keys) {
        if (-not (Get-Command -Name $name -ErrorAction SilentlyContinue)) {
            $body = $stubDefinitions[$name]
            Set-Item -Path "function:$name" -Value ([scriptblock]::Create($body))
        }
    }
    if (-not (Get-Command -Name 'wsl.exe' -ErrorAction SilentlyContinue)) {
        Set-Item -Path 'function:wsl.exe' -Value { }
    }

    $script:UserRoots = @(
        'C:\Users\tester'
        'C:\Users\tester\AppData\Roaming'
        'C:\Users\tester\AppData\Local'
        'C:\Users\tester\AppData\Local\Temp'
    )
    $script:MachineRoots = @('C:\ProgramData', 'C:\Program Files', 'C:\Program Files (x86)')

    function Reset-GoldenState {
        $script:Stats = @{ Deleted = 0; Planned = 0; Failed = 0; Skipped = 0; ProcessesKilled = 0; LinksSkipped = 0 }
        $script:ErrorRecords = @()
        $script:ModuleStats = @{}
        $script:OpCounter = 0
        $script:AllowedPathRoots = $script:UserRoots
        $script:DisabledMachineRoots = $script:MachineRoots
        $script:Options = New-WipeOptions
        $script:TestMode = $false
        $script:TestModeExplicit = $false
        $script:DryRun = $false
        $script:DryRunTargets = @()
        $script:DryRunFullReport = $false
        $script:DryRunMaxTargets = 5000
        $script:CurrentModule = $null
        $script:CurrentUserSid = 'S-1-5-21-1111-2222-3333-1001'
        $script:IsAdministrator = $false
        $script:ReportPath = $null
        $script:SummaryFile = $null
        $script:LogFile = $null
        $script:GoldenLogs = @()
        $script:Golden = @{
            Path     = @()
            Registry = @()
            Wildcard = @()
            Process  = @()
            Native   = @()
            Recycle  = 0
        }
    }

    # 所有破坏性原语：只记录调用，绝不落地
    function Register-GoldenMocks {
        Mock Write-Log { param($Message, $Level) $script:GoldenLogs += [string]$Message }
        Mock Remove-PathSafe {
            param($Path, $Retries, $Stage, $AllowedRoots, $MachineRoots)
            $script:Golden.Path += ('{0}|{1}' -f $Stage, $Path)
            $script:Stats.Deleted++
        }
        Mock Remove-RegistryKey {
            param($Path, $Stage)
            $script:Golden.Registry += ('{0}|{1}' -f $Stage, $Path)
            $script:Stats.Deleted++
        }
        Mock Remove-PathWildcard {
            param($Pattern, $Stage)
            $script:Golden.Wildcard += ('{0}|{1}' -f $Stage, $Pattern)
            $script:Stats.Deleted++
        }
        Mock Stop-ProcessAndWait {
            param($ProcessNames, $TimeoutSeconds, $PollIntervalMs)
            $script:Golden.Process += (@($ProcessNames) -join ',')
            return $true
        }
        Mock Invoke-NativeCommand {
            param($FilePath, $Arguments, $SuccessExitCodes)
            $script:Golden.Native += ('{0} {1}' -f $FilePath, (@($Arguments) -join ' '))
            return [pscustomobject]@{ Ok = $true; Code = 0; Output = @() }
        }
        Mock Clear-WipeRecycleBin { $script:Golden.Recycle++; $script:Stats.Deleted++ }
        Mock Test-Path { $false }
        Mock Get-ChildItem { @() }
        Mock Get-ItemProperty { $null }
        Mock Get-Item { $null }
        Mock Get-Process { $null }
        Mock Stop-Process { }
        Mock Get-AppxPackage { @() }
        Mock Get-Service { $null }
        Mock Stop-Service { }
        Mock Start-Service { }
        Mock Set-Clipboard { }
        Mock Set-PSReadLineOption { }
        Mock Get-CimInstance { @() }
    }

    function Get-GoldenPrimitiveCount {
        return @(
            $script:Golden.Path.Count
            $script:Golden.Registry.Count
            $script:Golden.Wildcard.Count
            $script:Golden.Process.Count
            $script:Golden.Native.Count
            $script:Golden.Recycle
        ) | Measure-Object -Sum | Select-Object -ExpandProperty Sum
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

Describe '模块 golden：21 个模块函数真实执行（原语全 mock）' {
    BeforeEach {
        Reset-GoldenState
        Register-GoldenMocks
    }

    It '<Function> 执行并触发删除/命令原语' -TestCases @(
        @{ Function = 'Invoke-M01Temp' }
        @{ Function = 'Invoke-M02RecycleBin' }
        @{ Function = 'Invoke-M03Traces' }
        @{ Function = 'Invoke-M04CmdHistory' }
        @{ Function = 'Invoke-M05Downloads' }
        @{ Function = 'Invoke-M06Screenshot' }
        @{ Function = 'Invoke-M07Browsers' }
        @{ Function = 'Invoke-M08IM' }
        @{ Function = 'Invoke-M09Mail' }
        @{ Function = 'Invoke-M10CloudDrives' }
        @{ Function = 'Invoke-M11Meeting' }
        @{ Function = 'Invoke-M12Notes' }
        @{ Function = 'Invoke-M13PasswordMgr' }
        @{ Function = 'Invoke-M14DbTools' }
        @{ Function = 'Invoke-M15Remote' }
        @{ Function = 'Invoke-M16GameCreative' }
        @{ Function = 'Invoke-M17NetworkTunnel' }
        @{ Function = 'Invoke-M18VCS' }
        @{ Function = 'Invoke-M19DevTools' }
        @{ Function = 'Invoke-M20MicrosoftUltimate' }
        @{ Function = 'Invoke-M21WSL' }
    ) {
        param($Function)
        # M20 涉及 WinRT PasswordVault 与真实服务：用测试模式执行脚本本体，
        # 避免在 CI runner 上读取/删除真实凭据；其余模块走真实分支（原语仍全 mock）。
        if ($Function -eq 'Invoke-M20MicrosoftUltimate') {
            $script:TestMode = $true
            $script:DryRun = $true
            $script:Options = New-WipeOptions -DryRun -TestModeEnabled $true
        }
        & $Function
        (Get-GoldenPrimitiveCount) | Should -BeGreaterThan 0
        $script:Stats.Failed | Should -Be 0
        # 统计口径与 mock 原语调用一致（每个原语调用计一次 Deleted）
        $expectedDeleted = $script:Golden.Path.Count + $script:Golden.Registry.Count + $script:Golden.Wildcard.Count + $script:Golden.Recycle
        $script:Stats.Deleted | Should -Be $expectedDeleted
    }

    It '模块循环按模块表顺序执行，事件日志收尾在最后，统计与退出码一致' {
        Reset-GoldenState
        Register-GoldenMocks
        $order = New-Object System.Collections.Generic.List[string]
        $script:GoldenOrder = $order
        $savedMap = $script:ModuleMap
        try {
            $script:ModuleMap = @{}
            foreach ($key in @($savedMap.Keys)) {
                $id = $key
                $action = $savedMap[$key]
                $script:ModuleMap[$id] = {
                    & $action | Out-Null
                    $order.Add($id)
                }.GetNewClosure()
            }
            Mock Invoke-WipeEventLogCleanup { $script:GoldenOrder.Add('M20.8') }
            Mock Register-EngineEvent { }
            Mock Register-ObjectEvent { }

            $code = Start-PersonalDataWipe -DryRun -NonInteractive -Modules M01, M03, M20 -MaxReportTargets 10
            $code | Should -Be 0
        } finally {
            $script:ModuleMap = $savedMap
        }

        ($script:GoldenOrder -join ',') | Should -Be 'M01,M03,M20,M20.8'
        foreach ($id in @('M01', 'M03', 'M20', 'M20.8')) {
            $script:ModuleStats.ContainsKey($id) | Should -BeTrue
        }
        $code | Should -Be (Get-WipeExitCode -Failed $script:Stats.Failed)
    }

    It '未选择 M20 时不执行事件日志收尾（保持 -Modules 语义）' {
        Reset-GoldenState
        Register-GoldenMocks
        Mock Invoke-WipeEventLogCleanup { }
        Mock Register-EngineEvent { }
        Mock Register-ObjectEvent { }

        $code = Start-PersonalDataWipe -DryRun -NonInteractive -Modules M01
        $code | Should -Be 0
        Should -Invoke Invoke-WipeEventLogCleanup -Times 0 -Exactly
        $script:ModuleStats.ContainsKey('M20.8') | Should -BeFalse
    }

    It 'M20.8 事件日志不再由 M20 内部执行（源码结构）' {
        $m20 = $script:SourceText.IndexOf('# ---------- M20:')
        $eventFn = $script:SourceText.IndexOf('# ---------- 收尾：系统事件日志')
        $m20 | Should -BeGreaterThan 0
        $eventFn | Should -BeGreaterThan $m20
        $m20Block = $script:SourceText.Substring($m20, $eventFn - $m20)
        $m20Block | Should -Not -Match 'wevtutil'
        $script:SourceText | Should -Match 'function Invoke-WipeEventLogCleanup'
    }
}

Describe '进程终止：kill / 超时 / 拒绝退出' {
    BeforeEach {
        Reset-GoldenState
        $script:Options = @{ AllowProcessStop = $true }
    }

    It '有进程时调用 Stop-Process 并累计 ProcessesKilled' {
        $script:ProcAlive = $true
        Mock Get-Process { param($Name) if ($script:ProcAlive) { [pscustomobject]@{ Name = $Name } } }
        Mock Stop-Process { param($Name, $Force) $script:ProcAlive = $false }

        $result = Stop-ProcessAndWait -ProcessNames @('notepad') -TimeoutSeconds 2 -PollIntervalMs 10
        $result | Should -BeTrue
        $script:Stats.ProcessesKilled | Should -Be 1
        Should -Invoke Stop-Process -Times 1 -Exactly
        $script:Stats.Failed | Should -Be 0
    }

    It '等待超时返回 false 并写入错误记录' {
        Mock Get-Process { param($Name) [pscustomobject]@{ Name = $Name } }
        Mock Stop-Process { param($Name, $Force) }

        $result = Stop-ProcessAndWait -ProcessNames @('stubborn') -TimeoutSeconds 0 -PollIntervalMs 1
        $result | Should -BeFalse
        $script:Stats.Failed | Should -Be 1
        $script:ErrorRecords.Count | Should -Be 1
        Should -Invoke Stop-Process -Times 1 -Exactly
    }

    It 'Stop-Process 抛异常（拒绝退出）时仍按超时失败处理' {
        Mock Get-Process { param($Name) [pscustomobject]@{ Name = $Name } }
        Mock Stop-Process { param($Name, $Force) throw 'access denied' }

        $result = Stop-ProcessAndWait -ProcessNames @('protected') -TimeoutSeconds 0 -PollIntervalMs 1
        $result | Should -BeFalse
        $script:Stats.ProcessesKilled | Should -Be 0
        $script:Stats.Failed | Should -Be 1
    }

    It '进程未运行时不调用 Stop-Process' {
        Mock Get-Process { $null }
        Mock Stop-Process { }

        (Stop-ProcessAndWait -ProcessNames @('ghost') -TimeoutSeconds 1) | Should -BeTrue
        Should -Invoke Stop-Process -Times 0 -Exactly
    }
}

Describe '系统服务：快照 / 停止失败 / 按原状态恢复' {
    BeforeEach { Reset-GoldenState }

    It '停止前保存原状态，原本 Running 的恢复，Stopped 的不启动' {
        Mock Get-Service {
            param($Name)
            if ($Name -eq 'TokenBroker') { return [pscustomobject]@{ Name = 'TokenBroker'; Status = 'Running'; StartType = 'Automatic' } }
            if ($Name -eq 'wlidsvc') { return [pscustomobject]@{ Name = 'wlidsvc'; Status = 'Stopped'; StartType = 'Manual' } }
            return $null
        }
        Mock Stop-Service { param($Name, $Force) }
        Mock Start-Service { param($Name) }

        $snapshots = @(Stop-ServiceTracked -Names @('TokenBroker', 'wlidsvc') -Stage 'unit')
        $snapshots.Count | Should -Be 2
        Should -Invoke Stop-Service -Times 2 -Exactly
        $script:Stats.Failed | Should -Be 0

        Restore-ServiceState -Snapshots $snapshots -Stage 'unit'
        Should -Invoke Start-Service -ParameterFilter { $Name -eq 'TokenBroker' } -Times 1 -Exactly
        Should -Invoke Start-Service -ParameterFilter { $Name -eq 'wlidsvc' } -Times 0 -Exactly
    }

    It '停止失败只记上下文不计 Failed（由 Test-ServiceStopped 统一判定），恢复失败计入 Failed' {
        Mock Get-Service { param($Name) [pscustomobject]@{ Name = $Name; Status = 'Running'; StartType = 'Automatic' } }
        Mock Stop-Service { param($Name, $Force) throw 'stop denied' }
        Mock Start-Service { param($Name) throw 'start denied' }

        $snapshots = @(Stop-ServiceTracked -Names @('NgcSvc') -Stage 'M20.7 NGC')
        # 错误记录保留（可审计），但不在停止处重复计数
        $script:Stats.Failed | Should -Be 0
        @($script:ErrorRecords)[0].Stage | Should -Be 'M20.7 NGC'
        # 最终判定：服务确实仍未停止才计一次失败
        @(Test-ServiceStopped -Names @('NgcSvc')).Count | Should -Be 1

        Restore-ServiceState -Snapshots $snapshots -Stage 'M20.7 NGC'
        $script:Stats.Failed | Should -Be 1
    }

    It 'Test-ServiceStopped 只报告仍未停止的服务' {
        Mock Get-Service {
            param($Name)
            if ($Name -eq 'A') { return [pscustomobject]@{ Name = 'A'; Status = 'Running' } }
            if ($Name -eq 'B') { return [pscustomobject]@{ Name = 'B'; Status = 'Stopped' } }
            return $null
        }
        $notStopped = @(Test-ServiceStopped -Names @('A', 'B', 'C'))
        ($notStopped -join ',') | Should -Be 'A'
    }
}

Describe '事件日志收尾：固定日志 / 额外日志 / 失败与上限' {
    BeforeEach { Reset-GoldenState }

    It '真实模式清空固定 9 条，额外日志去重且跳过已清理项' {
        $script:EventCalls = @()
        Mock Invoke-NativeCommand {
            param($FilePath, $Arguments, $SuccessExitCodes)
            $script:EventCalls += (@($Arguments) -join ' ')
            if (@($Arguments)[0] -eq 'el') {
                return [pscustomobject]@{ Ok = $true; Code = 0; Output = @('Application', 'Microsoft-Windows-Foo/Operational', 'Microsoft-Windows-Bar/Debug') }
            }
            return [pscustomobject]@{ Ok = $true; Code = 0; Output = @() }
        }

        Invoke-WipeEventLogCleanup
        # 9 条固定 + 1 条额外（Foo）；Application 不重复清、Debug 被排除
        $script:Stats.Deleted | Should -Be 10
        ($script:EventCalls | Where-Object { $_ -eq 'cl Application' }).Count | Should -Be 1
        ($script:EventCalls | Where-Object { $_ -eq 'cl Microsoft-Windows-Bar/Debug' }).Count | Should -Be 0
        $script:Stats.Failed | Should -Be 0
    }

    It '单条清理失败计入 Failed，不静默' {
        Mock Invoke-NativeCommand {
            param($FilePath, $Arguments, $SuccessExitCodes)
            if (@($Arguments)[0] -eq 'el') { return [pscustomobject]@{ Ok = $true; Code = 0; Output = @() } }
            if (@($Arguments)[1] -eq 'Security') { return [pscustomobject]@{ Ok = $false; Code = 5; Output = @() } }
            return [pscustomobject]@{ Ok = $true; Code = 0; Output = @() }
        }

        Invoke-WipeEventLogCleanup
        $script:Stats.Failed | Should -Be 1
        $script:Stats.Deleted | Should -Be 8
        ($script:ErrorRecords[0].Message) | Should -Match 'Security'
    }

    It '测试模式只计划，不调用 wevtutil' {
        $script:TestMode = $true
        $script:DryRun = $true
        $script:IsAdministrator = $true
        Mock Invoke-NativeCommand { throw 'wevtutil 不应在测试模式执行' }

        Invoke-WipeEventLogCleanup
        $script:Stats.Planned | Should -Be 9
        $script:DryRunTargets.Count | Should -Be 9
        $script:DryRunTargets[0].Action | Should -Be 'ClearEventLog'
        Should -Invoke Invoke-NativeCommand -Times 0 -Exactly
    }

    It '收尾步骤位于模块循环与可选擦除之后（源码顺序）' {
        $vssCall = $script:SourceText.IndexOf('Invoke-VolumeShadowCleanup | Out-Null')
        $eventCall = $script:SourceText.IndexOf('Invoke-WipeEventLogCleanup | Out-Null')
        $vssCall | Should -BeGreaterThan 0
        $eventCall | Should -BeGreaterThan $vssCall
        $script:SourceText | Should -Match 'function Invoke-WipeEventLogCleanup'
    }
}

Describe 'WSL（M21）真实路径 mock' {
    BeforeEach {
        Reset-GoldenState
        Mock Write-Log { param($Message, $Level) $script:GoldenLogs += [string]$Message }
        Mock Test-Path { param($LiteralPath, $Path) $true }
        Mock Get-ChildItem { @([pscustomobject]@{ PSPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss\{guid}' }) }
        Mock Get-ItemProperty { [pscustomobject]@{ DistributionName = 'Ubuntu' } }
        $script:WslRmDone = $false
        $script:WslProbeFail = $false
        $script:WslVerifyAlways = $false
        $script:WslSeen = @{}
        Mock Invoke-NativeCommand {
            param($FilePath, $Arguments, $SuccessExitCodes)
            $script:Golden.Native += (@($Arguments) -join ' ')
            if (@($Arguments)[0] -eq '--list') {
                return [pscustomobject]@{ Ok = $true; Code = 0; Output = @('Ubuntu') }
            }
            $scriptText = [string](@($Arguments)[-1])
            if ($scriptText -match 'if \[ -e ~/(?<t>[^ ]+) \]') {
                $target = $Matches['t']
                $isVerify = $script:WslSeen.ContainsKey($scriptText)
                if (-not $isVerify) { $script:WslSeen[$scriptText] = $true }
                if ($script:WslProbeFail) { return [pscustomobject]@{ Ok = $false; Code = 1; Output = @() } }
                $exists = if ($isVerify) {
                    $script:WslVerifyAlways
                } else {
                    ($target -eq '.ssh' -and -not $script:WslRmDone)
                }
                return [pscustomobject]@{ Ok = $true; Code = 0; Output = $(if ($exists) { @('EXISTS') } else { @() }) }
            }
            if ($scriptText -match '^rm -rf') {
                $script:WslRmDone = $true
                return [pscustomobject]@{ Ok = $true; Code = 0; Output = @() }
            }
            return [pscustomobject]@{ Ok = $true; Code = 0; Output = @() }
        }
    }

    It '探测存在才删除，删除后复检通过计 Deleted，其余计 Skipped' {
        Invoke-M21WSL
        $script:Stats.Deleted | Should -Be 1
        $script:Stats.Skipped | Should -Be 14
        $script:Stats.Failed | Should -Be 0
        ($script:Golden.Native -join "`n") | Should -Match '\-d Ubuntu -- bash -c'
    }

    It '探测失败计入 Failed' {
        $script:WslProbeFail = $true
        Invoke-M21WSL
        $script:Stats.Deleted | Should -Be 0
        $script:Stats.Failed | Should -Be 15
    }

    It '删除后仍存在计入 Failed（不假成功）' {
        $script:WslVerifyAlways = $true
        Invoke-M21WSL
        $script:Stats.Deleted | Should -Be 0
        $script:Stats.Failed | Should -Be 1
    }

    It '测试模式只计划 15 个目标，不启动 wsl' {
        $script:TestMode = $true
        $script:DryRun = $true
        Invoke-M21WSL
        $script:Stats.Planned | Should -Be 15
        $script:DryRunTargets.Count | Should -Be 16
        Should -Invoke Invoke-NativeCommand -Times 0 -Exactly
    }
}

Describe 'Appx（M20.4）状态接线' {
    BeforeEach {
        Reset-GoldenState
        Register-GoldenMocks
        $script:TestMode = $true
        $script:DryRun = $true
        $script:Options = New-WipeOptions -DryRun -TestModeEnabled $true
        Mock Get-AppxPackage { @([pscustomobject]@{ Name = 'Microsoft.WindowsStore'; InstallLocation = 'C:\Apps\Store'; PackageFullName = 'Store_1' }) }
    }

    It '计划状态写入 DryRun 目标并累计 Planned' {
        Mock Reset-WipeAppxPackage { [pscustomobject]@{ Status = 'planned'; Message = 'manifest'; UsedManifest = $null } }
        Invoke-M20MicrosoftUltimate
        $resetTargets = @($script:DryRunTargets | Where-Object { $_.Action -eq 'ResetAppx' })
        $resetTargets.Count | Should -Be 1
        $resetTargets[0].Target | Should -Be 'Microsoft.WindowsStore'
        $script:Stats.Planned | Should -BeGreaterOrEqual 1
    }
}
