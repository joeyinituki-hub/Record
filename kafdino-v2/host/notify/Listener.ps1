[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Root
)

$ErrorActionPreference = "Stop"
$modulePath = Join-Path (Split-Path -Parent $PSScriptRoot) "Kafdino.psm1"
Import-Module $modulePath -Force -DisableNameChecking

$rootPath = Resolve-KfdRoot $Root
$instance = Get-KfdInstance $rootPath
if ($null -eq $instance) {
    throw "instance.json 不存在。"
}

$logPath = Join-Path $rootPath ".local\logs\listener.log"
$readyPath = Join-Path $rootPath ".local\listener.ready.json"
$tokenPath = Join-Path $rootPath ".local\secrets\notify-token"
$codeHash = Get-KfdListenerCodeHash -Root $rootPath
$versions = Get-KfdVersions -Root $rootPath
$burntToastManifest = Get-KfdBurntToastManifest -Version ([string]$versions.BURNTOAST_VERSION)
if (-not $burntToastManifest) {
    throw "BurntToast $($versions.BURNTOAST_VERSION) 不存在；请打开 Panel.vbs，或运行 maintenance\Setup.cmd / maintenance\Repair.cmd。"
}
Get-Module BurntToast | Where-Object { $_.Version -ne [version]$versions.BURNTOAST_VERSION } |
    Remove-Module -Force -ErrorAction SilentlyContinue
$loadedBurntToast = Import-Module $burntToastManifest -Force -PassThru -ErrorAction Stop
if ($loadedBurntToast.Version -ne [version]$versions.BURNTOAST_VERSION) {
    throw "BurntToast 版本不匹配：$($loadedBurntToast.Version)。"
}
$notificationUri = Set-KfdNotificationProtocol -Root $rootPath

function Write-ListenerLog {
    param([string]$Message)
    try {
        if ((Test-Path -LiteralPath $logPath) -and (Get-Item -LiteralPath $logPath).Length -gt 1MB) {
            $archive = "$logPath.1"
            Move-Item -LiteralPath $logPath -Destination $archive -Force
        }
        "$(Get-Date -Format o) $Message" | Add-Content -LiteralPath $logPath -Encoding UTF8
    } catch {}
}

function Send-HttpResponse {
    param(
        [Parameter(Mandatory = $true)][System.Net.Sockets.NetworkStream]$Stream,
        [Parameter(Mandatory = $true)][int]$StatusCode,
        [Parameter(Mandatory = $true)][string]$StatusText,
        [Parameter(Mandatory = $true)][string]$Body,
        [string]$ContentType = "text/plain; charset=utf-8"
    )
    $bodyBytes = [System.Text.Encoding]::UTF8.GetBytes($Body)
    $header = "HTTP/1.1 $StatusCode $StatusText`r`n" +
        "Content-Type: $ContentType`r`n" +
        "Content-Length: $($bodyBytes.Length)`r`n" +
        "Connection: close`r`n" +
        "Cache-Control: no-store`r`n`r`n"
    $headerBytes = [System.Text.Encoding]::ASCII.GetBytes($header)
    $Stream.Write($headerBytes, 0, $headerBytes.Length)
    $Stream.Write($bodyBytes, 0, $bodyBytes.Length)
    $Stream.Flush()
}

function Read-HttpRequest {
    param([Parameter(Mandatory = $true)][System.Net.Sockets.NetworkStream]$Stream)

    $Stream.ReadTimeout = 2500
    $Stream.WriteTimeout = 2500
    $headerBuffer = New-Object System.Collections.Generic.List[byte]
    $matched = 0
    $terminator = [byte[]](13, 10, 13, 10)

    while ($headerBuffer.Count -lt 8192 -and $matched -lt 4) {
        $value = $Stream.ReadByte()
        if ($value -lt 0) { throw "连接在请求头结束前关闭。" }
        $byteValue = [byte]$value
        $headerBuffer.Add($byteValue)
        if ($byteValue -eq $terminator[$matched]) {
            $matched++
        } elseif ($byteValue -eq $terminator[0]) {
            $matched = 1
        } else {
            $matched = 0
        }
    }
    if ($matched -ne 4) { throw "请求头过大或不完整。" }

    $headerText = [System.Text.Encoding]::ASCII.GetString($headerBuffer.ToArray())
    $lines = $headerText.Split(@("`r`n"), [System.StringSplitOptions]::None)
    $requestParts = $lines[0].Split(" ")
    if ($requestParts.Count -ne 3) { throw "无效请求行。" }

    $headers = @{}
    for ($index = 1; $index -lt $lines.Count; $index++) {
        if (-not $lines[$index]) { continue }
        $separator = $lines[$index].IndexOf(":")
        if ($separator -le 0) { throw "无效请求头。" }
        $name = $lines[$index].Substring(0, $separator).Trim().ToLowerInvariant()
        $value = $lines[$index].Substring($separator + 1).Trim()
        $headers[$name] = $value
    }

    if ($headers.ContainsKey("transfer-encoding")) {
        throw "不接受 Transfer-Encoding。"
    }
    $contentLength = 0
    if ($headers.ContainsKey("content-length")) {
        if (-not [int]::TryParse($headers["content-length"], [ref]$contentLength)) {
            throw "Content-Length 无效。"
        }
    }
    if ($contentLength -lt 0 -or $contentLength -gt 512) {
        throw "请求正文过大。"
    }

    $bodyBytes = New-Object byte[] $contentLength
    $read = 0
    while ($read -lt $contentLength) {
        $count = $Stream.Read($bodyBytes, $read, $contentLength - $read)
        if ($count -le 0) { throw "请求正文不完整。" }
        $read += $count
    }

    return [pscustomobject]@{
        Method = $requestParts[0].ToUpperInvariant()
        Path = $requestParts[1]
        Headers = $headers
        Body = [System.Text.Encoding]::UTF8.GetString($bodyBytes)
    }
}

function Test-FixedToken {
    param([string]$Actual, [string]$Expected)

    if ([string]::IsNullOrWhiteSpace($Actual) -or
        [string]::IsNullOrWhiteSpace($Expected) -or
        $Actual.Length -lt 40 -or
        $Expected.Length -lt 40) {
        return $false
    }
    $actualBytes = [System.Text.Encoding]::UTF8.GetBytes($Actual)
    $expectedBytes = [System.Text.Encoding]::UTF8.GetBytes($Expected)
    if ($actualBytes.Length -ne $expectedBytes.Length) { return $false }
    $difference = 0
    for ($index = 0; $index -lt $actualBytes.Length; $index++) {
        $difference = $difference -bor ($actualBytes[$index] -bxor $expectedBytes[$index])
    }
    return ($difference -eq 0)
}

function Get-ValidatedNotifyToken {
    param([Parameter(Mandatory = $true)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "通知 token 文件不存在。"
    }
    try {
        $token = (Get-Content -LiteralPath $Path -Raw -Encoding ASCII -ErrorAction Stop).Trim()
    } catch {
        throw "无法读取通知 token。"
    }
    if ([string]::IsNullOrWhiteSpace($token) -or $token.Length -lt 40) {
        throw "通知 token 无效或过短。"
    }
    return $token
}

$createdNew = $false
$mutexName = "Local\KafdinoSandboxV2-$($instance.instanceId)"
$mutex = New-Object System.Threading.Mutex($true, $mutexName, ([ref]$createdNew))
if (-not $createdNew) {
    $mutex.Dispose()
    exit 0
}

$tcpListener = $null
$recentNotifications = New-Object System.Collections.Generic.Queue[datetime]
$notificationTitle = "Kafdino Sandbox v2"

try {
    $tcpListener = New-Object System.Net.Sockets.TcpListener(
        [System.Net.IPAddress]::Loopback,
        [int]$instance.notifyPort
    )
    $tcpListener.Start(16)

    $ready = [ordered]@{
        schemaVersion = 1
        pid = $PID
        instanceId = $instance.instanceId
        root = $rootPath
        port = [int]$instance.notifyPort
        codeHash = $codeHash
        startedAt = [DateTime]::UtcNow.ToString("o")
    }
    Write-KfdAtomicText -Path $readyPath -Content (($ready | ConvertTo-Json) + "`n")
    Write-ListenerLog "started pid=$PID port=$($instance.notifyPort) instance=$($instance.shortId)"

    while ($true) {
        if (-not $tcpListener.Pending()) {
            Start-Sleep -Milliseconds 80
            continue
        }

        $client = $tcpListener.AcceptTcpClient()
        try {
            $client.NoDelay = $true
            # A local process must not be able to monopolize the single-threaded
            # listener by opening a connection and sending an incomplete request.
            $client.ReceiveTimeout = 5000
            $client.SendTimeout = 5000
            $stream = $client.GetStream()
            try {
                $request = Read-HttpRequest -Stream $stream
                $healthPath = "/health/$($instance.shortId)"
                $notifyPath = "/notify/$($instance.shortId)"

                if ($request.Method -eq "GET" -and $request.Path -eq $healthPath) {
                    $health = [ordered]@{
                        ok = $true
                        instanceId = $instance.instanceId
                        pid = $PID
                        codeHash = $codeHash
                    }
                    Send-HttpResponse -Stream $stream -StatusCode 200 -StatusText "OK" `
                        -Body ($health | ConvertTo-Json -Compress) -ContentType "application/json; charset=utf-8"
                    continue
                }

                if ($request.Method -ne "POST" -or $request.Path -ne $notifyPath) {
                    Send-HttpResponse -Stream $stream -StatusCode 404 -StatusText "Not Found" -Body "not found"
                    continue
                }

                try {
                    $expectedToken = Get-ValidatedNotifyToken -Path $tokenPath
                } catch {
                    Send-HttpResponse -Stream $stream -StatusCode 503 -StatusText "Service Unavailable" `
                        -Body "notification unavailable"
                    Write-ListenerLog "notification unavailable: $($_.Exception.Message)"
                    continue
                }
                $actualToken = if ($request.Headers.ContainsKey("x-notify-token")) {
                    [string]$request.Headers["x-notify-token"]
                } else {
                    $null
                }
                if (-not (Test-FixedToken -Actual $actualToken -Expected $expectedToken)) {
                    Send-HttpResponse -Stream $stream -StatusCode 401 -StatusText "Unauthorized" -Body "unauthorized"
                    Write-ListenerLog "rejected notification with invalid token"
                    continue
                }

                $now = [DateTime]::UtcNow
                while ($recentNotifications.Count -gt 0 -and
                    ($now - $recentNotifications.Peek()).TotalSeconds -ge 60) {
                    $null = $recentNotifications.Dequeue()
                }
                if ($recentNotifications.Count -ge 10) {
                    Send-HttpResponse -Stream $stream -StatusCode 429 -StatusText "Too Many Requests" -Body "rate limited"
                    Write-ListenerLog "rate limited"
                    continue
                }
                $recentNotifications.Enqueue($now)

                $message = [regex]::Replace($request.Body, "[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]", " ").Trim()
                if (-not $message) { $message = "沙盒有更新" }
                if ($message.Length -gt 200) {
                    $message = $message.Substring(0, 197) + "..."
                }

                # Match the working v1 design: submit a real Windows Toast,
                # not the legacy tray balloon that Windows 11 may suppress.
                $binding = New-BTBinding -Children `
                    (New-BTText -Text $notificationTitle), `
                    (New-BTText -Text $message)
                $content = New-BTContent `
                    -Visual (New-BTVisual -BindingGeneric $binding) `
                    -Launch $notificationUri `
                    -ActivationType Protocol
                Submit-BTNotification -Content $content
                Send-HttpResponse -Stream $stream -StatusCode 200 -StatusText "OK" -Body "ok"
                Write-ListenerLog "toast submitted"
            } finally {
                $stream.Dispose()
            }
        } catch {
            Write-ListenerLog "request error: $($_.Exception.Message)"
            try {
                $stream = $client.GetStream()
                Send-HttpResponse -Stream $stream -StatusCode 400 -StatusText "Bad Request" -Body "bad request"
            } catch {}
        } finally {
            $client.Dispose()
        }
    }
} catch {
    Write-ListenerLog "fatal: $($_.Exception.Message)"
    throw
} finally {
    if ($null -ne $tcpListener) {
        try { $tcpListener.Stop() } catch {}
    }
    if (Test-Path -LiteralPath $readyPath) {
        Remove-Item -LiteralPath $readyPath -Force -ErrorAction SilentlyContinue
    }
    try { $mutex.ReleaseMutex() } catch {}
    $mutex.Dispose()
    Write-ListenerLog "stopped"
}
