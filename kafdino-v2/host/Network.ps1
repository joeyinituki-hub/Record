[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"
$rootPath = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $PSScriptRoot "Kafdino.psm1") -Force -DisableNameChecking

try {
    $rootPath = Resolve-KfdRoot $rootPath
    $instance = Get-KfdInstance $rootPath
    if ($null -eq $instance) {
        throw "尚未完成初始化。请打开 Panel.vbs，或运行 maintenance\Setup.cmd。"
    }

    Set-KfdDockerEnvironment -Root $rootPath
    $dockerInfoResult = Invoke-KfdDockerWithTimeout -Arguments @("info") -TimeoutMilliseconds 5000
    if ($dockerInfoResult.TimedOut -or $dockerInfoResult.ExitCode -ne 0) {
        throw "Docker Desktop 未运行。"
    }

    $containerResult = Invoke-KfdDockerWithTimeout `
        -Arguments @(
            "ps",
            "--filter", "label=kafdino.instance=$($instance.instanceId)",
            "--format", "{{.ID}}"
        ) `
        -TimeoutMilliseconds 5000
    $containerId = if (-not $containerResult.TimedOut -and $containerResult.ExitCode -eq 0) {
        @(
            ([string]$containerResult.Output -split "`r?`n") |
                ForEach-Object { $_.Trim() } |
                Where-Object { $_ } |
                Select-Object -First 1
        )
    } else {
        $null
    }
    if (-not $containerId) {
        if ($containerResult.TimedOut -or $containerResult.ExitCode -ne 0) {
            throw "Docker Desktop 当前无响应。请恢复 Docker 后重试。"
        }
        throw "容器尚未运行。请先打开 Panel.vbs 启动工作区，或运行 maintenance\Start.cmd，等待 VS Code 打开后再试。"
    }

    Write-Host "正在打开容器网络面板……" -ForegroundColor Cyan
    & docker exec -it -u coder $containerId /usr/local/bin/kafdino-network menu
    if ($LASTEXITCODE -ne 0) {
        throw "容器网络面板异常退出；请打开 Panel.vbs 的检查与维护，或运行 maintenance\Doctor.cmd 查看原因。"
    }
    exit 0
} catch {
    Write-Host "网络面板无法启动：$($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
