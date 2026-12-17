[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Root
)

$ErrorActionPreference = "Stop"
$modulePath = Join-Path $PSScriptRoot "Kafdino.psm1"
Import-Module $modulePath -Force -DisableNameChecking

$rootPath = Resolve-KfdRoot $Root
$instance = Get-KfdInstance $rootPath
if ($null -eq $instance) {
    throw "instance.json 不存在。"
}

$pipeName = "kafdino-no-ssh-agent-$($instance.shortId)"
$readyPath = Join-Path $rootPath ".local\state\no-ssh-agent.json"
$codeHash = Get-KfdNoSshAgentCodeHash -Root $rootPath
$createdNew = $false
$mutexName = "Local\KafdinoSandboxV2-NoSshAgent-$($instance.instanceId)"
$mutex = New-Object System.Threading.Mutex($true, $mutexName, ([ref]$createdNew))
if (-not $createdNew) {
    $mutex.Dispose()
    exit 0
}

function Read-PipeBytes {
    param(
        [Parameter(Mandatory = $true)][System.IO.Pipes.NamedPipeServerStream]$Pipe,
        [Parameter(Mandatory = $true)][int]$Count
    )

    $buffer = New-Object byte[] $Count
    $offset = 0
    while ($offset -lt $Count) {
        $read = $Pipe.Read($buffer, $offset, $Count - $offset)
        if ($read -le 0) { return $null }
        $offset += $read
    }
    return $buffer
}

$readyWritten = $false
try {
    while ($true) {
        $pipe = New-Object System.IO.Pipes.NamedPipeServerStream(
            $pipeName,
            [System.IO.Pipes.PipeDirection]::InOut,
            8,
            [System.IO.Pipes.PipeTransmissionMode]::Byte,
            [System.IO.Pipes.PipeOptions]::None
        )
        try {
            if (-not $readyWritten) {
                $ready = [ordered]@{
                    schemaVersion = 1
                    pid = $PID
                    instanceId = [string]$instance.instanceId
                    pipeName = $pipeName
                    codeHash = $codeHash
                    startedAt = [DateTime]::UtcNow.ToString("o")
                }
                Write-KfdAtomicText -Path $readyPath -Content (($ready | ConvertTo-Json) + "`n")
                $readyWritten = $true
            }

            $pipe.WaitForConnection()
            while ($pipe.IsConnected) {
                $lengthBytes = Read-PipeBytes -Pipe $pipe -Count 4
                if ($null -eq $lengthBytes) { break }
                $payloadLength = (
                    ([int]$lengthBytes[0] -shl 24) -bor
                    ([int]$lengthBytes[1] -shl 16) -bor
                    ([int]$lengthBytes[2] -shl 8) -bor
                    [int]$lengthBytes[3]
                )
                if ($payloadLength -lt 1 -or $payloadLength -gt 1MB) {
                    throw "SSH agent 请求长度无效。"
                }
                $payload = Read-PipeBytes -Pipe $pipe -Count $payloadLength
                if ($null -eq $payload) { break }

                # SSH2_AGENTC_REQUEST_IDENTITIES (11) receives a valid empty
                # identity list. Every mutating or signing request is rejected.
                $response = if ($payload[0] -eq 11) {
                    [byte[]](0, 0, 0, 5, 12, 0, 0, 0, 0)
                } else {
                    [byte[]](0, 0, 0, 1, 5)
                }
                $pipe.Write($response, 0, $response.Length)
                $pipe.Flush()
            }
        } catch [System.IO.IOException] {
            # Dev Containers may close and recreate the proxy connection.
        } finally {
            $pipe.Dispose()
        }
    }
} finally {
    if (Test-Path -LiteralPath $readyPath) {
        Remove-Item -LiteralPath $readyPath -Force -ErrorAction SilentlyContinue
    }
    try { $mutex.ReleaseMutex() } catch {}
    $mutex.Dispose()
}
