# PersonalDataWipe 静态与单元测试（Pester 5）
# 约束：只 dot-source 脚本并测试纯函数 / mock 行为，绝不执行真实删除、注册表写入或进程终止。

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:ScriptPath = Join-Path $script:RepoRoot 'PersonalDataWipe.ps1'
    $script:SourceText = Get-Content -LiteralPath $script:ScriptPath -Raw

    # 固定环境变量，保证路径断言与作用域测试跨平台可复现
    $script:SavedEnv = @{
        USERPROFILE      = $env:USERPROFILE
        APPDATA          = $env:APPDATA
        LOCALAPPDATA     = $env:LOCALAPPDATA
        TEMP             = $env:TEMP
        ProgramData      = $env:ProgramData
        ProgramFiles     = $env:ProgramFiles
        'ProgramFiles(x86)' = ${env:ProgramFiles(x86)}
        SystemDrive      = $env:SystemDrive
        PUBLIC           = $env:PUBLIC
        WIPE_TEST_MODE   = $env:WIPE_TEST_MODE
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
    $env:WIPE_TEST_MODE = $null

    . $script:ScriptPath

    # 非 Windows / 未安装 Appx 模块的环境没有这些 cmdlet；在脚本作用域内提供占位函数，
    # 这样 Pester 的 Mock 才能像对待脚本内函数一样拦截（Windows CI 上真实 cmdlet 存在，不会覆盖）
    if (-not (Get-Command -Name 'Get-AppxPackage' -ErrorAction SilentlyContinue)) {
        function Get-AppxPackage { param([string]$Name, [switch]$AllUsers) }
    }
    if (-not (Get-Command -Name 'Remove-AppxPackage' -ErrorAction SilentlyContinue)) {
        function Remove-AppxPackage { param([string]$Package, [switch]$AllUsers) }
    }
    if (-not (Get-Command -Name 'Add-AppxPackage' -ErrorAction SilentlyContinue)) {
        function Add-AppxPackage { param([switch]$DisableDevelopmentMode, [string]$Register) }
    }

    $script:UserRoots = @(
        'C:\Users\tester'
        'C:\Users\tester\AppData\Roaming'
        'C:\Users\tester\AppData\Local'
        'C:\Users\tester\AppData\Local\Temp'
    )
    $script:MachineRoots = @('C:\ProgramData', 'C:\Program Files', 'C:\Program Files (x86)')

    function Reset-WipeStats {
        $script:Stats = @{ Deleted = 0; Planned = 0; Failed = 0; Skipped = 0; ProcessesKilled = 0; LinksSkipped = 0 }
        $script:ErrorRecords = @()
        $script:ResultTargets = @()
        $script:OpCounter = 0
        $script:AllowedPathRoots = $script:UserRoots
        $script:DisabledMachineRoots = $script:MachineRoots
        $script:Options = New-WipeOptions
        $script:TestMode = $false
        $script:TestModeExplicit = $false
        $script:DryRun = $false
        $script:DryRunTargets = @()
        $script:CurrentModule = 'Unknown'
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

Describe '入口守卫与可测试性' {
    It 'dot-source 只定义函数，不产生任何副作用' {
        Get-Command Start-PersonalDataWipe -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        $script:OpCounter | Should -Be 0
        $script:Stats.Deleted | Should -Be 0
        $script:TranscriptActive | Should -BeFalse
    }

    It '文件以 dot-source 入口守卫结尾' {
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:ScriptPath, [ref]$tokens, [ref]$errors)
        $errors.Count | Should -Be 0
        $last = $ast.EndBlock.Statements[-1]
        $last | Should -BeOfType [System.Management.Automation.Language.IfStatementAst]
        $last.Clauses[0].Item1.Extent.Text | Should -Match '\$MyInvocation\.InvocationName\s+-ne\s+''\.'''
    }

    It '模块清单 21 项且与模块映射一一对应' {
        $modules = Get-WipeModuleList
        $modules.Count | Should -Be 21
        ($modules.Id | Select-Object -Unique).Count | Should -Be 21
        foreach ($mod in $modules) {
            $script:ModuleMap.ContainsKey($mod.Id) | Should -BeTrue
        }
    }
}

Describe '测试模式解析（fail-safe）' {
    It '接受 1/true/yes/on（大小写与空格不敏感）: <Value>' -TestCases @(
        @{ Value = '1' }
        @{ Value = 'true' }
        @{ Value = 'TRUE' }
        @{ Value = ' 1 ' }
        @{ Value = 'Yes' }
        @{ Value = 'on' }
        @{ Value = "`tON`t" }
    ) {
        $result = Resolve-WipeTestMode -EnvironmentValue $Value
        $result.Enabled | Should -BeTrue
        $result.Warning | Should -BeNullOrEmpty
    }

    It '未识别取值按未开启处理并给出警告: <Value>' -TestCases @(
        @{ Value = '0' }
        @{ Value = 'false' }
        @{ Value = 'off' }
        @{ Value = 'no' }
        @{ Value = '2' }
        @{ Value = 'maybe' }
    ) {
        $result = Resolve-WipeTestMode -EnvironmentValue $Value
        $result.Enabled | Should -BeFalse
        $result.Warning | Should -Not -BeNullOrEmpty
    }

    It '空值不开启且不告警' {
        $result = Resolve-WipeTestMode -EnvironmentValue ''
        $result.Enabled | Should -BeFalse
        $result.Warning | Should -BeNullOrEmpty
    }

    It '-TestMode 强制开启测试模式' {
        (Resolve-WipeTestMode -EnvironmentValue 'off' -ForceTestMode).Enabled | Should -BeTrue
        (Resolve-WipeTestMode -EnvironmentValue '' -ForceTestMode).Enabled | Should -BeTrue
    }

    It '测试模式下进程终止能力关闭' {
        (New-WipeOptions -TestModeEnabled $true).AllowProcessStop | Should -BeFalse
        (New-WipeOptions).AllowProcessStop | Should -BeTrue
    }
}

Describe '路径边界断言' {
    It '拒绝相对路径 / 上跳 / 盘符根 / 通配符: <Path>' -TestCases @(
        @{ Path = '' }
        @{ Path = '.' }
        @{ Path = '.\config' }
        @{ Path = 'foo\bar' }
        @{ Path = '..\..\Users' }
        @{ Path = 'C:' }
        @{ Path = 'C:\' }
        @{ Path = 'C:\Users\tester' }
        @{ Path = 'C:\Users\tester\AppData\Roaming\*' }
        @{ Path = '\OpenVPN\config' }
        @{ Path = 'C:\Windows' }
        @{ Path = 'C:\Windows\System32\config' }
    ) {
        $verdict = Test-TargetPathAllowed -Path $Path -AllowedRoots $script:UserRoots -MachineRoots $script:MachineRoots
        $verdict.Allowed | Should -BeFalse
        $verdict.Reason | Should -Be 'Invalid'
    }

    It '允许当前用户目录内的目标: <Path>' -TestCases @(
        @{ Path = 'C:\Users\tester\AppData\Roaming\Thunder' }
        @{ Path = 'C:\Users\tester\Dropbox' }
        @{ Path = 'C:\Users\tester\AppData\Local\Temp\a\b' }
    ) {
        $verdict = Test-TargetPathAllowed -Path $Path -AllowedRoots $script:UserRoots -MachineRoots $script:MachineRoots
        $verdict.Allowed | Should -BeTrue
        $verdict.Reason | Should -Be 'Allowed'
    }

    It '机器级目录默认要求 -SystemWide: <Path>' -TestCases @(
        @{ Path = 'C:\ProgramData\Thunder Network' }
        @{ Path = 'C:\Program Files\OpenVPN\config' }
        @{ Path = 'C:\Program Files (x86)\OpenVPN\config' }
    ) {
        $verdict = Test-TargetPathAllowed -Path $Path -AllowedRoots $script:UserRoots -MachineRoots $script:MachineRoots
        $verdict.Allowed | Should -BeFalse
        $verdict.Reason | Should -Be 'Scope:SystemWide'
    }

    It '开启 -SystemWide 后允许机器级目录' {
        $roots = $script:UserRoots + $script:MachineRoots
        $verdict = Test-TargetPathAllowed -Path 'C:\ProgramData\Thunder Network' -AllowedRoots $roots -MachineRoots @()
        $verdict.Allowed | Should -BeTrue
    }

    It '其他磁盘默认超出作用域，开启后允许' {
        $denied = Test-TargetPathAllowed -Path 'D:\Steam\config' -AllowedRoots $script:UserRoots -MachineRoots $script:MachineRoots
        $denied.Allowed | Should -BeFalse
        $denied.Reason | Should -Be 'Scope:OutOfScope'

        $allowed = Test-TargetPathAllowed -Path 'D:\Steam\config' -AllowedRoots ($script:UserRoots + 'D:\') -MachineRoots $script:MachineRoots
        $allowed.Allowed | Should -BeTrue
    }

    It '回收站子项始终允许（由 M02 的磁盘开关决定枚举范围）' {
        $verdict = Test-TargetPathAllowed -Path 'C:\$Recycle.Bin\S-1-5-21-1-2-3-1001' -AllowedRoots $script:UserRoots -MachineRoots $script:MachineRoots
        $verdict.Allowed | Should -BeTrue
    }

    It '规范化后日志使用绝对路径' {
        (Get-NormalizedTargetPath -Path 'C:/Users/tester/AppData/Local/Temp/./x') | Should -Be 'C:\Users\tester\AppData\Local\Temp\x'
        (Get-NormalizedTargetPath -Path 'C:\Users\tester\..\..\Windows') | Should -BeNullOrEmpty
    }
}

Describe 'junction / 符号链接处理' {
    It '识别 reparse point 属性' {
        Test-IsReparsePoint -Item ([pscustomobject]@{ Attributes = [IO.FileAttributes]::ReparsePoint }) | Should -BeTrue
        Test-IsReparsePoint -Item ([pscustomobject]@{ Attributes = [IO.FileAttributes]::Directory }) | Should -BeFalse
        Test-IsReparsePoint -Item $null | Should -BeFalse
    }

    It '测试模式下链接目标既不递归也不删除' {
        Reset-WipeStats
        $script:TestMode = $true
        Mock Test-Path { $true }
        Mock Get-Item { [pscustomobject]@{ Attributes = [IO.FileAttributes]::ReparsePoint } }
        Mock Remove-LinkOnly { }
        Mock Remove-Item { }

        $result = Remove-PathSafe -Path 'C:\Users\tester\Dropbox' -Stage 'test'
        $result | Should -BeTrue
        $script:Stats.Planned | Should -Be 1
        Should -Invoke Remove-Item -Times 0 -Exactly
        Should -Invoke Remove-LinkOnly -Times 0 -Exactly
        $script:TestMode = $false
    }

    It '真实模式只删链接本身，不递归目标' {
        Reset-WipeStats
        $script:TestMode = $false
        Mock Test-Path { $true }
        Mock Get-Item { [pscustomobject]@{ Attributes = [IO.FileAttributes]::ReparsePoint } }
        Mock Remove-LinkOnly { }
        Mock Remove-Item { }

        $result = Remove-PathSafe -Path 'C:\Users\tester\Dropbox' -Stage 'test'
        $result | Should -BeTrue
        $script:Stats.Deleted | Should -Be 1
        $script:Stats.LinksSkipped | Should -Be 1
        Should -Invoke Remove-LinkOnly -Times 1 -Exactly
        Should -Invoke Remove-Item -Times 0 -Exactly
    }

    It '祖先目录是 junction 时拒绝删除，不穿透到链接目标' {
        Reset-WipeStats
        $script:TestMode = $false
        $parent = 'C:\Users\tester\AppData\Local\LinkParent'
        $target = Join-Path $parent 'Child'
        Mock Test-Path { $true }
        Mock Get-Item {
            param($LiteralPath)
            if ([string]$LiteralPath -eq $parent) {
                return [pscustomobject]@{ Attributes = [IO.FileAttributes]::ReparsePoint }
            }
            return [pscustomobject]@{ Attributes = [IO.FileAttributes]::Directory }
        } -ParameterFilter { $LiteralPath }
        Mock Remove-TreeSafe { }
        Mock Remove-LinkOnly { }

        $result = Remove-PathSafe -Path $target -Stage 'ancestor-test'
        $result | Should -BeFalse
        $script:Stats.Deleted | Should -Be 0
        $script:Stats.Failed | Should -Be 1
        Should -Invoke Remove-TreeSafe -Times 0 -Exactly
        Should -Invoke Remove-LinkOnly -Times 0 -Exactly
        # 目标级失败以结果行承载明细（Errors[] 只留非目标错误）
        @($script:ResultTargets | Where-Object { $_.Status -eq 'failed' -and $_.ErrorCode -eq 'ancestor-junction' }).Count | Should -Be 1
    }
}

Describe '默认作用域与显式开关' {
    It '默认仅当前用户 profile，机器级根被禁用' {
        $options = New-WipeOptions
        Initialize-WipeState -Options $options -TestModeEnabled $false
        ($script:AllowedPathRoots -contains 'C:\Users\tester\AppData\Roaming') | Should -BeTrue
        ($script:AllowedPathRoots -contains 'C:\Users\tester\AppData\Local') | Should -BeTrue
        ($script:AllowedPathRoots -contains 'C:\ProgramData') | Should -BeFalse
        ($script:DisabledMachineRoots -contains 'C:\ProgramData') | Should -BeTrue
    }

    It '-SystemWide 打开机器级根' {
        $options = New-WipeOptions -SystemWide
        Initialize-WipeState -Options $options -TestModeEnabled $false
        ($script:AllowedPathRoots -contains 'C:\ProgramData') | Should -BeTrue
        ($script:AllowedPathRoots -contains 'C:\Program Files') | Should -BeTrue
        $script:DisabledMachineRoots.Count | Should -Be 0
    }

    It '-IncludeOtherDrives 加入其他盘符' {
        $options = New-WipeOptions -IncludeOtherDrives
        Initialize-WipeState -Options $options -TestModeEnabled $false
        ($script:AllowedPathRoots -contains 'D:\') | Should -BeTrue
        ($script:AllowedPathRoots -contains 'C:\') | Should -BeFalse
    }

    It '默认注册表作用域仅当前用户' {
        $sid = 'S-1-5-21-1111-2222-3333-1001'
        (Test-RegistryPathAllowed -Path 'HKCU:\Software\Microsoft\IdentityCRL' -CurrentUserSid $sid).Allowed | Should -BeTrue
        (Test-RegistryPathAllowed -Path "Registry::HKEY_USERS\$sid\Software\Microsoft\IdentityCRL" -CurrentUserSid $sid).Allowed | Should -BeTrue
        $other = Test-RegistryPathAllowed -Path 'Registry::HKEY_USERS\S-1-5-21-9999-8888-7777-1002\Software\Microsoft\IdentityCRL' -CurrentUserSid $sid
        $other.Allowed | Should -BeFalse
        $other.Reason | Should -Be 'Scope:AllUsers'
        (Test-RegistryPathAllowed -Path 'HKU\.DEFAULT\Software\Microsoft\IdentityCRL' -CurrentUserSid $sid).Allowed | Should -BeFalse
        (Test-RegistryPathAllowed -Path 'HKU\.DEFAULT\Software\Microsoft\IdentityCRL' -CurrentUserSid $sid -AllUsers).Allowed | Should -BeTrue
        (Test-RegistryPathAllowed -Path 'HKLM:\Software\Microsoft\Windows\CurrentVersion' -CurrentUserSid $sid).Allowed | Should -BeFalse
    }

    It 'HKU\.DEFAULT 状态：默认排除、不存在跳过、未提权需管理员' {
        (Get-WipeHkuDefaultStatus -AllUsers $false -Administrator $true -Exists $true) | Should -Be 'scope-excluded'
        (Get-WipeHkuDefaultStatus -AllUsers $true -Administrator $true -Exists $false) | Should -Be 'skipped'
        (Get-WipeHkuDefaultStatus -AllUsers $true -Administrator $false -Exists $true) | Should -Be 'requires-admin'
        (Get-WipeHkuDefaultStatus -AllUsers $true -Administrator $true -Exists $true) | Should -Be 'would-delete'
    }
}

Describe '进程终止保护' {
    It '测试模式不调用 Stop-Process' {
        Reset-WipeStats
        $script:TestMode = $true
        $script:Options = New-WipeOptions -TestModeEnabled $true
        Mock Stop-Process { }
        Mock Get-Process { }

        $result = Stop-ProcessAndWait -ProcessNames @('notepad') -TimeoutSeconds 1
        $result | Should -BeNullOrEmpty
        Should -Invoke Stop-Process -Times 0 -Exactly
        Should -Invoke Get-Process -Times 0 -Exactly
    }

    It '未开启进程终止能力时不调用 Stop-Process' {
        Reset-WipeStats
        $script:TestMode = $false
        $script:Options = @{ AllowProcessStop = $false }
        Mock Stop-Process { }
        Mock Get-Process { }

        $result = Stop-ProcessAndWait -ProcessNames @('notepad') -TimeoutSeconds 1
        $result | Should -BeNullOrEmpty
        Should -Invoke Stop-Process -Times 0 -Exactly
    }

    It '真实模式仅终止运行中的进程' {
        Reset-WipeStats
        $script:TestMode = $false
        $script:Options = @{ AllowProcessStop = $true }
        Mock Get-Process { $null }
        Mock Stop-Process { }

        $result = Stop-ProcessAndWait -ProcessNames @('notepad') -TimeoutSeconds 1
        $result | Should -BeTrue
        Should -Invoke Stop-Process -Times 0 -Exactly
    }

    It 'CloseMainWindow 受测试模式保护' {
        $start = $script:SourceText.IndexOf('[M20.2]')
        $end = $script:SourceText.IndexOf('Stop-ProcessAndWait -ProcessNames @("WINWORD"', $start)
        $start | Should -BeGreaterThan 0
        $end | Should -BeGreaterThan $start
        $block = $script:SourceText.Substring($start, $end - $start)
        $block | Should -Match 'if \(\$script:TestMode\)'
        $block | Should -Match 'CloseMainWindow'
        # CloseMainWindow 必须出现在 else 分支：先出现 TestMode 判断，再出现 CloseMainWindow
        $block.IndexOf('if ($script:TestMode)') | Should -BeLessThan $block.IndexOf('CloseMainWindow')
    }
}

Describe '退出码与统计口径' {
    It '退出码映射: Failed=<Failed> Cancelled=<Cancelled> Prereq=<Prereq>' -TestCases @(
        @{ Failed = 0; Cancelled = $false; Prereq = $false; Expected = 0 }
        @{ Failed = 3; Cancelled = $false; Prereq = $false; Expected = 2 }
        @{ Failed = 0; Cancelled = $true; Prereq = $false; Expected = 3 }
        @{ Failed = 9; Cancelled = $true; Prereq = $false; Expected = 3 }
        @{ Failed = 0; Cancelled = $false; Prereq = $true; Expected = 4 }
    ) {
        $code = Get-WipeExitCode -Failed $Failed -Cancelled:$Cancelled -PrerequisiteFailed:$Prereq
        $code | Should -Be $Expected
    }

    It '非法路径计 Failed 并写入逐目标结果' {
        Reset-WipeStats
        $script:TestMode = $false
        Mock Remove-Item { }

        $result = Remove-PathSafe -Path '.\config' -Stage 'unit'
        $result | Should -BeFalse
        $script:Stats.Failed | Should -Be 1
        @($script:ResultTargets | Where-Object { $_.Status -eq 'failed' -and $_.ErrorCode -eq 'path-invalid' }).Count | Should -Be 1
        Should -Invoke Remove-Item -Times 0 -Exactly
    }

    It '超出作用域的路径计 Skipped 而不是 Failed' {
        Reset-WipeStats
        $script:TestMode = $false
        Mock Remove-Item { }

        $result = Remove-PathSafe -Path 'C:\ProgramData\Thunder Network' -Stage 'unit'
        $result | Should -BeFalse
        $script:Stats.Skipped | Should -Be 1
        $script:Stats.Failed | Should -Be 0
        Should -Invoke Remove-Item -Times 0 -Exactly
    }

    It '测试模式计 Planned，不计 Deleted' {
        Reset-WipeStats
        $script:TestMode = $true
        Mock Test-Path { $true }
        Mock Get-Item { [pscustomobject]@{ Attributes = [IO.FileAttributes]::Directory } }
        Mock Remove-Item { }

        $result = Remove-PathSafe -Path 'C:\Users\tester\AppData\Roaming\Thunder' -Stage 'unit'
        $result | Should -BeTrue
        $script:Stats.Planned | Should -Be 1
        $script:Stats.Deleted | Should -Be 0
        Should -Invoke Remove-Item -Times 0 -Exactly
        $script:TestMode = $false
    }

    It '注册表测试模式只计划不写入' {
        Reset-WipeStats
        $script:TestMode = $true
        $script:CurrentUserSid = 'S-1-5-21-1111-2222-3333-1001'
        Mock Test-Path { $true }
        Mock Remove-Item { }

        Remove-RegistryKey -Path 'HKCU:\Software\Microsoft\IdentityCRL' -Stage 'unit'
        $script:Stats.Planned | Should -Be 1
        Should -Invoke Remove-Item -Times 0 -Exactly
        $script:TestMode = $false
    }
}

Describe 'Appx 多用户边界' {
    It 'Remove-AppxPackage 不得使用 -AllUsers' {
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:ScriptPath, [ref]$tokens, [ref]$errors)
        $commands = $ast.FindAll({
                param($node)
                $node -is [System.Management.Automation.Language.CommandAst] -and
                $node.GetCommandName() -eq 'Remove-AppxPackage'
            }, $true)
        $commands.Count | Should -BeGreaterThan 0
        foreach ($cmd in $commands) {
            $cmd.Extent.Text | Should -Not -Match '-AllUsers'
        }
    }

    It 'Get-AppxPackage 枚举限定当前用户，并显式阻止 -AllUsers 路径' {
        $script:SourceText | Should -Match '已阻止 Appx 的 -AllUsers 路径'
        $script:SourceText | Should -Match 'Remove-AppxPackage -Package \$app\.PackageFullName -ErrorAction Stop'
        $script:SourceText | Should -Not -Match 'Get-AppxPackage -AllUsers'
    }
}

Describe '静态红线' {
    BeforeAll {
        $script:Ast = [System.Management.Automation.Language.Parser]::ParseFile(
            $script:ScriptPath, [ref]$null, [ref]$null)
    }

    It '不存在网络调用' {
        $script:SourceText | Should -Not -Match 'Invoke-WebRequest|Invoke-RestMethod|Net\.WebClient|HttpClient'
    }

    It 'Remove-Item 只出现在注册表删除辅助函数内，文件树不使用 Remove-Item -Recurse' {
        $commands = $script:Ast.FindAll({
                param($node)
                $node -is [System.Management.Automation.Language.CommandAst] -and
                $node.GetCommandName() -eq 'Remove-Item'
            }, $true)
        $commands.Count | Should -Be 1
        foreach ($cmd in $commands) {
            $parent = $cmd.Parent
            while ($parent -and -not ($parent -is [System.Management.Automation.Language.FunctionDefinitionAst])) {
                $parent = $parent.Parent
            }
            $parent.Name | Should -Be 'Remove-RegistryKey'
            $cmd.Extent.Text | Should -Match '-Recurse'
        }
    }

    It '文件树删除走 Remove-TreeSafe，逐层检测 reparse point' {
        $script:SourceText | Should -Match 'function Remove-TreeSafe'
        $treeFn = $script:Ast.Find({
                param($node)
                $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Remove-TreeSafe'
            }, $true)
        $treeFn | Should -Not -BeNullOrEmpty
        $treeFn.Extent.Text | Should -Match 'Remove-LinkOnly'
        $treeFn.Extent.Text | Should -Match 'ReparsePoint'
        $treeFn.Extent.Text | Should -Not -Match 'Remove-Item'
        # Remove-PathSafe 必须调用 Remove-TreeSafe，且自身不再直接 Remove-Item -Recurse
        $pathSafeFn = $script:Ast.Find({
                param($node)
                $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Remove-PathSafe'
            }, $true)
        $pathSafeFn.Extent.Text | Should -Match 'Remove-TreeSafe'
        $pathSafeFn.Extent.Text | Should -Not -Match 'Remove-Item'
    }

    It 'Stop-Process 只出现在 Stop-ProcessAndWait 内' {
        $commands = $script:Ast.FindAll({
                param($node)
                $node -is [System.Management.Automation.Language.CommandAst] -and
                $node.GetCommandName() -eq 'Stop-Process'
            }, $true)
        $commands.Count | Should -Be 1
        $parent = $commands[0].Parent
        while ($parent -and -not ($parent -is [System.Management.Automation.Language.FunctionDefinitionAst])) {
            $parent = $parent.Parent
        }
        $parent.Name | Should -Be 'Stop-ProcessAndWait'
    }

    It '原生命令统一通过 Invoke-NativeCommand 调用' {
        foreach ($exe in @('cmdkey.exe', 'wevtutil.exe', 'reg.exe', 'wsl.exe')) {
            $script:SourceText | Should -Match ([regex]::Escape($exe))
        }
        $script:SourceText | Should -Not -Match '(?m)^\s*cmdkey\s+/list'
        $script:SourceText | Should -Not -Match '(?m)^\s*WevtUtil\s+cl'
    }
}

Describe '版本一致性' {
    It '脚本 / VERSION / README 版本号与发布日期一致（以脚本常量为唯一真相源）' {
        $versionFile = Join-Path $script:RepoRoot 'VERSION'
        $readmeFile = Join-Path $script:RepoRoot 'README.md'
        $versionText = Get-Content -LiteralPath $versionFile -Raw -Encoding UTF8
        $readmeText = Get-Content -LiteralPath $readmeFile -Raw -Encoding UTF8

        # 不在测试里硬编码版本号：发版时脚本常量改动，其余三处必须跟随
        $script:Version | Should -Match '^\d+\.\d+\.\d+$'
        $script:BuildDate | Should -Match '^\d{4}-\d{2}-\d{2}$'
        $versionText | Should -Match ([regex]::Escape("版本号: $($script:Version)"))
        $readmeText | Should -Match ([regex]::Escape("版本**: v$($script:Version)"))
        $readmeText | Should -Match ([regex]::Escape("发布日期**: $($script:BuildDate)"))
        $script:SourceText | Should -Match ([regex]::Escape("`$script:Version = `"$($script:Version)`""))
        $script:SourceText | Should -Match ([regex]::Escape("`$script:BuildDate = `"$($script:BuildDate)`""))
        # banner 使用变量而非硬编码，避免第四处漂移
        $script:SourceText | Should -Not -Match '版本: v6\.'
    }
}

Describe '模块选择（-Modules / -Exclude）' {
    BeforeAll {
        $script:SelectionModules = Get-WipeModuleList
    }

    It '默认选择全部 21 个模块' {
        $selection = Resolve-WipeModuleSelection -AllModules $script:SelectionModules
        $selection.Selected.Count | Should -Be 21
        $selection.Invalid.Count | Should -Be 0
    }

    It '按模块 ID 选择且大小写不敏感' {
        $selection = Resolve-WipeModuleSelection -AllModules $script:SelectionModules -Include @('m01', 'M03')
        ($selection.Selected.Id -join ',') | Should -Be 'M01,M03'
        $selection.Invalid.Count | Should -Be 0
    }

    It '单个逗号分隔字符串也能拆分' {
        $selection = Resolve-WipeModuleSelection -AllModules $script:SelectionModules -Include @('M01,M03')
        ($selection.Selected.Id -join ',') | Should -Be 'M01,M03'
    }

    It '按完整名称选择' {
        $target = $script:SelectionModules | Where-Object { $_.Id -eq 'M07' }
        $selection = Resolve-WipeModuleSelection -AllModules $script:SelectionModules -Include @($target.Name)
        $selection.Selected.Count | Should -Be 1
        $selection.Selected[0].Id | Should -Be 'M07'
    }

    It '按 ID 或名称排除' {
        $byId = Resolve-WipeModuleSelection -AllModules $script:SelectionModules -Exclude @('M21')
        $byId.Selected.Count | Should -Be 20
        ($byId.Selected.Id -contains 'M21') | Should -BeFalse

        $target = $script:SelectionModules | Where-Object { $_.Id -eq 'M01' }
        $byName = Resolve-WipeModuleSelection -AllModules $script:SelectionModules -Exclude @($target.Name)
        $byName.Selected.Count | Should -Be 20
        ($byName.Selected.Id -contains 'M01') | Should -BeFalse
    }

    It '排除优先于选择' {
        $selection = Resolve-WipeModuleSelection -AllModules $script:SelectionModules -Include @('M01', 'M02') -Exclude @('M01')
        ($selection.Selected.Id -join ',') | Should -Be 'M02'
    }

    It '非法名称进入 Invalid，不静默忽略' {
        $selection = Resolve-WipeModuleSelection -AllModules $script:SelectionModules -Include @('M01', 'NOT-A-MODULE')
        @($selection.Invalid) | Should -Contain 'NOT-A-MODULE'
        ($selection.Selected.Id -join ',') | Should -Be 'M01'
    }
}

Describe 'DryRun 计划模式' {
    BeforeEach {
        Reset-WipeStats
        $script:DryRun = $true
        $script:TestMode = $true
        $script:TestModeExplicit = $true
        $script:Options = New-WipeOptions -DryRun -TestModeEnabled $true
        $script:CurrentModule = 'M01'
    }

    It '存在的目标记录 would-delete，且不调用 Remove-Item' {
        Mock Test-Path { $true }
        Mock Get-Item { [pscustomobject]@{ Attributes = [IO.FileAttributes]::Directory } }
        Mock Remove-Item { }

        $result = Remove-PathSafe -Path 'C:\Users\tester\AppData\Roaming\Thunder' -Stage 'unit'
        $result | Should -BeTrue
        $script:DryRunTargets.Count | Should -Be 1
        $script:DryRunTargets[0].Module | Should -Be 'M01'
        $script:DryRunTargets[0].Status | Should -Be 'would-delete'
        $script:DryRunTargets[0].Action | Should -Be 'DeletePath'
        Should -Invoke Remove-Item -Times 0 -Exactly
    }

    It '不存在的目标记录 skipped' {
        Mock Test-Path { $false }

        Remove-PathSafe -Path 'C:\Users\tester\AppData\Roaming\Missing' -Stage 'unit' | Out-Null
        $script:DryRunTargets.Count | Should -Be 1
        $script:DryRunTargets[0].Status | Should -Be 'skipped'
        $script:DryRunTargets[0].Detail | Should -Be 'not-found'
    }

    It '超出作用域的目标记录 scope-excluded' {
        Remove-PathSafe -Path 'C:\ProgramData\Thunder Network' -Stage 'unit' | Out-Null
        $script:DryRunTargets.Count | Should -Be 1
        $script:DryRunTargets[0].Status | Should -Be 'scope-excluded'
    }

    It '非法路径记录 skipped 并计失败' {
        Mock Remove-Item { }
        Remove-PathSafe -Path '.\config' -Stage 'unit' | Out-Null
        $script:DryRunTargets[0].Status | Should -Be 'skipped'
        $script:Stats.Failed | Should -Be 1
        Should -Invoke Remove-Item -Times 0 -Exactly
    }

    It '注册表目标记录 would-delete 且不写注册表' {
        $script:CurrentUserSid = 'S-1-5-21-1111-2222-3333-1001'
        Mock Test-Path { $true }
        Mock Remove-Item { }

        Remove-RegistryKey -Path 'HKCU:\Software\Microsoft\IdentityCRL' -Stage 'unit'
        $script:DryRunTargets.Count | Should -Be 1
        $script:DryRunTargets[0].Action | Should -Be 'DeleteRegistryKey'
        $script:DryRunTargets[0].Status | Should -Be 'would-delete'
        Should -Invoke Remove-Item -Times 0 -Exactly
    }

    It 'DryRun 记录运行中的进程但不调用 Stop-Process' {
        $script:Options = New-WipeOptions -DryRun -TestModeEnabled $true
        Mock Get-Process { [pscustomobject]@{ Name = 'notepad' } }
        Mock Stop-Process { }

        $result = Stop-ProcessAndWait -ProcessNames @('notepad') -TimeoutSeconds 1
        $result | Should -BeNullOrEmpty
        $script:DryRunTargets.Count | Should -Be 1
        $script:DryRunTargets[0].Action | Should -Be 'StopProcess'
        $script:DryRunTargets[0].Status | Should -Be 'would-delete'
        Should -Invoke Stop-Process -Times 0 -Exactly
    }

    It '导出 JSON 报告包含汇总、目标和隐私提示' {
        $script:CurrentModule = 'M01'
        Add-DryRunTarget -Target 'C:\Users\tester\AppData\Roaming\A' -Action 'DeletePath' -Status 'would-delete'
        Add-DryRunTarget -Target 'C:\ProgramData\B' -Action 'DeletePath' -Status 'scope-excluded'
        $path = Join-Path $TestDrive 'wipe-plan.json'

        $written = Export-WipeDryRunReport -Path $path -Modules (Get-WipeModuleList | Select-Object -First 1)
        $written | Should -Be $path
        $json = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        $json.Tool | Should -Be 'PersonalDataWipe'
        $json.Version | Should -Be $script:Version
        $json.Mode | Should -Be 'dry-run+test-mode'
        $json.Summary.Total | Should -Be 2
        $json.Summary.WouldDelete | Should -Be 1
        $json.Summary.ScopeExcluded | Should -Be 1
        @($json.Targets).Count | Should -Be 2
        $json.Warning | Should -Match '请勿外发'
    }

    It '导出文本报告包含逐目标状态' {
        Add-DryRunTarget -Target 'C:\Users\tester\AppData\Roaming\A' -Action 'DeletePath' -Status 'would-delete'
        $path = Join-Path $TestDrive 'wipe-plan.txt'
        Export-WipeDryRunReport -Path $path -Modules @() | Out-Null
        $text = Get-Content -LiteralPath $path -Raw
        $text | Should -Match 'PersonalDataWipe DryRun Plan'
        $text | Should -Match 'would-delete'
        $text | Should -Match '请勿外发'
    }

    It 'Start 入口声明 -ReportPath 仅与 -DryRun / -Doctor 配合' {
        $script:SourceText | Should -Match 'ReportPath 仅与 -DryRun 或 -Doctor 配合'
    }

    It '运行模式文本区分 dry-run / test-mode / 组合' {
        Reset-WipeStats
        $script:DryRun = $true
        $script:TestMode = $true
        $script:TestModeExplicit = $false
        (Get-WipeRunModeText) | Should -Be 'dry-run'

        $script:TestMode = $true
        $script:DryRun = $false
        $script:TestModeExplicit = $true
        (Get-WipeRunModeText) | Should -Be 'test-mode'

        $script:DryRun = $true
        (Get-WipeRunModeText) | Should -Be 'dry-run+test-mode'

        $script:DryRun = $false
        $script:TestMode = $false
        $script:TestModeExplicit = $false
        (Get-WipeRunModeText) | Should -Be 'real'
    }
}

Describe '日志路径与脱敏' {
    It '默认日志目录机器级优先，不回落到用户桌面' {
        $candidates = Get-WipeLogPathCandidates -ProgramData 'C:\ProgramData' -Public 'C:\Users\Public' -Temp 'C:\Temp'
        $candidates[0] | Should -Match 'ProgramData[\\/]PersonalDataWipe[\\/]Logs$'
        $candidates[1] | Should -Match 'Users[\\/]Public[\\/]PersonalDataWipe[\\/]Logs$'
        $candidates[2] | Should -Match 'Temp[\\/]PersonalDataWipe[\\/]Logs$'
        $script:SourceText | Should -Not -Match 'Desktop\\PersonalDataWipe_'
    }

    It '-LogPath 覆盖默认路径' {
        (Get-PreferredWipeLogPath -Override 'D:\logs\custom.log' -TimeStamp '20260101_000000') | Should -Be 'D:\logs\custom.log'
    }

    It '默认文件名带时间戳并位于 ProgramData' {
        $path = Get-PreferredWipeLogPath -TimeStamp '20260101_000000' -ProgramData 'C:\ProgramData' -Public 'C:\Users\Public' -Temp 'C:\Temp'
        $path | Should -Match 'ProgramData[\\/]PersonalDataWipe[\\/]Logs[\\/]PersonalDataWipe_20260101_000000\.log$'
    }

    It '脱敏用户名、SID、用户目录与机器名' {
        $text = 'C:\Users\alice\AppData\Roaming\x S-1-5-21-1111-2222-3333-1001 alice PC-TEST'
        $redacted = Protect-WipeText -Text $text -UserName 'alice' -UserProfile 'C:\Users\alice' `
            -UserSid 'S-1-5-21-1111-2222-3333-1001' -ComputerName 'PC-TEST'
        $redacted | Should -Match '%USERPROFILE%'
        $redacted | Should -Match '<SID>'
        $redacted | Should -Match '<HOST>'
        $redacted | Should -Not -Match 'alice'
        $redacted | Should -Not -Match 'PC-TEST'
    }

    It '保护当前日志/报告路径（含父目录与子路径）' {
        Reset-WipeStats
        $script:LogFile = 'C:\ProgramData\PersonalDataWipe\Logs\a.log'
        (Test-ProtectedWipeArtifact -Path 'C:\ProgramData\PersonalDataWipe\Logs\a.log') | Should -BeTrue
        (Test-ProtectedWipeArtifact -Path 'C:\ProgramData\PersonalDataWipe\Logs') | Should -BeTrue
        (Test-ProtectedWipeArtifact -Path 'C:\ProgramData\PersonalDataWipe\Logs\a.log\child') | Should -BeTrue
        (Test-ProtectedWipeArtifact -Path 'C:\ProgramData\Thunder Network') | Should -BeFalse
    }

    It '结构化摘要为脱敏 JSON' {
        Reset-WipeStats
        $script:Stats.Deleted = 2
        $script:Stats.Failed = 1
        $script:ModuleStats['M01'] = @{ Deleted = 2; Planned = 0; Failed = 1; Skipped = 3; Seconds = 1.2 }
        $script:ErrorRecords = @([pscustomobject]@{ Stage = 'M01'; Message = 'failed C:\Users\alice\secret'; Time = '00:00:00' })
        $path = Join-Path $TestDrive 'summary.json'

        Write-WipeSummaryFile -Path $path | Out-Null
        $json = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        $json.Tool | Should -Be 'PersonalDataWipe'
        $json.Totals.Deleted | Should -Be 2
        @($json.Modules)[0].Id | Should -Be 'M01'
        @($json.Errors)[0].Message | Should -Not -Match 'alice'
    }

    It '不记录凭据 Target，且提供 -NoTranscript' {
        $script:SourceText | Should -Not -Match '已删除凭据: \$target'
        $script:SourceText | Should -Match 'Target 已脱敏'
        $script:SourceText | Should -Match '\[switch\]\$NoTranscript'
        $script:SourceText | Should -Match 'Start-Transcript'
    }
}

Describe 'AllUsers 与作用域开关' {
    It '默认四个危险开关均为关闭' {
        $options = New-WipeOptions
        $options.AllUsers | Should -BeFalse
        $options.IncludeOtherDrives | Should -BeFalse
        $options.IncludeRemovable | Should -BeFalse
        $options.SystemWide | Should -BeFalse
        $options.DryRun | Should -BeFalse
    }

    It '-AllUsers 开启注册表/回收站多用户范围，但不扩大文件 profile 根' {
        $options = New-WipeOptions -AllUsers
        $options.AllUsers | Should -BeTrue
        Initialize-WipeState -Options $options -TestModeEnabled $false
        ($script:AllowedPathRoots -contains 'C:\Users\tester\AppData\Roaming') | Should -BeTrue
        ($script:AllowedPathRoots -contains 'C:\ProgramData') | Should -BeFalse
        $sid = 'S-1-5-21-1111-2222-3333-1001'
        (Test-RegistryPathAllowed -Path 'Registry::HKEY_USERS\S-1-5-21-9999-8888-7777-1002\Software\Microsoft\IdentityCRL' -CurrentUserSid $sid -AllUsers).Allowed | Should -BeTrue
    }

    It '-IncludeRemovable 只影响回收站枚举，不把其他盘加入文件白名单' {
        $options = New-WipeOptions -IncludeRemovable
        $options.IncludeRemovable | Should -BeTrue
        Initialize-WipeState -Options $options -TestModeEnabled $false
        ($script:AllowedPathRoots -contains 'D:\') | Should -BeFalse
    }

    It '-IncludeOtherDrives 才扩大文件白名单到其他盘' {
        $options = New-WipeOptions -IncludeOtherDrives
        Initialize-WipeState -Options $options -TestModeEnabled $false
        ($script:AllowedPathRoots -contains 'D:\') | Should -BeTrue
    }

    It 'Appx 仍禁止 -AllUsers，只注册当前用户' {
        $script:SourceText | Should -Match '已阻止 Appx 的 -AllUsers 路径'
        $script:SourceText | Should -Not -Match 'Remove-AppxPackage -AllUsers'
        $script:SourceText | Should -Not -Match 'Get-AppxPackage -AllUsers'
    }
}

Describe 'PowerShell 5.1 / 7 入口守卫' {
    It '脚本声明 #Requires -Version 5.1' {
        $script:SourceText | Should -Match '#Requires -Version 5\.1'
    }

    It 'probe：-File 执行入口，dot-source 不执行入口' {
        $probe = Join-Path $TestDrive 'guard-probe.ps1'
        @'
param([switch]$Flag)
if ($MyInvocation.InvocationName -ne '.') { 'ENTRY-RAN' } else { 'DOT-SOURCED' }
'@ | Set-Content -LiteralPath $probe -Encoding UTF8

        $exe = (Get-Command powershell.exe -ErrorAction SilentlyContinue).Source
        if (-not $exe) { $exe = (Get-Command pwsh.exe -ErrorAction SilentlyContinue).Source }
        if (-not $exe) { $exe = (Get-Command pwsh -ErrorAction SilentlyContinue).Source }
        $exe | Should -Not -BeNullOrEmpty
        $fileOutput = (& $exe -NoProfile -ExecutionPolicy Bypass -File $probe 2>&1) -join "`n"
        $fileOutput | Should -Match 'ENTRY-RAN'

        $dotOutput = (. $probe) -join "`n"
        $dotOutput | Should -Match 'DOT-SOURCED'
    }

    It '实际脚本以 dot-source 守卫结尾' {
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:ScriptPath, [ref]$tokens, [ref]$errors)
        $errors.Count | Should -Be 0
        $last = $ast.EndBlock.Statements[-1]
        $last.Clauses[0].Item1.Extent.Text | Should -Match '\$MyInvocation\.InvocationName\s+-ne\s+''\.'''
    }
}

Describe 'DryRun / 模块参数静态契约' {
    It '参数与文档入口存在' {
        $script:SourceText | Should -Match '\[switch\]\$DryRun'
        $script:SourceText | Should -Match '\[string\[\]\]\$Modules'
        $script:SourceText | Should -Match '\[string\[\]\]\$Exclude'
        $script:SourceText | Should -Match '\[switch\]\$NoTranscript'
        $script:SourceText | Should -Match '\[string\]\$ReportPath'
    }

    It 'DryRun 不启动 transcript' {
        $script:SourceText | Should -Match '-not \$script:DryRun'
        $script:SourceText | Should -Match 'Resolve-WipeWritableLogPath'
    }

    It 'DryRun 目标状态覆盖四种约定值' {
        foreach ($status in @('would-delete', 'skipped', 'requires-admin', 'scope-excluded')) {
            $script:SourceText | Should -Match ([regex]::Escape("'$status'"))
        }
    }
}

Describe '安全递归删除（逐层 reparse point）' {
    BeforeEach { Reset-WipeStats }

    It 'Remove-TreeSafe 递归删除普通目录树' {
        $root = Join-Path $TestDrive ('tree-plain-{0}' -f [guid]::NewGuid().ToString('N'))
        $deep = Join-Path $root 'a\b\c'
        New-Item -ItemType Directory -Path $deep -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $root 'top.txt') -Value 'x'
        Set-Content -LiteralPath (Join-Path $deep 'deep.txt') -Value 'x'

        $result = Remove-TreeSafe -Path $root
        $result.FilesDeleted | Should -Be 2
        $result.LinksRemoved | Should -Be 0
        Test-Path -LiteralPath $root | Should -BeFalse
    }

    It 'Remove-TreeSafe 遇到嵌套链接只删链接，不触碰链接目标' {
        $root = Join-Path $TestDrive ('tree-link-{0}' -f [guid]::NewGuid().ToString('N'))
        $outside = Join-Path $TestDrive ('tree-outside-{0}' -f [guid]::NewGuid().ToString('N'))
        $nested = Join-Path $root 'a\b'
        New-Item -ItemType Directory -Path $nested -Force | Out-Null
        New-Item -ItemType Directory -Path $outside -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $outside 'keep.txt') -Value 'keep'
        Set-Content -LiteralPath (Join-Path $nested 'inner.txt') -Value 'x'
        $link = Join-Path $nested 'link'

        $created = $false
        if ($env:OS -eq 'Windows_NT') {
            try {
                New-Item -ItemType Junction -Path $link -Target $outside -ErrorAction Stop | Out-Null
                $created = Test-Path -LiteralPath $link
            } catch { $created = $false }
        } else {
            try {
                New-Item -ItemType SymbolicLink -Path $link -Target $outside -ErrorAction Stop | Out-Null
                $created = Test-Path -LiteralPath $link
            } catch { $created = $false }
        }
        if (-not $created) {
            Set-ItResult -Skipped -Because '当前环境无法创建 junction / 符号链接（无权限或不支持）'
            return
        }

        $result = Remove-TreeSafe -Path $root
        $result.LinksRemoved | Should -Be 1
        Test-Path -LiteralPath $root | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $outside 'keep.txt') | Should -BeTrue
        (Get-Content -LiteralPath (Join-Path $outside 'keep.txt') -Raw).Trim() | Should -Be 'keep'
    }

    It 'Remove-PathSafe 在临时目录删除含 junction 的树（仅删链接）' {
        if ($env:OS -ne 'Windows_NT') {
            Set-ItResult -Skipped -Because 'junction 集成测试仅在 Windows 上执行'
            return
        }
        $root = Join-Path $TestDrive ('wipe-junction-{0}' -f [guid]::NewGuid().ToString('N'))
        $outside = Join-Path $TestDrive ('wipe-junction-target-{0}' -f [guid]::NewGuid().ToString('N'))
        $nested = Join-Path $root 'level1\level2'
        New-Item -ItemType Directory -Path $nested -Force | Out-Null
        New-Item -ItemType Directory -Path $outside -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $outside 'keep.txt') -Value 'keep'
        Set-Content -LiteralPath (Join-Path $root 'root.txt') -Value 'x'
        $link = Join-Path $nested 'link'
        try {
            New-Item -ItemType Junction -Path $link -Target $outside -ErrorAction Stop | Out-Null
        } catch {
            Set-ItResult -Skipped -Because "无法创建 junction（可能无权限）: $($_.Exception.Message)"
            return
        }

        $result = Remove-PathSafe -Path $root -AllowedRoots @($TestDrive) -MachineRoots @() -Stage 'junction-test'
        $result | Should -BeTrue
        Test-Path -LiteralPath $root | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $outside 'keep.txt') | Should -BeTrue
        $script:Stats.LinksSkipped | Should -Be 1
        $script:Stats.Failed | Should -Be 0
    }
}

Describe 'SecureErase 盘符作用域' {
    It '默认只擦系统盘' {
        $drives = Get-WipeSecureEraseDrives -SystemDrive 'C:' -LogicalDisks @(
            [pscustomobject]@{ DeviceID = 'D:'; DriveType = 3 }
            [pscustomobject]@{ DeviceID = 'E:'; DriveType = 2 }
        )
        ($drives -join ',') | Should -Be 'C:\'
    }

    It '仅 -IncludeRemovable 不把其他固定盘纳入 cipher' {
        $drives = Get-WipeSecureEraseDrives -SystemDrive 'C:' -IncludeRemovable -LogicalDisks @(
            [pscustomobject]@{ DeviceID = 'D:'; DriveType = 3 }
            [pscustomobject]@{ DeviceID = 'E:'; DriveType = 2 }
        )
        ($drives -join ',') | Should -Be 'C:\,E:'
        ($drives -contains 'D:') | Should -BeFalse
    }

    It '仅 -IncludeOtherDrives 只扩到固定盘，不含可移动盘' {
        $drives = Get-WipeSecureEraseDrives -SystemDrive 'C:' -IncludeOtherDrives -LogicalDisks @(
            [pscustomobject]@{ DeviceID = 'D:'; DriveType = 3 }
            [pscustomobject]@{ DeviceID = 'E:'; DriveType = 2 }
        )
        ($drives -join ',') | Should -Be 'C:\,D:'
        ($drives -contains 'E:') | Should -BeFalse
    }

    It '两个开关同时开启才覆盖固定盘与可移动盘' {
        $drives = Get-WipeSecureEraseDrives -SystemDrive 'C:' -IncludeOtherDrives -IncludeRemovable -LogicalDisks @(
            [pscustomobject]@{ DeviceID = 'D:'; DriveType = 3 }
            [pscustomobject]@{ DeviceID = 'E:'; DriveType = 2 }
        )
        ($drives -join ',') | Should -Be 'C:\,D:,E:'
    }

    It '源码中不再出现对所有固定盘的统一 filter' {
        $script:SourceText | Should -Not -Match 'DriveType=2 or DriveType=3"\s*\}'
        $script:SourceText | Should -Match 'Get-WipeSecureEraseDrives'
    }
}

Describe 'Appx 清单保存与重注册' {
    It '默认名单包含常见预配应用但排除 Edge Stable: <Name>' -TestCases @(
        @{ Name = 'MSTeams'; Expected = $true }
        @{ Name = 'Microsoft.Office.Hub'; Expected = $true }
        @{ Name = 'Microsoft.WindowsStore'; Expected = $true }
        @{ Name = 'Microsoft.MicrosoftEdge.Stable'; Expected = $false }
        @{ Name = 'Microsoft.MicrosoftEdge'; Expected = $true }
        @{ Name = 'Contoso.Sample'; Expected = $false }
        @{ Name = ''; Expected = $false }
    ) {
        (Test-AppxPackageTargeted -Name $Name) | Should -Be $Expected
    }

    It '重置流程先保存清单、再移除、最后用清单注册' {
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:ScriptPath, [ref]$null, [ref]$null)
        $fn = $ast.Find({
                param($node)
                $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Reset-WipeAppxPackage'
            }, $true)
        $fn | Should -Not -BeNullOrEmpty
        $text = $fn.Extent.Text
        $copyIndex = $text.IndexOf('Copy-Item -LiteralPath')
        $removeIndex = $text.IndexOf('Remove-AppxPackage -Package')
        $registerIndex = $text.IndexOf('Add-AppxPackage -DisableDevelopmentMode')
        $copyIndex | Should -BeGreaterThan 0
        $removeIndex | Should -BeGreaterThan $copyIndex
        $registerIndex | Should -BeGreaterThan $removeIndex
        $text | Should -Match 'AppxManifest\.xml'
        $script:SourceText | Should -Match 'Microsoft\.MicrosoftEdge\.Stable'
    }

    It '成功路径：移除后用清单重新注册' {
        $install = Join-Path $TestDrive ('appx-install-{0}' -f [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $install -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $install 'AppxManifest.xml') -Value '<Package/>'
        $stage = Join-Path $TestDrive ('appx-stage-{0}' -f [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $stage -Force | Out-Null
        $app = [pscustomobject]@{ Name = 'MSTeams'; PackageFullName = 'MSTeams_1.0_x64__8wekyb3d8bbwe'; InstallLocation = $install }
        Mock Remove-AppxPackage { }
        Mock Add-AppxPackage { }
        Mock Get-AppxPackage { [pscustomobject]@{ Name = 'MSTeams' } }

        $result = Reset-WipeAppxPackage -App $app -StagingRoot $stage
        $result.Status | Should -Be 'registered'
        Should -Invoke Remove-AppxPackage -Times 1 -Exactly
        Should -Invoke Add-AppxPackage -Times 1 -Exactly
        $result.UsedManifest | Should -Be (Join-Path $install 'AppxManifest.xml')
    }

    It '删除后安装目录消失时使用删除前保存的清单副本' {
        $install = Join-Path $TestDrive ('appx-gone-{0}' -f [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $install -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $install 'AppxManifest.xml') -Value '<Package/>'
        $stage = Join-Path $TestDrive ('appx-stage2-{0}' -f [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $stage -Force | Out-Null
        $app = [pscustomobject]@{ Name = 'MSTeams'; PackageFullName = 'MSTeams_1.0_x64__8wekyb3d8bbwe'; InstallLocation = $install }
        Mock Remove-AppxPackage { Remove-Item -LiteralPath $install -Recurse -Force }
        Mock Add-AppxPackage { }
        Mock Get-AppxPackage { [pscustomobject]@{ Name = 'MSTeams' } }

        $result = Reset-WipeAppxPackage -App $app -StagingRoot $stage
        $result.Status | Should -Be 'registered'
        $result.UsedManifest | Should -Not -BeNullOrEmpty
        $result.UsedManifest | Should -Match 'AppxManifest\.xml$'
        $result.UsedManifest | Should -Not -BeLike "$install*"
        Test-Path -LiteralPath $result.UsedManifest | Should -BeTrue
    }

    It '重注册失败必须返回 register-failed 并带错误信息' {
        $install = Join-Path $TestDrive ('appx-fail-{0}' -f [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $install -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $install 'AppxManifest.xml') -Value '<Package/>'
        $stage = Join-Path $TestDrive ('appx-stage3-{0}' -f [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $stage -Force | Out-Null
        $app = [pscustomobject]@{ Name = 'MSTeams'; PackageFullName = 'MSTeams_1.0_x64__8wekyb3d8bbwe'; InstallLocation = $install }
        Mock Remove-AppxPackage { }
        Mock Add-AppxPackage { throw 'register boom' }
        Mock Get-AppxPackage { }

        $result = Reset-WipeAppxPackage -App $app -StagingRoot $stage
        $result.Status | Should -Be 'register-failed'
        $result.Message | Should -Match 'register boom'
    }

    It '删除后原安装目录与暂存清单都消失：register-failed 且不尝试 Add-AppxPackage' {
        $install = Join-Path $TestDrive ('appx-nomanifest-{0}' -f [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $install -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $install 'AppxManifest.xml') -Value '<Package/>'
        $stage = Join-Path $TestDrive ('appx-stage4-{0}' -f [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $stage -Force | Out-Null
        $app = [pscustomobject]@{ Name = 'MSTeams'; PackageFullName = 'MSTeams_1.0_x64__8wekyb3d8bbwe'; InstallLocation = $install }
        # 移除包时连同安装目录与删除前保存的清单副本一起消失
        Mock Remove-AppxPackage {
            Remove-Item -LiteralPath $install -Recurse -Force
            Remove-Item -LiteralPath $stage -Recurse -Force
        }
        Mock Add-AppxPackage { }
        Mock Get-AppxPackage { }

        $result = Reset-WipeAppxPackage -App $app -StagingRoot $stage
        $result.Status | Should -Be 'register-failed'
        $result.Message | Should -Match '找不到可用的 AppxManifest.xml'
        Should -Invoke Add-AppxPackage -Times 0 -Exactly
    }

    It '测试模式只返回 planned，不复制清单、不移除包' {
        $install = Join-Path $TestDrive ('appx-plan-{0}' -f [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $install -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $install 'AppxManifest.xml') -Value '<Package/>'
        $app = [pscustomobject]@{ Name = 'MSTeams'; PackageFullName = 'MSTeams_1.0_x64__8wekyb3d8bbwe'; InstallLocation = $install }
        Mock Remove-AppxPackage { throw '测试模式不应移除包' }

        $result = Reset-WipeAppxPackage -App $app -StagingRoot $TestDrive -TestMode
        $result.Status | Should -Be 'planned'
        $result.Message | Should -Match 'AppxManifest\.xml$'
        Should -Invoke Remove-AppxPackage -Times 0 -Exactly
    }

    It '移除失败不尝试重注册' {
        $install = Join-Path $TestDrive ('appx-removal-{0}' -f [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $install -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $install 'AppxManifest.xml') -Value '<Package/>'
        $app = [pscustomobject]@{ Name = 'MSTeams'; PackageFullName = 'MSTeams_1.0_x64__8wekyb3d8bbwe'; InstallLocation = $install }
        Mock Remove-AppxPackage { throw 'remove boom' }
        Mock Add-AppxPackage { }
        Mock Get-AppxPackage { }

        $result = Reset-WipeAppxPackage -App $app -StagingRoot $TestDrive
        $result.Status | Should -Be 'removal-failed'
        $result.Message | Should -Match 'remove boom'
        Should -Invoke Add-AppxPackage -Times 0 -Exactly
    }

    It '清单不可读时跳过，不删除包' {
        $app = [pscustomobject]@{ Name = 'MSTeams'; PackageFullName = 'MSTeams_1.0_x64__8wekyb3d8bbwe'; InstallLocation = (Join-Path $TestDrive 'not-exist') }
        Mock Remove-AppxPackage { }
        $result = Reset-WipeAppxPackage -App $app -StagingRoot $TestDrive
        $result.Status | Should -Be 'skipped'
        Should -Invoke Remove-AppxPackage -Times 0 -Exactly
    }

    It '清单暂存失败时 fail-closed：不删除包' {
        $install = Join-Path $TestDrive ('appx-nostage-{0}' -f [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $install -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $install 'AppxManifest.xml') -Value '<Package/>'
        # 用一个普通文件冒充暂存目录，New-Item -ItemType Directory 必然失败
        $stageFile = Join-Path $TestDrive ('appx-stage-file-{0}' -f [guid]::NewGuid().ToString('N'))
        Set-Content -LiteralPath $stageFile -Value 'not-a-directory'
        $app = [pscustomobject]@{ Name = 'MSTeams'; PackageFullName = 'MSTeams_1.0_x64__8wekyb3d8bbwe'; InstallLocation = $install }
        Mock Remove-AppxPackage { }

        $result = Reset-WipeAppxPackage -App $app -StagingRoot $stageFile
        $result.Status | Should -Be 'manifest-unavailable'
        $result.Message | Should -Match 'fail-closed'
        Should -Invoke Remove-AppxPackage -Times 0 -Exactly
    }

    It '未提供清单暂存目录时 fail-closed：不删除包' {
        $install = Join-Path $TestDrive ('appx-nostage2-{0}' -f [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $install -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $install 'AppxManifest.xml') -Value '<Package/>'
        $app = [pscustomobject]@{ Name = 'MSTeams'; PackageFullName = 'MSTeams_1.0_x64__8wekyb3d8bbwe'; InstallLocation = $install }
        Mock Remove-AppxPackage { }

        $result = Reset-WipeAppxPackage -App $app -StagingRoot $null
        $result.Status | Should -Be 'manifest-unavailable'
        Should -Invoke Remove-AppxPackage -Times 0 -Exactly
    }
}

Describe '退出码契约（异常 / 非交互 / 部分失败）' {
    It '确认判定: DryRun/TestMode/Yes 直接放行' {
        (Resolve-WipeConfirmation -DryRun $true) | Should -Be 'proceed'
        (Resolve-WipeConfirmation -TestMode $true) | Should -Be 'proceed'
        (Resolve-WipeConfirmation -AutoConfirm $true) | Should -Be 'proceed'
    }

    It '确认判定: 非交互且未 -Yes 返回 non-interactive-no-confirm' {
        (Resolve-WipeConfirmation -NonInteractive $true) | Should -Be 'non-interactive-no-confirm'
    }

    It '确认判定: Read-Host 抛错（EOF）不抛裸异常，按取消处理' {
        (Resolve-WipeConfirmation -ReadHostAction { throw 'end of file' }) | Should -Be 'eof'
        (Resolve-WipeConfirmation -ReadHostAction { $null }) | Should -Be 'eof'
        (Resolve-WipeConfirmation -ReadHostAction { '' }) | Should -Be 'eof'
    }

    It '确认判定: 输入 Y / N' {
        (Resolve-WipeConfirmation -ReadHostAction { ' y ' }) | Should -Be 'proceed'
        (Resolve-WipeConfirmation -ReadHostAction { 'n' }) | Should -Be 'cancelled'
        (Resolve-WipeConfirmation -ReadHostAction { 'yes' }) | Should -Be 'cancelled'
    }

    It '正常路径返回 0' {
        Reset-WipeStats
        $savedMap = $script:ModuleMap
        try {
            $script:ModuleMap = @{ 'M01' = { } }
            Mock Register-EngineEvent { }
            Mock Register-ObjectEvent { }
            $code = Start-PersonalDataWipe -DryRun -Modules M01 -NonInteractive
            $code | Should -Be 0
        } finally {
            $script:ModuleMap = $savedMap
        }
    }

    It '部分失败返回 2' {
        Reset-WipeStats
        $savedMap = $script:ModuleMap
        try {
            $script:ModuleMap = @{ 'M01' = { Add-ErrorItem -Stage 'M01' -Message 'simulated failure' } }
            Mock Register-EngineEvent { }
            Mock Register-ObjectEvent { }
            $code = Start-PersonalDataWipe -DryRun -Modules M01 -NonInteractive
            $code | Should -Be 2
        } finally {
            $script:ModuleMap = $savedMap
        }
    }

    It '未处理的终止错误收敛为 2，而不是裸异常退出 1' {
        Reset-WipeStats
        Mock Initialize-WipeState { throw 'boom-terminate' }
        $code = Start-PersonalDataWipe -DryRun -Modules M01 -NonInteractive
        $code | Should -Be 2
    }

    It '非交互且无 -Yes 返回 4（真实模式）' {
        Reset-WipeStats
        $savedMap = $script:ModuleMap
        try {
            $script:ModuleMap = @{ 'M01' = { } }
            Mock Test-IsAdministrator { $true }
            Mock Register-EngineEvent { }
            Mock Register-ObjectEvent { }
            $logPath = Join-Path $TestDrive ('noninteractive-{0}.log' -f [guid]::NewGuid().ToString('N'))
            $code = Start-PersonalDataWipe -Modules M01 -NonInteractive -NoTranscript -LogPath $logPath
            $code | Should -Be 4
        } finally {
            $script:ModuleMap = $savedMap
        }
    }
}

Describe '模块顺序与空 -Modules' {
    It '执行顺序按模块表固定，不按传参顺序' {
        $all = Get-WipeModuleList
        $selection = Resolve-WipeModuleSelection -AllModules $all -Include @('M20', 'M01') -IncludeSpecified
        ($selection.Selected.Id -join ',') | Should -Be 'M01,M20'
    }

    It '重复与逗号混用时仍按规范顺序去重' {
        $all = Get-WipeModuleList
        $selection = Resolve-WipeModuleSelection -AllModules $all -Include @('M19,M01', 'M19') -IncludeSpecified
        ($selection.Selected.Id -join ',') | Should -Be 'M01,M19'
    }

    It '显式空值必须报错而不是全量: <Value>' -TestCases @(
        @{ Value = @('') }
        @{ Value = @() }
        @{ Value = @(',') }
        @{ Value = @('  ') }
    ) {
        $all = Get-WipeModuleList
        $selection = Resolve-WipeModuleSelection -AllModules $all -Include $Value -IncludeSpecified
        $selection.EmptySelection | Should -BeTrue
        $selection.Selected.Count | Should -Be 0
    }

    It '未指定 -Modules 时仍默认全部 21 个' {
        $all = Get-WipeModuleList
        $selection = Resolve-WipeModuleSelection -AllModules $all
        $selection.EmptySelection | Should -BeFalse
        $selection.Selected.Count | Should -Be 21
    }

    It '入口对空 -Modules 打印可用列表并返回 4' {
        $script:SourceText | Should -Match '为避免静默执行全量清理，已中止'
        $script:SourceText | Should -Match 'IncludeSpecified'
    }
}

Describe 'ISE 入口守卫' {
    It 'ISE 且无参数时拒绝执行' {
        $reason = Test-WipeEntryAllowed -HostName 'Windows PowerShell ISE Host' -BoundParameterCount 0
        $reason | Should -Not -BeNullOrEmpty
        $reason | Should -Match 'ISE'
    }

    It 'ISE 但显式传参时放行' {
        (Test-WipeEntryAllowed -HostName 'Windows PowerShell ISE Host' -BoundParameterCount 1) | Should -BeNullOrEmpty
    }

    It '控制台宿主无参数时放行' {
        (Test-WipeEntryAllowed -HostName 'ConsoleHost' -BoundParameterCount 0) | Should -BeNullOrEmpty
    }

    It '入口守卫调用判定函数并以 4 退出' {
        $script:SourceText | Should -Match 'Test-WipeEntryAllowed'
        $script:SourceText | Should -Match 'Get-WipeExitCode -PrerequisiteFailed'
    }
}

Describe '日志路径归一化与 %PUBLIC% 回退' {
    It '空 -LogPath 视为未指定' {
        $result = Resolve-WipeLogPathInput -Path ''
        $result.Ok | Should -BeTrue
        $result.Path | Should -BeNullOrEmpty
    }

    It '相对路径归一化为绝对路径' {
        $result = Resolve-WipeLogPathInput -Path '.\x.log' -PathResolver { param($p) 'C:\Users\tester\x.log' }
        $result.Ok | Should -BeTrue
        $result.Path | Should -Be 'C:\Users\tester\x.log'
    }

    It '目录 / 非绝对路径一律拒绝' {
        (Resolve-WipeLogPathInput -Path '.\logs\' -PathResolver { param($p) 'C:\Users\tester\logs\' }).Ok | Should -BeFalse
        $relative = Resolve-WipeLogPathInput -Path 'x.log' -PathResolver { param($p) 'x.log' }
        $relative.Ok | Should -BeFalse
        $relative.Message | Should -Match '绝对路径'
    }

    It '判断路径是否在清理范围内' {
        (Test-WipePathInCleanupScope -Path 'C:\Users\tester\AppData\Local\Temp\x' -ScopeRoots @('C:\Users\tester')) | Should -BeTrue
        (Test-WipePathInCleanupScope -Path 'C:\Users\tester' -ScopeRoots @('C:\Users\tester')) | Should -BeTrue
        (Test-WipePathInCleanupScope -Path 'C:\ProgramData\x' -ScopeRoots @('C:\Users\tester')) | Should -BeFalse
    }

    It '未落在清理范围内的 %PUBLIC% 候选保留，落在范围内的剔除' {
        $candidates = @(
            'C:\ProgramData\PersonalDataWipe\Logs'
            'C:\Users\Public\PersonalDataWipe\Logs'
            'C:\Temp\PersonalDataWipe\Logs'
        )
        $kept = @(Get-WipeLogPathCandidatesSafe -Candidates $candidates -Public 'C:\Users\Public' -ScopeRoots @('C:\Users\tester'))
        $kept.Count | Should -Be 3

        $publicCandidates = @(
            'C:\ProgramData\PersonalDataWipe\Logs'
            'C:\Users\tester\Public\PersonalDataWipe\Logs'
        )
        $filtered = @(Get-WipeLogPathCandidatesSafe -Candidates $publicCandidates -Public 'C:\Users\tester\Public' -ScopeRoots @('C:\Users\tester'))
        ($filtered -join '|') | Should -Be 'C:\ProgramData\PersonalDataWipe\Logs'
    }

    It '日志目录不可写时回退到下一个可写候选' {
        $blocked = Join-Path $TestDrive ('blocked-{0}' -f [guid]::NewGuid().ToString('N'))
        Set-Content -LiteralPath $blocked -Value 'not-a-directory'
        $writable = Join-Path $TestDrive ('logs-{0}' -f [guid]::NewGuid().ToString('N'))
        $resolved = Resolve-WipeWritableLogPath -FileName 'a.log' -CandidateDirectories @($blocked, $writable)
        $resolved | Should -Be (Join-Path $writable 'a.log')
    }

    It '源码中对 -LogPath 使用归一化结果' {
        $script:SourceText | Should -Match 'Resolve-WipeLogPathInput'
        $script:SourceText | Should -Match 'Get-WipeLogPathCandidatesSafe'
    }
}

Describe '失败统计口径' {
    BeforeEach { Reset-WipeStats }

    It 'Add-ErrorItem 默认递增 Failed' {
        Add-ErrorItem -Stage 'unit' -Message 'boom'
        $script:Stats.Failed | Should -Be 1
        $script:ErrorRecords.Count | Should -Be 1
    }

    It '-NoCount 只记录不递增' {
        Add-ErrorItem -Stage 'unit' -Message 'notice' -NoCount
        $script:Stats.Failed | Should -Be 0
        $script:ErrorRecords.Count | Should -Be 1
    }

    It '源码中不存在 Add-ErrorItem 紧接手工 Failed++ 的重复计数' {
        $script:SourceText | Should -Not -Match '(?m)Add-ErrorItem[^\r\n]*\r?\n\s*\$script:Stats\.Failed\+\+'
    }

    It 'M02 整段失败时不打印“回收站已清空”，并计入 Failed' {
        $script:M02Messages = @()
        Mock Clear-WipeRecycleBin { throw 'simulated recycle failure' }
        Mock Write-Log { param($Message, $Level) $script:M02Messages += $Message }

        Invoke-M02RecycleBin
        $script:Stats.Failed | Should -Be 1
        $script:ErrorRecords.Count | Should -Be 1
        ($script:M02Messages -join "`n") | Should -Not -Match '回收站已清空'
        ($script:M02Messages -join "`n") | Should -Match '回收站清理未完成'
    }
}
