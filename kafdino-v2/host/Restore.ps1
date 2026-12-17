[CmdletBinding()]
param(
    [string]$BackupDirectory,
    [switch]$NoLaunch
)

$ErrorActionPreference = "Stop"
$rootPath = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $PSScriptRoot "Kafdino.psm1") -Force -DisableNameChecking
. (Join-Path $PSScriptRoot "BackupCore.ps1")

$createdVolumes = New-Object System.Collections.Generic.List[string]
$beforeRestoreBackup = $null
$oldWorkspace = $null
$oldHome = $null
$containerRemoved = $false
$targetConfigWritten = $false
$switchCompleted = $false
$maintenanceLock = $null

try {
    $rootPath = Resolve-KfdRoot $rootPath
    $maintenanceLock = Enter-KfdMaintenanceLock -Root $rootPath
    $instance = Get-KfdInstance $rootPath
    if ($null -eq $instance) { throw "尚未完成初始化。请打开 Panel.vbs，或运行 maintenance\Setup.cmd。" }

    if (-not $BackupDirectory) {
        $BackupDirectory = Read-Host "请输入包含 manifest.json、workspace.tgz、home.tgz 的备份目录"
    }
    $backupPath = [System.IO.Path]::GetFullPath($BackupDirectory.Trim('"'))
    if (-not (Test-Path -LiteralPath $backupPath -PathType Container)) {
        throw "备份目录不存在：$backupPath"
    }

    $manifestPath = Join-Path $backupPath "manifest.json"
    $workspaceArchive = Join-Path $backupPath "workspace.tgz"
    $homeArchive = Join-Path $backupPath "home.tgz"
    foreach ($requiredPath in @($manifestPath, $workspaceArchive, $homeArchive)) {
        if (-not (Test-Path -LiteralPath $requiredPath -PathType Leaf)) {
            throw "备份缺少：$requiredPath"
        }
    }
    $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($manifest.schemaVersion -ne 1) { throw "不支持的备份格式。" }

    Set-KfdDockerEnvironment -Root $rootPath
    $dockerInfoResult = Invoke-KfdDockerWithTimeout -Arguments @("info") -TimeoutMilliseconds 5000
    if ($dockerInfoResult.TimedOut -or $dockerInfoResult.ExitCode -ne 0) {
        throw "Docker Desktop 未运行。"
    }

    $containerId = Get-KfdSingleInstanceContainerId `
        -InstanceId ([string]$instance.instanceId) `
        -NotFoundMessage "请先用 Panel.vbs 或 maintenance\Start.cmd 完成一次容器构建，再执行恢复。"
    $imageResult = Invoke-KfdDockerWithTimeout `
        -Arguments @("inspect", "--format", "{{.Config.Image}}", $containerId) `
        -TimeoutMilliseconds 5000
    if ($imageResult.TimedOut -or $imageResult.ExitCode -ne 0) {
        throw "无法确定本项目镜像。"
    }
    $imageName = ([string]$imageResult.Output).Trim()
    if (-not $imageName) { throw "无法确定本项目镜像。" }

    $backupMount = "type=bind,source=$backupPath,target=/backup,readonly"
    foreach ($archiveName in @("workspace.tgz", "home.tgz")) {
        Write-KfdInfo "正在校验 $archiveName……"
        $entries = & docker run --rm --read-only --cap-drop=ALL `
            --security-opt=no-new-privileges:true `
            --user 0:0 `
            --mount $backupMount `
            --entrypoint /bin/tar `
            $imageName -tzf "/backup/$archiveName"
        if ($LASTEXITCODE -ne 0) { throw "$archiveName 完整性检查失败。" }
        foreach ($entry in $entries) {
            if ($entry -match "^/" -or $entry -match "(^|/)\.\.(/|$)") {
                throw "$archiveName 含不安全路径：$entry"
            }
        }
    }

    Write-KfdInfo "正在把当前工作区保存为恢复前备份……"
    $beforeRestoreBackup = Invoke-KfdBackup -Root $rootPath -Purpose "before-restore"
    Write-KfdOk "恢复前备份已保存到：$($beforeRestoreBackup.Directory)"

    $suffix = "{0}-{1}" -f `
        (Get-Date -Format "yyyyMMddHHmmss"), `
        ([guid]::NewGuid().ToString("N").Substring(0, 8))
    $workspaceVolume = "kafdino-v2-$($instance.shortId)-workspace-restore-$suffix"
    $homeVolume = "kafdino-v2-$($instance.shortId)-home-restore-$suffix"

    foreach ($volume in @(
        [pscustomobject]@{ Name = $workspaceVolume; Kind = "workspace" },
        [pscustomobject]@{ Name = $homeVolume; Kind = "home" }
    )) {
        & docker volume inspect $volume.Name *> $null
        if ($LASTEXITCODE -eq 0) { throw "拒绝复用已有恢复卷：$($volume.Name)" }
        & docker volume create `
            --label "kafdino.project=v2" `
            --label "kafdino.instance=$($instance.instanceId)" `
            --label "kafdino.restore=$suffix" `
            --label "kafdino.restore.kind=$($volume.Kind)" `
            $volume.Name *> $null
        if ($LASTEXITCODE -ne 0) { throw "创建恢复卷失败：$($volume.Name)" }
        $labelFormat = '{{ index .Labels "kafdino.instance" }}|{{ index .Labels "kafdino.restore" }}|{{ index .Labels "kafdino.restore.kind" }}'
        $actualLabels = [string](& docker volume inspect --format $labelFormat $volume.Name 2>$null)
        $actualLabels = $actualLabels.Trim()
        $expectedLabels = "$($instance.instanceId)|$suffix|$($volume.Kind)"
        if ($LASTEXITCODE -ne 0 -or $actualLabels -cne $expectedLabels) {
            throw "新恢复卷的随机标记校验失败，拒绝使用或清理：$($volume.Name)"
        }
        $createdVolumes.Add($volume.Name)
    }

    $imports = @(
        [pscustomobject]@{ Volume = $workspaceVolume; Archive = "workspace.tgz" },
        [pscustomobject]@{ Volume = $homeVolume; Archive = "home.tgz" }
    )
    foreach ($import in $imports) {
        Write-KfdInfo "正在导入 $($import.Archive) 到新卷……"
        $targetMount = "type=volume,source=$($import.Volume),target=/target"
        & docker run --rm --read-only --cap-drop=ALL `
            --cap-add=CHOWN `
            --cap-add=FOWNER `
            --security-opt=no-new-privileges:true `
            --user 0:0 `
            --mount $backupMount `
            --mount $targetMount `
            --entrypoint /bin/tar `
            $imageName -xzf "/backup/$($import.Archive)" -C /target
        if ($LASTEXITCODE -ne 0) {
            throw "导入失败。当前工作区仍在使用原卷；新建的恢复卷保留供检查。"
        }
    }

    $oldWorkspace = [string]$instance.volumes.workspace
    $oldHome = [string]$instance.volumes.home

    $inspectRaw = (& docker inspect $containerId 2>$null | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($inspectRaw)) {
        throw "无法确认当前工作区容器，已停止切换以保护原数据。"
    }
    $inspect = $inspectRaw | ConvertFrom-Json | Select-Object -First 1
    if ([string]$inspect.Config.Labels."kafdino.instance" -ne [string]$instance.instanceId) {
        throw "工作区容器身份校验失败，拒绝切换。"
    }

    Write-KfdInfo "正在关闭当前工作区并切换到恢复卷……"
    & docker rm --force $containerId *> $null
    if ($LASTEXITCODE -ne 0) {
        throw "无法关闭当前工作区；原数据卷和配置未切换。"
    }
    $containerRemoved = $true

    $null = Set-KfdInstanceVolumes `
        -Root $rootPath `
        -WorkspaceVolume $workspaceVolume `
        -HomeVolume $homeVolume
    $targetConfigWritten = $true
    $switchCompleted = $true
    Exit-KfdMaintenanceLock -Lock $maintenanceLock
    $maintenanceLock = $null

    Write-KfdOk "已切换到恢复卷；原数据卷未删除。"
    if ($NoLaunch) {
        Write-KfdWarn "已跳过自动启动；需要使用恢复后的工作区时请打开 Panel.vbs，或运行 maintenance\Start.cmd。"
    } else {
        Write-KfdInfo "正在重新打开恢复后的工作区……"
        & powershell.exe -NoProfile -ExecutionPolicy Bypass `
            -File (Join-Path $PSScriptRoot "Start.ps1")
        $startExitCode = [int]$LASTEXITCODE
        if ($startExitCode -ne 0) {
            Write-KfdWarn "已切换到恢复卷，但工作区未能自动打开；请打开 Panel.vbs，或运行 maintenance\Start.cmd。"
        } else {
            Write-KfdOk "恢复后的工作区已开始启动。"
        }
    }

    Write-KfdOk "恢复完成。"
    Write-Host "恢复前备份：$($beforeRestoreBackup.Directory)"
    Write-Host "所选备份：$backupPath"
    Write-Host "原 workspace 卷仍保留：$oldWorkspace"
    Write-Host "原 home 卷仍保留：$oldHome"
    exit 0
} catch {
    if ($targetConfigWritten -and -not $switchCompleted -and $oldWorkspace -and $oldHome) {
        try {
            $null = Set-KfdInstanceVolumes `
                -Root $rootPath `
                -WorkspaceVolume $oldWorkspace `
                -HomeVolume $oldHome
            Write-KfdWarn "切换未完成，已把配置恢复到原数据卷。"
        } catch {
            Write-KfdWarn "切换失败后无法自动恢复生成配置；请不要启动工作区，并打开 Panel.vbs 的检查与维护，或运行 maintenance\Doctor.cmd。"
        }
    }
    Write-Host "恢复失败：$($_.Exception.Message)" -ForegroundColor Red
    if ($beforeRestoreBackup) {
        Write-KfdWarn "恢复前备份仍保留：$($beforeRestoreBackup.Directory)"
    }
    if ($createdVolumes.Count -gt 0) {
        Write-KfdWarn "已创建的恢复卷未自动删除：$($createdVolumes -join ', ')"
    }
    if ($containerRemoved -and -not $switchCompleted) {
        Write-KfdWarn "当前工作区容器已关闭；原卷仍保留，请打开 Panel.vbs，或运行 maintenance\Start.cmd 恢复原工作区。"
    } else {
        Write-KfdWarn "当前工作区仍使用原数据卷。"
    }
    exit 1
} finally {
    Exit-KfdMaintenanceLock -Lock $maintenanceLock
}
