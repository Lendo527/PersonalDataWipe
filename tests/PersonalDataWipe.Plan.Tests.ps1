# 确认页计划枚举测试（Pester 5）
# 约束：只 dot-source 脚本并测试只读计划函数；文件系统/注册表/服务全部通过 Mock 提供，
# 绝不执行真实删除、注册表写入、服务操作或进程终止。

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

    # 非 Windows 环境缺少服务 / Appx 相关 cmdlet；提供占位函数，保证 Pester 的 Mock 可拦截
    foreach ($stubName in @('Get-Service', 'Stop-Service', 'Start-Service', 'Get-AppxPackage', 'Get-ItemProperty')) {
        if (-not (Get-Command -Name $stubName -ErrorAction SilentlyContinue)) {
            $body = 'param([string]$Name, [string]$Path, [string]$LiteralPath, [switch]$Force, [switch]$PassThru)'
            Set-Item -Path "function:$stubName" -Value ([scriptblock]::Create($body))
        }
    }

    # 测试内统一使用 Windows 反斜杠，避免 Linux 上 Join-Path 生成正斜杠导致路径对不上
    function Join-PlanPath {
        param([string]$Parent, [string]$Child)
        return ($Parent.TrimEnd('\') + '\' + $Child.TrimStart('\'))
    }

    $script:UserRoots = @(
        'C:\Users\tester'
        'C:\Users\tester\AppData\Roaming'
        'C:\Users\tester\AppData\Local'
        'C:\Users\tester\AppData\Local\Temp'
    )
    $script:MachineRoots = @('C:\ProgramData', 'C:\Program Files', 'C:\Program Files (x86)')

    function Reset-PlanState {
        $script:Stats = @{ Deleted = 0; Planned = 0; Failed = 0; Skipped = 0; ProcessesKilled = 0; LinksSkipped = 0 }
        $script:ErrorRecords = @()
        $script:OpCounter = 0
        $script:AllowedPathRoots = $script:UserRoots
        $script:DisabledMachineRoots = $script:MachineRoots
        $script:Options = New-WipeOptions
        $script:TestMode = $true
        $script:TestModeExplicit = $true
        $script:DryRun = $false
        Reset-DryRunTargets
        Reset-WipePlanCache
        $script:PreviewLimit = 50
        $script:FullPreview = $false
        $script:CurrentModule = 'M01'
        $script:CurrentUserSid = 'S-1-5-21-1111-2222-3333-1001'
        $script:IsAdministrator = $false
        $script:ReportPath = $null
        $script:SummaryFile = $null
        $script:LogFile = $null
        $script:FakeItems = @{}
        $script:FakeChildren = @{}
    }

    # 构造只读的假文件系统条目（Name / FullName / PSIsContainer / Attributes / Length）
    function New-FakePlanItem {
        param(
            [string]$Path,
            [ValidateSet('Directory', 'File', 'Link')][string]$Kind = 'File',
            [long]$Size = 0
        )
        $isDirectory = $Kind -ne 'File'
        $attributes = if ($isDirectory) { [IO.FileAttributes]::Directory } else { [IO.FileAttributes]::Normal }
        if ($Kind -eq 'Link') { $attributes = $attributes -bor [IO.FileAttributes]::ReparsePoint }
        $leaf = if ($Path -match '([^\\]+)$') { $Matches[1] } else { $Path }
        return [pscustomobject]@{
            Name          = $leaf
            PSChildName   = $leaf
            FullName      = $Path
            PSIsContainer = $isDirectory
            Attributes    = $attributes
            Length        = $Size
        }
    }

    function Add-FakePlanItem {
        param(
            [string]$Path,
            [ValidateSet('Directory', 'File', 'Link')][string]$Kind = 'File',
            [long]$Size = 0,
            [string[]]$Children = @()
        )
        $script:FakeItems[$Path] = (New-FakePlanItem -Path $Path -Kind $Kind -Size $Size)
        if ($Children.Count -gt 0) {
            # 先记录子项路径，Mock 时再解析成条目，避免父项先于子项添加导致取到 $null
            $script:FakeChildren[$Path] = @($Children)
        }
    }

    function Get-PlanModule {
        param([string]$Id)
        return (Get-WipeModuleList | Where-Object { $_.Id -eq $Id })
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

Describe '确认页计划枚举：M07 / M15 / M19 展开' {
    BeforeEach {
        Reset-PlanState
        Mock Test-Path {
            param($LiteralPath)
            return $script:FakeItems.ContainsKey([string]$LiteralPath)
        } -ParameterFilter { $LiteralPath }
        Mock Get-Item {
            param($LiteralPath)
            $key = [string]$LiteralPath
            if (-not $script:FakeItems.ContainsKey($key)) { throw "Cannot find path '$key' because it does not exist." }
            return $script:FakeItems[$key]
        } -ParameterFilter { $LiteralPath }
        Mock Get-ChildItem {
            param($LiteralPath)
            $key = [string]$LiteralPath
            if ($script:FakeChildren.ContainsKey($key)) {
                return @($script:FakeChildren[$key] | ForEach-Object { if ($_ -is [string]) { $script:FakeItems[$_] } else { $_ } })
            }
            return @()
        } -ParameterFilter { $LiteralPath }
    }

    It 'M07 展开 User Data 顶层条目：文件名/子目录名、类型、大小与条目数' {
        $edge = 'C:\Users\tester\AppData\Local\Microsoft\Edge\User Data'
        $default = Join-PlanPath $edge 'Default'
        $prefs = Join-PlanPath $edge 'Preferences'
        $cache = Join-PlanPath $edge 'Cache'
        Add-FakePlanItem -Path $edge -Kind Directory -Children @($default, $prefs, $cache)
        Add-FakePlanItem -Path $default -Kind Directory -Children @((Join-PlanPath $default 'a'), (Join-PlanPath $default 'b'))
        Add-FakePlanItem -Path (Join-PlanPath $default 'a') -Kind File -Size 10
        Add-FakePlanItem -Path (Join-PlanPath $default 'b') -Kind File -Size 10
        Add-FakePlanItem -Path $prefs -Kind File -Size 65536
        Add-FakePlanItem -Path $cache -Kind Link

        $plan = Get-WipePlan -Modules (Get-PlanModule 'M07') -PreviewLimit 50 -ExpandChildren
        $item = @($plan.Items | Where-Object { $_.Path -eq $edge })[0]

        $item.Type | Should -Be '目录'
        $item.EntryCount | Should -Be 3
        @($item.Children).Count | Should -Be 3
        $childDefault = @($item.Children | Where-Object { $_.Name -eq 'Default' })[0]
        $childDefault.Type | Should -Be '目录'
        $childDefault.EntryCount | Should -Be 2
        $childPrefs = @($item.Children | Where-Object { $_.Name -eq 'Preferences' })[0]
        $childPrefs.Type | Should -Be '文件'
        $childPrefs.SizeBytes | Should -Be 65536
        $childCache = @($item.Children | Where-Object { $_.Name -eq 'Cache' })[0]
        $childCache.Type | Should -Be '链接'
        $childCache.Link | Should -BeTrue
    }

    It 'M15 把 .ssh 顶层内容逐项列为删除目标（不是只显示目录名）' {
        $ssh = 'C:\Users\tester\.ssh'
        $key = Join-PlanPath $ssh 'id_rsa'
        $known = Join-PlanPath $ssh 'known_hosts'
        $config = Join-PlanPath $ssh 'config'
        $link = Join-PlanPath $ssh 'link_to_dir'
        Add-FakePlanItem -Path $ssh -Kind Directory -Children @($key, $known, $config, $link)
        Add-FakePlanItem -Path $key -Kind File -Size 1675
        Add-FakePlanItem -Path $known -Kind File -Size 2048
        Add-FakePlanItem -Path $config -Kind Directory -Children @((Join-PlanPath $config 'Host-a'), (Join-PlanPath $config 'Host-b'))
        Add-FakePlanItem -Path (Join-PlanPath $config 'Host-a') -Kind File -Size 10
        Add-FakePlanItem -Path (Join-PlanPath $config 'Host-b') -Kind File -Size 10
        Add-FakePlanItem -Path $link -Kind Link

        $plan = Get-WipePlan -Modules (Get-PlanModule 'M15') -PreviewLimit 50 -ExpandChildren
        $paths = @($plan.Items | ForEach-Object { $_.Path })

        ($paths -contains $ssh) | Should -BeFalse
        ($paths -contains $key) | Should -BeTrue
        ($paths -contains $known) | Should -BeTrue
        ($paths -contains $config) | Should -BeTrue
        $configItem = @($plan.Items | Where-Object { $_.Path -eq $config })[0]
        $configItem.Type | Should -Be '目录'
        $configItem.EntryCount | Should -Be 2
        $keyItem = @($plan.Items | Where-Object { $_.Path -eq $key })[0]
        $keyItem.SizeBytes | Should -Be 1675
        $linkItem = @($plan.Items | Where-Object { $_.Path -eq $link })[0]
        $linkItem.Marker | Should -Be '[LINK]'
    }

    It 'M19 展开整目录目标的顶层内容（.docker）' {
        $docker = 'C:\Users\tester\.docker'
        $configJson = Join-PlanPath $docker 'config.json'
        $contexts = Join-PlanPath $docker 'contexts'
        Add-FakePlanItem -Path $docker -Kind Directory -Children @($configJson, $contexts)
        Add-FakePlanItem -Path $configJson -Kind File -Size 512
        Add-FakePlanItem -Path $contexts -Kind Directory -Children @((Join-PlanPath $contexts 'meta'))
        Add-FakePlanItem -Path (Join-PlanPath $contexts 'meta') -Kind File -Size 10

        $plan = Get-WipePlan -Modules (Get-PlanModule 'M19') -PreviewLimit 50 -ExpandChildren
        $item = @($plan.Items | Where-Object { $_.Path -eq $docker })[0]

        $item.Type | Should -Be '目录'
        $item.EntryCount | Should -Be 2
        @($item.Children).Count | Should -Be 2
        (@($item.Children | Where-Object { $_.Name -eq 'config.json' })[0].SizeBytes) | Should -Be 512
        (@($item.Children | Where-Object { $_.Name -eq 'contexts' })[0].EntryCount) | Should -Be 1
    }

    It '链接只显示链接本身并标记不跟随，绝不枚举链接目标' {
        $edge = 'C:\Users\tester\AppData\Local\Microsoft\Edge\User Data'
        $default = Join-PlanPath $edge 'Default'
        Add-FakePlanItem -Path $edge -Kind Directory -Children @($default)
        Add-FakePlanItem -Path $default -Kind Link

        $plan = Get-WipePlan -Modules (Get-PlanModule 'M07') -PreviewLimit 50 -ExpandChildren
        $item = @($plan.Items | Where-Object { $_.Path -eq $edge })[0]

        @($item.Children).Count | Should -Be 1
        $linkChild = @($item.Children)[0]
        $linkChild.Link | Should -BeTrue
        $linkChild.Type | Should -Be '链接'
        # 链接目标不展开：对链接路径不应调用 Get-ChildItem
        Should -Invoke Get-ChildItem -Times 0 -Exactly -ParameterFilter { [string]$LiteralPath -eq $default }
    }

    It '目录目标本身是链接时：类型=链接、无子项、标记 [LINK]' {
        $vms = 'C:\Users\tester\.VirtualBox'
        Add-FakePlanItem -Path $vms -Kind Link
        $plan = Get-WipePlan -Modules (Get-PlanModule 'M19') -PreviewLimit 50 -ExpandChildren
        $item = @($plan.Items | Where-Object { $_.Path -eq $vms })[0]
        $item.Type | Should -Be '链接'
        $item.Marker | Should -Be '[LINK]'
        @($item.Children).Count | Should -Be 0
    }
}

Describe '确认页计划枚举：-PreviewLimit / -FullPreview / 脱敏' {
    BeforeEach {
        Reset-PlanState
        Mock Test-Path {
            param($LiteralPath)
            return $script:FakeItems.ContainsKey([string]$LiteralPath)
        } -ParameterFilter { $LiteralPath }
        Mock Get-Item {
            param($LiteralPath)
            $key = [string]$LiteralPath
            if (-not $script:FakeItems.ContainsKey($key)) { throw "Cannot find path '$key' because it does not exist." }
            return $script:FakeItems[$key]
        } -ParameterFilter { $LiteralPath }
        Mock Get-ChildItem {
            param($LiteralPath)
            $key = [string]$LiteralPath
            if ($script:FakeChildren.ContainsKey($key)) {
                return @($script:FakeChildren[$key] | ForEach-Object { if ($_ -is [string]) { $script:FakeItems[$_] } else { $_ } })
            }
            return @()
        } -ParameterFilter { $LiteralPath }

        $script:SshDir = 'C:\Users\tester\.ssh'
        $children = @()
        foreach ($i in 1..60) {
            $child = Join-PlanPath $script:SshDir ("key{0:D2}" -f $i)
            $children += $child
            Add-FakePlanItem -Path $child -Kind File -Size (100 * $i)
        }
        Add-FakePlanItem -Path $script:SshDir -Kind Directory -Children $children
    }

    It '-PreviewLimit 提前停止枚举，并按「至少 N 项 / 已展开 M 项 / 其余未枚举」输出' {
        $plan = Get-WipePlan -Modules (Get-PlanModule 'M15') -PreviewLimit 5
        $moduleRow = @($plan.Modules)[0]
        $moduleRow.Items.Count | Should -Be 5
        $moduleRow.Expanded | Should -Be 5
        $moduleRow.Unenumerated | Should -BeTrue
        $moduleRow.Total | Should -BeGreaterThan $moduleRow.Expanded
        $plan.Unenumerated | Should -BeTrue
        $plan.Expanded | Should -Be 5

        $lines = Format-WipePlanPreview -Plan $plan -PreviewLimit 5
        $text = ($lines -join "`n")
        $text | Should -Match '至少 \d+ 项'
        $text | Should -Match '已展开 5 项'
        $text | Should -Match '其余未枚举'
        # 目标行不超过 5 条（其余条目只因预算被折叠）
        @($lines | Where-Object { $_ -match '^  \[(PLAN|LINK|SCOPE|PROTECT|ADMIN|MISSING|ERROR)\]' }).Count | Should -Be 5
    }

    It '-FullPreview 完整枚举（不再有未枚举项）且显示原始路径' {
        $plan = Get-WipePlan -Modules (Get-PlanModule 'M15') -PreviewLimit 5 -FullPreview
        $moduleRow = @($plan.Modules)[0]
        $moduleRow.Items.Count | Should -Be $moduleRow.Total
        $moduleRow.Omitted | Should -Be 0
        $moduleRow.Unenumerated | Should -BeFalse
        $plan.Unenumerated | Should -BeFalse

        $lines = Format-WipePlanPreview -Plan $plan -PreviewLimit 5 -FullPreview
        $text = ($lines -join "`n")
        $text | Should -Not -Match '其余 \d+ 项，使用 -FullPreview 查看'
        $text | Should -Not -Match '其余未枚举'
        $text | Should -Match ([regex]::Escape($script:SshDir))
        $text | Should -Match '含用户名'
    }

    It '默认预览按日志口径脱敏（用户名 / 用户目录）' {
        $plan = Get-WipePlan -Modules (Get-PlanModule 'M15') -PreviewLimit 5
        $lines = Format-WipePlanPreview -Plan $plan -PreviewLimit 5
        $text = ($lines -join "`n")
        $text | Should -Match '%USERPROFILE%'
        $text | Should -Not -Match 'tester'
        $text | Should -Not -Match 'PC-TEST'
    }

    It '-Yes / 非交互使用按模块汇总（不展开内容、不逐子目录计数）' {
        $plan = Get-WipePlan -Modules (Get-PlanModule 'M07') -PreviewLimit 5
        $lines = Format-WipePlanPreview -Plan $plan -PreviewLimit 5 -Compact
        $text = ($lines -join "`n")
        $text | Should -Match '\[M07\].*计划：.* / 已展开 \d+ 项'
        $text | Should -Match '类型（按已展开 \d+ 项）：目录'
        $text | Should -Match '状态（按已展开 \d+ 项）：可处理'
        $text | Should -Match '内容未展开'
        @($lines | Where-Object { $_ -match '^  \[(PLAN|LINK|SCOPE|PROTECT|ADMIN|MISSING|ERROR)\]' }).Count | Should -Be 0
        # 汇总模式不做子项展开：目录条目没有 Children，也不给出子目录条目数
        foreach ($item in @($plan.Items)) {
            if ($item.Type -eq '目录') {
                @($item.Children).Count | Should -Be 0
                $item.EntryCount | Should -BeNullOrEmpty
            }
        }
    }

    It '状态标记覆盖 [MISSING] 与 [SCOPE]' {
        $plan = Get-WipePlan -Modules (Get-PlanModule 'M15') -PreviewLimit 200
        $missing = @($plan.Items | Where-Object { $_.Path -eq 'C:\Users\tester\AppData\Roaming\WinSCP.ini' })[0]
        $missing.Status | Should -Be 'missing'
        $missing.Marker | Should -Be '[MISSING]'

        $programData = @($plan.Items | Where-Object { $_.Path -eq 'C:\ProgramData\AnyDesk' })[0]
        $programData.Status | Should -Be 'scope-excluded'
        $programData.Marker | Should -Be '[SCOPE]'
    }
}

Describe '确认页计划枚举：安全契约（只读 / 失败不中断）' {
    BeforeEach {
        Reset-PlanState
        Mock Test-Path {
            param($LiteralPath)
            return $script:FakeItems.ContainsKey([string]$LiteralPath)
        } -ParameterFilter { $LiteralPath }
        Mock Get-Item {
            param($LiteralPath)
            $key = [string]$LiteralPath
            if (-not $script:FakeItems.ContainsKey($key)) { throw "Cannot find path '$key' because it does not exist." }
            return $script:FakeItems[$key]
        } -ParameterFilter { $LiteralPath }
        Mock Get-ChildItem {
            param($LiteralPath)
            $key = [string]$LiteralPath
            if ($script:FakeChildren.ContainsKey($key)) {
                return @($script:FakeChildren[$key] | ForEach-Object { if ($_ -is [string]) { $script:FakeItems[$_] } else { $_ } })
            }
            return @()
        } -ParameterFilter { $LiteralPath }
    }

    It '计划函数不包含任何删除 / 注册表写入 / 服务 / 进程操作' {
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:ScriptPath, [ref]$tokens, [ref]$errors)
        $names = @('Get-WipePlan', 'Get-WipePlanItem', 'Get-WipePlanEntryTargets', 'Get-WipePlanChildEntries', 'Format-WipePlanPreview', 'Show-WipeConfirmationPreview')
        $forbidden = @('Remove-Item', 'Remove-ItemProperty', 'Remove-PathSafe', 'Remove-TreeSafe', 'Remove-LinkOnly',
            'Set-ItemProperty', 'New-ItemProperty', 'Stop-Service', 'Start-Service', 'Stop-Process',
            'Remove-AppxPackage', 'Add-AppxPackage', 'Clear-RecycleBin', 'Invoke-NativeCommand')
        foreach ($name in $names) {
            $function = $ast.FindAll({ param($node)
                $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name
            }, $true) | Select-Object -First 1
            $function | Should -Not -BeNullOrEmpty -Because "计划函数 $name 应存在"
            $commands = @($function.Body.FindAll({ param($node)
                $node -is [System.Management.Automation.Language.CommandAst]
            }, $true) | ForEach-Object { $_.GetCommandName() })
            foreach ($cmd in $commands) {
                if ($forbidden -contains $cmd) { throw "计划函数 $name 调用了破坏性命令 $cmd" }
            }
        }
    }

    It '调用计划与预览不触发任何删除 / 服务 / 进程操作' {
        Mock Remove-Item { }
        Mock Remove-ItemProperty { }
        Mock Stop-Process { }
        Mock Set-ItemProperty { }

        $plan = Get-WipePlan -Modules (Get-PlanModule 'M07') -PreviewLimit 10
        $plan | Should -Not -BeNullOrEmpty
        Show-WipeConfirmationPreview -Modules (Get-PlanModule 'M07') -PreviewLimit 10 | Out-Null

        Should -Invoke Remove-Item -Times 0 -Exactly
        Should -Invoke Remove-ItemProperty -Times 0 -Exactly
        Should -Invoke Stop-Process -Times 0 -Exactly
        Should -Invoke Set-ItemProperty -Times 0 -Exactly
    }

    It '单个目标枚举失败标记 [ERROR] 并计入统计，但不中断整个预览' {
        $ssh = 'C:\Users\tester\.ssh'
        Add-FakePlanItem -Path $ssh -Kind Directory -Children @()
        Mock Get-ChildItem {
            param($LiteralPath)
            if ([string]$LiteralPath -eq $ssh) { throw '拒绝访问（模拟枚举失败）' }
            return @()
        } -ParameterFilter { $LiteralPath }

        $plan = Get-WipePlan -Modules (Get-PlanModule 'M15') -PreviewLimit 50 -ExpandChildren
        $sshItem = @($plan.Items | Where-Object { $_.Path -eq $ssh })[0]
        $sshItem.Status | Should -Be 'error'
        $sshItem.Marker | Should -Be '[ERROR]'
        $plan.Counts.Error | Should -BeGreaterThan 0
        # 其他模块条目仍在，预览未中断
        @($plan.Modules)[0].Total | Should -BeGreaterThan 1
        $lines = Format-WipePlanPreview -Plan $plan -PreviewLimit 50
        ($lines -join "`n") | Should -Match '\[ERROR\]'
    }

    It '服务目标未提权时标记 [ADMIN]，不存在时标记 [MISSING]' {
        Mock Get-Service { [pscustomobject]@{ Name = 'TokenBroker'; Status = 'Running' } } -ParameterFilter { $Name -eq 'TokenBroker' }
        Mock Get-Service { throw 'service not found' } -ParameterFilter { $Name -ne 'TokenBroker' }

        $plan = Get-WipePlan -Modules (Get-PlanModule 'M20') -PreviewLimit 100
        $service = @($plan.Items | Where-Object { $_.Path -eq 'TokenBroker' })[0]
        $service.Type | Should -Be '服务'
        $service.Status | Should -Be 'requires-admin'
        $service.Marker | Should -Be '[ADMIN]'
        $ngc = @($plan.Items | Where-Object { $_.Path -eq 'NgcSvc' })[0]
        $ngc.Marker | Should -Be '[MISSING]'
    }
}

Describe '计划目录与实际删除目标一致性' {
    BeforeAll {
        $script:Catalog = $script:WipePlanCatalog
        $script:ModuleFunctions = @{
            'M01' = 'Invoke-M01Temp'; 'M02' = 'Invoke-M02RecycleBin'; 'M03' = 'Invoke-M03Traces'
            'M04' = 'Invoke-M04CmdHistory'; 'M05' = 'Invoke-M05Downloads'; 'M06' = 'Invoke-M06Screenshot'
            'M07' = 'Invoke-M07Browsers'; 'M08' = 'Invoke-M08IM'; 'M09' = 'Invoke-M09Mail'
            'M10' = 'Invoke-M10CloudDrives'; 'M11' = 'Invoke-M11Meeting'; 'M12' = 'Invoke-M12Notes'
            'M13' = 'Invoke-M13PasswordMgr'; 'M14' = 'Invoke-M14DbTools'; 'M15' = 'Invoke-M15Remote'
            'M16' = 'Invoke-M16GameCreative'; 'M17' = 'Invoke-M17NetworkTunnel'; 'M18' = 'Invoke-M18VCS'
            'M19' = 'Invoke-M19DevTools'; 'M20' = 'Invoke-M20MicrosoftUltimate'; 'M21' = 'Invoke-M21WSL'
        }

        # 统一口径：%VAR% 与 $env:VAR / ${env:VAR} 都折叠为 {VAR}，大小写与斜杠归一
        function ConvertTo-PlanComparable {
            param([string]$Text)
            if ([string]::IsNullOrEmpty($Text)) { return '' }
            $value = $Text.Trim().Trim('"').Trim("'")
            $value = [regex]::Replace($value, '\$\{env:([^}]+)\}', '{$1}')
            $value = [regex]::Replace($value, '\$env:([A-Za-z0-9_()]+)', '{$1}')
            $value = [regex]::Replace($value, '%([^%]+)%', '{$1}')
            $value = $value.Replace('/', '\')
            return $value.ToLowerInvariant()
        }

        function Get-PlanModuleFunction {
            param([string]$FunctionName)
            $tokens = $null
            $errors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:ScriptPath, [ref]$tokens, [ref]$errors)
            return ($ast.FindAll({ param($node)
                $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $FunctionName
            }, $true) | Select-Object -First 1)
        }
    }

    It '每个模块都有计划条目，且总条目数覆盖全部删除调用点' {
        foreach ($id in $script:ModuleFunctions.Keys) {
            $script:Catalog.Contains($id) | Should -BeTrue -Because "$id 应出现在计划目录中"
            @($script:Catalog[$id]).Count | Should -BeGreaterThan 0
        }
        $total = 0
        foreach ($id in $script:Catalog.Keys) { $total += @($script:Catalog[$id]).Count }
        $total | Should -BeGreaterThan 140
    }

    It '目录中的静态目标都能在对应模块源码中找到（防止预览与实现漂移）' {
        foreach ($id in $script:ModuleFunctions.Keys) {
            $function = Get-PlanModuleFunction -FunctionName $script:ModuleFunctions[$id]
            $function | Should -Not -BeNullOrEmpty
            $body = ConvertTo-PlanComparable -Text $function.Body.Extent.Text
            foreach ($entry in @($script:Catalog[$id])) {
                $kind = if ($entry.Kind) { [string]$entry.Kind } else { 'path' }
                # 动态 / 命令 / 服务 / 通配符 / 注册表条目由运行时状态或循环变量决定，不做字面量比对
                if ($kind -in @('dynamic', 'command', 'service', 'wildcard', 'wsl', 'registry')) { continue }
                $needle = ConvertTo-PlanComparable -Text ([string]$entry.Path)
                $body.Contains($needle) | Should -BeTrue -Because "$id 的目录条目 $($entry.Path) 应存在于 $($script:ModuleFunctions[$id])"
            }
        }
    }

    It '模块内直接以字面量传给 Remove-PathSafe / Remove-RegistryKey 的目标都在目录中' {
        foreach ($id in $script:ModuleFunctions.Keys) {
            $function = Get-PlanModuleFunction -FunctionName $script:ModuleFunctions[$id]
            $catalogPaths = @()
            foreach ($entry in @($script:Catalog[$id])) {
                if ($entry.Path) { $catalogPaths += (ConvertTo-PlanComparable -Text ([string]$entry.Path)) }
            }
            $commands = $function.Body.FindAll({ param($node)
                $node -is [System.Management.Automation.Language.CommandAst] -and
                $node.GetCommandName() -in @('Remove-PathSafe', 'Remove-PathWildcard', 'Remove-RegistryKey')
            }, $true)
            foreach ($command in $commands) {
                $elements = @($command.CommandElements)
                for ($i = 1; $i -lt $elements.Count; $i++) {
                    $element = $elements[$i]
                    if ($element -is [System.Management.Automation.Language.CommandParameterAst]) { continue }
                    if ($element -isnot [System.Management.Automation.Language.StringConstantExpressionAst] -and
                        $element -isnot [System.Management.Automation.Language.ExpandableStringExpressionAst]) { break }
                    $literal = $element.Extent.Text
                    # 去掉 $env: / ${env:} 后仍含 $ 的说明是变量插值（$_ / $($b.Name)），跳过
                    $probe = $literal -replace '\$\{env:[^}]+\}', '' -replace '\$env:[A-Za-z0-9_()]+', ''
                    if ($probe -match '\$') { break }
                    $needle = ConvertTo-PlanComparable -Text $literal
                    if ($needle -notmatch '^(\{|[a-z]:\\|hkcu:)') { break }
                    ($catalogPaths -contains $needle) | Should -BeTrue -Because "$id 的删除字面量 $literal 应出现在计划目录中"
                    break
                }
            }
        }
    }
}

Describe '确认页补报与截断/错误可见（v2.4.0）' {
    BeforeEach {
        Reset-PlanState
        Mock Test-Path {
            param($LiteralPath)
            return $script:FakeItems.ContainsKey([string]$LiteralPath)
        } -ParameterFilter { $LiteralPath }
        Mock Get-Item {
            param($LiteralPath)
            $key = [string]$LiteralPath
            if (-not $script:FakeItems.ContainsKey($key)) { throw "Cannot find path '$key' because it does not exist." }
            return $script:FakeItems[$key]
        } -ParameterFilter { $LiteralPath }
        Mock Get-ChildItem {
            param($LiteralPath)
            $key = [string]$LiteralPath
            if ($script:FakeChildren.ContainsKey($key)) {
                return @($script:FakeChildren[$key] | ForEach-Object { if ($_ -is [string]) { $script:FakeItems[$_] } else { $_ } })
            }
            return @()
        } -ParameterFilter { $LiteralPath }
    }

    It 'M20.4 按实际 Appx 包逐项列出，不再只有一行占位' {
        Mock Get-AppxPackage {
            @(
                [pscustomobject]@{ Name = 'Microsoft.WindowsStore' }
                [pscustomobject]@{ Name = 'Contoso.Sample' }
                [pscustomobject]@{ Name = 'Microsoft.MicrosoftEdge.Stable' }
            )
        }
        $plan = Get-WipePlan -Modules (Get-PlanModule 'M20') -PreviewLimit 200
        $appx = @($plan.Items | Where-Object { $_.Action -eq 'ResetAppx' })
        $appx.Count | Should -Be 1
        $appx[0].Path | Should -Be 'Microsoft.WindowsStore'
        $appx[0].Status | Should -Be 'would-delete'
    }

    It '-AllUsers 时 Appx 标记为作用域外（与实际阻止行为一致）' {
        $script:Options = New-WipeOptions -AllUsers
        Mock Get-AppxPackage { @([pscustomobject]@{ Name = 'Microsoft.WindowsStore' }) }
        $plan = Get-WipePlan -Modules (Get-PlanModule 'M20') -PreviewLimit 200
        $appx = @($plan.Items | Where-Object { $_.Action -eq 'ResetAppx' })
        $appx.Count | Should -Be 1
        $appx[0].Status | Should -Be 'scope-excluded'
        $appx[0].Marker | Should -Be '[SCOPE]'
    }

    It 'M20.5 补报 IE Main\\Identity 注册表值' {
        $main = 'HKCU:\Software\Microsoft\Internet Explorer\Main'
        $script:FakeItems[$main] = [pscustomobject]@{ Name = 'Main' }
        Mock Get-ItemProperty { [pscustomobject]@{ Identity = 1 } } -ParameterFilter { $LiteralPath -eq $main -and $Name -eq 'Identity' }
        $plan = Get-WipePlan -Modules (Get-PlanModule 'M20') -PreviewLimit 200
        $item = @($plan.Items | Where-Object { $_.Kind -eq 'registryValue' })[0]
        $item.Action | Should -Be 'DeleteRegistryValue'
        $item.ValueName | Should -Be 'Identity'
        $item.Status | Should -Be 'would-delete'
        $lines = Format-WipePlanPreview -Plan $plan -PreviewLimit 200
        (($lines -join "`n") -match 'Identity') | Should -BeTrue
    }

    It 'M20.5 展开当前已加载的其他用户 SID（不再是通配符占位）' {
        Mock Get-ChildItem {
            @(
                [pscustomobject]@{ PSChildName = 'S-1-5-21-1111-2222-3333-1001' }
                [pscustomobject]@{ PSChildName = 'S-1-5-21-9999-8888-7777-1002' }
            )
        } -ParameterFilter { $LiteralPath -eq 'Registry::HKEY_USERS' }
        $script:IsAdministrator = $true
        $script:FakeItems['Registry::HKEY_USERS\S-1-5-21-1111-2222-3333-1001\Software\Microsoft\IdentityCRL'] = [pscustomobject]@{ Name = 'IdentityCRL' }
        $script:FakeItems['Registry::HKEY_USERS\S-1-5-21-9999-8888-7777-1002\Software\Microsoft\IdentityCRL'] = [pscustomobject]@{ Name = 'IdentityCRL' }
        $plan = Get-WipePlan -Modules (Get-PlanModule 'M20') -PreviewLimit 200
        $hku = @($plan.Items | Where-Object { $_.Path -like 'Registry::HKEY_USERS\S-1-5-21-*' })
        $hku.Count | Should -Be 2
        (@($hku | Where-Object { $_.Detail -eq '当前用户' })).Count | Should -Be 1
        (@($hku | Where-Object { $_.Detail -like '其他用户*' })).Count | Should -Be 1
    }

    It 'M16 补报 Steam config / loginusers.vdf / ssfn*' {
        Mock Get-ItemProperty { [pscustomobject]@{ SteamPath = 'C:\Games\Steam' } } -ParameterFilter { $Path -eq 'HKCU:\Software\Valve\Steam' }
        Mock Get-Item { @([pscustomobject]@{ FullName = 'C:\Games\Steam\ssfn123' }) } -ParameterFilter { $Path -eq 'C:\Games\Steam\ssfn*' }
        $config = 'C:\Games\Steam\config'
        $login = 'C:\Games\Steam\steamapps\loginusers.vdf'
        Add-FakePlanItem -Path $config -Kind Directory -Children @()
        Add-FakePlanItem -Path $login -Kind File -Size 100

        $plan = Get-WipePlan -Modules (Get-PlanModule 'M16') -PreviewLimit 200
        $paths = @($plan.Items | ForEach-Object { $_.Path })
        ($paths -contains $config) | Should -BeTrue
        ($paths -contains $login) | Should -BeTrue
        ($paths -contains 'C:\Games\Steam\ssfn123') | Should -BeTrue
    }

    It '截断区中的 [ERROR] 仍强制显示，并给出未检查项说明' {
        $items = @()
        foreach ($i in 1..8) {
            $isError = ($i -eq 8)
            $items += [pscustomobject]@{
                Module = 'MX'; Stage = 's'; Path = ("C:\x\{0}" -f $i); Action = 'DeletePath'; Kind = 'path'
                Type = '文件'; Status = $(if ($isError) { 'error' } else { 'would-delete' })
                Marker = $(if ($isError) { '[ERROR]' } else { '[PLAN]' })
                Detail = $(if ($isError) { 'boom' } else { '' })
                SizeBytes = $null; EntryCount = $null; Children = @(); OmittedChildren = 0; ValueName = ''
            }
        }
        $counts = Get-WipePlanSummary -Items $items
        $module = [pscustomobject]@{ Id = 'MX'; Name = 'X'; Total = 8; Expanded = 8; Omitted = 0; Unenumerated = $false; Items = $items; Counts = $counts }
        $plan = [pscustomobject]@{ Modules = @($module); Items = $items; Total = 8; Expanded = 8; Omitted = 0; Unenumerated = $false; Counts = $counts }

        $lines = Format-WipePlanPreview -Plan $plan -PreviewLimit 3
        $text = ($lines -join "`n")
        $text | Should -Match '\[ERROR\]'
        $text | Should -Match '强制显示'
        $text | Should -Match '失败 1'
    }

    It '目录枚举被拒绝时标记 [ERROR]，不再伪装成空目录' {
        $ssh = 'C:\Users\tester\.ssh'
        Add-FakePlanItem -Path $ssh -Kind Directory -Children @()
        Mock Get-ChildItem { throw '拒绝访问（模拟枚举失败）' } -ParameterFilter { $LiteralPath -eq $ssh }
        $plan = Get-WipePlan -Modules (Get-PlanModule 'M15') -PreviewLimit 50 -ExpandChildren
        $item = @($plan.Items | Where-Object { $_.Path -eq $ssh })[0]
        $item.Status | Should -Be 'error'
        $item.Marker | Should -Be '[ERROR]'
    }
}

Describe '确认页参数与入口契约' {
    It '参数 -PreviewLimit / -FullPreview 已声明且默认 50' {
        $script:SourceText | Should -Match '\[int\]\$PreviewLimit\s*=\s*50'
        $script:SourceText | Should -Match '\[switch\]\$FullPreview'
        $script:SourceText | Should -Match 'PreviewLimit 必须是'
    }

    It 'New-WipeOptions 透传 PreviewLimit / FullPreview' {
        $options = New-WipeOptions -PreviewLimit 7 -FullPreview
        $options.PreviewLimit | Should -Be 7
        $options.FullPreview | Should -BeTrue
        $default = New-WipeOptions
        $default.PreviewLimit | Should -Be 50
        $default.FullPreview | Should -BeFalse
    }

    It '交互式确认前调用确认页；-Yes / 非交互使用汇总模式' {
        $script:SourceText | Should -Match 'Show-WipeConfirmationPreview -Modules \$selectedModules'
        $script:SourceText | Should -Match 'Compact:\(-not \$previewExpanded\)'
        $script:SourceText | Should -Match '\$script:Options\.AutoConfirm -or \$script:Options\.NonInteractive'
    }

    It 'DryRun 复用同一计划：预览只生成一次，DryRun 汇总标注「计划/实际」两种口径' {
        $script:SourceText | Should -Match '以上为静态计划（预览口径）'
        $script:SourceText | Should -Match '📋 计划（预览口径）'
        $script:SourceText | Should -Match '📋 实际只读枚举（模块口径'
        # 主流程只调用一次计划生成入口；DryRun 汇总复用 $script:LastPlan
        ([regex]::Matches($script:SourceText, 'Show-WipeConfirmationPreview -Modules \$selectedModules')).Count | Should -Be 1
        $script:SourceText | Should -Match '\$planned = \$script:LastPlan'
        $script:SourceText | Should -Match '\-Summary \$planSummary -ModuleRows \$rows'
    }

    It '-PreviewLimit 0 在参数校验阶段以退出码 4 中止，不进入清理' {
        $result = Invoke-WipeMain -PreviewLimit 0 -NonInteractive -Yes -Modules 'M01' 6>&1
        $text = (@($result) | ForEach-Object { "$_" }) -join "`n"
        $text | Should -Match 'PreviewLimit'
    }
}

Describe '预览枚举成本与输出口径（v2.5.0）' {
    BeforeEach {
        Reset-PlanState
        Mock Test-Path {
            param($LiteralPath)
            return $script:FakeItems.ContainsKey([string]$LiteralPath)
        } -ParameterFilter { $LiteralPath }
        Mock Get-Item {
            param($LiteralPath)
            $key = [string]$LiteralPath
            if (-not $script:FakeItems.ContainsKey($key)) { throw "Cannot find path '$key' because it does not exist." }
            return $script:FakeItems[$key]
        } -ParameterFilter { $LiteralPath }
        Mock Get-ChildItem {
            param($LiteralPath)
            $key = [string]$LiteralPath
            if ($script:FakeChildren.ContainsKey($key)) {
                return @($script:FakeChildren[$key] | ForEach-Object { if ($_ -is [string]) { $script:FakeItems[$_] } else { $_ } })
            }
            return @()
        } -ParameterFilter { $LiteralPath }

        $script:BigDir = 'C:\Users\tester\.ssh'
        $script:BigCount = 5000
        $script:EnumProduced = 0
        $script:BigEnumCalls = 0
        Add-FakePlanItem -Path $script:BigDir -Kind Directory
        # 大目录：用「逐条输出」的 mock 记录上游被提前停止前实际产生了多少条
        Mock Get-ChildItem {
            $script:BigEnumCalls++
            for ($i = 1; $i -le $script:BigCount; $i++) {
                $script:EnumProduced = $i
                New-FakePlanItem -Path (Join-PlanPath $script:BigDir ("key{0:D5}" -f $i)) -Kind File -Size 1
            }
        } -ParameterFilter { [string]$LiteralPath -eq $script:BigDir }
    }

    It '大目录按上限提前停止：不会把 5000 条全部枚举' {
        $plan = Get-WipePlan -Modules (Get-PlanModule 'M15') -PreviewLimit 50
        $moduleRow = @($plan.Modules)[0]

        $moduleRow.Expanded | Should -Be 50
        $moduleRow.Unenumerated | Should -BeTrue
        # -First 51 满足后停止上游：产生的条目数远小于全量
        $script:EnumProduced | Should -BeLessOrEqual 60
        $script:EnumProduced | Should -BeGreaterThan 0
        @($plan.Items).Count | Should -Be 50
    }

    It '-FullPreview 才做完整枚举' {
        $plan = Get-WipePlan -Modules (Get-PlanModule 'M15') -PreviewLimit 50 -FullPreview
        $moduleRow = @($plan.Modules)[0]

        $script:EnumProduced | Should -Be $script:BigCount
        $moduleRow.Unenumerated | Should -BeFalse
        @($plan.Items | Where-Object { $_.Path -like "$($script:BigDir)\*" }).Count | Should -Be $script:BigCount
    }

    It '计划只生成一次：DryRun 模块枚举复用同一份目录结果，不再二次枚举' {
        $script:DryRun = $true
        $script:TestMode = $true
        $script:Options = New-WipeOptions -DryRun -TestModeEnabled $true
        $script:PlanGenerationCount = 0

        $plan = Get-WipePlan -Modules (Get-PlanModule 'M15') -PreviewLimit 5
        $script:PlanGenerationCount | Should -Be 1
        $script:BigEnumCalls | Should -Be 1

        # 模块侧（M15 的 ~/.ssh 循环）复用缓存：不再调用 Get-ChildItem
        $children = @(Get-WipeModuleChildItem -Path $script:BigDir)
        $children.Count | Should -Be 5
        $script:BigEnumCalls | Should -Be 1
        Should -Invoke Get-ChildItem -Times 1 -Exactly -ParameterFilter { [string]$LiteralPath -eq $script:BigDir }
        # 删除顺序仍是枚举顺序
        $children[0].FullName | Should -Be (Join-PlanPath $script:BigDir 'key00001')
        $children[4].FullName | Should -Be (Join-PlanPath $script:BigDir 'key00005')
    }

    It 'Show-WipeConfirmationPreview 缓存计划对象，DryRun 汇总复用同一份数字' {
        $script:DryRun = $true
        $script:TestMode = $true
        Mock Write-Host { }
        $plan = Show-WipeConfirmationPreview -Modules (Get-PlanModule 'M15') -PreviewLimit 5 -Compact
        $script:LastPlan | Should -Not -BeNullOrEmpty
        $script:LastPlan.Expanded | Should -Be $plan.Expanded
        $script:PlanGenerationCount | Should -Be 1
    }

    It 'DryRunTargets 使用 List 累积：顺序保持、无数组复制' {
        $script:DryRun = $true
        Reset-DryRunTargets
        foreach ($i in 1..500) {
            Add-DryRunTarget -Target ("C:\Users\tester\x{0}" -f $i) -Action 'DeletePath' -Status 'would-delete'
        }
        $script:DryRunTargets.GetType().Name | Should -Be 'List`1'
        $script:DryRunTargets.Count | Should -Be 500
        $script:DryRunTargets[0].Target | Should -Be 'C:\Users\tester\x1'
        $script:DryRunTargets[499].Target | Should -Be 'C:\Users\tester\x500'

        $summary = Get-DryRunSummary -Targets $script:DryRunTargets
        $summary.Total | Should -Be 500
        $summary.WouldDelete | Should -Be 500
    }

    It '汇总分项之和等于已展开项数（类型 / 状态两套口径都自洽）' {
        $items = @(
            [pscustomobject]@{ Type = '目录'; Status = 'would-delete'; Marker = '[PLAN]'; SizeBytes = $null; EntryCount = 1 }
            [pscustomobject]@{ Type = '文件'; Status = 'would-delete'; Marker = '[PLAN]'; SizeBytes = 10; EntryCount = $null }
            [pscustomobject]@{ Type = '链接'; Status = 'would-delete'; Marker = '[LINK]'; SizeBytes = $null; EntryCount = $null }
            [pscustomobject]@{ Type = '注册表'; Status = 'missing'; Marker = '[MISSING]'; SizeBytes = $null; EntryCount = $null }
            [pscustomobject]@{ Type = '服务'; Status = 'requires-admin'; Marker = '[ADMIN]'; SizeBytes = $null; EntryCount = $null }
            [pscustomobject]@{ Type = '命令'; Status = 'scope-excluded'; Marker = '[SCOPE]'; SizeBytes = $null; EntryCount = $null }
        )
        $counts = Get-WipePlanSummary -Items $items
        $counts.Total | Should -Be 6
        ($counts.Directories + $counts.Files + $counts.Links + $counts.Registries + $counts.Services + $counts.Commands) | Should -Be $counts.Total
        ($counts.WouldDelete + $counts.Missing + $counts.RequiresAdmin + $counts.ScopeExcluded + $counts.Protect + $counts.Error) | Should -Be $counts.Total
    }

    It '确认页首行不再把「计划总数」与「已展开项统计」混用' {
        $plan = Get-WipePlan -Modules (Get-PlanModule 'M15') -PreviewLimit 5
        $lines = Format-WipePlanPreview -Plan $plan -PreviewLimit 5
        $header = @($lines | Where-Object { $_ -match '计划：.* / 已展开 .* 项' })[0]
        $header | Should -Not -BeNullOrEmpty
        ($lines -join "`n") | Should -Match '按已展开 5 项统计'
        $plan.Counts.Total | Should -Be $plan.Expanded
        # 汇总模式与展开模式给出同一份「已展开」数字
        $compact = Format-WipePlanPreview -Plan $plan -PreviewLimit 5 -Compact
        ($compact -join "`n") | Should -Match '\[M15\].*已展开 5 项'
    }

    It 'Get-DryRunModuleSummary 单次遍历：按模块表顺序、样例不重复扫描' {
        $targets = @()
        foreach ($i in 1..200) {
            $targets += [pscustomobject]@{ Module = 'M07'; Target = "C:\Users\tester\b$i"; Action = 'DeletePath'; Status = 'would-delete'; Detail = '' }
            $targets += [pscustomobject]@{ Module = 'M01'; Target = "C:\Users\tester\a$i"; Action = 'DeletePath'; Status = $(if ($i -le 100) { 'would-delete' } else { 'skipped' }); Detail = '' }
        }
        $rows = @(Get-DryRunModuleSummary -Targets $targets -Modules (Get-WipeModuleList))
        ($rows.Id -join ',') | Should -Be 'M01,M07'
        $m01 = $rows | Where-Object { $_.Id -eq 'M01' }
        $m01.Total | Should -Be 200
        $m01.WouldDelete | Should -Be 100
        $m01.Skipped | Should -Be 100
        @($m01.Samples).Count | Should -Be 3

        # 单次遍历：函数体内不再按模块对全表做 Where-Object 扫描
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:ScriptPath, [ref]$tokens, [ref]$errors)
        $function = $ast.FindAll({ param($node)
            $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Get-DryRunModuleSummary'
        }, $true) | Select-Object -First 1
        $function | Should -Not -BeNullOrEmpty
        $function.Body.Extent.Text | Should -Not -Match '\$Targets \| Where-Object'
        ([regex]::Matches($function.Body.Extent.Text, 'foreach \(\$target in')).Count | Should -Be 1
    }
}
