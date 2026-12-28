Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Path $PSScriptRoot -Parent
. (Join-Path $repoRoot 'bin\add-app.ps1')

$script:passed = 0
$script:failed = 0

function Assert-Equal {
    param(
        [Parameter(Mandatory)]$Actual,
        [Parameter(Mandatory)]$Expected,
        [Parameter(Mandatory)][string]$Message
    )
    if ($Actual -ceq $Expected) {
        $script:passed++
    }
    else {
        $script:failed++
        Write-Host "FAIL: $Message (Expected: '$Expected', Actual: '$Actual')" -ForegroundColor Red
    }
}

function Assert-True {
    param(
        [Parameter(Mandatory)][bool]$Condition,
        [Parameter(Mandatory)][string]$Message
    )
    if ($Condition) {
        $script:passed++
    }
    else {
        $script:failed++
        Write-Host "FAIL: $Message" -ForegroundColor Red
    }
}

function Assert-Throws {
    param(
        [Parameter(Mandatory)][scriptblock]$ScriptBlock,
        [Parameter(Mandatory)][string]$Message
    )
    $threw = $false
    try {
        & $ScriptBlock
    }
    catch {
        $threw = $true
    }
    Assert-True -Condition $threw -Message $Message
}

# 1. Parse-GitHubRepoUrl
$r1 = Parse-GitHubRepoUrl -InputUrl 'https://github.com/BurntSushi/ripgrep'
Assert-Equal $r1.Owner 'BurntSushi' 'Parse standard URL owner'
Assert-Equal $r1.Repo 'ripgrep' 'Parse standard URL repo'

$r2 = Parse-GitHubRepoUrl -InputUrl 'https://github.com/jqlang/jq.git'
Assert-Equal $r2.Repo 'jq' 'Strip .git suffix'

$r3 = Parse-GitHubRepoUrl -InputUrl 'https://github.com/jqlang/jq/releases/tag/jq-1.8.1'
Assert-Equal $r3.Owner 'jqlang' 'Parse releases URL owner'
Assert-Equal $r3.Repo 'jq' 'Parse releases URL repo'

$r4 = Parse-GitHubRepoUrl -InputUrl 'cli/cli'
Assert-Equal $r4.RepoUrl 'https://github.com/cli/cli' 'Parse owner/repo shorthand'

Assert-Throws { Parse-GitHubRepoUrl -InputUrl 'https://gitlab.com/foo/bar' } 'Reject non-GitHub URL'
Assert-Throws { Parse-GitHubRepoUrl -InputUrl 'not-a-valid-url' } 'Reject invalid shorthand'

# 2. Parse-ReleaseVersion
$v1 = Parse-ReleaseVersion -TagName 'v1.2.3'
Assert-Equal $v1.Version '1.2.3' 'Parse v1.2.3 version'
Assert-Equal $v1.TagPrefix 'v' 'Parse v1.2.3 prefix'

$v2 = Parse-ReleaseVersion -TagName '1.2.3'
Assert-Equal $v2.Version '1.2.3' 'Parse bare 1.2.3 version'
Assert-Equal $v2.TagPrefix '' 'Parse bare 1.2.3 prefix'

$v3 = Parse-ReleaseVersion -TagName 'tool-v2.0.1-beta.1'
Assert-Equal $v3.Version '2.0.1-beta.1' 'Parse prefixed prerelease version'
Assert-Equal $v3.TagPrefix 'tool-v' 'Parse prefixed prerelease prefix'

# 3. Select-WindowsAssets
$mockAssets = @(
    [pscustomobject]@{ name = 'demo-1.0.0-linux-amd64.tar.gz'; browser_download_url = 'https://example.com/linux' },
    [pscustomobject]@{ name = 'demo-1.0.0-darwin-arm64.tar.gz'; browser_download_url = 'https://example.com/darwin' },
    [pscustomobject]@{ name = 'demo-1.0.0-win-x64-setup.exe'; browser_download_url = 'https://example.com/setup' },
    [pscustomobject]@{ name = 'demo-1.0.0-win-x64.zip'; browser_download_url = 'https://example.com/win64zip' },
    [pscustomobject]@{ name = 'demo-1.0.0-win-x64.zip.sha256'; browser_download_url = 'https://example.com/sha' },
    [pscustomobject]@{ name = 'demo-1.0.0-win-arm64.zip'; browser_download_url = 'https://example.com/arm64zip' },
    [pscustomobject]@{ name = 'demo-1.0.0-win32.zip'; browser_download_url = 'https://example.com/win32' }
)

$selected = Select-WindowsAssets -Assets $mockAssets
Assert-True ($selected.Contains('64bit')) 'Select 64bit asset'
Assert-True ($selected.Contains('arm64')) 'Select arm64 asset'
Assert-Equal $selected['64bit'].Name 'demo-1.0.0-win-x64.zip' 'Prefer portable zip over setup exe'
Assert-Equal $selected['arm64'].Name 'demo-1.0.0-win-arm64.zip' 'Select arm64 zip'

$customSelected = Select-WindowsAssets -Assets $mockAssets -AssetPattern 'setup\.exe$'
Assert-Equal $customSelected['64bit'].Name 'demo-1.0.0-win-x64-setup.exe' 'Honor custom AssetPattern'

# 4. ConvertTo-AutoupdateUrl
$auto1 = ConvertTo-AutoupdateUrl -Url 'https://github.com/o/r/releases/download/v1.2.3/app-1.2.3-win64.zip' -Version '1.2.3' -TagName 'v1.2.3' -TagPrefix 'v'
Assert-Equal $auto1 'https://github.com/o/r/releases/download/v$version/app-$version-win64.zip' 'Convert tag and version placeholders'

$auto2 = ConvertTo-AutoupdateUrl -Url 'https://github.com/jqlang/jq/releases/download/jq-1.8.1/jq-windows-amd64.exe' -Version '1.8.1' -TagName 'jq-1.8.1' -TagPrefix 'jq-'
Assert-Equal $auto2 'https://github.com/jqlang/jq/releases/download/jq-$version/jq-windows-amd64.exe' 'Preserve custom tag prefix'

# 5. Inspect-ZipArchive
Add-Type -AssemblyName System.IO.Compression.FileSystem
$tempTestDir = Join-Path ([System.IO.Path]::GetTempPath()) ("scoop-test-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tempTestDir -Force | Out-Null
try {
    $zipSourceDir = Join-Path $tempTestDir 'src\demo-1.0.0'
    New-Item -ItemType Directory -Path $zipSourceDir -Force | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $zipSourceDir 'demo.exe'), 'dummy')
    [System.IO.File]::WriteAllText((Join-Path $zipSourceDir 'README.txt'), 'readme')

    $zipPath = Join-Path $tempTestDir 'demo.zip'
    [System.IO.Compression.ZipFile]::CreateFromDirectory((Join-Path $tempTestDir 'src'), $zipPath)

    $zipInfo = Inspect-ZipArchive -ZipPath $zipPath -AppName 'demo'
    Assert-Equal $zipInfo.ExtractDir 'demo-1.0.0' 'Detect single top-level extract_dir'
    Assert-Equal $zipInfo.Bin 'demo.exe' 'Detect matching exe inside zip'
}
finally {
    if (Test-Path $tempTestDir) {
        Remove-Item -Path $tempTestDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# 6. Build-ScoopManifest (standalone exe + custom homepage)
$exeArch = [ordered]@{
    '64bit' = [pscustomobject]@{
        Url           = 'https://github.com/jqlang/jq/releases/download/jq-1.8.1/jq-windows-amd64.exe'
        AutoupdateUrl = 'https://github.com/jqlang/jq/releases/download/jq-$version/jq-windows-amd64.exe'
        Hash          = 'a' * 64
        Extension     = '.exe'
        ExtractDir    = $null
        DetectedBin   = $null
    }
}
$mExe = Build-ScoopManifest -AppName 'jq' -Version '1.8.1' -RepoUrl 'https://github.com/jqlang/jq' -Description 'JSON processor' -Homepage 'https://jqlang.org' -License 'MIT' -ArchEntries $exeArch
Assert-Equal $mExe.architecture['64bit'].url 'https://github.com/jqlang/jq/releases/download/jq-1.8.1/jq-windows-amd64.exe#/jq.exe' 'Standalone exe appends #/<app>.exe'
Assert-Equal $mExe.autoupdate.architecture['64bit'].url 'https://github.com/jqlang/jq/releases/download/jq-$version/jq-windows-amd64.exe#/jq.exe' 'Autoupdate standalone exe appends #/<app>.exe'
Assert-Equal $mExe.bin 'jq.exe' 'Standalone exe sets bin to <app>.exe'
Assert-Equal $mExe.checkver.github 'https://github.com/jqlang/jq' 'Custom homepage uses checkver.github object'

# 7. Build-ScoopManifest (zip with extract_dir + GitHub homepage)
$zipArch = [ordered]@{
    '64bit' = [pscustomobject]@{
        Url           = 'https://github.com/o/demo/releases/download/v1.0.0/demo-1.0.0-win64.zip'
        AutoupdateUrl = 'https://github.com/o/demo/releases/download/v$version/demo-$version-win64.zip'
        Hash          = 'b' * 64
        Extension     = '.zip'
        ExtractDir    = 'demo-1.0.0'
        DetectedBin   = 'demo.exe'
    }
}
$mZip = Build-ScoopManifest -AppName 'demo' -Version '1.0.0' -RepoUrl 'https://github.com/o/demo' -Description 'Demo' -Homepage '' -License 'NOASSERTION' -ArchEntries $zipArch
Assert-Equal $mZip.checkver 'github' 'GitHub homepage uses string checkver'
Assert-True (-not $mZip.Contains('license')) 'NOASSERTION license is omitted'
Assert-Equal $mZip.architecture['64bit'].extract_dir 'demo-1.0.0' 'Include extract_dir on zip arch'
Assert-Equal $mZip.autoupdate.architecture['64bit'].extract_dir 'demo-$version' 'Template extract_dir in autoupdate'

# 8. Start Menu shortcuts generation and -NoShortcut
$mShortcut = Build-ScoopManifest -AppName 'demo' -Version '1.0.0' -RepoUrl 'https://github.com/o/DemoApp' -Description 'Demo' -Homepage '' -License 'MIT' -ArchEntries $zipArch -ShortcutName 'DemoApp'
$parsedShortcut = (Format-ScoopJson -Object $mShortcut) | ConvertFrom-Json
Assert-Equal $parsedShortcut.shortcuts.Count 1 'Emit single shortcuts entry'
Assert-Equal $parsedShortcut.shortcuts[0][0] 'demo.exe' 'Shortcut target matches bin'
Assert-Equal $parsedShortcut.shortcuts[0][1] 'DemoApp' 'Shortcut display name matches ShortcutName'

$mNoShortcut = Build-ScoopManifest -AppName 'demo' -Version '1.0.0' -RepoUrl 'https://github.com/o/DemoApp' -Description 'Demo' -Homepage '' -License 'MIT' -ArchEntries $zipArch -NoShortcut
Assert-True (-not $mNoShortcut.Contains('shortcuts')) 'Omit shortcuts when -NoShortcut is set'

# 9. Persist parameter handling
$mPersistSingle = Build-ScoopManifest -AppName 'demo' -Version '1.0.0' -RepoUrl 'https://github.com/o/DemoApp' -Description 'Demo' -Homepage '' -License 'MIT' -ArchEntries $zipArch -Persist 'data'
$parsedPersistSingle = (Format-ScoopJson -Object $mPersistSingle) | ConvertFrom-Json
Assert-Equal $parsedPersistSingle.persist 'data' 'Single persist value serializes as string'

$mPersistCsv = Build-ScoopManifest -AppName 'demo' -Version '1.0.0' -RepoUrl 'https://github.com/o/DemoApp' -Description 'Demo' -Homepage '' -License 'MIT' -ArchEntries $zipArch -Persist 'data, config.json'
$parsedPersistCsv = (Format-ScoopJson -Object $mPersistCsv) | ConvertFrom-Json
Assert-Equal $parsedPersistCsv.persist.Count 2 'Comma-separated persist serializes as 2-element array'
Assert-Equal $parsedPersistCsv.persist[0] 'data' 'First CSV persist item matches'
Assert-Equal $parsedPersistCsv.persist[1] 'config.json' 'Second CSV persist item matches'

$mPersistArr = Build-ScoopManifest -AppName 'demo' -Version '1.0.0' -RepoUrl 'https://github.com/o/DemoApp' -Description 'Demo' -Homepage '' -License 'MIT' -ArchEntries $zipArch -Persist @('data', 'config.json')
$parsedPersistArr = (Format-ScoopJson -Object $mPersistArr) | ConvertFrom-Json
Assert-Equal $parsedPersistArr.persist.Count 2 'Array persist serializes as 2-element array'
Assert-Equal $parsedPersistArr.persist[0] 'data' 'First array persist item matches'
Assert-Equal $parsedPersistArr.persist[1] 'config.json' 'Second array persist item matches'

$mPersistEmpty = Build-ScoopManifest -AppName 'demo' -Version '1.0.0' -RepoUrl 'https://github.com/o/DemoApp' -Description 'Demo' -Homepage '' -License 'MIT' -ArchEntries $zipArch -Persist '   '
Assert-True (-not $mPersistEmpty.Contains('persist')) 'Whitespace persist is omitted'
Assert-True (-not $mZip.Contains('persist')) 'Omitted persist is not included'

# 10. x86_64 / x86-64 architecture matching and NSIS setup.exe (#/dl.7z)
$waveFlowAssets = @(
    [pscustomobject]@{ name = 'WaveFlow_2.6.0_linux-x86_64.AppImage'; browser_download_url = 'https://example.com/linux' },
    [pscustomobject]@{ name = 'WaveFlow_2.6.0_macos-universal.app.tar.gz'; browser_download_url = 'https://example.com/mac' },
    [pscustomobject]@{ name = 'WaveFlow_2.6.0_windows-x86_64-setup.exe'; browser_download_url = 'https://example.com/setup' },
    [pscustomobject]@{ name = 'WaveFlow_2.6.0_windows-x86_64-setup.exe.sig'; browser_download_url = 'https://example.com/sig' },
    [pscustomobject]@{ name = 'WaveFlow_2.6.0_windows-x86_64.msi'; browser_download_url = 'https://example.com/msi' }
)
$wfSelected = Select-WindowsAssets -Assets $waveFlowAssets
Assert-True ($wfSelected.Contains('64bit')) 'Select x86_64 Windows setup.exe as 64bit'
Assert-Equal $wfSelected['64bit'].Name 'WaveFlow_2.6.0_windows-x86_64-setup.exe' 'Do not drop x86_64 as 32-bit x86'

$x86HyphenAssets = @(
    [pscustomobject]@{ name = 'tool-1.0.0-win-x86-64.zip'; browser_download_url = 'https://example.com/win64' },
    [pscustomobject]@{ name = 'tool-1.0.0-win-x86.zip'; browser_download_url = 'https://example.com/win32' }
)
$x86HyphenSelected = Select-WindowsAssets -Assets $x86HyphenAssets
Assert-Equal $x86HyphenSelected['64bit'].Name 'tool-1.0.0-win-x86-64.zip' 'Accept x86-64 as 64bit'

$nsisArch = [ordered]@{
    '64bit' = [pscustomobject]@{
        Url           = 'https://github.com/InstaZDLL/WaveFlow/releases/download/v2.6.0/WaveFlow_2.6.0_windows-x86_64-setup.exe'
        AutoupdateUrl = 'https://github.com/InstaZDLL/WaveFlow/releases/download/v$version/WaveFlow_$version_windows-x86_64-setup.exe'
        Hash          = 'c' * 64
        Extension     = '.exe'
        ExtractDir    = $null
        DetectedBin   = 'WaveFlow.exe'
        UrlFragment   = '#/dl.7z'
    }
}
$mNsis = Build-ScoopManifest -AppName 'waveflow' -Version '2.6.0' -RepoUrl 'https://github.com/InstaZDLL/WaveFlow' -Description 'WaveFlow' -Homepage '' -License 'MIT' -ArchEntries $nsisArch -ShortcutName 'WaveFlow'
$parsedNsis = (Format-ScoopJson -Object $mNsis) | ConvertFrom-Json
Assert-Equal $parsedNsis.architecture.'64bit'.url 'https://github.com/InstaZDLL/WaveFlow/releases/download/v2.6.0/WaveFlow_2.6.0_windows-x86_64-setup.exe#/dl.7z' 'NSIS setup.exe appends #/dl.7z'
Assert-Equal $parsedNsis.autoupdate.architecture.'64bit'.url 'https://github.com/InstaZDLL/WaveFlow/releases/download/v$version/WaveFlow_$version_windows-x86_64-setup.exe#/dl.7z' 'NSIS autoupdate appends #/dl.7z'
Assert-Equal $parsedNsis.bin 'WaveFlow.exe' 'NSIS manifest uses detected app exe for bin'
Assert-Equal $parsedNsis.shortcuts[0][0] 'WaveFlow.exe' 'NSIS shortcut targets detected app exe'
Assert-Equal $parsedNsis.shortcuts[0][1] 'WaveFlow' 'NSIS shortcut display name matches'

Write-Host ""
Write-Host "Tests completed: $($script:passed) passed, $($script:failed) failed."
if ($script:failed -gt 0) {
    exit 1
}
