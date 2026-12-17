[CmdletBinding()]
param()

# Shared by Backup.ps1 and Restore.ps1. The file intentionally only defines
# backup/container helpers so Restore can create a recovery point without
# starting a nested command session or terminating its own workflow. The
# cross-session maintenance lock lives in Kafdino.psm1 and covers every host
# entry point that mutates instance configuration or containers.

function Get-KfdSingleInstanceContainerId {
    param(
        [Parameter(Mandatory = $true)][string]$InstanceId,
        [Parameter(Mandatory = $true)][string]$NotFoundMessage
    )

    $containerIds = @(Get-KfdInstanceContainerIds -InstanceId $InstanceId)
    if ($containerIds.Count -eq 0) { throw $NotFoundMessage }
    if ($containerIds.Count -ne 1) {
        throw "检测到 $($containerIds.Count) 个属于本实例的容器；为避免备份或切换错误对象，已停止操作。请先运行 maintenance\Repair.cmd。"
    }
    return [string]$containerIds[0]
}

function Invoke-KfdBackup {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [ValidateSet("manual", "before-restore", "before-fresh-workspace")][string]$Purpose = "manual"
    )

    $ErrorActionPreference = "Stop"
    $rootPath = Resolve-KfdRoot $Root
    $instance = Get-KfdInstance $rootPath
    if ($null -eq $instance) {
        throw "尚未完成初始化。请打开 Panel.vbs，或运行 maintenance\Setup.cmd。"
    }

    Set-KfdDockerEnvironment -Root $rootPath
    $dockerInfoResult = Invoke-KfdDockerWithTimeout -Arguments @("info") -TimeoutMilliseconds 5000
    if ($dockerInfoResult.TimedOut -or $dockerInfoResult.ExitCode -ne 0) {
        throw "Docker Desktop 未运行。"
    }

    $containerId = Get-KfdSingleInstanceContainerId `
        -InstanceId ([string]$instance.instanceId) `
        -NotFoundMessage "尚未创建本实例容器；没有可用的项目镜像来执行备份。"

    $imageResult = Invoke-KfdDockerWithTimeout `
        -Arguments @("inspect", "--format", "{{.Config.Image}}", $containerId) `
        -TimeoutMilliseconds 5000
    if ($imageResult.TimedOut -or $imageResult.ExitCode -ne 0) {
        throw "无法确定容器镜像。"
    }
    $imageName = ([string]$imageResult.Output).Trim()
    if (-not $imageName) { throw "无法确定容器镜像。" }

    $pausedByUs = $false
    try {
        $runningResult = Invoke-KfdDockerWithTimeout `
            -Arguments @("inspect", "--format", "{{.State.Running}}", $containerId) `
            -TimeoutMilliseconds 5000
        if ($runningResult.TimedOut -or $runningResult.ExitCode -ne 0) {
            throw "无法确认当前工作区容器状态。"
        }
        $runningText = ([string]$runningResult.Output).Trim()
        if ($runningText -eq "true") {
            Write-KfdInfo "短暂暂停容器以获得一致备份……"
            & docker pause $containerId *> $null
            if ($LASTEXITCODE -ne 0) { throw "无法暂停容器。" }
            $pausedByUs = $true
        }

        $stamp = "{0}-{1}" -f `
            (Get-Date -Format "yyyyMMdd-HHmmss"), `
            ([guid]::NewGuid().ToString("N").Substring(0, 8))
        $directoryName = switch ($Purpose) {
            "before-restore" { "before-restore-$stamp"; break }
            "before-fresh-workspace" { "before-fresh-workspace-$stamp"; break }
            default { $stamp }
        }
        $backupDirectory = Join-Path $rootPath ".local\backups\$directoryName"
        New-Item -ItemType Directory -Path $backupDirectory | Out-Null

        $aclArguments = @("/inheritance:r", "/grant:r")
        foreach ($sidValue in Get-KfdUserSidValues) {
            $aclArguments += "*${sidValue}:(OI)(CI)F"
        }
        $aclArguments += "*S-1-5-18:(OI)(CI)F"
        & icacls.exe $backupDirectory @aclArguments | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "无法限制备份目录权限。"
        }

        $archives = @(
            [pscustomobject]@{
                Name = "workspace"
                Volume = [string]$instance.volumes.workspace
                File = "workspace.tgz"
            },
            [pscustomobject]@{
                Name = "home"
                Volume = [string]$instance.volumes.home
                File = "home.tgz"
            }
        )

        foreach ($archive in $archives) {
            Write-KfdInfo "正在备份 $($archive.Name) 卷……"
            $sourceMount = "type=volume,source=$($archive.Volume),target=/source,readonly"
            $backupMount = "type=bind,source=$backupDirectory,target=/backup"
            & docker run --rm --read-only --cap-drop=ALL `
                --cap-add=DAC_READ_SEARCH `
                --security-opt=no-new-privileges:true `
                --user 0:0 `
                --mount $sourceMount `
                --mount $backupMount `
                --entrypoint /bin/tar `
                $imageName -czf "/backup/$($archive.File)" -C /source .
            if ($LASTEXITCODE -ne 0) {
                throw "$($archive.Name) 卷打包失败。"
            }

            & docker run --rm --read-only --cap-drop=ALL `
                --security-opt=no-new-privileges:true `
                --user 0:0 `
                --mount $backupMount `
                --entrypoint /bin/tar `
                $imageName -tzf "/backup/$($archive.File)" *> $null
            if ($LASTEXITCODE -ne 0) {
                throw "$($archive.File) 完整性检查失败。"
            }
        }

        $manifest = [ordered]@{
            schemaVersion = 1
            createdAt = [DateTime]::UtcNow.ToString("o")
            purpose = $Purpose
            instanceId = $instance.instanceId
            profile = $instance.profile
            image = $imageName
            volumes = $instance.volumes
            files = @("workspace.tgz", "home.tgz")
            warning = "home.tgz contains container-local login credentials; keep this directory private."
        }
        Write-KfdAtomicText `
            -Path (Join-Path $backupDirectory "manifest.json") `
            -Content (($manifest | ConvertTo-Json -Depth 6) + "`n")

        return [pscustomobject][ordered]@{
            Directory = $backupDirectory
            Name = $directoryName
            Purpose = $Purpose
            CreatedAt = $manifest.createdAt
        }
    } finally {
        if ($pausedByUs -and $containerId) {
            & docker unpause $containerId *> $null
            if ($LASTEXITCODE -eq 0) {
                Write-KfdOk "容器已恢复运行。"
            } else {
                Write-KfdWarn "容器未能自动恢复；请在 Docker Desktop 中手动 Resume。"
            }
        }
    }
}
