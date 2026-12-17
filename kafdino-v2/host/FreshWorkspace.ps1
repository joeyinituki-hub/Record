[CmdletBinding()]
param(
    [switch]$NoLaunch
)

$ErrorActionPreference = "Stop"
$rootPath = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $PSScriptRoot "Kafdino.psm1") -Force -DisableNameChecking
. (Join-Path $PSScriptRoot "BackupCore.ps1")

$createdVolumes = New-Object System.Collections.Generic.List[string]
$beforeFreshBackup = $null
$oldWorkspace = $null
$oldHome = $null
$containerId = $null
$containerRemoved = $false
$containerPaused = $false
$volumeSwitchAttempted = $false
$targetConfigWritten = $false
$switchCompleted = $false
$maintenanceLock = $null

try {
    $rootPath = Resolve-KfdRoot $rootPath
    $maintenanceLock = Enter-KfdMaintenanceLock -Root $rootPath
    $instance = Get-KfdInstance $rootPath
    if ($null -eq $instance) {
        throw "尚未完成初始化。请打开 Panel.vbs，或运行 maintenance\Setup.cmd。"
    }

    $oldWorkspace = [string]$instance.volumes.workspace
    $oldHome = [string]$instance.volumes.home
    Set-KfdDockerEnvironment -Root $rootPath
    $dockerInfoResult = Invoke-KfdDockerWithTimeout -Arguments @("info") -TimeoutMilliseconds 5000
    if ($dockerInfoResult.TimedOut -or $dockerInfoResult.ExitCode -ne 0) {
        throw "Docker Desktop 未运行。"
    }

    $containerId = Get-KfdSingleInstanceContainerId `
        -InstanceId ([string]$instance.instanceId) `
        -NotFoundMessage "请先用 Panel.vbs 或 maintenance\Start.cmd 完成一次容器构建，再创建新卷。"
    $imageResult = Invoke-KfdDockerWithTimeout `
        -Arguments @("inspect", "--format", "{{.Config.Image}}", $containerId) `
        -TimeoutMilliseconds 5000
    if ($imageResult.TimedOut -or $imageResult.ExitCode -ne 0) {
        throw "无法确定本项目镜像。"
    }
    $imageName = ([string]$imageResult.Output).Trim()
    if (-not $imageName) { throw "无法确定本项目镜像。" }

    Write-KfdInfo "正在把当前工作区保存为创建新卷前备份……"
    $beforeFreshBackup = Invoke-KfdBackup -Root $rootPath -Purpose "before-fresh-workspace"
    Write-KfdOk "创建新卷前备份已保存到：$($beforeFreshBackup.Directory)"

    $runningResult = Invoke-KfdDockerWithTimeout `
        -Arguments @("inspect", "--format", "{{.State.Running}}", $containerId) `
        -TimeoutMilliseconds 5000
    if ($runningResult.TimedOut -or $runningResult.ExitCode -ne 0) {
        throw "无法确认当前工作区容器状态。"
    }
    $runningText = ([string]$runningResult.Output).Trim()
    if ($runningText -eq "true") {
        Write-KfdInfo "正在短暂暂停容器，以复制选定的登录和配置状态……"
        & docker pause $containerId *> $null
        if ($LASTEXITCODE -ne 0) { throw "无法暂停当前工作区。" }
        $containerPaused = $true
    }

    $suffix = "{0}-{1}" -f `
        (Get-Date -Format "yyyyMMddHHmmss"), `
        ([guid]::NewGuid().ToString("N").Substring(0, 8))
    $workspaceVolume = "kafdino-v2-$($instance.shortId)-workspace-fresh-$suffix"
    $homeVolume = "kafdino-v2-$($instance.shortId)-home-fresh-$suffix"
    foreach ($volume in @(
        [pscustomobject]@{ Name = $workspaceVolume; Kind = "workspace" },
        [pscustomobject]@{ Name = $homeVolume; Kind = "home" }
    )) {
        & docker volume inspect $volume.Name *> $null
        if ($LASTEXITCODE -eq 0) { throw "拒绝复用已有新工作区卷：$($volume.Name)" }
        & docker volume create `
            --label "kafdino.project=v2" `
            --label "kafdino.instance=$($instance.instanceId)" `
            --label "kafdino.fresh=$suffix" `
            --label "kafdino.fresh.kind=$($volume.Kind)" `
            $volume.Name *> $null
        if ($LASTEXITCODE -ne 0) { throw "创建新卷失败：$($volume.Name)" }
        $labelFormat = '{{ index .Labels "kafdino.instance" }}|{{ index .Labels "kafdino.fresh" }}|{{ index .Labels "kafdino.fresh.kind" }}'
        $actualLabels = [string](& docker volume inspect --format $labelFormat $volume.Name 2>$null)
        $actualLabels = $actualLabels.Trim()
        $expectedLabels = "$($instance.instanceId)|$suffix|$($volume.Kind)"
        if ($LASTEXITCODE -ne 0 -or $actualLabels -cne $expectedLabels) {
            throw "新工作区卷的随机标记校验失败，拒绝使用或清理：$($volume.Name)"
        }
        $createdVolumes.Add($volume.Name)
    }

    Write-KfdInfo "正在迁移 Codex 登录、CodexSwitch 账户、skills 和 VS Code settings.json……"
    $sourceMount = "type=volume,source=$oldHome,target=/source,readonly"
    $targetMount = "type=volume,source=$homeVolume,target=/target"
    $migrationScriptPath = Join-Path $rootPath ".devcontainer\scripts\kafdino-selective-home-migrate"
    if (-not (Test-Path -LiteralPath $migrationScriptPath -PathType Leaf)) {
        throw "找不到白名单迁移器：$migrationScriptPath"
    }
    $hostVsCodeUserDataPath = Get-KfdVsCodeUserDataPath -Root $rootPath
    if (-not (Test-Path -LiteralPath $hostVsCodeUserDataPath -PathType Container)) {
        throw "找不到项目专属 VS Code 用户数据目录：$hostVsCodeUserDataPath"
    }
    $migrationScriptMount = "type=bind,source=$migrationScriptPath,target=/opt/kafdino-selective-home-migrate,readonly"
    $hostVsCodeUserDataMount = "type=bind,source=$hostVsCodeUserDataPath,target=/host-vscode-user-data,readonly"
    $migrationOutput = & docker run --rm --read-only --cap-drop=ALL `
        --cap-add=DAC_READ_SEARCH `
        --cap-add=CHOWN `
        --cap-add=FOWNER `
        --security-opt=no-new-privileges:true `
        --user 0:0 `
        --mount $sourceMount `
        --mount $targetMount `
        --mount $migrationScriptMount `
        --mount $hostVsCodeUserDataMount `
        --entrypoint /bin/bash `
        $imageName /opt/kafdino-selective-home-migrate 2>&1
    $migrationExitCode = [int]$LASTEXITCODE
    $migrationOutputText = (@($migrationOutput) | ForEach-Object { [string]$_ }) -join "`n"
    if (-not [string]::IsNullOrWhiteSpace($migrationOutputText)) {
        Write-Host $migrationOutputText
    }
    if ($migrationExitCode -ne 0) {
        throw "选定状态迁移失败；当前工作区仍使用原卷。"
    }

    $inspectRaw = (& docker inspect $containerId 2>$null | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($inspectRaw)) {
        throw "无法确认当前工作区容器，已停止切换以保护原数据。"
    }
    $inspect = $inspectRaw | ConvertFrom-Json | Select-Object -First 1
    if ([string]$inspect.Config.Labels."kafdino.instance" -ne [string]$instance.instanceId) {
        throw "工作区容器身份校验失败，拒绝切换。"
    }

    Write-KfdInfo "正在关闭当前工作区并切换到新卷……"
    & docker rm --force $containerId *> $null
    if ($LASTEXITCODE -ne 0) {
        throw "无法关闭当前工作区；原数据卷和配置未切换。"
    }
    $containerRemoved = $true
    $containerPaused = $false

    $volumeSwitchAttempted = $true
    $null = Set-KfdInstanceVolumes `
        -Root $rootPath `
        -WorkspaceVolume $workspaceVolume `
        -HomeVolume $homeVolume
    # Keep CodexSwitch available in the fresh home even if the user had
    # disabled the general bundled-extension option. Saving that option as
    # disabled later clears this fresh-workspace requirement.
    $null = Set-KfdInstanceOptions -Root $rootPath -ForceCodexSwitch $true
    $targetConfigWritten = $true
    $switchCompleted = $true
    Exit-KfdMaintenanceLock -Lock $maintenanceLock
    $maintenanceLock = $null

    Write-KfdOk "已切换到全新的 workspace 和 home 卷；旧卷未删除。"
    if ($NoLaunch) {
        Write-KfdWarn "已跳过自动启动；请打开 Panel.vbs，或运行 maintenance\Start.cmd。"
    } else {
        Write-KfdInfo "正在重新打开全新的工作区……"
        & powershell.exe -NoProfile -ExecutionPolicy Bypass `
            -File (Join-Path $PSScriptRoot "Start.ps1")
        $startExitCode = [int]$LASTEXITCODE
        if ($startExitCode -ne 0) {
            Write-KfdWarn "新卷已切换，但工作区未能自动打开；请打开 Panel.vbs，或运行 maintenance\Start.cmd。"
        } else {
            Write-KfdOk "全新工作区已开始启动；CodexSwitch 会在连接时自动安装。"
        }
    }

    Write-KfdOk "创建新卷完成。"
    Write-Host "创建新卷前备份：$($beforeFreshBackup.Directory)"
    Write-Host "新的 workspace 卷：$workspaceVolume"
    Write-Host "新的 home 卷：$homeVolume"
    Write-Host "原 workspace 卷仍保留：$oldWorkspace"
    Write-Host "原 home 卷仍保留：$oldHome"
    exit 0
} catch {
    if ($volumeSwitchAttempted -and -not $switchCompleted -and $oldWorkspace -and $oldHome) {
        try {
            $null = Set-KfdInstanceVolumes `
                -Root $rootPath `
                -WorkspaceVolume $oldWorkspace `
                -HomeVolume $oldHome
            $targetConfigWritten = $true
            Write-KfdWarn "切换未完成，已把配置恢复到原数据卷。"
        } catch {
            Write-KfdWarn "切换失败后无法自动恢复生成配置；请不要启动工作区，并运行 maintenance\Doctor.cmd。"
        }
    }
    Write-Host "创建新卷失败：$($_.Exception.Message)" -ForegroundColor Red
    if ($beforeFreshBackup) {
        Write-KfdWarn "创建新卷前备份仍保留：$($beforeFreshBackup.Directory)"
    }
    if ($createdVolumes.Count -gt 0) {
        Write-KfdWarn "已创建的新卷未自动删除：$($createdVolumes -join ', ')"
    }
    if ($containerRemoved -and -not $switchCompleted) {
        Write-KfdWarn "当前工作区容器已关闭；原卷仍保留，请运行 maintenance\Start.cmd 恢复原工作区。"
    } else {
        Write-KfdWarn "当前工作区仍使用原数据卷。"
    }
    exit 1
} finally {
    if ($containerPaused -and -not $containerRemoved -and $containerId) {
        & docker unpause $containerId *> $null
        if ($LASTEXITCODE -eq 0) {
            Write-KfdOk "容器已恢复运行。"
        } else {
            Write-KfdWarn "容器未能自动恢复；请在 Docker Desktop 中手动 Resume。"
        }
    }
    Exit-KfdMaintenanceLock -Lock $maintenanceLock
}
