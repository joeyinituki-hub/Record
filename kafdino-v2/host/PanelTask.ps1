[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet(
        "Snapshot", "Setup", "Start", "Doctor", "DoctorAndAutoRepair", "AutoMaintain",
        "Repair", "RepairAndRecheck", "Backup", "Restore", "FreshWorkspace", "RotateToken",
        "NetworkStatus", "NetworkSubscribe", "NetworkUpdate", "NetworkAuto", "NetworkSwitch",
        "NetworkEnable", "NetworkDisable", "NetworkTest", "NetworkRemoveSubscription", "NetworkDownloadTest"
    )]
    [string]$Action,
    [ValidateSet("standard", "extended")][string]$Profile = "standard",
    [ValidateSet("official", "china")][string]$Mirror = "official",
    [ValidateSet("performance", "balanced", "eco")][string]$PowerMode,
    [ValidateSet("enabled", "disabled")][string]$BundledExtensions,
    [ValidateSet("enabled", "disabled")][string]$ReadableVsCodeSettings,
    [ValidateSet("enabled", "disabled")][string]$OpenVsCodeOnPanelLaunch,
    [string]$BackupDirectory,
    [string]$NetworkName,
    [ValidateSet("default", "v2rayn")][string]$NetworkClientProfile,
    [string]$NetworkId,
    [switch]$NoShortcut,
    [switch]$NoListener
)

$ErrorActionPreference = "Stop"
[Console]::InputEncoding = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
$rootPath = Split-Path -Parent $PSScriptRoot
$modulePath = Join-Path $PSScriptRoot "Kafdino.psm1"
Import-Module $modulePath -Force -DisableNameChecking

function Get-PanelContainerId {
    param([switch]$IncludeStopped)

    $instance = Get-KfdInstance -Root $rootPath
    if ($null -eq $instance) {
        throw "尚未完成初始化。请先在《环境设置》中保存设置。"
    }
    Set-KfdDockerEnvironment -Root $rootPath
    $dockerCommand = Get-Command docker -ErrorAction SilentlyContinue
    if (-not $dockerCommand) {
        throw "Docker CLI 尚未安装。"
    }
    $dockerPath = [string]$dockerCommand.Source
    if ([string]::IsNullOrWhiteSpace($dockerPath)) { $dockerPath = [string]$dockerCommand.Path }
    $dockerReady = Invoke-PanelDockerWithTimeout `
        -FilePath $dockerPath `
        -Arguments @("info") `
        -TimeoutMilliseconds 5000
    if ($dockerReady.TimedOut -or $dockerReady.ExitCode -ne 0) {
        throw "Docker Desktop 尚未运行。"
    }
    $dockerArguments = @("ps")
    if ($IncludeStopped) { $dockerArguments += "-a" }
    $dockerArguments += @(
        "--filter", "label=kafdino.instance=$($instance.instanceId)",
        "--format", "{{.ID}}"
    )
    $containerResult = Invoke-PanelDockerWithTimeout `
        -FilePath $dockerPath `
        -Arguments $dockerArguments `
        -TimeoutMilliseconds 5000
    if ($containerResult.TimedOut -or $containerResult.ExitCode -ne 0) {
        throw "Docker Desktop 当前无响应。请恢复 Docker 后重试。"
    }
    $containerId = @(
        ([string]$containerResult.Output -split "`r?`n") |
            Where-Object { $_.Trim() } |
            Select-Object -First 1
    )
    if ($containerId.Count -eq 0) {
        throw "工作区容器尚未运行。请先选择《启动工作区》，等待 VS Code 打开后再试。"
    }
    return [string]$containerId[0]
}

function Invoke-PanelNetwork {
    param(
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [switch]$ReadStandardInput
    )

    if ($NetworkId -and $NetworkId -notmatch "^[a-zA-Z0-9_.:-]{1,160}$") {
        throw "网络项目标识无效。请刷新状态后重试。"
    }
    $containerId = Get-PanelContainerId
    if ($Arguments[0] -in @("subscribe", "update", "test-download")) {
        $capabilities = Invoke-PanelNetworkJson -ContainerId $containerId -Arguments @("status")
        if (-not $capabilities.subscriptionDownload) {
            throw "容器网络程序需要更新。请关闭工作区后通过面板重新启动，等待容器重建，再使用订阅下载设置。"
        }
        if ($NetworkClientProfile -and -not $capabilities.subscriptionClients) {
            throw "容器尚不支持订阅兼容模式。请关闭工作区后通过面板重新启动并等待重建。"
        }
    }
    $dockerArguments = @("exec")
    if ($ReadStandardInput) { $dockerArguments += "-i" }
    $dockerArguments += @("-u", "coder", $containerId, "/usr/local/bin/kafdino-network", "--json")
    $dockerArguments += $Arguments

    $dockerCommand = Get-Command docker -ErrorAction SilentlyContinue
    if (-not $dockerCommand) { throw "Docker CLI 尚未安装。" }
    $dockerPath = [string]$dockerCommand.Source
    if ([string]::IsNullOrWhiteSpace($dockerPath)) { $dockerPath = [string]$dockerCommand.Path }
    $secretInput = $null
    try {
        if ($ReadStandardInput) {
            $secretInput = [Console]::In.ReadToEnd()
            if ([string]::IsNullOrWhiteSpace($secretInput)) {
                throw "订阅地址不能为空。"
            }
        }
        $networkResult = Invoke-PanelDockerWithTimeout `
            -FilePath $dockerPath `
            -Arguments $dockerArguments `
            -InputText $secretInput `
            -TimeoutMilliseconds 40000
    } finally {
        $secretInput = $null
    }
    if ($networkResult.TimedOut) {
        throw "网络操作在 40 秒内未完成。请检查订阅服务和代理连接后重试。"
    }
    $networkOutput = @(
        ([string]$networkResult.Output).TrimEnd()
        ([string]$networkResult.Error).TrimEnd()
    ) | Where-Object { $_ }
    $networkExitCode = [int]$networkResult.ExitCode
    if ($networkExitCode -ne 0) {
        $networkResponse = $null
        try { $networkResponse = ([string]$networkResult.Output).Trim() | ConvertFrom-Json } catch {}
        if ($null -ne $networkResponse -and $networkResponse.error -and $networkResponse.error.message) {
            Write-Output ([string]$networkResponse.error.message)
            exit $networkExitCode
        }
        if ($networkOutput.Count -gt 0) { Write-Error ($networkOutput -join "`n") }
        exit $networkExitCode
    }
    if ($Arguments[0] -eq "test-download") {
        $response = ([string]$networkResult.Output).Trim() | ConvertFrom-Json
        Write-Output ([string]$response.data.message)
    } elseif ($networkOutput.Count -gt 0) { Write-Output ($networkOutput -join "`n") }
}

function Invoke-PanelNetworkJson {
    param(
        [Parameter(Mandatory = $true)][string]$ContainerId,
        [Parameter(Mandatory = $true)][string[]]$Arguments
    )

    $dockerCommand = Get-Command docker -ErrorAction SilentlyContinue
    if (-not $dockerCommand) { throw "Docker CLI 尚未安装。" }
    $dockerPath = [string]$dockerCommand.Source
    if ([string]::IsNullOrWhiteSpace($dockerPath)) { $dockerPath = [string]$dockerCommand.Path }
    $dockerArguments = @(
        "exec", "-u", "coder", $ContainerId,
        "/usr/bin/env", "HOME=/home/coder",
        "/usr/local/bin/kafdino-network", "--json"
    ) + @($Arguments)
    $networkResult = Invoke-PanelDockerWithTimeout `
        -FilePath $dockerPath `
        -Arguments $dockerArguments `
        -TimeoutMilliseconds 10000
    if ($networkResult.TimedOut) {
        throw "Docker Desktop 在 10 秒内没有响应。请恢复 Docker 后重试。"
    }
    $raw = ([string]$networkResult.Output).Trim()
    if ($networkResult.ExitCode -ne 0) {
        $errorText = @(
            $raw
            ([string]$networkResult.Error).Trim()
        ) | Where-Object { $_ }
        throw $(if ($errorText.Count -gt 0) { $errorText -join "`n" } else { "网络控制器未能完成请求。" })
    }
    try {
        $envelope = $raw | ConvertFrom-Json
    } catch {
        throw "网络控制器返回了无法识别的状态。"
    }
    if (-not $envelope.ok) {
        throw $(if ($envelope.error.message) { [string]$envelope.error.message } else { "网络控制器未能完成请求。" })
    }
    return $envelope.data
}

function Invoke-PanelNetworkTest {
    $containerId = Get-PanelContainerId
    $initial = Invoke-PanelNetworkJson -ContainerId $containerId -Arguments @("status")
    if ([int]$initial.nodeCount -le 0) {
        throw "尚未添加节点。请先添加订阅后再测速。"
    }
    if (-not [bool]$initial.enabled) {
        throw "网络配置当前已暂停。请先恢复节点隧道后再测速。"
    }

    Write-Host "[信息] 正在启动新一轮节点测速……" -ForegroundColor Cyan
    $null = Invoke-PanelNetworkJson -ContainerId $containerId -Arguments @("restart")
    $deadline = [DateTime]::UtcNow.AddSeconds(30)
    $completed = 0
    $total = [int]$initial.nodeCount
    do {
        Start-Sleep -Seconds 1
        $status = Invoke-PanelNetworkJson -ContainerId $containerId -Arguments @("status")
        $total = [int]$status.nodeCount
        $completed = @($status.nodes | Where-Object { $null -ne $_.alive }).Count
        Write-Host "[信息] 已收到 $completed / $total 个节点的测速结果……" -ForegroundColor Cyan
    } while ($completed -lt $total -and [DateTime]::UtcNow -lt $deadline)

    if ($completed -lt $total) {
        Write-KfdWarn "已取得 $completed / $total 个结果；其余节点会由后台继续检测。"
    } else {
        Write-KfdOk "全部 $total 个节点测速完成。"
    }
}

function Get-PanelVsCodeLaunchFailure {
    param([Parameter(Mandatory = $true)][DateTime]$StartedAt)

    $logsRoot = Join-Path (Get-KfdVsCodeUserDataPath -Root $rootPath) "logs"
    if (-not (Test-Path -LiteralPath $logsRoot -PathType Container)) { return $null }
    $recentMainLog = Get-ChildItem -LiteralPath $logsRoot -Recurse -File -Filter "main.log" -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTimeUtc -ge $StartedAt.AddSeconds(-5) } |
        Sort-Object LastWriteTimeUtc -Descending |
        Select-Object -First 1
    if (-not $recentMainLog) { return $null }
    $recentContent = (Get-Content -LiteralPath $recentMainLog.FullName -Tail 120 -ErrorAction SilentlyContinue) -join "`n"
    if ($recentContent -match "Code is currently being updated") {
        return "VS Code 当时正在更新，新窗口没有成功打开。更新完成后可以重新尝试。"
    }
    if ($recentContent -match "Unable to write program user data") {
        return "VS Code 无法写入专用用户数据目录，新窗口没有成功打开。"
    }
    return $null
}

function Get-PanelVsCodeProcessStatus {
    # The Dev Containers build is owned by the isolated VS Code instance. If
    # that instance exits before a container exists, BuildKit is cancelled but
    # its last progress line remains in the log. Distinguish that terminal state
    # from a slow build so the panel does not display stale progress for an hour.
    $codeProcesses = $null
    try {
        $codeProcesses = @(Get-Process -Name "Code" -ErrorAction SilentlyContinue)
    } catch {
        return [pscustomobject]@{ checked = $false; running = $false }
    }
    if ($codeProcesses.Count -eq 0) {
        return [pscustomobject]@{ checked = $true; running = $false }
    }

    try {
        $isolatedUserDataPath = Get-KfdVsCodeUserDataPath -Root $rootPath
        $matchingProcess = Get-CimInstance Win32_Process -Filter "Name = 'Code.exe'" -ErrorAction Stop |
            Where-Object {
                $commandLine = [string]$_.CommandLine
                $commandLine.IndexOf($isolatedUserDataPath, [StringComparison]::OrdinalIgnoreCase) -ge 0
            } |
            Select-Object -First 1
        return [pscustomobject]@{
            checked = $true
            running = ($null -ne $matchingProcess)
        }
    } catch {
        # Process command lines can be unavailable under a restricted Windows
        # policy. Treat that as unknown rather than reporting a false failure.
        return [pscustomobject]@{ checked = $false; running = $false }
    }
}

function ConvertTo-PanelCommandLine {
    param([AllowEmptyCollection()][string[]]$Arguments)

    return (@($Arguments | ForEach-Object {
        $value = [string]$_
        if ($value.Length -eq 0) { '""' }
        elseif ($value -notmatch '[\s"]') { $value }
        else {
            '"' + (($value -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1') + '"'
        }
    }) -join " ")
}

function Invoke-PanelProcessWithTimeout {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][string]$Arguments,
        [ValidateRange(100, 60000)][int]$TimeoutMilliseconds = 5000,
        [AllowNull()][string]$InputText = $null
    )

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = New-Object System.Diagnostics.ProcessStartInfo
    $process.StartInfo.FileName = $FilePath
    $process.StartInfo.Arguments = $Arguments
    $process.StartInfo.UseShellExecute = $false
    $process.StartInfo.CreateNoWindow = $true
    $process.StartInfo.RedirectStandardOutput = $true
    $process.StartInfo.RedirectStandardError = $true
    $process.StartInfo.RedirectStandardInput = ($null -ne $InputText)
    try {
        if (-not $process.Start()) { throw "无法启动子进程。" }
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        if ($null -ne $InputText) {
            $process.StandardInput.Write($InputText)
            $process.StandardInput.Close()
        }
        if (-not $process.WaitForExit($TimeoutMilliseconds)) {
            try { $process.Kill() } catch {}
            try { $null = $process.WaitForExit(1000) } catch {}
            return [pscustomobject]@{ TimedOut = $true; ExitCode = $null; Output = ""; Error = "" }
        }
        $streamsCompleted = $false
        try {
            $outputTasks = [System.Threading.Tasks.Task[]]@($stdoutTask, $stderrTask)
            $streamsCompleted = [System.Threading.Tasks.Task]::WaitAll($outputTasks, 1000)
        } catch {}
        if (-not $streamsCompleted) {
            try { $process.Kill() } catch {}
            return [pscustomobject]@{ TimedOut = $true; ExitCode = $null; Output = ""; Error = "" }
        }
        return [pscustomobject]@{
            TimedOut = $false
            ExitCode = $process.ExitCode
            Output = $stdoutTask.Result
            Error = $stderrTask.Result
        }
    } finally {
        $process.Dispose()
    }
}

function Invoke-PanelDockerWithTimeout {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [ValidateRange(100, 60000)][int]$TimeoutMilliseconds = 5000,
        [AllowNull()][string]$InputText = $null
    )

    return Invoke-PanelProcessWithTimeout `
        -FilePath $FilePath `
        -Arguments (ConvertTo-PanelCommandLine $Arguments) `
        -InputText $InputText `
        -TimeoutMilliseconds $TimeoutMilliseconds
}

function Get-PanelSnapshot {
    $instance = Get-KfdInstance -Root $rootPath
    $snapshot = [ordered]@{
        schemaVersion = 1
        initialized = ($null -ne $instance)
        instance = $instance
        docker = [ordered]@{
            installed = $false
            running = $false
        }
        container = [ordered]@{
            exists = $false
            running = $false
            id = $null
        }
        auth = [ordered]@{
            callbackPortBusy = $false
            callbackPortOwners = @()
        }
        launch = $null
        network = $null
        doctor = $null
        backup = $null
    }

    $callbackListeners = @(Get-NetTCPConnection `
        -LocalPort 1455 `
        -State Listen `
        -ErrorAction SilentlyContinue)
    if ($callbackListeners.Count -gt 0) {
        $snapshot.auth.callbackPortBusy = $true
        $snapshot.auth.callbackPortOwners = @($callbackListeners |
            Select-Object -ExpandProperty OwningProcess -Unique |
            ForEach-Object {
                $process = Get-Process -Id $_ -ErrorAction SilentlyContinue
                if ($process) { "$($process.ProcessName) (PID $($process.Id))" } else { "PID $_" }
            })
    }

    $dockerCommand = Get-Command docker -ErrorAction SilentlyContinue
    if ($dockerCommand) {
        $snapshot.docker.installed = $true
        if ($instance) {
            Set-KfdDockerEnvironment -Root $rootPath
        }
        $dockerPath = [string]$dockerCommand.Source
        if ([string]::IsNullOrWhiteSpace($dockerPath)) { $dockerPath = [string]$dockerCommand.Path }
        $dockerInfoResult = Invoke-PanelDockerWithTimeout `
            -FilePath $dockerPath `
            -Arguments @("info") `
            -TimeoutMilliseconds 5000
        $dockerReady = (-not $dockerInfoResult.TimedOut -and $dockerInfoResult.ExitCode -eq 0)
        if ($dockerReady) {
            $snapshot.docker.running = $true
            if ($instance) {
                $containerResult = Invoke-PanelDockerWithTimeout `
                    -FilePath $dockerPath `
                    -Arguments @(
                        "ps", "-a",
                        "--filter", "label=kafdino.instance=$($instance.instanceId)",
                        "--format", "{{.ID}}"
                    ) `
                    -TimeoutMilliseconds 5000
                $containerId = @(
                    ([string]$containerResult.Output -split "`r?`n") |
                        Where-Object { $_.Trim() } |
                        Select-Object -First 1
                )
                if (-not $containerResult.TimedOut -and $containerResult.ExitCode -eq 0 -and $containerId.Count -gt 0) {
                    $containerId = [string]$containerId[0]
                    $snapshot.container.exists = $true
                    $snapshot.container.id = $containerId
                    $inspectResult = Invoke-PanelDockerWithTimeout `
                        -FilePath $dockerPath `
                        -Arguments @("inspect", "--format", "{{.State.Running}}", $containerId) `
                        -TimeoutMilliseconds 5000
                    $runningText = if (-not $inspectResult.TimedOut -and $inspectResult.ExitCode -eq 0) {
                        ([string]$inspectResult.Output).Trim()
                    } else { "" }
                    $snapshot.container.running = ($runningText -eq "true")
                    if ($snapshot.container.running -and
                        [string]$containerId -match '^[a-fA-F0-9]{12,64}$') {
                        $networkResult = Invoke-PanelProcessWithTimeout `
                            -FilePath ([string]$dockerCommand.Source) `
                            -Arguments "exec -u coder $containerId /usr/local/bin/kafdino-network --json status" `
                            -TimeoutMilliseconds 5000
                        $networkRaw = ([string]$networkResult.Output).Trim()
                        if (-not $networkResult.TimedOut -and
                            $networkResult.ExitCode -eq 0 -and $networkRaw) {
                            try {
                                $networkEnvelope = $networkRaw | ConvertFrom-Json
                                if ($networkEnvelope.ok) {
                                    $snapshot.network = $networkEnvelope.data
                                }
                            } catch {}
                        }
                    }
                }
            }
        }
    }

    $launchStatePath = Join-Path $rootPath ".local\state\workspace-launch.json"
    $launchRecord = $null
    $launchRecordPersisted = Test-Path -LiteralPath $launchStatePath -PathType Leaf
    if ($launchRecordPersisted) {
        try {
            $launchRecord = Get-Content -LiteralPath $launchStatePath -Raw -Encoding UTF8 | ConvertFrom-Json
        } catch {
            Remove-Item -LiteralPath $launchStatePath -Force -ErrorAction SilentlyContinue
            $launchRecordPersisted = $false
        }
    } elseif ($instance -and -not $snapshot.container.running) {
        # Recover launches started by an older panel version without changing
        # state: the dedicated VS Code user-data path identifies this instance.
        try {
            $isolatedUserDataPath = Get-KfdVsCodeUserDataPath -Root $rootPath
            $kafdinoCodeProcess = Get-CimInstance Win32_Process -Filter "Name = 'Code.exe'" -ErrorAction Stop |
                Where-Object { [string]$_.CommandLine -like "*$isolatedUserDataPath*" } |
                Sort-Object CreationDate |
                Select-Object -First 1
            if ($kafdinoCodeProcess) {
                $launchRecord = [pscustomobject]@{
                    instanceId = [string]$instance.instanceId
                    startedAt = ([DateTime]$kafdinoCodeProcess.CreationDate).ToUniversalTime().ToString("o")
                    requestedAction = "inferred-existing-vscode"
                }
            }
        } catch {}
    }

    if ($launchRecord) {
        try {
            if ($instance -and [string]$launchRecord.instanceId -ne [string]$instance.instanceId) {
                if ($launchRecordPersisted) {
                    Remove-Item -LiteralPath $launchStatePath -Force -ErrorAction SilentlyContinue
                }
            } else {
                $startedAt = [DateTime]::Parse([string]$launchRecord.startedAt).ToUniversalTime()
                $elapsedSeconds = [int][Math]::Max(0, ([DateTime]::UtcNow - $startedAt).TotalSeconds)
                if ($snapshot.container.running) {
                    if ($launchRecordPersisted) {
                        Remove-Item -LiteralPath $launchStatePath -Force -ErrorAction SilentlyContinue
                    }
                } else {
                    $devContainerFailure = Get-KfdDevContainerFailure -Root $rootPath -StartedAt $startedAt
                    $launchFailure = Get-PanelVsCodeLaunchFailure -StartedAt $startedAt
                    $vsCodeExitFailure = $null
                    # The launch marker is written immediately before Code.exe
                    # starts. Allow the process tree time to appear before using
                    # its absence as terminal evidence.
                    if ($launchRecordPersisted -and $elapsedSeconds -ge 20) {
                        $vsCodeStatus = Get-PanelVsCodeProcessStatus
                        if ($vsCodeStatus.checked -and -not $vsCodeStatus.running) {
                            $vsCodeExitFailure = "负责创建工作区的 VS Code 窗口已经退出。请重新尝试创建；已下载的 Docker 构建缓存会继续复用。"
                        }
                    }
                    if ($devContainerFailure -or $launchFailure -or $vsCodeExitFailure) {
                        if ($launchRecordPersisted) {
                            Remove-Item -LiteralPath $launchStatePath -Force -ErrorAction SilentlyContinue
                        }
                        $snapshot.launch = [ordered]@{
                            inProgress = $false
                            timedOut = $false
                            failed = $true
                            startedAt = $startedAt.ToString("o")
                            elapsedSeconds = $elapsedSeconds
                            phase = "failed"
                            phaseTitle = if ($devContainerFailure) {
                                [string]$devContainerFailure.title
                            } elseif ($vsCodeExitFailure) {
                                "VS Code 已提前退出"
                            } else {
                                "VS Code 窗口未能打开"
                            }
                            phaseDetail = if ($devContainerFailure) {
                                [string]$devContainerFailure.detail
                            } elseif ($vsCodeExitFailure) {
                                $vsCodeExitFailure
                            } else {
                                $launchFailure
                            }
                        }
                    } else {
                        $timedOut = ($elapsedSeconds -ge 3600)
                        if (-not $snapshot.docker.running) {
                            $phase = "waiting-docker"
                            $phaseTitle = "阶段 1/3 · 正在等待 Docker Desktop"
                            $phaseDetail = "Docker 恢复运行后会继续准备工作区。"
                        } elseif (-not $snapshot.container.exists) {
                            $phase = "building"
                            $phaseTitle = "阶段 2/3 · 正在构建首次环境"
                            $phaseDetail = "正在读取 VS Code 的实时构建进度……"
                        } else {
                            $phase = "starting"
                            $phaseTitle = "阶段 3/3 · 容器已创建，正在启动"
                            $phaseDetail = "正在运行容器启动脚本并等待 VS Code 完成连接。"
                        }
                        $snapshot.launch = [ordered]@{
                            inProgress = (-not $timedOut)
                            timedOut = $timedOut
                            failed = $false
                            startedAt = $startedAt.ToString("o")
                            elapsedSeconds = $elapsedSeconds
                            phase = $phase
                            phaseTitle = if ($timedOut) { "等待时间过长，需要确认" } else { $phaseTitle }
                            phaseDetail = if ($timedOut) { "已等待超过 60 分钟。请查看 VS Code 的 Dev Containers 日志，确认后可以重新尝试。" } else { $phaseDetail }
                        }
                        if (-not $timedOut -and $phase -eq "building") {
                            $liveProgress = Get-KfdDevContainerProgress -Root $rootPath -StartedAt $startedAt
                            if ($liveProgress) {
                                $snapshot.launch.progressSource = $liveProgress.source
                                $snapshot.launch.progressTitle = $liveProgress.title
                                $snapshot.launch.progressDetail = $liveProgress.detail
                                $snapshot.launch.progressStep = $liveProgress.step
                                $snapshot.launch.progressTotalSteps = $liveProgress.totalSteps
                                $snapshot.launch.progressUpdatedAt = $liveProgress.logUpdatedAt
                            }
                        }
                    }
                }
            }
        } catch {
            if ($launchRecordPersisted) {
                Remove-Item -LiteralPath $launchStatePath -Force -ErrorAction SilentlyContinue
            }
        }
    }

    $doctorPath = Join-Path $rootPath ".local\logs\doctor-last.json"
    if (Test-Path -LiteralPath $doctorPath -PathType Leaf) {
        try {
            $doctorReport = Get-Content -LiteralPath $doctorPath -Raw -Encoding UTF8 | ConvertFrom-Json
            $doctorCheckedAt = [DateTime]::Parse([string]$doctorReport.checkedAt).ToUniversalTime()
            $normalizedDoctorResults = @($doctorReport.results | ForEach-Object {
                if ($_.status -eq "WARN" -and
                    $_.name -eq "容器内部/TLS 自检" -and
                    $_.detail -eq "容器存在但未运行") {
                    [pscustomobject]@{
                        status = "PASS"
                        name = $_.name
                        detail = "工作区当前处于停止状态；无需执行运行中自检"
                    }
                } else {
                    $_
                }
            })
            $doctorPassCount = @($normalizedDoctorResults | Where-Object { $_.status -eq "PASS" }).Count
            $doctorWarnCount = @($normalizedDoctorResults | Where-Object { $_.status -eq "WARN" }).Count
            $doctorFailCount = @($normalizedDoctorResults | Where-Object { $_.status -eq "FAIL" }).Count
            $snapshot.doctor = [ordered]@{
                checkedAt = $doctorReport.checkedAt
                pass = $doctorPassCount
                warn = $doctorWarnCount
                fail = $doctorFailCount
                isStale = ($doctorCheckedAt -lt [DateTime]::UtcNow.AddDays(-7))
                issues = @($normalizedDoctorResults | Where-Object {
                    $_.status -eq "WARN" -or $_.status -eq "FAIL"
                } | ForEach-Object {
                    [ordered]@{
                        status = $_.status
                        name = $_.name
                        detail = $_.detail
                    }
                })
            }
        } catch {}
    }

    $backupRoot = Join-Path $rootPath ".local\backups"
    if (Test-Path -LiteralPath $backupRoot -PathType Container) {
        $latestBackup = Get-ChildItem -LiteralPath $backupRoot -Directory -ErrorAction SilentlyContinue |
            Where-Object {
                (Test-Path -LiteralPath (Join-Path $_.FullName "manifest.json") -PathType Leaf -ErrorAction SilentlyContinue) -and
                (Test-Path -LiteralPath (Join-Path $_.FullName "workspace.tgz") -PathType Leaf -ErrorAction SilentlyContinue) -and
                (Test-Path -LiteralPath (Join-Path $_.FullName "home.tgz") -PathType Leaf -ErrorAction SilentlyContinue)
            } |
            Sort-Object LastWriteTimeUtc -Descending |
            Select-Object -First 1
        if ($latestBackup) {
            $snapshot.backup = [ordered]@{
                name = $latestBackup.Name
                path = $latestBackup.FullName
                updatedAt = $latestBackup.LastWriteTimeUtc.ToString("o")
            }
        }
    }
    return $snapshot
}

function Invoke-PanelChildScript {
    param(
        [Parameter(Mandatory = $true)][string]$ScriptName,
        [string[]]$Arguments = @()
    )

    $childPath = Join-Path $PSScriptRoot $ScriptName
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $childPath @Arguments
    $script:lastChildExitCode = [int]$LASTEXITCODE
}

function Get-PanelDoctorReport {
    $doctorPath = Join-Path $rootPath ".local\logs\doctor-last.json"
    if (-not (Test-Path -LiteralPath $doctorPath -PathType Leaf)) { return $null }
    try {
        return (Get-Content -LiteralPath $doctorPath -Raw -Encoding UTF8 | ConvertFrom-Json)
    } catch {
        return $null
    }
}

function Get-PanelRepairableFailures {
    param($Report)

    $repairableNames = @(
        "生成配置",
        "宿主凭据隔离",
        "宿主 Codex 应急隔离",
        "通知 token",
        "TLS 模式",
        "VS Code 本地扩展边界",
        "Codex 扩展运行位置",
        "通知服务",
        "运行时安全参数",
        "容器 Codex 配置来源"
    )
    return @($Report.results | Where-Object {
        $_.status -eq "FAIL" -and $repairableNames -contains [string]$_.name
    })
}

function Invoke-PanelDoctorWithAutoRepair {
    $script:maintenanceExitCode = 1
    Write-Host "正在运行完整检查……" -ForegroundColor Cyan
    Invoke-PanelChildScript -ScriptName "Doctor.ps1" -Arguments @("-NoNotificationTest")
    $report = Get-PanelDoctorReport
    if ($null -eq $report) {
        Write-Host "检查没有生成可读取的报告。" -ForegroundColor Red
        return
    }

    $repairable = @(Get-PanelRepairableFailures -Report $report)
    if ($repairable.Count -gt 0) {
        $repairNames = @($repairable | ForEach-Object { $_.name }) -join "、"
        Write-Host ""
        Write-Host "发现可安全自动修复的项目：$repairNames" -ForegroundColor Yellow
        Invoke-PanelChildScript -ScriptName "Repair.ps1"
        if ($script:lastChildExitCode -ne 0) {
            Write-Host "自动修复未能完成；保留检查报告供手动处理。" -ForegroundColor Red
            return
        }

        Write-Host ""
        Write-Host "修复完成，正在自动复检……" -ForegroundColor Cyan
        Invoke-PanelChildScript -ScriptName "Doctor.ps1" -Arguments @("-NoNotificationTest")
        $report = Get-PanelDoctorReport
        if ($null -eq $report) {
            Write-Host "复检没有生成可读取的报告。" -ForegroundColor Red
            return
        }
    }

    $remainingFailures = [int]$report.summary.fail
    if ($remainingFailures -gt 0) {
        Write-Host "仍有 $remainingFailures 项需要手动处理。" -ForegroundColor Yellow
        $script:maintenanceExitCode = 1
    } else {
        $script:maintenanceExitCode = 0
    }
}

try {
    switch ($Action) {
        "Snapshot" {
            Write-Output ((Get-PanelSnapshot | ConvertTo-Json -Depth 10 -Compress))
        }
        "Setup" {
            $parameters = @{
                Profile = $Profile
                Mirror = $Mirror
            }
            if ($PowerMode) { $parameters["PowerMode"] = $PowerMode }
            if ($BundledExtensions) { $parameters["BundledExtensions"] = $BundledExtensions }
            if ($ReadableVsCodeSettings) { $parameters["ReadableVsCodeSettings"] = $ReadableVsCodeSettings }
            if ($OpenVsCodeOnPanelLaunch) { $parameters["OpenVsCodeOnPanelLaunch"] = $OpenVsCodeOnPanelLaunch }
            if ($NoShortcut) { $parameters["NoShortcut"] = $true }
            if ($NoListener) { $parameters["NoListener"] = $true }
            & (Join-Path $PSScriptRoot "Setup.ps1") @parameters
            exit $LASTEXITCODE
        }
        "Start" {
            $parameters = @{}
            if ($PowerMode) { $parameters["PowerMode"] = $PowerMode }
            & (Join-Path $PSScriptRoot "Start.ps1") @parameters
            exit $LASTEXITCODE
        }
        "Doctor" {
            & (Join-Path $PSScriptRoot "Doctor.ps1") -NoNotificationTest
            exit $LASTEXITCODE
        }
        "DoctorAndAutoRepair" {
            Invoke-PanelDoctorWithAutoRepair
            exit $script:maintenanceExitCode
        }
        "AutoMaintain" {
            $report = Get-PanelDoctorReport
            $due = ($null -eq $report)
            if ($report) {
                try {
                    $checkedAt = [DateTime]::Parse([string]$report.checkedAt).ToUniversalTime()
                    $due = ($checkedAt -lt [DateTime]::UtcNow.AddDays(-7))
                } catch {
                    $due = $true
                }
            }
            if (-not $due) {
                Write-Host "最近 7 天内已完成检查，无需自动复检。"
                exit 0
            }
            Write-Host "检查结果已超过 7 天，正在执行定期检查。" -ForegroundColor Cyan
            Invoke-PanelDoctorWithAutoRepair
            exit $script:maintenanceExitCode
        }
        "Repair" {
            & (Join-Path $PSScriptRoot "Repair.ps1")
            exit $LASTEXITCODE
        }
        "RepairAndRecheck" {
            Invoke-PanelChildScript -ScriptName "Repair.ps1"
            if ($script:lastChildExitCode -ne 0) { exit $script:lastChildExitCode }
            Write-Host ""
            Write-Host "修复完成，正在自动复检……" -ForegroundColor Cyan
            Invoke-PanelChildScript -ScriptName "Doctor.ps1" -Arguments @("-NoNotificationTest")
            $report = Get-PanelDoctorReport
            if ($null -eq $report -or [int]$report.summary.fail -gt 0) { exit 1 }
            exit 0
        }
        "Backup" {
            & (Join-Path $PSScriptRoot "Backup.ps1")
            exit $LASTEXITCODE
        }
        "Restore" {
            if ([string]::IsNullOrWhiteSpace($BackupDirectory)) {
                throw "请选择有效的备份目录。"
            }
            & (Join-Path $PSScriptRoot "Restore.ps1") -BackupDirectory $BackupDirectory
            exit $LASTEXITCODE
        }
        "FreshWorkspace" {
            & (Join-Path $PSScriptRoot "FreshWorkspace.ps1")
            exit $LASTEXITCODE
        }
        "RotateToken" {
            & (Join-Path $PSScriptRoot "Rotate-Token.ps1")
            exit $LASTEXITCODE
        }
        "NetworkDownloadTest" { Invoke-PanelNetwork -Arguments @("test-download") }
        "NetworkStatus" { Invoke-PanelNetwork -Arguments @("status") }
        "NetworkSubscribe" {
            $displayName = if ([string]::IsNullOrWhiteSpace($NetworkName)) { "家庭订阅" } else { $NetworkName.Trim() }
            if ($displayName.Length -gt 120) { throw "订阅名称不能超过 120 个字符。" }
            $subscribeArguments = @("subscribe", "--name", $displayName)
            if ($NetworkClientProfile) { $subscribeArguments += @("--client-profile", $NetworkClientProfile) }
            Invoke-PanelNetwork -Arguments $subscribeArguments -ReadStandardInput
        }
        "NetworkUpdate" {
            $updateArguments = if ($NetworkId) { @("update", $NetworkId) } else { @("update") }
            if ($NetworkClientProfile) { $updateArguments += @("--client-profile", $NetworkClientProfile) }
            Invoke-PanelNetwork -Arguments $updateArguments
        }
        "NetworkAuto" { Invoke-PanelNetwork -Arguments @("auto") }
        "NetworkSwitch" {
            if (-not $NetworkId) { throw "请先选择一个节点。" }
            Invoke-PanelNetwork -Arguments @("switch", $NetworkId)
        }
        "NetworkEnable" { Invoke-PanelNetwork -Arguments @("enable") }
        "NetworkDisable" { Invoke-PanelNetwork -Arguments @("disable") }
        "NetworkTest" { Invoke-PanelNetworkTest }
        "NetworkRemoveSubscription" {
            if (-not $NetworkId) { throw "请先选择一个订阅。" }
            Invoke-PanelNetwork -Arguments @("remove-subscription", $NetworkId)
        }
    }
    exit 0
} catch {
    Write-Error $_.Exception.Message
    exit 1
}
