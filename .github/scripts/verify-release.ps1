# 发布闸门：校验版本号在 tag / VERSION / 脚本常量 / README 之间一致
# 用法：
#   pwsh -File .github/scripts/verify-release.ps1              # 分支/PR：只校验三处版本
#   pwsh -File .github/scripts/verify-release.ps1 -Tag v2.2.0  # tag 发布：额外校验 tag 名
[CmdletBinding()]
param(
    [string]$Tag
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$scriptPath = Join-Path $root 'PersonalDataWipe.ps1'
$versionPath = Join-Path $root 'VERSION'
$readmePath = Join-Path $root 'README.md'

$errors = New-Object System.Collections.Generic.List[string]

$scriptText = Get-Content -LiteralPath $scriptPath -Raw
$versionText = Get-Content -LiteralPath $versionPath -Raw
$readmeText = Get-Content -LiteralPath $readmePath -Raw

$scriptVersion = $null
if ($scriptText -match '(?m)^\s*\$script:Version\s*=\s*"([^"]+)"') { $scriptVersion = $Matches[1] }
else { $errors.Add('脚本中找不到 $script:Version 常量') }

$buildDate = $null
if ($scriptText -match '(?m)^\s*\$script:BuildDate\s*=\s*"([^"]+)"') { $buildDate = $Matches[1] }
else { $errors.Add('脚本中找不到 $script:BuildDate 常量') }

$fileVersion = $null
if ($versionText -match '(?m)版本号:\s*([0-9]+\.[0-9]+\.[0-9]+)') { $fileVersion = $Matches[1] }
else { $errors.Add('VERSION 中找不到「版本号: x.y.z」') }

$readmeVersion = $null
if ($readmeText -match '(?m)版本\*\*:\s*v([0-9]+\.[0-9]+\.[0-9]+)') { $readmeVersion = $Matches[1] }
else { $errors.Add('README 中找不到「版本**: vX.Y.Z」') }

$readmeDate = $null
if ($readmeText -match '(?m)发布日期\*\*:\s*(\d{4}-\d{2}-\d{2})') { $readmeDate = $Matches[1] }
else { $errors.Add('README 中找不到「发布日期**: YYYY-MM-DD」') }

if ($scriptVersion -and $fileVersion -and ($scriptVersion -ne $fileVersion)) {
    $errors.Add("脚本版本 $scriptVersion 与 VERSION $fileVersion 不一致")
}
if ($scriptVersion -and $readmeVersion -and ($scriptVersion -ne $readmeVersion)) {
    $errors.Add("脚本版本 $scriptVersion 与 README $readmeVersion 不一致")
}
if ($buildDate -and $readmeDate -and ($buildDate -ne $readmeDate)) {
    $errors.Add("脚本 BuildDate $buildDate 与 README 发布日期 $readmeDate 不一致")
}

if (-not [string]::IsNullOrWhiteSpace($Tag)) {
    $tagVersion = $Tag.Trim()
    if ($tagVersion.StartsWith('v') -or $tagVersion.StartsWith('V')) {
        $tagVersion = $tagVersion.Substring(1)
    }
    if ($scriptVersion -and ($tagVersion -ne $scriptVersion)) {
        $errors.Add("tag '$Tag' 解析为 $tagVersion，与脚本版本 $scriptVersion 不一致")
    }
}

if ($errors.Count -gt 0) {
    foreach ($message in $errors) { Write-Host "[RELEASE-GATE][FAIL] $message" }
    # 用 throw 而不是 exit：被 CI 以 & 方式调用时 exit 不会让 step 失败
    throw "release gate failed: $($errors.Count) 项不一致"
}

$tagDisplay = if ([string]::IsNullOrWhiteSpace($Tag)) { '(none)' } else { $Tag }
Write-Host "[RELEASE-GATE] OK: version=$scriptVersion buildDate=$buildDate tag=$tagDisplay"
