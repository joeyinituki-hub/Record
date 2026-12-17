[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"
$rootPath = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $PSScriptRoot "Kafdino.psm1") -Force -DisableNameChecking
$maintenanceLock = $null

try {
    $rootPath = Resolve-KfdRoot $rootPath
    $maintenanceLock = Enter-KfdMaintenanceLock -Root $rootPath
    $null = Initialize-KfdInstallation -Root $rootPath
    $null = Ensure-KfdToken -Root $rootPath -Rotate
    $null = Start-KfdListener -Root $rootPath
    Send-KfdTestNotification -Root $rootPath -Message "通知 token 已自动轮换；点击可切换到对应 VS Code 窗口"
    Write-KfdOk "token 已轮换。容器和监听器会在下一次通知时自动读取新值。"
    Write-KfdOk "无需修改 Claude/Codex 配置，也无需重建容器。"
    exit 0
} catch {
    Write-Host "token 轮换失败：$($_.Exception.Message)" -ForegroundColor Red
    exit 1
} finally {
    Exit-KfdMaintenanceLock -Lock $maintenanceLock
}
