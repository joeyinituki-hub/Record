[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Root
)

$ErrorActionPreference = "Stop"
$modulePath = Join-Path $PSScriptRoot "Kafdino.psm1"
Import-Module $modulePath -Force -DisableNameChecking
$maintenanceLock = $null

try {
    $rootPath = Resolve-KfdRoot $Root
    $maintenanceLock = Enter-KfdMaintenanceLock -Root $rootPath -TimeoutMilliseconds 10000
    $null = Initialize-KfdInstallation -Root $rootPath
    $null = Start-KfdListener -Root $rootPath
    exit 0
} catch {
    $logDirectory = Join-Path $Root ".local\logs"
    try {
        New-Item -ItemType Directory -Path $logDirectory -Force | Out-Null
        "$(Get-Date -Format o) Initialize failed: $($_.Exception.Message)" |
            Add-Content -LiteralPath (Join-Path $logDirectory "initialize.log") -Encoding UTF8
    } catch {}
    Write-Error $_.Exception.Message
    exit 1
} finally {
    Exit-KfdMaintenanceLock -Lock $maintenanceLock
}
