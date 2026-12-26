# PersonalDataWipe 模块执行 golden 测试（Pester 5）
# 目标：真正调用 21 个 Invoke-Mxx 与关键辅助函数，所有文件/注册表/服务/进程/Appx/WSL
# 原语全部 mock。绝不执行真实删除、注册表写入、服务操作或进程终止。
#
# v2.5.1 起不再用 `Mock Test-Path { $false }` 把目标整体变“不存在”，而是：
#   1) 按 WipePlanCatalog 为每个模块播种一份“真实存在”的假文件系统 / 假注册表；
#   2) 模块的 Test-Path / Get-Item / Get-ChildItem / Get-ItemProperty 只对这棵树返回命中；
#   3) 断言目录中每个静态目标都被模块发现并交给删除原语（不是“函数被调用过”就算通过）；
#   4) mock 的删除原语不再自增 Stats，统计只来自模块自身逻辑，避免循环断言。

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

    # ---------- 假文件系统 / 假注册表（只存在于内存，不落地） ----------
    function ConvertTo-FakeKey {
        param([string]$Path)
        if ([string]::IsNullOrWhiteSpace($Path)) { return '' }
        $key = $Path.Trim().Replace('/', '\')
        if ($key.Length -gt 3) { $key = $key.TrimEnd('\') }
        return $key
    }

    function New-FakeEntry {
        param(
            [string]$Path,
            [switch]$Directory,
            [switch]$Link,
            [long]$Size = 64
        )
        $key = ConvertTo-FakeKey $Path
        $leaf = @($key -split '\\' | Where-Object { $_ -ne '' })[-1]
        if (-not $leaf) { $leaf = $key }
        $attributes = if ($Directory -or $Link) { [IO.FileAttributes]::Directory } else { [IO.FileAttributes]::Normal }
        if ($Link) { $attributes = $attributes -bor [IO.FileAttributes]::ReparsePoint }
        return [pscustomobject]@{
            Name          = $leaf
            PSChildName   = $leaf
            FullName      = $key
            PSPath        = $key
            PSIsContainer = [bool]($Directory -or $Link)
            Attributes    = $attributes
            Length        = [long]$Size
        }
    }

    function Add-FakeEntry {
        param([string]$Path, [switch]$Directory, [switch]$Link, [long]$Size = 64)
        $entry = New-FakeEntry -Path $Path -Directory:$Directory -Link:$Link -Size $Size
        $script:FakeFs[$entry.FullName] = $entry
        return $entry
    }

    function Add-FakeChild {
        param([string]$Parent, [string]$ChildPath)
        $parentKey = ConvertTo-FakeKey $Parent
        if (-not $script:FakeChildren.ContainsKey($parentKey)) { $script:FakeChildren[$parentKey] = @() }
        $script:FakeChildren[$parentKey] = @($script:FakeChildren[$parentKey]) + (ConvertTo-FakeKey $ChildPath)
    }

    function Add-FakeWildcard {
        param([string]$Pattern, [string]$ConcretePath, [switch]$Directory)
        $patternKey = ConvertTo-FakeKey $Pattern
        $entry = Add-FakeEntry -Path $ConcretePath -Directory:$Directory
        if (-not $script:FakeWildcards.ContainsKey($patternKey)) { $script:FakeWildcards[$patternKey] = @() }
        $script:FakeWildcards[$patternKey] = @($script:FakeWildcards[$patternKey]) + $entry
    }

    function Add-FakeProperty {
        param([string]$Path, [string]$Name, $Value)
        $key = ConvertTo-FakeKey $Path
        $script:FakeProps["$key|$Name"] = $Value
    }

    # %VAR% / {SID} 展开（与 Expand-WipePlanPath 同口径）
    function Expand-GoldenPath {
        param([string]$Path)
        if ([string]::IsNullOrWhiteSpace($Path)) { return $Path }
        $evaluator = [System.Text.RegularExpressions.MatchEvaluator] {
            param($match)
            $name = $match.Groups[1].Value
            $value = [Environment]::GetEnvironmentVariable($name)
            if ($null -eq $value) { return $match.Value }
            return $value
        }
        $expanded = [regex]::Replace($Path, '%([^%]+)%', $evaluator)
        if ($script:CurrentUserSid) { $expanded = $expanded.Replace('{SID}', $script:CurrentUserSid) }
        return $expanded
    }

    function ConvertTo-GoldenComparable {
        param([string]$Text)
        if ([string]::IsNullOrEmpty($Text)) { return '' }
        $value = $Text.Trim().Trim('"').Trim("'")
        $value = [regex]::Replace($value, '\$\{env:([^}]+)\}', '{$1}')
        $value = [regex]::Replace($value, '\$env:([A-Za-z0-9_()]+)', '{$1}')
        $value = [regex]::Replace($value, '%([^%]+)%', '{$1}')
        $value = $value.Replace('/', '\')
        return $value.ToLowerInvariant()
    }

    function Get-GoldenTargets {
        param([ValidateSet('Path', 'Registry', 'Wildcard', 'RegistryValue')][string]$Kind)
        $source = switch ($Kind) {
            'Path' { $script:Golden.Path }
            'Registry' { $script:Golden.Registry }
            'Wildcard' { $script:Golden.Wildcard }
            'RegistryValue' { $script:Golden.RegistryValue }
        }
        return @($source | ForEach-Object { ConvertTo-GoldenComparable (($_ -split '\|', 2)[1]) })
    }

    function Reset-GoldenState {
        $script:Stats = @{ Deleted = 0; Planned = 0; Failed = 0; Skipped = 0; ProcessesKilled = 0; LinksSkipped = 0 }
        $script:ErrorRecords = @()
        $script:ResultTargets = @()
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
        $script:PreviewLimit = 50
        $script:FullPreview = $false
        $script:PlanCache = @{}
        $script:LastPlan = $null
        $script:PlanGenerationCount = 0
        $script:PlanEnumLimit = 0
        $script:MaxScanEntries = 0
        $script:ScanTruncated = $false
        $script:ScanUnenumerated = 0
        $script:ProcessBlocked = $false
        $script:CurrentModule = $null
        $script:CurrentUserSid = 'S-1-5-21-1111-2222-3333-1001'
        $script:IsAdministrator = $false
        $script:ReportPath = $null
        $script:SummaryFile = $null
        $script:LogFile = $null
        $script:DeleteRetryDelayMs = 0
        $script:GoldenLogs = @()
        $script:GoldenChecked = 0
        $script:Golden = @{
            Path          = @()
            Registry      = @()
            Wildcard      = @()
            RegistryValue = @()
            Process       = @()
            Native        = @()
        }
        $script:FakeFs = @{}
        $script:FakeChildren = @{}
        $script:FakeWildcards = @{}
        $script:FakeProps = @{}
    }

    # 所有破坏性原语：只记录调用，绝不落地，也不自增 Stats
    function Register-GoldenMocks {
        Mock Write-Log { param($Message, $Level) $script:GoldenLogs += [string]$Message }
        Mock Remove-PathSafe {
            param($Path, $Retries, $Stage, $AllowedRoots, $MachineRoots)
            $script:Golden.Path += ('{0}|{1}' -f $Stage, $Path)
        }
        Mock Remove-RegistryKey {
            param($Path, $Stage)
            $script:Golden.Registry += ('{0}|{1}' -f $Stage, $Path)
        }
        Mock Remove-PathWildcard {
            param($Pattern, $Stage)
            $script:Golden.Wildcard += ('{0}|{1}' -f $Stage, $Pattern)
        }
        Mock Remove-ItemProperty {
            param($Path, $Name)
            $script:Golden.RegistryValue += ('{0}|{1}|{2}' -f $Path, $Name, '')
        }
        Mock Stop-ProcessAndWait {
            param($ProcessNames, $TimeoutSeconds, $PollIntervalMs)
            $script:Golden.Process += (@($ProcessNames) -join ',')
            return $true
        }
        Mock Invoke-NativeCommand {
            param($FilePath, $Arguments, $SuccessExitCodes, $TimeoutSeconds)
            $script:Golden.Native += ('{0} {1}' -f $FilePath, (@($Arguments) -join ' '))
            return [pscustomobject]@{ Ok = $true; Code = 0; Output = @() }
        }
        Mock Get-Process { $null }
        Mock Stop-Process { }
        Mock Get-AppxPackage { @() }
        Mock Get-Service { $null }
        Mock Stop-Service { }
        Mock Start-Service { }
        Mock Set-Clipboard { }
        Mock Set-PSReadLineOption { }
        Mock Get-CimInstance { @() }
        Mock New-Item { } -ParameterFilter { $false }
        Mock Copy-Item { } -ParameterFilter { $false }

        # 只对这棵“假文件系统”命中的目标返回 True，其余（含真实系统路径）返回 False
        Mock Test-Path {
            param($Path, $LiteralPath, $PathType)
            $raw = if ($LiteralPath) { [string]$LiteralPath } else { [string]$Path }
            $key = ConvertTo-FakeKey $raw
            if (-not $script:FakeFs.ContainsKey($key)) { return $false }
            if (([string]$PathType) -eq 'Container') { return [bool]$script:FakeFs[$key].PSIsContainer }
            return $true
        }
        Mock Get-Item {
            param($Path, $LiteralPath, $Force)
            $raw = if ($LiteralPath) { [string]$LiteralPath } else { [string]$Path }
            $key = ConvertTo-FakeKey $raw
            if ($script:FakeWildcards.ContainsKey($key)) { return @($script:FakeWildcards[$key]) }
            if ($script:FakeFs.ContainsKey($key)) { return $script:FakeFs[$key] }
            # 与 -ErrorAction SilentlyContinue 的真实语义一致：缺失项不返回结果
            return $null
        }
        Mock Get-ChildItem {
            param($Path, $LiteralPath, $Filter, $Force)
            $raw = if ($LiteralPath) { [string]$LiteralPath } else { [string]$Path }
            $key = ConvertTo-FakeKey $raw
            $items = @()
            foreach ($child in @($script:FakeChildren[$key])) {
                if (-not $child) { continue }
                if ($script:FakeFs.ContainsKey($child)) { $items += $script:FakeFs[$child] }
            }
            if ($Filter) {
                $items = @($items | Where-Object { $_.Name -like $Filter -or $_.PSChildName -like $Filter })
            }
            return $items
        }
        Mock Get-ItemProperty {
            param($Path, $LiteralPath, $Name)
            # Pester 会把被 mock 命令的默认参数值一并注入：Get-ItemProperty -Name 是 String[]，
            # 这里必须显式取第一个元素，否则会拿数组当属性名
            $valueName = [string](@($Name) | Where-Object { $_ } | Select-Object -First 1)
            $raw = if ($LiteralPath) { [string](@($LiteralPath) | Select-Object -First 1) } else { [string](@($Path) | Select-Object -First 1) }
            $key = ConvertTo-FakeKey $raw
            $propKey = "$key|$valueName"
            if ($script:FakeProps.ContainsKey($propKey)) {
                return [pscustomobject]@{ $valueName = $script:FakeProps[$propKey] }
            }
            if ($script:FakeProps.ContainsKey($key)) { return $script:FakeProps[$key] }
            return $null
        }
    }

    function Get-GoldenPrimitiveCount {
        return @(
            $script:Golden.Path.Count
            $script:Golden.Registry.Count
            $script:Golden.Wildcard.Count
            $script:Golden.RegistryValue.Count
            $script:Golden.Process.Count
            $script:Golden.Native.Count
        ) | Measure-Object -Sum | Select-Object -ExpandProperty Sum
    }

    # 按计划目录为模块播种真实目标；返回无法用目录表达的模块特定目标数量
    function Initialize-GoldenSeed {
        param([string]$Id)
        foreach ($entry in @($script:WipePlanCatalog[$Id])) {
            $kind = if ($entry.Kind) { [string]$entry.Kind } else { 'path' }
            if ($kind -in @('dynamic', 'command', 'service', 'wsl')) { continue }
            $path = Expand-GoldenPath ([string]$entry.Path)
            switch ($kind) {
                'children' {
                    [void](Add-FakeEntry -Path $path -Directory)
                    [void](Add-FakeEntry -Path (($path.TrimEnd('\')) + '\child-01.txt'))
                    Add-FakeChild -Parent $path -ChildPath (($path.TrimEnd('\')) + '\child-01.txt')
                }
                'wildcard' {
                    $concrete = $path -replace '\*', 'SAMPLE'
                    Add-FakeWildcard -Pattern $path -ConcretePath $concrete -Directory
                }
                'registry' {
                    [void](Add-FakeEntry -Path $path -Directory)
                }
                'registryValue' {
                    [void](Add-FakeEntry -Path $path -Directory)
                    Add-FakeProperty -Path $path -Name ([string]$entry.ValueName) -Value 1
                }
                default {
                    [void](Add-FakeEntry -Path $path)
                }
            }
        }
        switch ($Id) {
            'M02' {
                $sid = $script:CurrentUserSid
                $recycleRoot = 'C:\$Recycle.Bin'
                $sidDir = "$recycleRoot\$sid"
                [void](Add-FakeEntry -Path $recycleRoot -Directory)
                [void](Add-FakeEntry -Path $sidDir -Directory)
                Add-FakeChild -Parent $recycleRoot -ChildPath $sidDir
            }
            'M11' {
                $packages = "$env:LOCALAPPDATA\Packages"
                $concrete = "$packages\MSTeams_8wekyb3d8bbwe"
                [void](Add-FakeEntry -Path $concrete -Directory)
                Add-FakeWildcard -Pattern "$packages\MSTeams_*" -ConcretePath $concrete -Directory
            }
            'M14' {
                $ssms = 'HKCU:\Software\Microsoft\SQL Server Management Studio'
                $version = "$ssms\18.0"
                $leaf = "$version\ServerConnections"
                [void](Add-FakeEntry -Path $ssms -Directory)
                [void](Add-FakeEntry -Path $version -Directory)
                [void](Add-FakeEntry -Path $leaf -Directory)
                Add-FakeChild -Parent $ssms -ChildPath $version
                Add-FakeChild -Parent $version -ChildPath $leaf
            }
            'M16' {
                $steam = 'C:\Games\Steam'
                Add-FakeProperty -Path 'HKCU:\Software\Valve\Steam' -Name 'SteamPath' -Value $steam
                [void](Add-FakeEntry -Path "$steam\config" -Directory)
                [void](Add-FakeEntry -Path "$steam\steamapps\loginusers.vdf")
                [void](Add-FakeEntry -Path "$steam\ssfn123")
                Add-FakeWildcard -Pattern "$steam\ssfn*" -ConcretePath "$steam\ssfn123"
            }
            'M19' {
                $jetbrains = "$env:APPDATA\JetBrains"
                $profile = "$jetbrains\IdeaIC2024.1"
                $options = "$profile\options"
                [void](Add-FakeEntry -Path $jetbrains -Directory)
                [void](Add-FakeEntry -Path $profile -Directory)
                [void](Add-FakeEntry -Path $options -Directory)
                [void](Add-FakeEntry -Path "$options\other.xml")
                Add-FakeChild -Parent $jetbrains -ChildPath $profile
                Add-FakeChild -Parent $profile -ChildPath $options
                Add-FakeChild -Parent $options -ChildPath "$options\other.xml"
            }
            'M20' {
                $protect = "$env:APPDATA\Microsoft\Protect"
                [void](Add-FakeEntry -Path $protect -Directory)
                [void](Add-FakeEntry -Path "$protect\$($script:CurrentUserSid)" -Directory)
                Add-FakeChild -Parent $protect -ChildPath "$protect\$($script:CurrentUserSid)"
                $hkuRoot = 'Registry::HKEY_USERS'
                [void](Add-FakeEntry -Path $hkuRoot -Directory)
                foreach ($sidName in @($script:CurrentUserSid, 'S-1-5-21-9999-8888-7777-1002')) {
                    $sidKey = "$hkuRoot\$sidName"
                    [void](Add-FakeEntry -Path $sidKey -Directory)
                    Add-FakeChild -Parent $hkuRoot -ChildPath $sidKey
                }
            }
            'M21' {
                $lxssRoot = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss'
                $distro = "$lxssRoot\{11111111-2222-3333-4444-555555555555}"
                [void](Add-FakeEntry -Path $lxssRoot -Directory)
                [void](Add-FakeEntry -Path $distro -Directory)
                Add-FakeChild -Parent $lxssRoot -ChildPath $distro
                Add-FakeProperty -Path $distro -Name 'DistributionName' -Value 'Ubuntu'
            }
        }
    }

    # 目录 → 模块：每个静态计划条目都必须被模块“发现”并交给对应删除原语
    function Assert-GoldenCatalogCovered {
        param([string]$Id, [switch]$SkipRegistry, [string[]]$SkipPathPatterns = @())
        $pathTargets = Get-GoldenTargets -Kind 'Path'
        $wildcardTargets = Get-GoldenTargets -Kind 'Wildcard'
        $registryTargets = Get-GoldenTargets -Kind 'Registry'
        $registryValueTargets = Get-GoldenTargets -Kind 'RegistryValue'
        $checked = 0
        foreach ($entry in @($script:WipePlanCatalog[$Id])) {
            $kind = if ($entry.Kind) { [string]$entry.Kind } else { 'path' }
            if ($kind -in @('dynamic', 'command', 'service', 'wsl')) { continue }
            if ($SkipRegistry -and $kind -in @('registry', 'registryValue')) { continue }
            $expanded = Expand-GoldenPath ([string]$entry.Path)
            $token = ConvertTo-GoldenComparable $expanded
            $skip = $false
            foreach ($pattern in $SkipPathPatterns) {
                if ($expanded -like $pattern) { $skip = $true }
            }
            if ($skip) { continue }
            switch ($kind) {
                'children' {
                    $prefix = $token.TrimEnd('\') + '\'
                    @($pathTargets | Where-Object { $_.StartsWith($prefix) }).Count |
                        Should -BeGreaterThan 0 -Because "$Id 的 children 条目 $($entry.Path) 应展开到子项删除"
                }
                'wildcard' {
                    $hit = @($wildcardTargets | Where-Object { $_ -eq $token }).Count -gt 0
                    if (-not $hit) { $hit = @($pathTargets | Where-Object { $_ -like $token }).Count -gt 0 }
                    $hit | Should -BeTrue -Because "$Id 的通配符条目 $($entry.Path) 应被展开并删除匹配项"
                }
                'registry' {
                    ($registryTargets -contains $token) |
                        Should -BeTrue -Because "$Id 的注册表条目 $($entry.Path) 应交给 Remove-RegistryKey"
                }
                'registryValue' {
                    $valueToken = $token + '|' + ([string]$entry.ValueName).ToLowerInvariant()
                    ($registryValueTargets -contains $valueToken) |
                        Should -BeTrue -Because "$Id 的注册表值 $($entry.Path)::$($entry.ValueName) 应被删除"
                }
                default {
                    ($pathTargets -contains $token) |
                        Should -BeTrue -Because "$Id 的目标 $($entry.Path) 应交给 Remove-PathSafe"
                }
            }
            $checked++
        }
        $checked | Should -BeGreaterThan 0 -Because "$Id 应至少有一个静态计划条目被覆盖"
        $script:GoldenChecked += $checked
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

Describe '模块 golden：21 个模块按真实目标执行（原语全 mock）' {
    BeforeEach {
        Reset-GoldenState
        Register-GoldenMocks
    }

    It '<Id> <Function> 发现计划目录目标并交给删除原语' -TestCases @(
        @{ Id = 'M01'; Function = 'Invoke-M01Temp' }
        @{ Id = 'M02'; Function = 'Invoke-M02RecycleBin' }
        @{ Id = 'M03'; Function = 'Invoke-M03Traces' }
        @{ Id = 'M04'; Function = 'Invoke-M04CmdHistory' }
        @{ Id = 'M05'; Function = 'Invoke-M05Downloads' }
        @{ Id = 'M06'; Function = 'Invoke-M06Screenshot' }
        @{ Id = 'M07'; Function = 'Invoke-M07Browsers' }
        @{ Id = 'M08'; Function = 'Invoke-M08IM' }
        @{ Id = 'M09'; Function = 'Invoke-M09Mail' }
        @{ Id = 'M10'; Function = 'Invoke-M10CloudDrives' }
        @{ Id = 'M11'; Function = 'Invoke-M11Meeting' }
        @{ Id = 'M12'; Function = 'Invoke-M12Notes' }
        @{ Id = 'M13'; Function = 'Invoke-M13PasswordMgr' }
        @{ Id = 'M14'; Function = 'Invoke-M14DbTools' }
        @{ Id = 'M15'; Function = 'Invoke-M15Remote' }
        @{ Id = 'M16'; Function = 'Invoke-M16GameCreative' }
        @{ Id = 'M17'; Function = 'Invoke-M17NetworkTunnel' }
        @{ Id = 'M18'; Function = 'Invoke-M18VCS' }
        @{ Id = 'M19'; Function = 'Invoke-M19DevTools' }
        @{ Id = 'M20'; Function = 'Invoke-M20MicrosoftUltimate' }
        @{ Id = 'M21'; Function = 'Invoke-M21WSL' }
    ) {
        param($Id, $Function)
        Initialize-GoldenSeed -Id $Id

        switch ($Id) {
            'M02' {
                # 回收站：注入假 Shell.Application（不触碰真实 COM）+ 假盘符枚举，
                # 验证“真的发现了回收站条目”，而不是只断言 Clear-WipeRecycleBin 被调用
                $script:FakeRecycleItems = @(
                    [pscustomobject]@{ Path = "C:\`$Recycle.Bin\$($script:CurrentUserSid)\deleted.txt" }
                )
                $script:FakeNamespaceObject = [pscustomobject]@{}
                $script:FakeNamespaceObject | Add-Member -MemberType ScriptMethod -Name Items -Value {
                    return $script:FakeRecycleItems
                }
                $script:FakeShellObject = [pscustomobject]@{}
                $script:FakeShellObject | Add-Member -MemberType ScriptMethod -Name Namespace -Value {
                    param($NamespaceId)
                    return $script:FakeNamespaceObject
                }
                Mock Get-CimInstance {
                    return @([pscustomobject]@{ DeviceID = 'C:'; DriveType = 3 })
                } -ParameterFilter { $ClassName -eq 'Win32_LogicalDisk' }
            }
            'M20' {
                # M20 涉及 WinRT PasswordVault 与真实服务：测试模式执行，避免读写真实凭据
                $script:TestMode = $true
                $script:DryRun = $true
                $script:CurrentModule = 'M20'
                $script:Options = New-WipeOptions -DryRun -TestModeEnabled $true
                Reset-DryRunTargets
                Mock Get-AppxPackage {
                    return @([pscustomobject]@{ Name = 'MSTeams'; InstallLocation = 'C:\Apps\MSTeams'; PackageFullName = 'MSTeams_1' })
                }
                Mock Reset-WipeAppxPackage {
                    return [pscustomobject]@{ Status = 'planned'; Message = 'manifest'; UsedManifest = $null }
                }
            }
            'M21' {
                # 测试模式只读取 Lxss 注册表并输出计划，不启动 wsl.exe
                $script:TestMode = $true
                $script:DryRun = $true
                $script:CurrentModule = 'M21'
                $script:Options = New-WipeOptions -DryRun -TestModeEnabled $true
                Reset-DryRunTargets
            }
        }

        if ($Id -eq 'M02') {
            Invoke-M02RecycleBin -Shell $script:FakeShellObject
        } else {
            & $Function
        }

        if ($Id -ne 'M21') {
            (Get-GoldenPrimitiveCount) | Should -BeGreaterThan 0 -Because "$Id 应至少触发一个删除/命令原语"
        }

        switch ($Id) {
            'M02' {
                $paths = Get-GoldenTargets -Kind 'Path'
                ($paths -contains (ConvertTo-GoldenComparable "C:\`$Recycle.Bin\$($script:CurrentUserSid)\deleted.txt")) |
                    Should -BeTrue -Because '回收站 Shell 条目应被发现并删除'
                ($paths -contains (ConvertTo-GoldenComparable "C:\`$Recycle.Bin\$($script:CurrentUserSid)")) |
                    Should -BeTrue -Because '回收站 SID 目录应对当前用户生效'
            }
            'M16' {
                $paths = Get-GoldenTargets -Kind 'Path'
                ($paths -contains 'c:\games\steam\config') | Should -BeTrue -Because ($paths -join ' | ')
                ($paths -contains 'c:\games\steam\steamapps\loginusers.vdf') | Should -BeTrue -Because ($paths -join ' | ')
                ((Get-GoldenTargets -Kind 'Wildcard') -contains 'c:\games\steam\ssfn*') | Should -BeTrue
            }
            'M20' {
                Assert-GoldenCatalogCovered -Id $Id -SkipRegistry -SkipPathPatterns @('*Microsoft\Ngc')
                # TestMode 分支只计划、不写注册表；这些目标必须以 DryRun 计划的形式出现
                $dryTargets = $script:DryRunTargets
                $services = @($dryTargets | Where-Object { $_.Action -eq 'StopService' } | ForEach-Object { $_.Target })
                ($services -contains 'TokenBroker') | Should -BeTrue
                ($services -contains 'wlidsvc') | Should -BeTrue
                ($services -contains 'NgcSvc') | Should -BeTrue
                $appx = @($dryTargets | Where-Object { $_.Action -eq 'ResetAppx' })
                $appx.Count | Should -Be 1
                $appx[0].Target | Should -Be 'MSTeams'
                $regTargets = @($dryTargets | Where-Object { $_.Action -eq 'DeleteRegistryKey' } | ForEach-Object { $_.Target })
                ($regTargets | Where-Object { $_ -like "Registry::HKEY_USERS\$($script:CurrentUserSid)\Software\Microsoft\IdentityCRL" }).Count | Should -Be 1
                ($regTargets | Where-Object { $_ -like 'Registry::HKEY_USERS\S-1-5-21-9999-8888-7777-1002\*' }).Count | Should -Be 1
                ($regTargets -contains 'HKU\.DEFAULT\Software\Microsoft\IdentityCRL') | Should -BeTrue
                # DPAPI 主密钥（dynamic）确实按当前用户 SID 定位
                $paths = Get-GoldenTargets -Kind 'Path'
                @($paths | Where-Object { $_ -eq (ConvertTo-GoldenComparable "$env:APPDATA\Microsoft\Protect\$($script:CurrentUserSid)") }).Count |
                    Should -Be 1
                # TestMode 不得写 HKCU 的 IdentityCRL / IdentityStore / ProtectedStorage
                @($script:Golden.Registry | Where-Object { $_ -like '*IdentityCRL*' -or $_ -like '*IdentityStore*' -or $_ -like '*ProtectedStorage*' }).Count |
                    Should -Be 0
            }
            'M21' {
                $script:Stats.Planned | Should -Be 15
                $script:DryRunTargets.Count | Should -Be 16
                Should -Invoke Invoke-NativeCommand -Times 0 -Exactly
            }
            default {
                Assert-GoldenCatalogCovered -Id $Id
            }
        }

        # mock 原语不自增统计：非 TestMode 模块的 Deleted 只能来自模块自身逻辑
        if ($Id -notin @('M20', 'M21')) {
            $script:Stats.Deleted | Should -Be 0 -Because '原语已被 mock，不能由 mock 伪造删除计数'
        }
        $script:Stats.Failed | Should -Be 0
    }

    It '静态计划条目覆盖量：18 个数据模块合计覆盖 ≥ 300 条且每模块都有原语调用' {
        $dataModules = @{
            'M01' = 'Invoke-M01Temp'; 'M03' = 'Invoke-M03Traces'; 'M04' = 'Invoke-M04CmdHistory'
            'M05' = 'Invoke-M05Downloads'; 'M06' = 'Invoke-M06Screenshot'; 'M07' = 'Invoke-M07Browsers'
            'M08' = 'Invoke-M08IM'; 'M09' = 'Invoke-M09Mail'; 'M10' = 'Invoke-M10CloudDrives'
            'M11' = 'Invoke-M11Meeting'; 'M12' = 'Invoke-M12Notes'; 'M13' = 'Invoke-M13PasswordMgr'
            'M14' = 'Invoke-M14DbTools'; 'M15' = 'Invoke-M15Remote'; 'M16' = 'Invoke-M16GameCreative'
            'M17' = 'Invoke-M17NetworkTunnel'; 'M18' = 'Invoke-M18VCS'; 'M19' = 'Invoke-M19DevTools'
        }
        $sumChecked = 0
        $sumPrimitives = 0
        $modulesWithCalls = 0
        foreach ($id in @($dataModules.Keys | Sort-Object)) {
            Reset-GoldenState
            Register-GoldenMocks
            Initialize-GoldenSeed -Id $id
            & $dataModules[$id]
            Assert-GoldenCatalogCovered -Id $id
            $sumChecked += $script:GoldenChecked
            $primitiveCount = Get-GoldenPrimitiveCount
            $sumPrimitives += $primitiveCount
            if ($primitiveCount -gt 0) { $modulesWithCalls++ }
        }
        $sumChecked | Should -BeGreaterThan 300 -Because '静态目录条目应逐条被真实目标覆盖，而不是只抽查 24%'
        $sumPrimitives | Should -BeGreaterThan 300 -Because '每条静态目标都应落到删除原语调用上'
        $modulesWithCalls | Should -Be 18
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
            $code | Should -Be 0 -Because (@($script:ErrorRecords | ForEach-Object { "$($_.Stage): $($_.Message)" }) -join ' / ')
        } finally {
            $script:ModuleMap = $savedMap
        }

        ($script:GoldenOrder -join ',') | Should -Be 'M01,M03,M20,M20.8'
        foreach ($id in @('M01', 'M03', 'M20', 'M20.8')) {
            $script:ModuleStats.ContainsKey($id) | Should -BeTrue
        }
        $code | Should -Be (Get-WipeExitCode -Failed $script:Stats.Failed)
    }

    It '真实目标下 DryRun 的退出码与失败统计一致（0 / 2）' {
        Initialize-GoldenSeed -Id 'M01'
        Mock Register-EngineEvent { }
        Mock Register-ObjectEvent { }
        Mock Invoke-WipeEventLogCleanup { }

        $codeOk = Start-PersonalDataWipe -DryRun -NonInteractive -Modules M01 -PreviewLimit 5
        $codeOk | Should -Be 0
        $codeOk | Should -Be (Get-WipeExitCode -Failed $script:Stats.Failed)

        # 让 M02 的回收站枚举整段失败：必须落到退出码 2，且与 Stats.Failed 一致
        Reset-GoldenState
        Register-GoldenMocks
        Mock New-Object { throw 'COM 不可用（模拟）' } -ParameterFilter { $ComObject -eq 'Shell.Application' }
        Mock Register-EngineEvent { }
        Mock Register-ObjectEvent { }
        Mock Invoke-WipeEventLogCleanup { }

        $codeFail = Start-PersonalDataWipe -DryRun -NonInteractive -Modules M02
        $script:Stats.Failed | Should -BeGreaterThan 0
        $codeFail | Should -Be 2
        $codeFail | Should -Be (Get-WipeExitCode -Failed $script:Stats.Failed)
    }

    It '未选择 M20 时不执行事件日志收尾（保持 -Modules 语义）' {
        Reset-GoldenState
        Register-GoldenMocks
        Initialize-GoldenSeed -Id 'M01'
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

Describe 'Remove-PathWildcard 行为：有匹配 / 无匹配 / 枚举失败 / 非法模式' {
    BeforeEach {
        Reset-GoldenState
        $script:AllowedPathRoots = @('C:\Users\tester')
        $script:DisabledMachineRoots = @()
        $script:Parent = 'C:\Users\tester\AppData\Local\Temp'
        $script:Pattern = "$script:Parent\thumbcache_*.db"
        $script:WildcardCalls = @()
        Mock Remove-PathSafe {
            param($Path, $Stage)
            $script:WildcardCalls += [string]$Path
        }
    }

    It '有匹配：逐个匹配项交给 Remove-PathSafe，且不再重复枚举' {
        Mock Test-Path { $true } -ParameterFilter { [string]$LiteralPath -eq $script:Parent }
        Mock Get-ChildItem {
            return @(
                [pscustomobject]@{ FullName = "$script:Parent\thumbcache_1.db" }
                [pscustomobject]@{ FullName = "$script:Parent\thumbcache_2.db" }
            )
        } -ParameterFilter { [string]$LiteralPath -eq $script:Parent -and [string]$Filter -eq 'thumbcache_*.db' }

        Remove-PathWildcard -Pattern $script:Pattern -Stage 'unit'

        ($script:WildcardCalls -join ',') | Should -Be (@("$script:Parent\thumbcache_1.db", "$script:Parent\thumbcache_2.db") -join ',')
        Should -Invoke Get-ChildItem -Times 1 -Exactly -ParameterFilter { [string]$LiteralPath -eq $script:Parent }
        $script:Stats.Failed | Should -Be 0
    }

    It '无匹配：不计删除、计 Skipped，并记录 no-match' {
        $script:DryRun = $true
        Reset-DryRunTargets
        Mock Test-Path { $true } -ParameterFilter { [string]$LiteralPath -eq $script:Parent }
        Mock Get-ChildItem { @() } -ParameterFilter { [string]$LiteralPath -eq $script:Parent }

        Remove-PathWildcard -Pattern $script:Pattern -Stage 'unit'

        $script:WildcardCalls.Count | Should -Be 0
        $script:Stats.Skipped | Should -Be 1
        $script:Stats.Failed | Should -Be 0
        $last = $script:DryRunTargets[$script:DryRunTargets.Count - 1]
        $last.Status | Should -Be 'skipped'
        $last.Detail | Should -Be 'no-match'
    }

    It '枚举失败：计 Failed 并记录 enumeration-failed，不伪装成无匹配' {
        $script:DryRun = $true
        Reset-DryRunTargets
        Mock Test-Path { $true } -ParameterFilter { [string]$LiteralPath -eq $script:Parent }
        Mock Get-ChildItem { throw '拒绝访问（模拟）' } -ParameterFilter { [string]$LiteralPath -eq $script:Parent }

        Remove-PathWildcard -Pattern $script:Pattern -Stage 'unit'

        $script:Stats.Failed | Should -Be 1
        $script:Stats.Skipped | Should -Be 0
        $script:ErrorRecords.Count | Should -Be 1
        $script:ErrorRecords[0].Message | Should -Match '拒绝访问'
        $script:DryRunTargets[$script:DryRunTargets.Count - 1].Detail | Should -Be 'enumeration-failed'
    }

    It '非法模式（没有父目录）：计 Failed 且不枚举' {
        Mock Get-ChildItem { throw '不应该被调用' }

        Remove-PathWildcard -Pattern 'thumbcache_*.db' -Stage 'unit'

        $script:Stats.Failed | Should -Be 1
        Should -Invoke Get-ChildItem -Times 0 -Exactly
    }
}

Describe '删除重试：首次失败第二次成功 / 超过重试次数' {
    BeforeEach {
        Reset-GoldenState
        $script:TestMode = $false
        $script:DryRun = $false
        $script:IsAdministrator = $true
        $script:DeleteRetryDelayMs = 0
        $script:Target = 'C:\Users\tester\AppData\Roaming\Thunder'
        Mock Test-Path { $true } -ParameterFilter { [string]$LiteralPath -eq $script:Target }
        Mock Get-Item {
            return [pscustomobject]@{ Attributes = [IO.FileAttributes]::Directory; PSIsContainer = $true }
        } -ParameterFilter { [string]$LiteralPath -eq $script:Target }
        Mock Get-WipeAncestorReparsePoint { $null }
    }

    It '首次失败、第二次成功：计 Deleted 且只重试一次' {
        $script:Attempt = 0
        Mock Remove-TreeSafe {
            param($Path)
            $script:Attempt++
            if ($script:Attempt -lt 2) { throw '文件被占用（模拟）' }
            return [pscustomobject]@{ LinksRemoved = 0; FilesDeleted = 1; DirectoriesDeleted = 1 }
        }

        $result = Remove-PathSafe -Path $script:Target -Stage 'unit'

        $result | Should -BeTrue
        $script:Attempt | Should -Be 2
        $script:Stats.Deleted | Should -Be 1
        $script:Stats.Failed | Should -Be 0
    }

    It '超过重试次数：三次都失败后计 Failed 并保留错误记录' {
        $script:Attempt = 0
        Mock Remove-TreeSafe {
            param($Path)
            $script:Attempt++
            throw '拒绝访问（模拟）'
        }

        $result = Remove-PathSafe -Path $script:Target -Stage 'unit'

        $result | Should -BeFalse
        $script:Attempt | Should -Be 3
        $script:Stats.Deleted | Should -Be 0
        $script:Stats.Failed | Should -Be 1
        @($script:ResultTargets | Where-Object { $_.Status -eq 'failed' -and $_.Unit -eq 'path' }).Count | Should -Be 1
    }
}

Describe 'Invoke-NativeCommand 行为：退出码 / 复位 / 异常 / 超时' {
    BeforeAll {
        $script:PowerShellExe = (Get-Process -Id $PID).Path
    }

    It '退出码 0 视为成功，并复位上一次残留的 LASTEXITCODE' {
        $global:LASTEXITCODE = 42

        $result = Invoke-NativeCommand -FilePath $script:PowerShellExe `
            -Arguments @('-NoLogo', '-NoProfile', '-NonInteractive', '-Command', 'exit 0')

        $result.Code | Should -Be 0
        $result.Ok | Should -BeTrue
        $global:LASTEXITCODE | Should -Be 0
    }

    It '非 0 退出码视为失败，可通过 -SuccessExitCodes 放行' {
        $result = Invoke-NativeCommand -FilePath $script:PowerShellExe `
            -Arguments @('-NoLogo', '-NoProfile', '-NonInteractive', '-Command', 'exit 7')
        $result.Code | Should -Be 7
        $result.Ok | Should -BeFalse

        $allowed = Invoke-NativeCommand -FilePath $script:PowerShellExe `
            -Arguments @('-NoLogo', '-NoProfile', '-NonInteractive', '-Command', 'exit 7') `
            -SuccessExitCodes @(0, 7)
        $allowed.Ok | Should -BeTrue
    }

    It '命令无法启动时返回 Code -1 而不是抛出' {
        $result = Invoke-NativeCommand -FilePath 'definitely-not-a-command-pdw' -Arguments @()
        $result.Ok | Should -BeFalse
        $result.Code | Should -Be -1
        @($result.Output).Count | Should -BeGreaterThan 0
    }

    It '-TimeoutSeconds 到点后终止并返回 Code -2' {
        $result = Invoke-NativeCommand -FilePath $script:PowerShellExe `
            -Arguments @('-NoLogo', '-NoProfile', '-NonInteractive', '-Command', 'Start-Sleep -Seconds 30') `
            -TimeoutSeconds 1

        $result.Ok | Should -BeFalse
        $result.Code | Should -Be -2
        ($result.Output -join ' ') | Should -Match '超时'
    }

    It '未超时的命令保持原有退出码语义' {
        $result = Invoke-NativeCommand -FilePath $script:PowerShellExe `
            -Arguments @('-NoLogo', '-NoProfile', '-NonInteractive', '-Command', 'exit 3') `
            -TimeoutSeconds 30
        $result.Code | Should -Be 3
        $result.Ok | Should -BeFalse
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

    It '等待超时返回 false，记 blocked 并触发 fail-closed' {
        Mock Get-Process { param($Name) [pscustomobject]@{ Name = $Name } }
        Mock Stop-Process { param($Name, $Force) }

        $result = Stop-ProcessAndWait -ProcessNames @('stubborn') -TimeoutSeconds 0 -PollIntervalMs 1
        $result | Should -BeFalse
        $script:Stats.Failed | Should -Be 1
        $script:ProcessBlocked | Should -BeTrue
        @($script:ResultTargets | Where-Object { $_.Unit -eq 'process' -and $_.Status -eq 'blocked' }).Count | Should -Be 1
        Should -Invoke Stop-Process -Times 1 -Exactly
    }

    It 'Stop-Process 抛异常（拒绝退出）时仍按超时失败处理' {
        Mock Get-Process { param($Name) [pscustomobject]@{ Name = $Name } }
        Mock Stop-Process { param($Name, $Force) throw 'access denied' }

        $result = Stop-ProcessAndWait -ProcessNames @('protected') -TimeoutSeconds 0 -PollIntervalMs 1
        $result | Should -BeFalse
        $script:Stats.ProcessesKilled | Should -Be 0
        $script:Stats.Failed | Should -Be 1
        @($script:ResultTargets | Where-Object { $_.Unit -eq 'process' -and $_.Status -eq 'blocked' }).Count | Should -Be 1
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
        # 停止 + 恢复只记一条目标（Action=service），不得记两条 deleted
        $serviceRows = @($script:ResultTargets | Where-Object { $_.Unit -eq 'service' })
        $serviceRows.Count | Should -Be 2
        @($serviceRows | Where-Object { $_.Action -eq 'service' }).Count | Should -Be 2
        @($serviceRows | Where-Object { $_.Status -eq 'deleted' }).Count | Should -Be 1
        @($serviceRows | Where-Object { $_.Status -eq 'skipped' }).Count | Should -Be 1
    }

    It '停止失败在恢复阶段记一条 failed（不重复计数），恢复失败同样标 failed' {
        Mock Get-Service { param($Name) [pscustomobject]@{ Name = $Name; Status = 'Running'; StartType = 'Automatic' } }
        Mock Stop-Service { param($Name, $Force) throw 'stop denied' }
        Mock Start-Service { param($Name) throw 'start denied' }

        $snapshots = @(Stop-ServiceTracked -Names @('NgcSvc') -Stage 'M20.7 NGC')
        # 停止阶段不落目标行，也不计入 Failed
        $script:Stats.Failed | Should -Be 0
        $snapshots[0].StopOk | Should -BeFalse
        # 最终判定：服务确实仍未停止才计一次失败
        @(Test-ServiceStopped -Names @('NgcSvc')).Count | Should -Be 1

        Restore-ServiceState -Snapshots $snapshots -Stage 'M20.7 NGC'
        $script:Stats.Failed | Should -Be 1
        $serviceRows = @($script:ResultTargets | Where-Object { $_.Unit -eq 'service' })
        $serviceRows.Count | Should -Be 1
        $serviceRows[0].Status | Should -Be 'failed'
        $serviceRows[0].ErrorCode | Should -Be 'service-stop-failed'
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
            param($FilePath, $Arguments, $SuccessExitCodes, $TimeoutSeconds)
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
            param($FilePath, $Arguments, $SuccessExitCodes, $TimeoutSeconds)
            if (@($Arguments)[0] -eq 'el') { return [pscustomobject]@{ Ok = $true; Code = 0; Output = @() } }
            if (@($Arguments)[1] -eq 'Security') { return [pscustomobject]@{ Ok = $false; Code = 5; Output = @() } }
            return [pscustomobject]@{ Ok = $true; Code = 0; Output = @() }
        }

        Invoke-WipeEventLogCleanup
        $script:Stats.Failed | Should -Be 1
        $script:Stats.Deleted | Should -Be 8
        @($script:ResultTargets | Where-Object { $_.Unit -eq 'event-log' -and $_.Status -eq 'failed' -and $_.Path -eq 'Security' }).Count | Should -Be 1
        @($script:ResultTargets | Where-Object { $_.Unit -eq 'event-log' -and $_.Status -eq 'deleted' }).Count | Should -Be 8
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
            param($FilePath, $Arguments, $SuccessExitCodes, $TimeoutSeconds)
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

    It '清单不可用（fail-closed）计入 Failed，且不产生 ResetAppx 计划' {
        Mock Reset-WipeAppxPackage { [pscustomobject]@{ Status = 'manifest-unavailable'; Message = 'no staging'; UsedManifest = $null } }
        Invoke-M20MicrosoftUltimate
        @($script:DryRunTargets | Where-Object { $_.Action -eq 'ResetAppx' }).Count | Should -Be 0
        $script:Stats.Failed | Should -BeGreaterThan 0
        @($script:ErrorRecords | Where-Object { $_.Stage -eq 'M20.4 Appx' }).Count | Should -BeGreaterThan 0
    }
}

# v2.9.0：补漏记 / fail-closed / 结果行口径（全部 mock，不执行真实删除）
Describe '结果行补漏与 fail-closed（v2.9.0）' {
    BeforeEach {
        Reset-GoldenState
        $script:CurrentModule = 'M20'
    }

    It '进程终止成功 / 未运行都写入 process 结果行' {
        $script:Options = @{ AllowProcessStop = $true }
        $script:ProcAlive = $true
        Mock Get-Process { param($Name) if ($script:ProcAlive) { [pscustomobject]@{ Name = $Name } } }
        Mock Stop-Process { param($Name, $Force) $script:ProcAlive = $false }

        (Stop-ProcessAndWait -ProcessNames @('notepad') -TimeoutSeconds 1 -PollIntervalMs 1) | Should -BeTrue
        @($script:ResultTargets | Where-Object { $_.Unit -eq 'process' -and $_.Status -eq 'deleted' -and $_.Path -eq 'notepad' }).Count |
            Should -Be 1

        Mock Get-Process { $null }
        (Stop-ProcessAndWait -ProcessNames @('ghost') -TimeoutSeconds 1) | Should -BeTrue
        @($script:ResultTargets | Where-Object { $_.Unit -eq 'process' -and $_.Status -eq 'not-found' -and $_.Path -eq 'ghost' }).Count |
            Should -Be 1
    }

    It 'blocked fail-closed：进程未退出后 Remove-PathSafe 只记 blocked，不调用删除原语' {
        $script:ProcessBlocked = $true
        Mock Remove-TreeSafe { }
        Mock Test-Path { $true } -ParameterFilter { [string]$LiteralPath -eq 'C:\Users\tester\AppData\Local\Temp\blocked.tmp' }
        Mock Get-Item { [pscustomobject]@{ Attributes = [IO.FileAttributes]::Normal; PSIsContainer = $false } } `
            -ParameterFilter { [string]$LiteralPath -eq 'C:\Users\tester\AppData\Local\Temp\blocked.tmp' }
        Mock Get-WipeAncestorReparsePoint { $null }

        $result = Remove-PathSafe -Path 'C:\Users\tester\AppData\Local\Temp\blocked.tmp' -Stage 'unit'
        $result | Should -BeFalse
        Should -Invoke Remove-TreeSafe -Times 0 -Exactly
        @($script:ResultTargets | Where-Object { $_.Status -eq 'blocked' -and $_.ErrorCode -eq 'process-blocked' }).Count |
            Should -Be 1
    }

    It '回收站作用域外写 out-of-scope 结果行（不是静默跳过）' {
        Register-GoldenMocks
        $script:Options = New-WipeOptions
        Mock Get-CimInstance { @([pscustomobject]@{ DeviceID = 'D:'; DriveType = 3 }) } `
            -ParameterFilter { $ClassName -eq 'Win32_LogicalDisk' }
        $shell = [pscustomobject]@{}
        $shell | Add-Member -MemberType ScriptMethod -Name Namespace -Value { param($NamespaceId) $null }

        Clear-WipeRecycleBin -Shell $shell

        @($script:ResultTargets | Where-Object { $_.Unit -eq 'recycle-bin' -and $_.Status -eq 'out-of-scope' }).Count |
            Should -Be 1
    }

    It '剪贴板清空写入 command 结果行' {
        Register-GoldenMocks
        Mock Remove-PathSafe { }
        Mock Set-Clipboard { }
        $script:TestMode = $false
        $script:DryRun = $false

        Invoke-M03Traces

        @($script:ResultTargets | Where-Object { $_.Unit -eq 'command' -and $_.Path -eq 'Clipboard' -and $_.Status -eq 'deleted' }).Count |
            Should -Be 1
    }

    It 'PasswordVault 不可用/空也写入 vault 结果行' {
        Register-GoldenMocks
        $script:TestMode = $true
        $script:DryRun = $false
        $script:Options = New-WipeOptions -TestModeEnabled $true
        Mock Get-AppxPackage { @() }
        Mock Reset-WipeAppxPackage { [pscustomobject]@{ Status = 'skipped'; Message = 'none'; UsedManifest = $null } }

        Invoke-M20MicrosoftUltimate

        @($script:ResultTargets | Where-Object { $_.Unit -eq 'vault' }).Count | Should -Be 1
    }
}
