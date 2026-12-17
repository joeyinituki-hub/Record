[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"
$rootPath = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $PSScriptRoot "Kafdino.psm1") -Force -DisableNameChecking
$maintenanceLock = $null

try {
    $rootPath = Resolve-KfdRoot $rootPath
    $maintenanceLock = Enter-KfdMaintenanceLock -Root $rootPath
    Write-Host "正在执行安全修复；不会删除工作区、登录状态或 Docker 卷。" -ForegroundColor Cyan
    $instance = Initialize-KfdInstallation -Root $rootPath -RefreshCertificates
    $null = Ensure-KfdVsCodeHostExtensions -Root $rootPath
    $null = Start-KfdListener -Root $rootPath
    Set-KfdDockerEnvironment -Root $rootPath
    $removedContainers = 0
    if (Get-Command docker -ErrorAction SilentlyContinue) {
        $dockerInfoResult = Invoke-KfdDockerWithTimeout -Arguments @("info") -TimeoutMilliseconds 5000
        if (-not $dockerInfoResult.TimedOut -and $dockerInfoResult.ExitCode -eq 0) {
            $removedContainers = Remove-KfdStaleContainers -Root $rootPath
        } else {
            Write-KfdWarn "Docker Desktop 当前不可用；Panel.vbs 或 maintenance\Start.cmd 会在 Docker 启动后再次检查旧容器。"
        }
    } else {
        Write-KfdWarn "未找到 Docker；Panel.vbs 或 maintenance\Start.cmd 会在 Docker 可用后再次检查旧容器。"
    }
    Write-KfdOk "已重新生成容器配置、凭据隔离设置和专属扩展目录；容器仅信任 Debian CA。"
    Write-KfdOk "宿主侧不再加载 Codex 扩展；Codex 扩展只在容器内安装和运行。"
    if ($removedContainers -gt 0) {
        Write-KfdOk "已移除 $removedContainers 个过期容器本体；workspace/home 数据卷完整保留。"
    }
    Write-KfdOk "通知服务正常。"
    Write-Host ""
    Write-Host "请关闭旧的 v2 VS Code 窗口，再打开 Panel.vbs；需要时会自动重建，无需手工执行 Rebuild Container。" -ForegroundColor Yellow
    exit 0
} catch {
    Write-Host "修复失败：$($_.Exception.Message)" -ForegroundColor Red
    exit 1
} finally {
    Exit-KfdMaintenanceLock -Lock $maintenanceLock
}
