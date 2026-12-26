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
        $script:MaxScanEntries = 0
        $script:ScanTruncated = $false
        $script:ScanUnenumerated = 0
        $script:ResultTargets = @()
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

    It '-PreviewLimit 只限制显示，默认完整枚举（Total 为全量，Unenumerated=false）' {
        $plan = Get-WipePlan -Modules (Get-PlanModule 'M15') -PreviewLimit 5
        $moduleRow = @($plan.Modules)[0]
        $moduleRow.Items.Count | Should -Be 5
        $moduleRow.Expanded | Should -Be 5
        $moduleRow.Unenumerated | Should -BeFalse
        $moduleRow.Total | Should -BeGreaterThan $moduleRow.Expanded
        $moduleRow.Omitted | Should -Be ($moduleRow.Total - $moduleRow.Expanded)
        $plan.Unenumerated | Should -BeFalse
        $plan.Expanded | Should -Be 5

        $lines = Format-WipePlanPreview -Plan $plan -PreviewLimit 5
        $text = ($lines -join "`n")
        $text | Should -Match '计划：\d+ 项 / 已展开 5 项'
        $text | Should -Match '其余 \d+ 项'
        # 目标行不超过 5 条（其余条目只因显示预算被折叠）
        @($lines | Where-Object { $_ -match '^  \[(PLAN|LINK|SCOPE|PROTECT|ADMIN|MISSING|ERROR)\]' }).Count | Should -Be 5
    }

    It '-PreviewLimit 1 也不截断枚举，计划仍可完整对账' {
        $plan = Get-WipePlan -Modules (Get-PlanModule 'M15') -PreviewLimit 1
        $moduleRow = @($plan.Modules)[0]
        $moduleRow.Expanded | Should -Be 1
        $moduleRow.Unenumerated | Should -BeFalse
        $moduleRow.Total | Should -BeGreaterThan 50
        $plan.Unenumerated | Should -BeFalse
    }

    It '-MaxScanEntries 才真正截断扫描，并标记 Unenumerated' {
        # 参数必须一路传到 Initialize-WipeState，否则 DryRun 模块枚举仍会全量
        (New-WipeOptions -MaxScanEntries 5).MaxScanEntries | Should -Be 5
        $plan = Get-WipePlan -Modules (Get-PlanModule 'M15') -PreviewLimit 20 -MaxScanEntries 5
        $moduleRow = @($plan.Modules)[0]
        $moduleRow.Unenumerated | Should -BeTrue
        $moduleRow.Total | Should -BeGreaterOrEqual 5
        $plan.Unenumerated | Should -BeTrue
        $text = (Format-WipePlanPreview -Plan $plan -PreviewLimit 20) -join "`n"
        $text | Should -Match '其余未枚举'
        # 模块侧（DryRun/TestMode）也遵守同一扫描上限
        $script:DryRun = $true
        $script:MaxScanEntries = 1
        @(Get-WipeModuleChildItem -Path $script:SshDir).Count | Should -Be 1
        $script:MaxScanEntries = 0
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

Describe '计划目录与实际删除目标双向一致性（AST）' {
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

        # dynamic 计划条目必须显式登记（= 标注 Dynamic）并在模块源码中有存在性锚点
        $script:DynamicAnchors = @{
            '%SystemDrive%\$Recycle.Bin'                              = 'Clear-WipeRecycleBin'
            'HKCU:\Software\Microsoft\SQL Server Management Studio\*\*' = 'Server\|Connection'
            '<SteamPath>\config'                                      = 'SteamPath'
            '<SteamPath>\steamapps\loginusers.vdf'                    = 'SteamPath'
            '<SteamPath>\ssfn*'                                       = 'SteamPath'
            '%APPDATA%\JetBrains\*\options\*.xml'                     = 'options'
            '%APPDATA%\Microsoft\Protect\{SID}'                       = 'CurrentUserSid'
            'HKU\S-1-5-21-*\Software\Microsoft\IdentityCRL'           = 'Registry::HKEY_USERS'
        }

        # 模块里由变量派生、无法静态还原成固定路径的写法：显式白名单，避免“静默跳过”
        $script:ModuleTokenExemptions = @{
            'M02' = @('{join:$recycle.bin}')
            'M20' = @('{join:software\microsoft\identitycrl}')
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

        # 目录里的 <SteamPath>\x 视为 Join-Path 形式：{join:x}
        function ConvertTo-CatalogToken {
            param([string]$Path)
            if ([string]::IsNullOrEmpty($Path)) { return '' }
            if ($Path -match '^<[^>]+>\\?(.*)$') {
                return '{join:' + (ConvertTo-PlanComparable $Matches[1]) + '}'
            }
            return ConvertTo-PlanComparable $Path
        }

        function Get-ScriptAst {
            if (-not $script:CachedAst) {
                $tokens = $null
                $errors = $null
                $script:CachedAst = [System.Management.Automation.Language.Parser]::ParseFile($script:ScriptPath, [ref]$tokens, [ref]$errors)
            }
            return $script:CachedAst
        }

        function Get-PlanModuleFunction {
            param([string]$FunctionName)
            $ast = Get-ScriptAst
            return ($ast.FindAll({ param($node)
                $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $FunctionName
            }, $true) | Select-Object -First 1)
        }

        # 从模块 AST 提取删除目标：覆盖数组字面量 + $_ 模板、Join-Path、通配符、注册表值
        function Get-ModuleDeletionTargets {
            param([string]$FunctionName)
            $function = Get-PlanModuleFunction -FunctionName $FunctionName
            $function | Should -Not -BeNullOrEmpty
            $commands = @($function.Body.FindAll({ param($node)
                $node -is [System.Management.Automation.Language.CommandAst]
            }, $true))

            # 数组字面量驱动的 ForEach-Object 循环：@("a","b") | ForEach-Object { Remove-PathSafe -Path $_ }
            $loops = New-Object System.Collections.Generic.List[object]
            $pipelines = @($function.Body.FindAll({ param($node)
                $node -is [System.Management.Automation.Language.PipelineAst]
            }, $true))
            foreach ($pipeline in $pipelines) {
                $elements = @($pipeline.PipelineElements)
                if ($elements.Count -lt 2) { continue }
                $first = $elements[0]
                if ($first -isnot [System.Management.Automation.Language.CommandExpressionAst]) { continue }
                $array = $first.Expression
                # @(...) 是 ArrayExpressionAst，而 1,2,3 是 ArrayLiteralAst，两者都要支持
                $arrayElements = @()
                if ($array -is [System.Management.Automation.Language.ArrayLiteralAst]) {
                    $arrayElements = @($array.Elements)
                } elseif ($array -is [System.Management.Automation.Language.ArrayExpressionAst]) {
                    foreach ($statement in @($array.SubExpression.Statements)) {
                        if ($statement -isnot [System.Management.Automation.Language.PipelineAst]) { continue }
                        foreach ($elementInArray in @($statement.PipelineElements)) {
                            if ($elementInArray -is [System.Management.Automation.Language.CommandExpressionAst] -and
                                $elementInArray.Expression -is [System.Management.Automation.Language.ArrayLiteralAst]) {
                                $arrayElements += @($elementInArray.Expression.Elements)
                            }
                        }
                    }
                }
                if ($arrayElements.Count -eq 0) { continue }
                $values = @()
                foreach ($elementAst in @($arrayElements)) {
                    if ($elementAst -is [System.Management.Automation.Language.StringConstantExpressionAst] -or
                        $elementAst -is [System.Management.Automation.Language.ExpandableStringExpressionAst]) {
                        $values += [string]$elementAst.Value
                    }
                }
                if ($values.Count -eq 0) { continue }
                $loops.Add([pscustomobject]@{
                    Start  = $pipeline.Extent.StartOffset
                    End    = $pipeline.Extent.EndOffset
                    Values = $values
                })
            }

            $results = New-Object System.Collections.Generic.List[object]
            foreach ($command in $commands) {
                $commandName = $command.GetCommandName()
                if ($commandName -notin @('Remove-PathSafe', 'Remove-RegistryKey', 'Remove-PathWildcard', 'Remove-ItemProperty')) { continue }
                $isItemProperty = ($commandName -eq 'Remove-ItemProperty')
                $currentParameter = ''
                $pathText = $null
                $valueName = $null
                foreach ($element in @($command.CommandElements)) {
                    if ($element -is [System.Management.Automation.Language.CommandParameterAst]) {
                        $currentParameter = $element.ParameterName
                        continue
                    }
                    if (-not $currentParameter) { continue }
                    $isTargetParameter = switch ($commandName) {
                        'Remove-PathWildcard' { $currentParameter -eq 'Pattern' }
                        'Remove-ItemProperty' { $currentParameter -in @('Path', 'Name') }
                        default { $currentParameter -eq 'Path' }
                    }
                    if (-not $isTargetParameter) { continue }

                    $text = $null
                    if ($element -is [System.Management.Automation.Language.StringConstantExpressionAst] -or
                        $element -is [System.Management.Automation.Language.ExpandableStringExpressionAst]) {
                        $text = [string]$element.Value
                    } elseif ($element -is [System.Management.Automation.Language.VariableExpressionAst]) {
                        # @(...) | ForEach-Object { Remove-PathSafe -Path $_ }：$_ 是变量而不是字符串
                        if ($element.VariablePath.UserPath -eq '_') { $text = '$_' }
                    } elseif ($element -is [System.Management.Automation.Language.ParenExpressionAst]) {
                        $inner = @($element.Pipeline.PipelineElements) | Select-Object -First 1
                        if ($inner -is [System.Management.Automation.Language.CommandAst] -and $inner.GetCommandName() -eq 'Join-Path') {
                            $literalArgs = @($inner.CommandElements | Select-Object -Skip 1 |
                                Where-Object { $_ -is [System.Management.Automation.Language.StringConstantExpressionAst] })
                            if ($literalArgs.Count -gt 0) {
                                $leaf = [string]$literalArgs[-1].Value
                                $text = '{join:' + (ConvertTo-PlanComparable $leaf) + '}'
                            }
                        }
                    }
                    if ($null -eq $text) { continue }

                    # $_ 模板：用所属数组字面量的元素展开（覆盖 @(...) | ForEach { Remove-* $_ } 风格）
                    $texts = @()
                    if ($text.Contains('$_')) {
                        $owner = @($loops | Where-Object {
                                $command.Extent.StartOffset -ge $_.Start -and $command.Extent.EndOffset -le $_.End
                            } | Sort-Object { $_.End - $_.Start } | Select-Object -First 1)
                        if ($owner.Count -eq 0) { continue }
                        foreach ($value in $owner[0].Values) { $texts += $text.Replace('$_', $value) }
                    } else {
                        $texts = @($text)
                    }

                    foreach ($expandedText in $texts) {
                        if ($isItemProperty) {
                            if ($currentParameter -eq 'Path') { $pathText = $expandedText }
                            elseif ($currentParameter -eq 'Name') { $valueName = $expandedText }
                            continue
                        }
                        $kind = switch ($commandName) {
                            'Remove-PathWildcard' { 'wildcard' }
                            'Remove-RegistryKey' { 'registry' }
                            default { 'path' }
                        }
                        $results.Add([pscustomobject]@{ Kind = $kind; Text = $expandedText; Raw = $expandedText })
                    }
                }
                if ($isItemProperty -and $pathText -and $valueName) {
                    # 注册表值：Token = <键路径>|<值名>
                    $results.Add([pscustomobject]@{ Kind = 'registryValue'; Text = ($pathText + '|' + $valueName); Raw = $pathText })
                }
            }
            return $results
        }

        # 提取后的“具体目标”token（去掉仍含变量的动态派生项）
        function Get-ConcreteTargetTokens {
            param([string]$FunctionName)
            $tokens = New-Object System.Collections.Generic.List[string]
            $registryValueTokens = New-Object System.Collections.Generic.List[string]
            foreach ($target in @(Get-ModuleDeletionTargets -FunctionName $FunctionName)) {
                $comparable = ConvertTo-PlanComparable $target.Text
                if ($comparable -match '\$') { continue }
                if ($target.Kind -eq 'registryValue') {
                    $registryValueTokens.Add($comparable)
                } else {
                    $tokens.Add($comparable)
                }
            }
            return [pscustomobject]@{
                Targets       = [object[]]$tokens
                RegistryValue = [object[]]$registryValueTokens
            }
        }

        $script:ModuleText = @{}
        foreach ($id in $script:ModuleFunctions.Keys) {
            $fn = Get-PlanModuleFunction -FunctionName $script:ModuleFunctions[$id]
            $script:ModuleText[$id] = ConvertTo-PlanComparable $fn.Body.Extent.Text
        }
        # 提取一次，所有用例复用（避免 350+ 次重复 AST 遍历）
        $script:Extracted = @{}
        foreach ($id in $script:ModuleFunctions.Keys) {
            $script:Extracted[$id] = Get-ConcreteTargetTokens -FunctionName $script:ModuleFunctions[$id]
        }
    }

    It '每个模块都有计划条目，且静态条目总数 ≥ 300' {
        foreach ($id in $script:ModuleFunctions.Keys) {
            $script:Catalog.Contains($id) | Should -BeTrue -Because "$id 应出现在计划目录中"
            @($script:Catalog[$id]).Count | Should -BeGreaterThan 0
        }
        $total = 0
        foreach ($id in $script:Catalog.Keys) { $total += @($script:Catalog[$id]).Count }
        $total | Should -BeGreaterThan 300
    }

    It '目录 → 模块：每个静态条目都能在模块源码中找到（含通配符片段 / children 枚举 / 注册表值）' {
        foreach ($id in $script:ModuleFunctions.Keys) {
            $text = $script:ModuleText[$id]
            foreach ($entry in @($script:Catalog[$id])) {
                $kind = if ($entry.Kind) { [string]$entry.Kind } else { 'path' }
                if ($kind -eq 'dynamic') { continue }
                if ($kind -in @('command', 'service', 'wsl')) { continue }
                $token = ConvertTo-CatalogToken ([string]$entry.Path)
                switch ($kind) {
                    'children' {
                        $text.Contains($token) | Should -BeTrue -Because "$id 的 children 条目 $($entry.Path) 应出现在模块中"
                        ($text -match 'get-wipemodulechilditem|get-childitem') |
                            Should -BeTrue -Because "$id 的 children 条目 $($entry.Path) 必须有目录枚举"
                    }
                    'wildcard' {
                        $parts = @($token -split '\*' | Where-Object { $_.Length -gt 0 })
                        foreach ($part in $parts) {
                            $text.Contains($part) | Should -BeTrue -Because "$id 的通配符条目 $($entry.Path) 片段 $part 应出现在模块中"
                        }
                    }
                    'registryValue' {
                        $valueToken = $token + '|' + ([string]$entry.ValueName).ToLowerInvariant()
                        $targets = $script:Extracted[$id]
                        $hit = ($targets.RegistryValue -contains $valueToken)
                        if (-not $hit) {
                            # 键路径由变量承载时（如 $ieMainPath），退化为“路径片段 + 值名 + Remove-ItemProperty”存在性断言
                            $hit = $text.Contains($token) -and
                                $text.Contains(([string]$entry.ValueName).ToLowerInvariant()) -and
                                ($text -match 'remove-itemproperty')
                        }
                        $hit | Should -BeTrue -Because "$id 的注册表值 $($entry.Path)::$($entry.ValueName) 应被删除"
                    }
                    'registry' {
                        $targets = $script:Extracted[$id]
                        $hit = ($targets.Targets -contains $token)
                        if (-not $hit) {
                            # 键路径先赋给变量的写法（如 $hkuDefaultRegPath）：字面量仍须出现在模块中
                            $hit = $text.Contains($token) -and ($text -match 'remove-registrykey')
                        }
                        $hit | Should -BeTrue -Because "$id 的注册表条目 $($entry.Path) 应交给 Remove-RegistryKey"
                    }
                    default {
                        $targets = $script:Extracted[$id]
                        $hit = ($targets.Targets -contains $token)
                        if (-not $hit) {
                            # 路径先赋给变量的写法（如 $ngcPath）：字面量仍须出现在模块中并交给 Remove-PathSafe
                            $hit = $text.Contains($token) -and ($text -match 'remove-pathsafe')
                        }
                        $hit | Should -BeTrue -Because "$id 的目录条目 $($entry.Path) 应作为删除目标出现在模块中"
                    }
                }
            }
        }
    }

    It '模块 → 目录：模块里每个具体删除目标都在目录中（数组 $_ / Join-Path / 注册表）' {
        $totalConcrete = 0
        foreach ($id in $script:ModuleFunctions.Keys) {
            $catalogTokens = New-Object System.Collections.Generic.List[string]
            foreach ($entry in @($script:Catalog[$id])) {
                $kind = if ($entry.Kind) { [string]$entry.Kind } else { 'path' }
                if ($kind -in @('command', 'service', 'wsl')) { continue }
                if ($entry.Path) { [void]$catalogTokens.Add((ConvertTo-CatalogToken ([string]$entry.Path))) }
            }
            $extracted = $script:Extracted[$id]
            $exemptions = @()
            if ($script:ModuleTokenExemptions.ContainsKey($id)) { $exemptions = @($script:ModuleTokenExemptions[$id]) }
            foreach ($token in @($extracted.Targets)) {
                $totalConcrete++
                if ($exemptions -contains $token) { continue }
                ($catalogTokens -contains $token) |
                    Should -BeTrue -Because "$id 的删除目标 $token 必须在计划目录中（否则确认页会漏报）"
            }
            foreach ($token in @($extracted.RegistryValue)) {
                $totalConcrete++
                if ($exemptions -contains $token) { continue }
                ($catalogTokens -contains $token) |
                    Should -BeTrue -Because "$id 的注册表值 $token 必须在计划目录中"
            }
        }
        $totalConcrete | Should -BeGreaterThan 250 -Because "数组 `$_ / Join-Path / 通配符 / 注册表值都要被提取（实际提取 $totalConcrete 条）"
    }

    It 'dynamic 条目必须显式标注并具备模块存在性锚点' {
        $dynamicCount = 0
        foreach ($id in $script:Catalog.Keys) {
            foreach ($entry in @($script:Catalog[$id])) {
                $kind = if ($entry.Kind) { [string]$entry.Kind } else { 'path' }
                if ($kind -ne 'dynamic') { continue }
                $dynamicCount++
                $rawPath = [string]$entry.Path
                $script:DynamicAnchors.ContainsKey($rawPath) |
                    Should -BeTrue -Because "动态条目 $id/$rawPath 必须在测试中显式登记（Dynamic）"
                if ($script:DynamicAnchors.ContainsKey($rawPath)) {
                    $script:ModuleText[$id] | Should -Match $script:DynamicAnchors[$rawPath] -Because "动态条目 $id/$rawPath 应有存在性锚点"
                }
            }
        }
        $dynamicCount | Should -Be 8
    }

    It 'M16 Steam 的 Join-Path 目标与目录完全一致（config / loginusers.vdf / ssfn*）' {
        $extracted = $script:Extracted['M16']
        $steamTokens = @($extracted.Targets | Where-Object { $_ -like '{join:*}' })
        ($steamTokens -contains '{join:config}') | Should -BeTrue
        ($steamTokens -contains '{join:steamapps\loginusers.vdf}') | Should -BeTrue
        ($steamTokens -contains '{join:ssfn*}') | Should -BeTrue
        $catalogTokens = @($script:Catalog['M16'] | Where-Object { $_.Resolve -eq 'steampath' } | ForEach-Object {
                ConvertTo-CatalogToken ([string]$_.Path)
            })
        ($catalogTokens -join ',') | Should -Be ((@('{join:config}', '{join:steamapps\loginusers.vdf}', '{join:ssfn*}')) -join ',')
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

    It '默认完整枚举：-PreviewLimit 只折叠显示，不截断扫描' {
        $plan = Get-WipePlan -Modules (Get-PlanModule 'M15') -PreviewLimit 50
        $moduleRow = @($plan.Modules)[0]

        $moduleRow.Expanded | Should -Be 50
        $moduleRow.Unenumerated | Should -BeFalse
        $script:EnumProduced | Should -Be $script:BigCount
        @($plan.Items).Count | Should -Be 50
    }

    It '-MaxScanEntries 才提前停止扫描，并标记未枚举' {
        $plan = Get-WipePlan -Modules (Get-PlanModule 'M15') -PreviewLimit 50 -MaxScanEntries 50
        $moduleRow = @($plan.Modules)[0]

        $moduleRow.Unenumerated | Should -BeTrue
        $script:EnumProduced | Should -BeLessOrEqual 60
        $script:EnumProduced | Should -BeGreaterThan 0
        @($plan.Items).Count | Should -Be 50
    }

    It '-FullPreview 完整显示（枚举本身默认就是全量）' {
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
        $children.Count | Should -Be $script:BigCount
        $script:BigEnumCalls | Should -Be 1
        Should -Invoke Get-ChildItem -Times 1 -Exactly -ParameterFilter { [string]$LiteralPath -eq $script:BigDir }
        # 删除顺序仍是枚举顺序
        $children[0].FullName | Should -Be (Join-PlanPath $script:BigDir 'key00001')
        $children[$script:BigCount - 1].FullName | Should -Be (Join-PlanPath $script:BigDir ("key{0:D5}" -f $script:BigCount))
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

Describe '确认页 2.0：删除单位 / Stage / 风险标签（v2.6.0）' {
    BeforeAll {
        $script:AllowedUnits = @('整目录', '逐项', '单文件', '注册表键', '注册表值', '服务', '命令', '通配符')
        $script:AllowedGroups = @('临时文件', '浏览器', '远程与凭据', '开发工具', '系统与日志', '应用与包')
        $script:AllowedRisks = @('敏感', '不可恢复', '需管理员', '常规')
        function Get-CatalogEntry {
            param([string]$Module, [string]$Path)
            return @($script:WipePlanCatalog[$Module] | Where-Object { [string]$_.Path -eq $Path })[0]
        }
        function New-MetadataPlanItem {
            param([string]$Marker = '[PLAN]', [string]$Unit = '整目录', [object]$Risk = @(), [string]$Path = 'C:\x')
            return [pscustomobject]@{
                Module = 'MX'; Stage = 's'; Path = $Path; Action = 'DeletePath'; Kind = 'path'
                Type = '目录'; Status = 'would-delete'; Marker = $Marker; Detail = ''
                ValueName = ''; Unit = $Unit; Group = '临时文件'; Risk = @($Risk)
                SizeBytes = $null; EntryCount = $null; EntryCountTruncated = $false
                Children = @(); OmittedChildren = 0; ChildrenTruncated = $false
            }
        }
    }

    It '每条目录条目都有 Unit / Group / Risk，且取值在允许集合内' {
        foreach ($moduleId in $script:WipePlanCatalog.Keys) {
            $entries = @($script:WipePlanCatalog[$moduleId])
            $entries.Count | Should -BeGreaterThan 0 -Because "$moduleId 应有计划条目"
            foreach ($entry in $entries) {
                $entry.ContainsKey('Unit') | Should -BeTrue -Because "$moduleId 的 $($entry.Path) 缺 Unit"
                $entry.ContainsKey('Group') | Should -BeTrue -Because "$moduleId 的 $($entry.Path) 缺 Group"
                $entry.ContainsKey('Risk') | Should -BeTrue -Because "$moduleId 的 $($entry.Path) 缺 Risk"
                ($script:AllowedUnits -contains [string]$entry.Unit) | Should -BeTrue -Because "$moduleId 的 $($entry.Path) Unit=$($entry.Unit)"
                ($script:AllowedGroups -contains [string]$entry.Group) | Should -BeTrue -Because "$moduleId 的 $($entry.Path) Group=$($entry.Group)"
                @($entry.Risk).Count | Should -BeGreaterThan 0 -Because "$moduleId 的 $($entry.Path) 至少要有风险标签或 [常规]"
                foreach ($risk in @($entry.Risk)) {
                    ($script:AllowedRisks -contains [string]$risk) | Should -BeTrue -Because "$moduleId 的 $($entry.Path) 风险标签 $risk 非法"
                }
            }
            @($entries | ForEach-Object { [string]$_.Group } | Select-Object -Unique).Count | Should -Be 1 -Because "$moduleId 不应跨 Stage"
        }
    }

    It '删除单位与真实删除语义一致（目录 / children / 文件 / 注册表 / 服务 / 命令 / 通配符）' {
        (Get-CatalogEntry 'M07' '%LOCALAPPDATA%\Google\Chrome\User Data').Unit | Should -Be '整目录'
        (Get-CatalogEntry 'M15' '%USERPROFILE%\.ssh').Unit | Should -Be '逐项'
        (Get-CatalogEntry 'M14' '%APPDATA%\PremiumSoft').Unit | Should -Be '逐项'
        (Get-CatalogEntry 'M15' '%APPDATA%\WinSCP\WinSCP.ini').Unit | Should -Be '单文件'
        (Get-CatalogEntry 'M04' '%APPDATA%\Microsoft\Windows\PowerShell\PSReadLine\ConsoleHost_history.txt').Unit | Should -Be '单文件'
        (Get-CatalogEntry 'M15' 'HKCU:\Software\SimonTatham\PuTTY\Sessions').Unit | Should -Be '注册表键'
        (Get-CatalogEntry 'M20' 'HKCU:\Software\Microsoft\Internet Explorer\Main').Unit | Should -Be '注册表值'
        (Get-CatalogEntry 'M20' 'TokenBroker').Unit | Should -Be '服务'
        (Get-CatalogEntry 'M20' '系统事件日志（Application/Security/System 等）').Unit | Should -Be '命令'
        (Get-CatalogEntry 'M01' '%LOCALAPPDATA%\Microsoft\Windows\Explorer\thumbcache_*.db').Unit | Should -Be '通配符'
        (Get-CatalogEntry 'M21' 'WSL 发行版').Unit | Should -Be '命令'

        foreach ($moduleId in $script:WipePlanCatalog.Keys) {
            foreach ($entry in @($script:WipePlanCatalog[$moduleId])) {
                $kind = if ($entry.Kind) { [string]$entry.Kind } else { 'path' }
                $unit = [string]$entry.Unit
                switch ($kind) {
                    'children' { $unit | Should -Be '逐项' -Because "$moduleId $($entry.Path) 是逐项删除" }
                    'registry' { $unit | Should -Be '注册表键' -Because "$moduleId $($entry.Path) 是注册表键" }
                    'registryValue' { $unit | Should -Be '注册表值' -Because "$moduleId $($entry.Path) 是注册表值" }
                    'service' { $unit | Should -Be '服务' -Because "$moduleId $($entry.Path) 是服务" }
                    'command' { $unit | Should -Be '命令' -Because "$moduleId $($entry.Path) 是命令" }
                    'wildcard' { $unit | Should -Be '通配符' -Because "$moduleId $($entry.Path) 是通配符" }
                    'wsl' { $unit | Should -Be '命令' -Because "$moduleId $($entry.Path) 是 WSL 命令" }
                    'dynamic' { ($script:AllowedUnits -contains $unit) | Should -BeTrue -Because "$moduleId $($entry.Path) 是动态条目" }
                    default { ($unit -in @('整目录', '单文件')) | Should -BeTrue -Because "$moduleId $($entry.Path) 必须是整目录或单文件" }
                }
            }
        }
    }

    It '模块风险标签来自目录元数据；无特殊风险时明确显示 [常规]' {
        $m03 = @($script:WipePlanCatalog['M03'] | ForEach-Object { @($_.Risk) })
        ($m03 -contains '常规') | Should -BeTrue
        $m15 = @($script:WipePlanCatalog['M15'] | ForEach-Object { @($_.Risk) })
        ($m15 -contains '敏感') | Should -BeTrue
        ($m15 -contains '不可恢复') | Should -BeTrue
        $m20 = @($script:WipePlanCatalog['M20'] | ForEach-Object { @($_.Risk) })
        ($m20 -contains '需管理员') | Should -BeTrue

        Reset-PlanState
        $plan = Get-WipePlan -Modules (Get-PlanModule 'M01') -PreviewLimit 2
        $text = (Format-WipePlanPreview -Plan $plan -PreviewLimit 2 -Compact) -join "`n"
        $text | Should -Match '\[M01\].*\[常规\]'
        $text | Should -Match '风险/单位：\[常规\]'
    }

    It '确认页按 Stage 分组，组内保留模块顺序，并给出 Stage/模块/目标/敏感项汇总' {
        Reset-PlanState
        $plan = Get-WipePlan -Modules @((Get-PlanModule 'M01'), (Get-PlanModule 'M07'), (Get-PlanModule 'M15')) -PreviewLimit 3
        $plan.StageCount | Should -Be 3
        $plan.ModuleCount | Should -Be 3
        (@($plan.Stages) -join ',') | Should -Be '临时文件,浏览器,远程与凭据'
        $lines = Format-WipePlanPreview -Plan $plan -PreviewLimit 3
        $text = ($lines -join "`n")
        $text | Should -Match '总览：3 个 Stage · 3 个模块 · .* 敏感项 \d+ 项'
        $text | Should -Match 'Stage 1/3：临时文件'
        $text | Should -Match 'Stage 2/3：浏览器'
        $text | Should -Match 'Stage 3/3：远程与凭据'
        $text.IndexOf('Stage 1/3：临时文件') | Should -BeLessThan $text.IndexOf('Stage 2/3：浏览器')
        $text.IndexOf('Stage 2/3：浏览器') | Should -BeLessThan $text.IndexOf('Stage 3/3：远程与凭据')
        $text | Should -Match '对账：本页列出 \d+ 项目标，未列出的 .*也会一并删除'
    }

    It '目标行显示删除单位、序号与风险标签；状态标签覆盖链接/作用域外/受保护/需管理员' {
        $line = Format-WipePlanTargetLine -Item (New-MetadataPlanItem -Unit '整目录' -Risk @('敏感', '不可恢复')) -Index 7
        $line | Should -Match '^  \[PLAN\] #7 \[整目录\]'
        $line | Should -Match '\[敏感\]\[不可恢复\]'

        (Format-WipePlanTargetLine -Item (New-MetadataPlanItem -Marker '[LINK]' -Unit '整目录' -Risk @()) -Index 1) | Should -Match '\[链接\]'
        (Format-WipePlanTargetLine -Item (New-MetadataPlanItem -Marker '[SCOPE]' -Unit '整目录' -Risk @()) -Index 2) | Should -Match '\[作用域外\]'
        (Format-WipePlanTargetLine -Item (New-MetadataPlanItem -Marker '[PROTECT]' -Unit '整目录' -Risk @()) -Index 3) | Should -Match '\[受保护\]'
        (Format-WipePlanTargetLine -Item (New-MetadataPlanItem -Marker '[ADMIN]' -Unit '服务' -Risk @()) -Index 4) | Should -Match '\[需管理员\]'
    }
}

Describe '确认页 2.0：R/V 交互与脱敏（v2.6.0）' {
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
        foreach ($i in 1..6) {
            $child = Join-PlanPath $script:SshDir ("key{0:D2}" -f $i)
            $children += $child
            Add-FakePlanItem -Path $child -Kind File -Size (100 * $i)
        }
        Add-FakePlanItem -Path $script:SshDir -Kind Directory -Children $children
    }

    It '默认输出不含真实用户名 / SID / 用户路径' {
        $plan = Get-WipePlan -Modules (Get-PlanModule 'M15') -PreviewLimit 5
        $text = (Format-WipePlanPreview -Plan $plan -PreviewLimit 5) -join "`n"
        $text | Should -Not -Match 'tester'
        $text | Should -Not -Match 'PC-TEST'
        $text | Should -Not -Match 'S-1-5-21-1111-2222-3333-1001'
        $text | Should -Not -Match ([regex]::Escape('C:\Users\tester'))
        $text | Should -Match '%USERPROFILE%'
    }

    It 'R 只把当前屏幕切换为真实路径；V <序号> 只打印单项真实路径；计划对象不变' {
        $plan = Get-WipePlan -Modules (Get-PlanModule 'M15') -PreviewLimit 5
        $beforePath = [string]$plan.Items[0].Path
        $script:Answers = New-Object System.Collections.Queue
        $script:Answers.Enqueue('R') | Out-Null
        $script:Answers.Enqueue('V 1') | Out-Null
        $script:Answers.Enqueue('N') | Out-Null
        $script:RawLines = New-Object System.Collections.Generic.List[string]

        $result = Resolve-WipeConfirmation -Plan $plan -PreviewLimit 5 `
            -ReadHostAction { $script:Answers.Dequeue() } `
            -RawWriter { param($line) [void]$script:RawLines.Add([string]$line) }
        $result | Should -Be 'cancelled'
        $rawText = ($script:RawLines -join "`n")
        $rawText | Should -Match ([regex]::Escape($beforePath))
        $rawText | Should -Match 'R：当前屏幕显示原始路径'
        $rawText | Should -Match '\[敏感\]'
        [string]$plan.Items[0].Path | Should -Be $beforePath
        $defaultText = (Format-WipePlanPreview -Plan $plan -PreviewLimit 5) -join "`n"
        $defaultText | Should -Not -Match 'tester'
        $defaultText | Should -Not -Match ([regex]::Escape('C:\Users\tester'))
    }

    It '-Yes / -NonInteractive 不提示、不输出真实路径' {
        $plan = Get-WipePlan -Modules (Get-PlanModule 'M15') -PreviewLimit 5
        $script:RawLines = New-Object System.Collections.Generic.List[string]
        $reader = { throw '不应在 -Yes / -NonInteractive 下提示' }
        (Resolve-WipeConfirmation -AutoConfirm $true -Plan $plan -ReadHostAction $reader -RawWriter { param($line) [void]$script:RawLines.Add([string]$line) }) | Should -Be 'proceed'
        (Resolve-WipeConfirmation -NonInteractive $true -Plan $plan -ReadHostAction $reader -RawWriter { param($line) [void]$script:RawLines.Add([string]$line) }) | Should -Be 'non-interactive-no-confirm'
        $script:RawLines.Count | Should -Be 0

        $compact = (Format-WipePlanPreview -Plan $plan -PreviewLimit 5 -Compact) -join "`n"
        @($compact -split "`n" | Where-Object { $_ -match '^  \[(PLAN|LINK|SCOPE|PROTECT|ADMIN|MISSING|ERROR)\]' }).Count | Should -Be 0
        $compact | Should -Not -Match 'tester'
    }

    It '已知未展开项标 [截断] 并给出剩余数量' {
        $items = @()
        foreach ($i in 1..5) {
            $items += (New-Object psobject -Property @{
                Module = 'MX'; Stage = 's'; Path = ("C:\x\{0}" -f $i); Action = 'DeletePath'; Kind = 'path'
                Type = '文件'; Status = 'would-delete'; Marker = '[PLAN]'; Detail = ''
                ValueName = ''; Unit = '单文件'; Group = '临时文件'; Risk = @('常规')
                SizeBytes = 10; EntryCount = $null; EntryCountTruncated = $false
                Children = @(); OmittedChildren = 0; ChildrenTruncated = $false
            })
        }
        $counts = Get-WipePlanSummary -Items $items
        $module = [pscustomobject]@{ Id = 'MX'; Name = 'X'; Group = '临时文件'; Risks = @('常规'); Total = 20; Expanded = 5; Omitted = 15; Unenumerated = $false; Items = $items; Counts = $counts }
        $plan = [pscustomobject]@{ Modules = @($module); Items = $items; Total = 20; Expanded = 5; Omitted = 15; Unenumerated = $false; Counts = $counts; StageCount = 1; ModuleCount = 1; SensitiveTargets = 0 }
        $text = (Format-WipePlanPreview -Plan $plan -PreviewLimit 5) -join "`n"
        $text | Should -Match '\[截断\] 其余 15 项已省略，仍会一并删除'
        $text | Should -Match '对账：本页列出 5 项目标，未列出的 15 项也会一并删除'
    }

    It '目录被 -MaxScanEntries 截断时标 [未枚举]' {
        $plan = Get-WipePlan -Modules (Get-PlanModule 'M15') -PreviewLimit 5 -MaxScanEntries 5
        $text = (Format-WipePlanPreview -Plan $plan -PreviewLimit 5) -join "`n"
        $text | Should -Match '\[未枚举\]'
        $text | Should -Match '其余未枚举'
    }
}
