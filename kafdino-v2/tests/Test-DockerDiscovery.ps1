[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"
$rootPath = Split-Path -Parent $PSScriptRoot
$module = Import-Module (Join-Path $rootPath "host\Kafdino.psm1") -Force -DisableNameChecking -PassThru
. (Join-Path $rootPath "host\BackupCore.ps1")

function Assert-Discovery {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw "[FAIL] $Message" }
    Write-Host "[PASS] $Message" -ForegroundColor Green
}

function New-ProbeResult {
    param([int]$Code = 0, [string]$Output = "", [string]$ErrorText = "", [switch]$TimedOut)
    return [pscustomobject]@{ TimedOut = [bool]$TimedOut; ExitCode = $Code; Output = $Output; Error = $ErrorText }
}

# Replace Docker and delays in this isolated module session. No container,
# configuration, daemon, or user data is touched by these tests.
& $module {
    function script:Invoke-KfdDockerWithTimeout {
        param([string[]]$Arguments, [int]$TimeoutMilliseconds)
        $script:calls.Add([pscustomobject]@{ Arguments = $Arguments; Timeout = $TimeoutMilliseconds })
        if ($Arguments[0] -ne "ps") { throw "Unexpected Docker mutation or inspect: $($Arguments -join ' ')" }
        if ($script:results.Count -eq 0) { throw "Unexpected extra Docker call" }
        return $script:results.Dequeue()
    }
    function script:Start-Sleep {
        param([int]$Milliseconds)
        $script:delays.Add($Milliseconds)
    }
    function script:Resolve-KfdRoot { param([string]$Root) return $Root }
    function script:Get-KfdInstance {
        param([string]$Root)
        return [pscustomobject]@{ instanceId = "fixture-instance"; powerMode = "balanced" }
    }
    function script:Get-KfdRuntimeHash { param([string]$Root) return "fixture-hash" }
    function script:Set-KfdDockerEnvironment { param([string]$Root) }
}

function Set-ProbeResults {
    param([object[]]$Results)
    & $module {
        param($Items)
        $script:results = New-Object System.Collections.Queue
        foreach ($item in $Items) { $script:results.Enqueue($item) }
        $script:calls = New-Object 'System.Collections.Generic.List[object]'
        $script:delays = New-Object 'System.Collections.Generic.List[int]'
    } -Items $Results
}

function Get-ProbeTrace {
    return (& $module { [pscustomobject]@{ Calls = $script:calls.ToArray(); Delays = $script:delays.ToArray() } })
}

function Get-DiscoveryError {
    param([scriptblock]$Action = { Get-KfdInstanceContainerIds -InstanceId "fixture-instance" })
    try { $null = & $Action } catch { return $_.Exception.Message }
    throw "Expected discovery to fail"
}

Set-ProbeResults @((New-ProbeResult -Output "abc123`r`ndef456`n"))
$ids = @(Get-KfdInstanceContainerIds -InstanceId "fixture-instance")
$trace = Get-ProbeTrace
Assert-Discovery (($ids -join ',') -eq 'abc123,def456' -and $trace.Calls.Count -eq 1 -and $trace.Delays.Count -eq 0) "正常查询立即返回所有容器，无额外等待"
Assert-Discovery (($trace.Calls[0].Arguments -join '|') -eq 'ps|-a|--filter|label=kafdino.instance=fixture-instance|--format|{{.ID}}') "查询始终限定当前实例并包含已停止容器"

Set-ProbeResults @((New-ProbeResult))
Assert-Discovery (@(Get-KfdInstanceContainerIds -InstanceId "fixture-instance").Count -eq 0) "成功的空列表表示尚未创建容器"

Set-ProbeResults @((New-ProbeResult -TimedOut), (New-ProbeResult -Code 1 -ErrorText 'unexpected EOF'), (New-ProbeResult -Output "abc123`n"))
$ids = @(Get-KfdInstanceContainerIds -InstanceId "fixture-instance")
$trace = Get-ProbeTrace
Assert-Discovery (($ids -join ',') -eq 'abc123' -and ($trace.Calls.Timeout -join ',') -eq '5000,10000,15000' -and ($trace.Delays -join ',') -eq '1000,2000') "超时和瞬时断连自动恢复，逐步增加等待且最多三次"

foreach ($transientError in @(
    'Cannot connect to the Docker daemon',
    'open //./pipe/docker_engine: The system cannot find the file specified.',
    'request returned 503 Service Unavailable for API route'
)) {
    Set-ProbeResults @((New-ProbeResult -Code 1 -ErrorText $transientError), (New-ProbeResult -Output 'abc123'))
    $ids = @(Get-KfdInstanceContainerIds -InstanceId "fixture-instance")
    Assert-Discovery ($ids.Count -eq 1 -and (Get-ProbeTrace).Calls.Count -eq 2) "引擎连接或服务暂不可用可自动恢复：$transientError"
}

foreach ($permanentError in @(
    'permission denied while trying to connect to the docker API',
    'Access is denied.',
    'unknown flag: --invalid',
    'client version 1.20 is too old. Minimum supported API version is 1.24',
    'unexpected configuration failure'
)) {
    Set-ProbeResults @((New-ProbeResult -Code 1 -ErrorText $permanentError))
    $message = Get-DiscoveryError
    $trace = Get-ProbeTrace
    Assert-Discovery ($trace.Calls.Count -eq 1 -and $trace.Delays.Count -eq 0 -and $message.Contains($permanentError) -and $message.Contains('退出码 1')) "明确错误保留原始原因并立即停止：$permanentError"
}

Set-ProbeResults @((New-ProbeResult -TimedOut), (New-ProbeResult -TimedOut), (New-ProbeResult -TimedOut))
$message = Get-DiscoveryError
Assert-Discovery ((Get-ProbeTrace).Calls.Count -eq 3 -and $message.Contains('已尝试 3 次') -and $message.Contains('15 秒内未响应')) "持续超时有界退出，不能伪装成空列表"

Set-ProbeResults @((New-ProbeResult -Code 1 -Output 'configuration error on stdout'))
Assert-Discovery ((Get-DiscoveryError).Contains('configuration error on stdout')) "stderr 为空时仍保留 stdout 中的失败原因"

foreach ($operation in @(
    { Remove-KfdStaleContainers -Root 'fixture-root' },
    { Set-KfdContainerPowerMode -Root 'fixture-root' },
    { Get-KfdSingleInstanceContainerId -InstanceId 'fixture-instance' -NotFoundMessage 'missing fixture' }
)) {
    Set-ProbeResults @((New-ProbeResult -TimedOut), (New-ProbeResult -TimedOut), (New-ProbeResult -TimedOut))
    $message = Get-DiscoveryError -Action $operation
    $trace = Get-ProbeTrace
    Assert-Discovery ($trace.Calls.Count -eq 3 -and @($trace.Calls | Where-Object { $_.Arguments[0] -ne 'ps' }).Count -eq 0 -and $message.Contains('已尝试 3 次')) "查询失败后调用方停止，不执行删除、更新或备份：$operation"
}

Set-ProbeResults @((New-ProbeResult -TimedOut), (New-ProbeResult -Output 'abc123'))
$backupId = Get-KfdSingleInstanceContainerId -InstanceId 'fixture-instance' -NotFoundMessage 'missing fixture'
Assert-Discovery ($backupId -eq 'abc123') "备份入口也可在查询恢复后继续"

Set-ProbeResults @((New-ProbeResult -Output "abc123`ndef456"))
Assert-Discovery ((Get-DiscoveryError -Action { Get-KfdSingleInstanceContainerId -InstanceId 'fixture-instance' -NotFoundMessage 'missing fixture' }).Contains('2 个')) "多个容器仍阻止备份，避免选择错误对象"

Write-Host "Docker discovery checks passed." -ForegroundColor Green
