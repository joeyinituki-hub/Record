[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$PackageDirectory)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$dest = Join-Path $root 'attaches'
$packages = @{
    'codex-switch-0.1.2.vsix' = '128B78BD62000560919420342B727A4FDE74ADEB995A366849BD048B5C1F9473'
    'still-current-theme-0.2.1.vsix' = '1FD0D080E3E52628EBC9E6F1EC14DDA7152AD5B00C8F69B77933622F7AEDD1F9'
}
foreach ($name in $packages.Keys) {
    $source = Join-Path $PackageDirectory $name
    if ((Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -ne $packages[$name]) {
        throw "Package verification failed for $name"
    }
}
[void][IO.Directory]::CreateDirectory($dest)
foreach ($name in $packages.Keys) {
    $target = Join-Path $dest $name
    if (-not (Test-Path -LiteralPath $target)) {
        Copy-Item -LiteralPath (Join-Path $PackageDirectory $name) -Destination $target
    }
    if ((Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash -ne $packages[$name]) {
        throw "Unexpected local package at $target"
    }
}
$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$icon = Join-Path $root 'assets\kafdino-vscode-window-icon.exe'
$source = Join-Path $root 'host\VsCodeWindowIcon.cs'
& $csc /nologo /target:winexe /reference:System.Management.dll "/out:$icon" $source
if ($LASTEXITCODE -ne 0) { throw 'Icon helper compilation failed' }
Write-Host 'Dependencies verified and icon helper built.'
