[CmdletBinding()]
param(
    [ValidateSet("standard", "extended")][string]$Profile,
    [ValidateSet("official", "china")][string]$Mirror,
    [ValidateSet("performance", "balanced", "eco")][string]$PowerMode,
    [ValidateSet("enabled", "disabled")][string]$BundledExtensions,
    [ValidateSet("enabled", "disabled")][string]$ReadableVsCodeSettings,
    [ValidateSet("enabled", "disabled")][string]$OpenVsCodeOnPanelLaunch,
    [switch]$NoShortcut,
    [switch]$NoListener,
    [switch]$RefreshCertificates
)

$ErrorActionPreference = "Stop"
$rootPath = Split-Path -Parent $PSScriptRoot
$modulePath = Join-Path $PSScriptRoot "Kafdino.psm1"
Import-Module $modulePath -Force -DisableNameChecking
$maintenanceLock = $null

try {
    $rootPath = Resolve-KfdRoot $rootPath
    $maintenanceLock = Enter-KfdMaintenanceLock -Root $rootPath
    Write-Host ""
    Write-Host "Kafdino Sandbox v2 初始化" -ForegroundColor White
    Write-Host "项目位置：$rootPath"
    Write-Host ""

    $initializeParameters = @{
        Root = $rootPath
        RefreshCertificates = $RefreshCertificates
    }
    if ($Profile) { $initializeParameters["Profile"] = $Profile }
    if ($Mirror) { $initializeParameters["Mirror"] = $Mirror }
    if ($PowerMode) { $initializeParameters["PowerMode"] = $PowerMode }
    if ($BundledExtensions) { $initializeParameters["BundledExtensions"] = $BundledExtensions }
    if ($ReadableVsCodeSettings) { $initializeParameters["ReadableVsCodeSettings"] = $ReadableVsCodeSettings }
    if ($OpenVsCodeOnPanelLaunch) { $initializeParameters["OpenVsCodeOnPanelLaunch"] = $OpenVsCodeOnPanelLaunch }
    $instance = Initialize-KfdInstallation @initializeParameters

    Write-KfdOk "实例已就绪：$($instance.displayName)"
    $powerSettings = Get-KfdPowerModeSettings -PowerMode ([string]$instance.powerMode)
    Write-KfdInfo "工具档：$($instance.profile)；运行档位：$($powerSettings.DisplayName)（$($powerSettings.Cpu) CPU / $($powerSettings.Memory) 内存）；下载源：$($instance.mirror)"
    Write-KfdInfo "工作区卷：$($instance.volumes.workspace)"
    Write-KfdInfo "工具状态卷：$($instance.volumes.home)"

    $codeCli = Get-KfdCodeCli
    if (-not $codeCli) {
        Write-KfdWarn "未找到 VS Code。安装后重新打开 Panel.vbs，或运行 maintenance\Setup.cmd。"
    } else {
        $null = Ensure-KfdVsCodeHostExtensions -Root $rootPath
        $extensionSummary = if ([bool]$instance.installBundledExtensions) {
            "Dev Containers 与附带的静潮主题已安装；Codex 和 CodexSwitch 将在容器侧运行。"
        } elseif ([bool]$instance.codexSwitchRequired) {
            "仅保留 Dev Containers；当前新卷仍会安装 CodexSwitch，Codex 也将在容器侧运行。"
        } else {
            "仅保留 Dev Containers；Codex 将安装在容器侧。"
        }
        Write-KfdOk "VS Code 本地扩展已隔离：$extensionSummary"
    }

    if (-not $NoListener) {
        $null = Start-KfdListener -Root $rootPath
        Write-KfdOk "点击通知服务已启动（仅监听本机）。"
    }

    if (-not $NoShortcut) {
        $desktopShortcutPath = New-KfdDesktopShortcut -Root $rootPath
        $startMenuShortcutPath = New-KfdStartMenuShortcut -Root $rootPath
        Write-KfdOk "桌面快捷方式已创建：$desktopShortcutPath"
        Write-KfdOk "开始菜单快捷方式已创建：$startMenuShortcutPath"
    }

    $dockerCommand = Get-Command docker -ErrorAction SilentlyContinue
    if ($dockerCommand) {
        Write-KfdOk "Docker 命令可用。"
    } else {
        Write-KfdWarn "尚未找到 Docker Desktop；安装后可直接打开 Panel.vbs，或运行 maintenance\Start.cmd。"
    }

    Write-Host ""
    Write-Host "初始化完成。日常使用只需打开 Panel.vbs。" -ForegroundColor Green
    Write-Host "首次构建会下载镜像和 Chromium，依网络情况通常需要 5-30 分钟；之后会使用缓存。"
    Write-Host "进入容器后分别运行：claude、codex login、gh auth login。"
    Write-Host ""
    Write-Host "如官方源下载困难：maintenance\Setup.cmd -Mirror china" -ForegroundColor DarkGray
    Write-Host "如需 QEMU/LaTeX：maintenance\Setup.cmd -Profile extended" -ForegroundColor DarkGray
    Write-Host "启动时切换档位：maintenance\Start.cmd -PowerMode performance|balanced|eco" -ForegroundColor DarkGray
    exit 0
} catch {
    Write-Host ""
    Write-Host "初始化失败：$($_.Exception.Message)" -ForegroundColor Red
    Write-Host "可打开 Panel.vbs 的检查与维护，或运行 maintenance\Doctor.cmd 获取更详细的结果。" -ForegroundColor Yellow
    exit 1
} finally {
    Exit-KfdMaintenanceLock -Lock $maintenanceLock
}
