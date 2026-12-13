$scoopHome = if ($env:SCOOP) { $env:SCOOP } else { Join-Path $HOME 'scoop' }
$target = Join-Path $scoopHome 'apps\scoop\current\bin\checkhashes.ps1'
if (-not (Test-Path $target)) {
    throw "Scoop checkhashes.ps1 not found at '$target'. Install Scoop or set `$env:SCOOP."
}
& $target -Dir (Join-Path (Split-Path $PSScriptRoot -Parent) 'bucket') @args
