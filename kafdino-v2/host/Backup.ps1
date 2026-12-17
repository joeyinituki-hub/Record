[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"
$rootPath = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $PSScriptRoot "Kafdino.psm1") -Force -DisableNameChecking
. (Join-Path $PSScriptRoot "BackupCore.ps1")
$maintenanceLock = $null

try {
    $rootPath = Resolve-KfdRoot $rootPath
    $maintenanceLock = Enter-KfdMaintenanceLock -Root $rootPath
    $backup = Invoke-KfdBackup -Root $rootPath -Purpose "manual"
    Write-KfdOk "备份完成并通过完整性检查：$($backup.Directory)"
    Write-KfdWarn "home.tgz 含容器内登录凭据；不要上传或分享。"
    exit 0
} catch {
    Write-Host "备份失败：$($_.Exception.Message)" -ForegroundColor Red
    exit 1
} finally {
    Exit-KfdMaintenanceLock -Lock $maintenanceLock
}
