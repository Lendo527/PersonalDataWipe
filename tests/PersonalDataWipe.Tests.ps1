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
    $env:WIPE_TEST_MODE = $null

    . $script:ScriptPath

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
        $script:OpCounter = 0
        $script:AllowedPathRoots = $script:UserRoots
        $script:DisabledMachineRoots = $script:MachineRoots
        $script:Options = New-WipeOptions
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

    It '非法路径计 Failed 并写入错误记录' {
        Reset-WipeStats
        $script:TestMode = $false
        Mock Remove-Item { }

        $result = Remove-PathSafe -Path '.\config' -Stage 'unit'
        $result | Should -BeFalse
        $script:Stats.Failed | Should -Be 1
        $script:ErrorRecords.Count | Should -Be 1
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

    It 'Remove-Item 只出现在两个删除辅助函数内' {
        $commands = $script:Ast.FindAll({
                param($node)
                $node -is [System.Management.Automation.Language.CommandAst] -and
                $node.GetCommandName() -eq 'Remove-Item'
            }, $true)
        $commands.Count | Should -Be 2
        foreach ($cmd in $commands) {
            $parent = $cmd.Parent
            while ($parent -and -not ($parent -is [System.Management.Automation.Language.FunctionDefinitionAst])) {
                $parent = $parent.Parent
            }
            $parent.Name | Should -BeIn @('Remove-PathSafe', 'Remove-RegistryKey')
        }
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
    It '脚本 / VERSION / README 版本号一致' {
        $versionFile = Join-Path $script:RepoRoot 'VERSION'
        $readmeFile = Join-Path $script:RepoRoot 'README.md'
        $versionText = Get-Content -LiteralPath $versionFile -Raw
        $readmeText = Get-Content -LiteralPath $readmeFile -Raw

        $versionText | Should -Match '版本号:\s*2\.0\.0'
        $readmeText | Should -Match '版本\*\*:\s*v?2\.0\.0'
        $script:SourceText | Should -Match '\$script:Version\s*=\s*"2\.0\.0"'
        # banner 使用变量而非硬编码，避免第四处漂移
        $script:SourceText | Should -Not -Match '版本: v6\.'
    }
}
