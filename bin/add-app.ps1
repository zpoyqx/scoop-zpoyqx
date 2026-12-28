param(
    [Parameter(Position = 0)]
    [string]$RepoUrl,
    [string]$Name,
    [string]$AssetPattern,
    [string]$Bin,
    [string[]]$Persist,
    [string]$ShortcutName,
    [switch]$NoShortcut,
    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Parse-GitHubRepoUrl {
    <#
    .SYNOPSIS
        Parse a GitHub URL or owner/repo shorthand into Owner, Repo, and RepoUrl.
    #>
    param(
        [Parameter(Mandatory)]
        [string]$InputUrl
    )

    $trimmed = $InputUrl.Trim()
    if ([string]::IsNullOrWhiteSpace($trimmed)) {
        throw "GitHub URL cannot be empty."
    }

    if ($trimmed -match '^(?:https?://)?github\.com/([^/]+)/([^/?#]+?)(?:\.git)?(?:/.*)?(?:[?#].*)?$') {
        $owner = $Matches[1]
        $repo = $Matches[2]
    }
    elseif ($trimmed -match '^([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+?)(?:\.git)?$') {
        $owner = $Matches[1]
        $repo = $Matches[2]
    }
    else {
        throw "Invalid GitHub repository URL or shorthand: '$InputUrl'. Expected https://github.com/<owner>/<repo> or <owner>/<repo>."
    }

    if ($owner -notmatch '^[A-Za-z0-9._-]+$' -or $repo -notmatch '^[A-Za-z0-9._-]+$') {
        throw "Invalid GitHub owner or repository name parsed from '$InputUrl'."
    }

    return [pscustomobject]@{
        Owner   = $owner
        Repo    = $repo
        RepoUrl = "https://github.com/$owner/$repo"
    }
}

function Parse-ReleaseVersion {
    <#
    .SYNOPSIS
        Extract a Scoop-compatible version string and tag prefix from a release tag.
    #>
    param(
        [Parameter(Mandatory)]
        [string]$TagName
    )

    $trimmed = $TagName.Trim()
    if ($trimmed -match '^(?<prefix>.*?)(?<version>\d+(?:\.\d+)+(?:[-+][A-Za-z0-9.-]+)?)$') {
        return [pscustomobject]@{
            Version   = $Matches['version']
            TagPrefix = $Matches['prefix']
        }
    }

    if ($trimmed -match '^(?<prefix>v?)(?<version>.+)$') {
        return [pscustomobject]@{
            Version   = $Matches['version']
            TagPrefix = $Matches['prefix']
        }
    }

    throw "Could not parse version from release tag '$TagName'."
}

function Get-AssetExtension {
    param([string]$FileName)

    $lower = $FileName.ToLowerInvariant()
    foreach ($ext in @('.tar.gz', '.tgz', '.zip', '.7z', '.exe')) {
        if ($lower.EndsWith($ext)) {
            return $ext
        }
    }
    return ''
}

function Get-AssetScore {
    param(
        [string]$FileName,
        [string]$Extension,
        [string]$Arch
    )

    $lower = $FileName.ToLowerInvariant()
    $score = switch ($Extension) {
        '.zip'    { 40 }
        '.7z'     { 30 }
        '.exe'    { 20 }
        '.tar.gz' { 10 }
        '.tgz'    { 10 }
        default   { 0 }
    }

    if ($lower -match '(?:^|[^a-z0-9])(win|windows|win64|msvc)(?:[^a-z0-9]|$)') {
        $score += 25
    }
    if ($Arch -eq '64bit' -and $lower -match '(?:^|[^a-z0-9])(x86_64|x86-64|x64|amd64|win64)(?:[^a-z0-9]|$)') {
        $score += 20
    }
    if ($lower -match '(?:^|[^a-z0-9])portable(?:[^a-z0-9]|$)') {
        $score += 15
    }
    if ($lower -match '(?:^|[^a-z0-9])(setup|installer|install|nsis|inno|msi)(?:[^a-z0-9]|$)') {
        $score -= 100
    }
    if ($lower -match '(?:^|[^a-z0-9])(symbols|debug|pdb)(?:[^a-z0-9]|$)') {
        $score -= 50
    }

    return $score
}

function Select-WindowsAssets {
    <#
    .SYNOPSIS
        Filter release assets for Windows 64bit and arm64 portable archives or standalone exes.
    #>
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Assets,
        [string]$AssetPattern
    )

    if (-not $Assets -or $Assets.Count -eq 0) {
        throw "No release assets found."
    }

    $candidates = @()
    foreach ($asset in $Assets) {
        $name = [string]$asset.name
        $lower = $name.ToLowerInvariant()

        if ($lower -match '\.(sha\d+|md5|sig|asc|minisig|blockmap)$') {
            continue
        }

        $ext = Get-AssetExtension -FileName $name
        if (-not $ext) {
            continue
        }

        if ($AssetPattern) {
            if ($name -notmatch $AssetPattern) {
                continue
            }
        }
        elseif ($lower -match '(?:^|[^a-z0-9])(linux|darwin|macos|osx|freebsd|netbsd|openbsd|android|ios|source)(?:[^a-z0-9]|$)') {
            continue
        }

        $arch = $null
        if ($lower -match '(?:^|[^a-z0-9])(arm64|aarch64)(?:[^a-z0-9]|$)') {
            $arch = 'arm64'
        }
        elseif ($lower -match '(?:^|[^a-z0-9])(x86_64|x86-64|x64|amd64|win64)(?:[^a-z0-9]|$)') {
            $arch = '64bit'
        }
        elseif ($lower -match '(?:^|[^a-z0-9])(x86|386|i386|i686|win32|ia32|armv7|arm32|arm)(?:[^a-z0-9]|$)') {
            continue
        }
        else {
            $arch = '64bit'
        }

        $candidates += [pscustomobject]@{
            Asset     = $asset
            Name      = $name
            Extension = $ext
            Arch      = $arch
            Score     = Get-AssetScore -FileName $name -Extension $ext -Arch $arch
        }
    }

    if ($candidates.Count -eq 0) {
        $available = ($Assets | ForEach-Object { $_.name }) -join ', '
        throw "No matching Windows assets found. Available assets: $available"
    }

    $selected = [ordered]@{}
    foreach ($archName in @('64bit', 'arm64')) {
        $match = $candidates |
            Where-Object { $_.Arch -eq $archName } |
            Sort-Object -Property @{ Expression = 'Score'; Descending = $true }, @{ Expression = { $_.Name.Length }; Ascending = $true } |
            Select-Object -First 1

        if ($match) {
            $selected[$archName] = $match
        }
    }

    if ($selected.Count -eq 0) {
        $available = ($Assets | ForEach-Object { $_.name }) -join ', '
        throw "No 64bit or arm64 Windows assets found. Available assets: $available"
    }

    return $selected
}

function ConvertTo-AutoupdateUrl {
    <#
    .SYNOPSIS
        Replace release tag and version in an asset URL with Scoop autoupdate placeholders.
    #>
    param(
        [Parameter(Mandatory)]
        [string]$Url,
        [Parameter(Mandatory)]
        [string]$Version,
        [string]$TagName,
        [string]$TagPrefix = ''
    )

    $result = $Url
    if (-not [string]::IsNullOrEmpty($TagName)) {
        $result = $result.Replace($TagName, ($TagPrefix + '$version'))
    }
    if (-not [string]::IsNullOrEmpty($Version)) {
        $result = $result.Replace($Version, '$version')
    }
    return $result
}

function Inspect-ZipArchive {
    <#
    .SYNOPSIS
        Inspect a zip archive without extracting to detect single top-level extract_dir and executable binary.
    #>
    param(
        [Parameter(Mandatory)]
        [string]$ZipPath,
        [Parameter(Mandatory)]
        [string]$AppName
    )

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [System.IO.Compression.ZipFile]::OpenRead($ZipPath)
    try {
        $fileEntries = @($zip.Entries | Where-Object { -not [string]::IsNullOrEmpty($_.Name) })
        if ($fileEntries.Count -eq 0) {
            return [pscustomobject]@{
                ExtractDir = $null
                Bin        = $null
            }
        }

        $topDirs = New-Object System.Collections.Generic.HashSet[string]
        $allUnderSubdir = $true
        foreach ($entry in $fileEntries) {
            $norm = $entry.FullName.Replace('\', '/').TrimStart('/')
            $slashIndex = $norm.IndexOf('/')
            if ($slashIndex -le 0) {
                $allUnderSubdir = $false
                break
            }
            [void]$topDirs.Add($norm.Substring(0, $slashIndex))
        }

        $extractDir = $null
        if ($allUnderSubdir -and $topDirs.Count -eq 1) {
            $extractDir = ($topDirs | Select-Object -First 1)
        }

        $relPaths = @()
        foreach ($entry in $fileEntries) {
            $norm = $entry.FullName.Replace('\', '/').TrimStart('/')
            if ($extractDir -and $norm.StartsWith("$extractDir/")) {
                $norm = $norm.Substring($extractDir.Length + 1)
            }
            $relPaths += $norm
        }

        $exePaths = @($relPaths | Where-Object { $_ -imatch '\.exe$' })
        $detectedBin = $null
        if ($exePaths.Count -gt 0) {
            $expectedExe = "$AppName.exe"
            $exact = $exePaths | Where-Object { [System.IO.Path]::GetFileName($_) -ieq $expectedExe } | Select-Object -First 1
            if ($exact) {
                $detectedBin = $exact
            }
            elseif ($exePaths.Count -eq 1) {
                $detectedBin = $exePaths[0]
            }
        }

        return [pscustomobject]@{
            ExtractDir = $extractDir
            Bin        = $detectedBin
        }
    }
    finally {
        $zip.Dispose()
    }
}

function Inspect-SevenZipArchive {
    <#
    .SYNOPSIS
        Inspect a 7z archive or NSIS installer using 7z CLI to confirm extractability and detect executable binary.
    #>
    param(
        [Parameter(Mandatory)]
        [string]$ArchivePath,
        [Parameter(Mandatory)]
        [string]$AppName
    )

    $sevenZip = Get-Command 7z -ErrorAction SilentlyContinue
    if (-not $sevenZip) {
        return $null
    }

    $output = & $sevenZip.Source l -slt -- $ArchivePath 2>$null
    if ($LASTEXITCODE -ne 0) {
        return $null
    }

    $inEntries = $false
    $exePaths = [System.Collections.Generic.List[string]]::new()
    foreach ($line in $output) {
        if (-not $inEntries) {
            if ($line -eq '----------') {
                $inEntries = $true
            }
            continue
        }
        if ($line -match '^Path = (.+)$') {
            $norm = $Matches[1].Replace('\', '/').TrimStart('/')
            if ($norm -imatch '\.exe$' -and
                $norm -notmatch '(?i)^\$(PLUGINSDIR|R\d+|TEMP)/' -and
                $norm -notmatch '(?i)(^|/)uninst(all)?[^/]*\.exe$') {
                $exePaths.Add($norm)
            }
        }
    }

    $detectedBin = $null
    if ($exePaths.Count -gt 0) {
        $expectedExe = "$AppName.exe"
        $exact = $exePaths | Where-Object { [System.IO.Path]::GetFileName($_) -ieq $expectedExe } | Select-Object -First 1
        if ($exact) {
            $detectedBin = $exact
        }
        elseif ($exePaths.Count -eq 1) {
            $detectedBin = $exePaths[0]
        }
    }

    return [pscustomobject]@{
        IsExtractable = $true
        Bin           = $detectedBin
    }
}

function Resolve-PersistItems {
    param([string[]]$Persist)

    $items = [System.Collections.Generic.List[string]]::new()
    if ($Persist) {
        foreach ($entry in $Persist) {
            if ([string]::IsNullOrWhiteSpace($entry)) {
                continue
            }
            foreach ($part in ($entry -split '[,;\r\n]+')) {
                $trimmed = $part.Trim()
                if ($trimmed) {
                    $items.Add($trimmed)
                }
            }
        }
    }
    return , $items.ToArray()
}

function Build-ScoopManifest {
    <#
    .SYNOPSIS
        Assemble an ordered Scoop manifest hashtable ready for JSON serialization.
    #>
    param(
        [Parameter(Mandatory)]
        [string]$AppName,
        [Parameter(Mandatory)]
        [string]$Version,
        [Parameter(Mandatory)]
        [string]$RepoUrl,
        [string]$Description,
        [string]$Homepage,
        [string]$License,
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$ArchEntries,
        [string]$Bin,
        [string[]]$Persist,
        [string]$ShortcutName,
        [switch]$NoShortcut
    )

    $resolvedHomepage = if (-not [string]::IsNullOrWhiteSpace($Homepage) -and $Homepage.Trim() -match '^https?://') {
        $Homepage.Trim().TrimEnd('/')
    }
    else {
        $RepoUrl.TrimEnd('/')
    }

    $manifest = [ordered]@{
        version = $Version
    }

    if (-not [string]::IsNullOrWhiteSpace($Description)) {
        $manifest['description'] = $Description.Trim()
    }

    $manifest['homepage'] = $resolvedHomepage

    if (-not [string]::IsNullOrWhiteSpace($License) -and $License -ne 'NOASSERTION') {
        $manifest['license'] = $License.Trim()
    }

    $archBlock = [ordered]@{}
    $autoupdateArch = [ordered]@{}
    $isStandaloneExe = $false

    foreach ($archKey in $ArchEntries.Keys) {
        $item = $ArchEntries[$archKey]
        $url = [string]$item.Url
        $autoUrl = [string]$item.AutoupdateUrl

        $fragment = $null
        if ($null -ne $item.PSObject.Properties['UrlFragment']) {
            $fragment = [string]$item.UrlFragment
        }
        elseif ($item.Extension -eq '.exe') {
            $fragment = "#/$AppName.exe"
        }

        if (-not [string]::IsNullOrWhiteSpace($fragment)) {
            if ($item.Extension -eq '.exe' -and $fragment -eq "#/$AppName.exe") {
                $isStandaloneExe = $true
            }
            if (-not $url.EndsWith($fragment)) {
                $url = "$url$fragment"
            }
            if (-not $autoUrl.EndsWith($fragment)) {
                $autoUrl = "$autoUrl$fragment"
            }
        }

        $archObj = [ordered]@{
            url  = $url
            hash = ([string]$item.Hash).ToLowerInvariant()
        }
        if (-not [string]::IsNullOrWhiteSpace($item.ExtractDir)) {
            $archObj['extract_dir'] = $item.ExtractDir
        }
        $archBlock[$archKey] = $archObj

        $autoArchObj = [ordered]@{
            url = $autoUrl
        }
        if (-not [string]::IsNullOrWhiteSpace($item.ExtractDir) -and $item.ExtractDir.Contains($Version)) {
            $autoArchObj['extract_dir'] = $item.ExtractDir.Replace($Version, '$version')
        }
        $autoupdateArch[$archKey] = $autoArchObj
    }

    $manifest['architecture'] = $archBlock

    $resolvedBin = $null
    if (-not [string]::IsNullOrWhiteSpace($Bin)) {
        $resolvedBin = $Bin
    }
    elseif ($isStandaloneExe) {
        $resolvedBin = "$AppName.exe"
    }
    else {
        foreach ($archKey in $ArchEntries.Keys) {
            if (-not [string]::IsNullOrWhiteSpace($ArchEntries[$archKey].DetectedBin)) {
                $resolvedBin = $ArchEntries[$archKey].DetectedBin
                break
            }
        }
    }

    if ($resolvedBin) {
        $manifest['bin'] = $resolvedBin
        if (-not $NoShortcut) {
            $resolvedShortcutName = if (-not [string]::IsNullOrWhiteSpace($ShortcutName)) {
                $ShortcutName.Trim()
            }
            else {
                $AppName
            }
            $manifest['shortcuts'] = [object[]]@(, [string[]]@($resolvedBin, $resolvedShortcutName))
        }
    }

    $persistItems = Resolve-PersistItems -Persist $Persist
    if ($persistItems.Count -eq 1) {
        $manifest['persist'] = $persistItems[0]
    }
    elseif ($persistItems.Count -gt 1) {
        $manifest['persist'] = [string[]]$persistItems
    }

    if ($resolvedHomepage -eq $RepoUrl.TrimEnd('/')) {
        $manifest['checkver'] = 'github'
    }
    else {
        $manifest['checkver'] = [ordered]@{
            github = $RepoUrl.TrimEnd('/')
        }
    }

    $manifest['autoupdate'] = [ordered]@{
        architecture = $autoupdateArch
    }

    return $manifest
}

function Format-ScoopJson {
    param([Parameter(Mandatory)]$Object)

    $raw = $Object | ConvertTo-Json -Depth 10
    $lines = $raw -split "`r?`n" | ForEach-Object {
        if ($_ -match '^(\s+)(.*)$') {
            (' ' * ($Matches[1].Length * 2)) + $Matches[2]
        }
        else {
            $_
        }
    }
    return ($lines -join "`n") + "`n"
}

function Invoke-GitHubApi {
    param(
        [Parameter(Mandatory)]
        [string]$Uri,
        [hashtable]$Headers
    )

    return Invoke-RestMethod -Uri $Uri -Headers $Headers -Method Get
}

function Invoke-AddAppMain {
    param(
        [string]$RepoUrl,
        [string]$Name,
        [string]$AssetPattern,
        [string]$Bin,
        [string[]]$Persist,
        [string]$ShortcutName,
        [switch]$NoShortcut,
        [switch]$Force
    )

    if ([string]::IsNullOrWhiteSpace($RepoUrl)) {
        throw "RepoUrl is required. Usage: pwsh ./bin/add-app.ps1 <GitHub URL>"
    }

    $parsed = Parse-GitHubRepoUrl -InputUrl $RepoUrl
    $appName = if (-not [string]::IsNullOrWhiteSpace($Name)) {
        $Name.Trim().ToLowerInvariant()
    }
    else {
        ($parsed.Repo.ToLowerInvariant() -replace '[^a-z0-9._-]', '-')
    }

    if ($appName -notmatch '^[a-z0-9][a-z0-9._-]*$') {
        throw "Invalid Scoop app name '$appName'. Use lowercase letters, digits, '.', '_', or '-'."
    }

    $repoRoot = Split-Path -Path $PSScriptRoot -Parent
    $bucketDir = Join-Path $repoRoot 'bucket'
    if (-not (Test-Path $bucketDir)) {
        New-Item -ItemType Directory -Path $bucketDir -Force | Out-Null
    }
    $manifestPath = Join-Path $bucketDir "$appName.json"
    if ((Test-Path $manifestPath) -and -not $Force) {
        throw "Manifest already exists at '$manifestPath'. Pass -Force to overwrite."
    }

    $headers = @{
        'User-Agent' = 'scoop-bucket-add-app'
        'Accept'     = 'application/vnd.github+json'
    }
    $token = if ($env:GITHUB_TOKEN) { $env:GITHUB_TOKEN } elseif ($env:GH_TOKEN) { $env:GH_TOKEN } else { $null }
    if (-not [string]::IsNullOrWhiteSpace($token)) {
        $headers['Authorization'] = "Bearer $token"
    }

    $apiBase = "https://api.github.com/repos/$($parsed.Owner)/$($parsed.Repo)"
    Write-Host "Fetching metadata for $($parsed.Owner)/$($parsed.Repo)..."
    $repoInfo = Invoke-GitHubApi -Uri $apiBase -Headers $headers

    $release = $null
    try {
        $release = Invoke-GitHubApi -Uri "$apiBase/releases/latest" -Headers $headers
    }
    catch {
        $statusCode = $_.Exception.Response.StatusCode.value__
        if ($statusCode -eq 404) {
            $releases = Invoke-GitHubApi -Uri "$apiBase/releases?per_page=10" -Headers $headers
            $release = $releases | Where-Object { -not $_.draft -and -not $_.prerelease } | Select-Object -First 1
            if (-not $release) {
                $release = $releases | Where-Object { -not $_.draft } | Select-Object -First 1
            }
        }
        else {
            throw
        }
    }

    if (-not $release) {
        throw "No published GitHub releases found for $($parsed.Owner)/$($parsed.Repo)."
    }

    $verInfo = Parse-ReleaseVersion -TagName $release.tag_name
    $selectedAssets = Select-WindowsAssets -Assets $release.assets -AssetPattern $AssetPattern

    $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ("scoop-add-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tempDir -Force | Out-Null

    $archEntries = [ordered]@{}
    $needsManualBinReview = $false

    try {
        foreach ($archKey in $selectedAssets.Keys) {
            $candidate = $selectedAssets[$archKey]
            $downloadUrl = [string]$candidate.Asset.browser_download_url
            $localFile = Join-Path $tempDir $candidate.Name

            Write-Host "Downloading [$archKey] $($candidate.Name)..."
            Invoke-WebRequest -Uri $downloadUrl -OutFile $localFile -Headers @{ 'User-Agent' = 'scoop-bucket-add-app' }

            $sha256 = (Get-FileHash -Path $localFile -Algorithm SHA256).Hash.ToLowerInvariant()
            $extractDir = $null
            $detectedBin = $null
            $urlFragment = $null
            $isInstallerExe = ($candidate.Extension -eq '.exe') -and ($candidate.Name.ToLowerInvariant() -match '(?:^|[^a-z0-9])(setup|installer|install|nsis)(?:[^a-z0-9]|$)')

            if ($candidate.Extension -eq '.zip') {
                $zipInfo = Inspect-ZipArchive -ZipPath $localFile -AppName $appName
                $extractDir = $zipInfo.ExtractDir
                $detectedBin = $zipInfo.Bin
                if (-not $detectedBin -and [string]::IsNullOrWhiteSpace($Bin)) {
                    $needsManualBinReview = $true
                }
            }
            elseif ($isInstallerExe) {
                $szInfo = Inspect-SevenZipArchive -ArchivePath $localFile -AppName $appName
                if ($szInfo -and $szInfo.IsExtractable) {
                    $urlFragment = '#/dl.7z'
                    $detectedBin = $szInfo.Bin
                    if (-not $detectedBin -and [string]::IsNullOrWhiteSpace($Bin)) {
                        $needsManualBinReview = $true
                    }
                }
                else {
                    Write-Warning "Asset '$($candidate.Name)' appears to be an installer that 7z cannot inspect/extract (e.g. Inno Setup). Please review the generated manifest manually."
                    $urlFragment = "#/$appName.exe"
                }
            }
            elseif ($candidate.Extension -eq '.7z') {
                $szInfo = Inspect-SevenZipArchive -ArchivePath $localFile -AppName $appName
                if ($szInfo) {
                    $detectedBin = $szInfo.Bin
                }
                if (-not $detectedBin -and [string]::IsNullOrWhiteSpace($Bin)) {
                    $needsManualBinReview = $true
                }
            }
            elseif ($candidate.Extension -eq '.exe') {
                $urlFragment = "#/$appName.exe"
            }
            elseif ([string]::IsNullOrWhiteSpace($Bin)) {
                $needsManualBinReview = $true
            }

            $autoUrl = ConvertTo-AutoupdateUrl -Url $downloadUrl -Version $verInfo.Version -TagName $release.tag_name -TagPrefix $verInfo.TagPrefix

            $archEntries[$archKey] = [pscustomobject]@{
                Url           = $downloadUrl
                AutoupdateUrl = $autoUrl
                Hash          = $sha256
                Extension     = $candidate.Extension
                ExtractDir    = $extractDir
                DetectedBin   = $detectedBin
                UrlFragment   = $urlFragment
            }
        }
    }
    finally {
        if (Test-Path $tempDir) {
            Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    $resolvedShortcutName = if (-not [string]::IsNullOrWhiteSpace($ShortcutName)) {
        $ShortcutName.Trim()
    }
    elseif (-not [string]::IsNullOrWhiteSpace($Name)) {
        $Name.Trim()
    }
    else {
        $parsed.Repo
    }

    $licenseId = if ($repoInfo.license -and $repoInfo.license.spdx_id) { [string]$repoInfo.license.spdx_id } else { '' }
    $manifest = Build-ScoopManifest `
        -AppName $appName `
        -Version $verInfo.Version `
        -RepoUrl $parsed.RepoUrl `
        -Description ([string]$repoInfo.description) `
        -Homepage ([string]$repoInfo.homepage) `
        -License $licenseId `
        -ArchEntries $archEntries `
        -Bin $Bin `
        -Persist $Persist `
        -ShortcutName $resolvedShortcutName `
        -NoShortcut:$NoShortcut

    $jsonText = Format-ScoopJson -Object $manifest
    $utf8NoBom = [System.Text.UTF8Encoding]::new($false)
    [System.IO.File]::WriteAllText($manifestPath, $jsonText, $utf8NoBom)

    Write-Host "Generated manifest: $manifestPath (version $($verInfo.Version))"
    if ($needsManualBinReview) {
        Write-Warning "Could not automatically determine a unique executable for 'bin'. Please inspect the archive and add 'bin' in $manifestPath if needed."
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    Invoke-AddAppMain -RepoUrl $RepoUrl -Name $Name -AssetPattern $AssetPattern -Bin $Bin -Persist $Persist -ShortcutName $ShortcutName -NoShortcut:$NoShortcut -Force:$Force
}
