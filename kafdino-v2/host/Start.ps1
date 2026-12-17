[CmdletBinding()]
param(
    [ValidateSet("performance", "balanced", "eco")][string]$PowerMode
)

$ErrorActionPreference = "Stop"
$rootPath = Split-Path -Parent $PSScriptRoot
$modulePath = Join-Path $PSScriptRoot "Kafdino.psm1"
Import-Module $modulePath -Force -DisableNameChecking
$launchStatePath = $null
$launchMarkerCreated = $false
$maintenanceLock = $null
$vsCodeIconHelperProcess = $null
$vsCodeIconHelperHandedOff = $false

function Show-StartError {
    param([string]$Message)
    try {
        Add-Type -AssemblyName System.Windows.Forms
        [System.Windows.Forms.MessageBox]::Show(
            $Message,
            "Kafdino Sandbox v2",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        ) | Out-Null
    } catch {}
}

function Test-KfdVsCodeUpdateInProgress {
    $updateMutex = $null
    $acquired = $false
    try {
        $updateMutex = [System.Threading.Mutex]::OpenExisting("vscode-updating")
        try {
            $acquired = $updateMutex.WaitOne(0)
        } catch [System.Threading.AbandonedMutexException] {
            $acquired = $true
        }
        if ($acquired) {
            $updateMutex.ReleaseMutex()
            return $false
        }
        return $true
    } catch [System.Threading.WaitHandleCannotBeOpenedException] {
        return $false
    } finally {
        if ($updateMutex) { $updateMutex.Dispose() }
    }
}

function Wait-KfdVsCodeReady {
    param([int]$TimeoutSeconds = 180)

    if (-not (Test-KfdVsCodeUpdateInProgress)) { return }
    Write-KfdInfo "VS Code 正在更新；完成后会自动继续打开工作区……"
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ([DateTime]::UtcNow -lt $deadline) {
        Start-Sleep -Seconds 1
        if (-not (Test-KfdVsCodeUpdateInProgress)) { return }
    }
    throw "VS Code 更新超过 $TimeoutSeconds 秒仍未完成。请等待更新结束后重新启动工作区。"
}

try {
    $rootPath = Resolve-KfdRoot $rootPath
    $maintenanceLock = Enter-KfdMaintenanceLock -Root $rootPath
    $initializeParameters = @{ Root = $rootPath }
    if ($PowerMode) { $initializeParameters["PowerMode"] = $PowerMode }
    $instance = Initialize-KfdInstallation @initializeParameters
    Set-KfdDockerEnvironment -Root $rootPath

    # A previous attempt may have handed off to VS Code and then timed out
    # without ever creating a container. Remove only that expired marker before
    # a new explicit retry; a fresh marker is written immediately before the
    # VS Code handoff below.
    $launchStatePath = Join-Path $rootPath ".local\state\workspace-launch.json"
    if (Test-Path -LiteralPath $launchStatePath -PathType Leaf) {
        $removeExpiredMarker = $false
        try {
            $existingLaunch = Get-Content -LiteralPath $launchStatePath -Raw -Encoding UTF8 | ConvertFrom-Json
            $existingStartedAt = [DateTime]::Parse([string]$existingLaunch.startedAt).ToUniversalTime()
            $removeExpiredMarker = (([DateTime]::UtcNow - $existingStartedAt).TotalSeconds -ge 3600)
        } catch {
            $removeExpiredMarker = $true
        }
        if ($removeExpiredMarker) {
            Remove-Item -LiteralPath $launchStatePath -Force -ErrorAction SilentlyContinue
        }
    }

    $dockerCommand = Get-Command docker -ErrorAction SilentlyContinue
    if (-not $dockerCommand) {
        throw "未找到 Docker。请先安装 Docker Desktop。"
    }

    $dockerPath = [string]$dockerCommand.Source
    if ([string]::IsNullOrWhiteSpace($dockerPath)) { $dockerPath = [string]$dockerCommand.Path }
    $dockerInfoResult = Invoke-KfdProcessWithTimeout `
        -FilePath $dockerPath `
        -Arguments @("info") `
        -TimeoutMilliseconds 5000
    $dockerReady = (-not $dockerInfoResult.TimedOut -and $dockerInfoResult.ExitCode -eq 0)
    if (-not $dockerReady) {
        $dockerDesktop = Join-Path $env:ProgramFiles "Docker\Docker\Docker Desktop.exe"
        if (-not (Test-Path -LiteralPath $dockerDesktop)) {
            throw "Docker Desktop 未运行，且找不到安装程序。"
        }
        Write-KfdInfo "正在启动 Docker Desktop……"
        Start-Process -FilePath $dockerDesktop -WindowStyle Hidden | Out-Null
        $deadline = [DateTime]::UtcNow.AddSeconds(180)
        $ready = $false
        do {
            Start-Sleep -Seconds 2
            $dockerInfoResult = Invoke-KfdProcessWithTimeout `
                -FilePath $dockerPath `
                -Arguments @("info") `
                -TimeoutMilliseconds 5000
            $ready = (-not $dockerInfoResult.TimedOut -and $dockerInfoResult.ExitCode -eq 0)
        } while (-not $ready -and [DateTime]::UtcNow -lt $deadline)
        if (-not $ready) {
            throw "Docker Desktop 在 3 分钟内没有准备好。"
        }
    }

    $removedContainers = Remove-KfdStaleContainers -Root $rootPath
    if ($removedContainers -gt 0) {
        Write-KfdInfo "已移除 $removedContainers 个过期容器；工作区和登录状态卷均已保留。"
    }
    $powerSettings = Get-KfdPowerModeSettings -PowerMode ([string]$instance.powerMode)
    $updatedExistingContainer = Set-KfdContainerPowerMode -Root $rootPath
    if ($updatedExistingContainer) {
        Write-KfdInfo "已将现有容器切换为$($powerSettings.DisplayName)档（$($powerSettings.Cpu) CPU / $($powerSettings.Memory) 内存）。"
    } else {
        Write-KfdInfo "将以$($powerSettings.DisplayName)档创建容器（$($powerSettings.Cpu) CPU / $($powerSettings.Memory) 内存）。"
    }

    $null = Start-KfdListener -Root $rootPath
    $null = Start-KfdNoSshAgent -Root $rootPath

    $codeExe = Get-KfdCodeExecutable
    if (-not $codeExe) {
        throw "未找到 VS Code。请安装 VS Code 后重试。"
    }

    Wait-KfdVsCodeReady
    $null = Ensure-KfdVsCodeHostExtensions -Root $rootPath
    $userDataPath = Get-KfdVsCodeUserDataPath -Root $rootPath
    $extensionsPath = Get-KfdVsCodeExtensionsPath -Root $rootPath
    $hostCodexHome = Get-KfdHostCodexHomePath -Root $rootPath
    $env:DOCKER_CONFIG = Join-Path $rootPath ".local\docker-config"
    $env:CODEX_HOME = $hostCodexHome
    $env:VSCODE_EXTENSIONS = $extensionsPath

    # Defense in depth: the local VS Code process receives neither the normal
    # host Codex home nor common API-token environment variables. openai.chatgpt
    # is not installed locally and is forced to the remote workspace host.
    foreach ($credentialName in @(
        "OPENAI_API_KEY",
        "CODEX_API_KEY",
        "ANTHROPIC_API_KEY"
    )) {
        [Environment]::SetEnvironmentVariable($credentialName, $null, "Process")
    }

    # A real agent-protocol endpoint that always reports zero identities keeps
    # Dev Containers from falling back to the host OpenSSH agent without
    # producing a misleading connection-failure notification.
    $env:SSH_AUTH_SOCK = "\\.\pipe\kafdino-no-ssh-agent-$($instance.shortId)"
    $env:GPG_AGENT_INFO = ""
    $env:GIT_ASKPASS = ""
    $env:SSH_ASKPASS = ""

    # Port 1455 is used by browser-based ChatGPT sign-in. A busy callback port
    # must not prevent Dev Containers from creating or opening the workspace:
    # existing sessions do not need it, and device-code login does not bind a
    # local callback. Keep the fixed port for the normal IDE flow, but downgrade
    # a host conflict to a compatibility warning.
    $codexCallbackListeners = @(Get-NetTCPConnection `
        -LocalPort 1455 `
        -State Listen `
        -ErrorAction SilentlyContinue)
    if ($codexCallbackListeners.Count -gt 0) {
        $ownerDescriptions = @($codexCallbackListeners |
            Select-Object -ExpandProperty OwningProcess -Unique |
            ForEach-Object {
                $process = Get-Process -Id $_ -ErrorAction SilentlyContinue
                if ($process) {
                    "$($process.ProcessName) (PID $($process.Id))"
                } else {
                    "PID $_"
                }
            })
        $portMessage = (
            "登录回调端口 1455 正被 {0} 占用；工作区仍会正常创建或打开。" +
            "若容器内尚未登录，请在 VS Code 终端运行 codex login --device-auth；" +
            "也可以关闭占用端口的程序后再从 Codex 侧边栏登录。"
        ) -f ($ownerDescriptions -join "、")
        Write-KfdWarn $portMessage
    }

    $workspaceBytes = [System.Text.Encoding]::UTF8.GetBytes($rootPath)
    $workspaceHex = -join ($workspaceBytes | ForEach-Object { $_.ToString("x2") })
    $folderUri = "vscode-remote://dev-container+$workspaceHex/workspace"

    # The extension checks above can overlap with an update beginning in another
    # VS Code instance, so close the race immediately before creating the window.
    Wait-KfdVsCodeReady

    $launchStatePath = Join-Path $rootPath ".local\state\workspace-launch.json"
    $launchState = [ordered]@{
        schemaVersion = 1
        instanceId = [string]$instance.instanceId
        startedAt = [DateTime]::UtcNow.ToString("o")
        requestedAction = "open-dev-container"
    }
    Write-KfdAtomicText -Path $launchStatePath -Content (($launchState | ConvertTo-Json -Depth 3) + "`n")
    $launchMarkerCreated = $true

    Write-KfdInfo "正在打开 $($instance.displayName)……"
    $vsCodeIconHelperPath = Join-Path $rootPath "assets\kafdino-vscode-window-icon.exe"
    $vsCodeIconPath = Join-Path $rootPath "assets\kafdino-vscode-icon.ico"
    if (-not (Test-Path -LiteralPath $vsCodeIconHelperPath -PathType Leaf) -or
        -not (Test-Path -LiteralPath $vsCodeIconPath -PathType Leaf)) {
        throw "缺少 Kafdino VS Code 运行时图标资源。"
    }
    $vsCodeIconHelperProcess = Start-Process -FilePath $vsCodeIconHelperPath -ArgumentList @(
        "--user-data-dir", "`"$userDataPath`"",
        "--code-exe", "`"$codeExe`"",
        "--icon", "`"$vsCodeIconPath`"",
        "--app-id", "Kafdino.Sandbox.v2.VSCode.$($instance.shortId)",
        "--startup-timeout-ms", "120000"
    ) -WindowStyle Hidden -PassThru
    $codeProcess = Start-Process -FilePath $codeExe -ArgumentList @(
        "--user-data-dir", "`"$userDataPath`"",
        "--extensions-dir", "`"$extensionsPath`"",
        "--new-window",
        "--folder-uri", $folderUri
    ) -PassThru
    try {
        if ($codeProcess.WaitForExit(2000) -and $codeProcess.ExitCode -ne 0) {
            throw "VS Code 启动进程立即退出，退出码为 $($codeProcess.ExitCode)。"
        }
    } finally {
        $codeProcess.Dispose()
    }
    $vsCodeIconHelperHandedOff = $true
    Write-KfdInfo "VS Code 已接管工作区准备任务；首次构建期间控制面板会持续显示状态。"
    exit 0
} catch {
    $startError = $_
    if ($launchMarkerCreated -and $launchStatePath -and (Test-Path -LiteralPath $launchStatePath)) {
        Remove-Item -LiteralPath $launchStatePath -Force -ErrorAction SilentlyContinue
    }
    $message = "启动失败：$($startError.Exception.Message)`n`n请打开 Panel.vbs 的检查与维护，或运行 maintenance\Doctor.cmd。"
    try {
        $errorLogPath = Join-Path $rootPath ".local\logs\start-last-error.log"
        $errorLog = @(
            [DateTime]::UtcNow.ToString("o"),
            $startError.Exception.ToString(),
            $startError.InvocationInfo.PositionMessage,
            $startError.ScriptStackTrace
        ) -join "`r`n"
        Write-KfdAtomicText -Path $errorLogPath -Content ($errorLog + "`r`n")
        $message += "`n`n错误详情：$errorLogPath"
    } catch {
        # Failure to save diagnostics must not obscure the startup failure.
    }
    Write-Host $message -ForegroundColor Red
    Show-StartError $message
    exit 1
} finally {
    if ($vsCodeIconHelperProcess) {
        if (-not $vsCodeIconHelperHandedOff) {
            try {
                if (-not $vsCodeIconHelperProcess.HasExited) {
                    $vsCodeIconHelperProcess.Kill()
                }
            } catch {}
        }
        $vsCodeIconHelperProcess.Dispose()
    }
    Exit-KfdMaintenanceLock -Lock $maintenanceLock
}
