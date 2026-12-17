# Kafdino Sandbox Notify Bridge
# Listens for HTTP POST from container, triggers Windows toast.
# Lifecycle: launched by devcontainer.json initializeCommand,
#            self-terminates when sandbox container stops.

$ErrorActionPreference = "Continue"
$PORT        = 42729
$SCRIPT_DIR  = Split-Path -Parent $MyInvocation.MyCommand.Path
$TOKEN_PATH  = Join-Path $SCRIPT_DIR "token.txt"
$LOG_PATH    = Join-Path $SCRIPT_DIR "listener.log"
$VOLUME_NAME = "kafdino-sandbox-home"    # 识别沙盒容器用的卷名(必须与 devcontainer.json 一致)
$IDLE_HARD_LIMIT_HOURS = 8               # 兜底:8 小时无活动强制退出

# ★ 安全关键:Launch URL 硬编码在此,容器端无权影响。
#   协议本身指向 focus-vscode.ps1(见 ARCHITECTURE.md "通知桥"),负责聚焦已有 VS Code 窗口。
$WORKSPACE_URL = "claudesandbox://focus"

function Rotate-Log($path) {
    if ((Test-Path $path) -and (Get-Item $path).Length -gt 1MB) {
        $lines = Get-Content $path
        $keep  = $lines[([int]($lines.Count / 2))..($lines.Count - 1)]
        $keep | Set-Content $path
        "$(Get-Date -Format o)  [log rotated, kept $($keep.Count)/$($lines.Count) lines]" | Add-Content $path
    }
}

# --- 幂等:已有 listener 占用则静默退出 ---
try {
    $probe = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, $PORT)
    $probe.Start(); $probe.Stop()
} catch {
    "$(Get-Date -Format o)  port $PORT busy (another instance?), exit" | Add-Content $LOG_PATH
    exit 0
}

if (-not (Test-Path $TOKEN_PATH)) {
    "FATAL: token.txt missing at $TOKEN_PATH" | Add-Content $LOG_PATH
    exit 1
}
$expectedToken = (Get-Content $TOKEN_PATH -Raw).Trim()
if ($expectedToken.Length -lt 32) {
    "FATAL: token too short (<32 chars)" | Add-Content $LOG_PATH
    exit 1
}

# 限流状态
$script:windowStart = [DateTime]::UtcNow
$script:windowCount = 0

function Test-RateLimit {
    $now = [DateTime]::UtcNow
    if (($now - $script:windowStart).TotalSeconds -ge 60) {
        $script:windowStart = $now
        $script:windowCount = 0
    }
    $script:windowCount++
    return ($script:windowCount -le 10)
}

function Test-SandboxRunning {
    try {
        $out = docker ps --filter "volume=$VOLUME_NAME" --format "{{.ID}}" 2>$null
        return -not [string]::IsNullOrWhiteSpace(($out | Out-String).Trim())
    } catch {
        # docker 不可用时保守认定"还在跑",避免误杀
        return $true
    }
}

$listener = New-Object System.Net.HttpListener
# ★ 安全关键:绑 loopback 而非 +/0.0.0.0,物理隔绝 LAN
$listener.Prefixes.Add("http://127.0.0.1:$PORT/notify/")
try {
    $listener.Start()
} catch [System.Net.HttpListenerException] {
    if ($_.Exception.ErrorCode -eq 5) {
        "FATAL: URL ACL missing. Run once as admin:" | Add-Content $LOG_PATH
        "  netsh http add urlacl url=http://127.0.0.1:$PORT/notify/ user=`"$env:USERNAME`"" | Add-Content $LOG_PATH
    } else {
        "FATAL: cannot bind 127.0.0.1:$PORT  -  $_" | Add-Content $LOG_PATH
    }
    exit 1
}
Rotate-Log $LOG_PATH
"$(Get-Date -Format o)  started on 127.0.0.1:$PORT (tracks volume $VOLUME_NAME)" | Add-Content $LOG_PATH

$lastActivity = [DateTime]::UtcNow
$contextTask = $null
$everSeenSandbox = $false   # 兜底:从未见过 container(首次 Reopen + 镜像 build 期间)不自杀

try {
    while ($listener.IsListening) {
        # 幂等获取 task:已有 pending 就复用,避免重复 Accept 泄漏
        if ($null -eq $contextTask -or $contextTask.IsCompleted) {
            $contextTask = $listener.GetContextAsync()
        }

        # 每 60s 轮询一次,利用这个间隔做健康检查
        if (-not $contextTask.Wait(60000)) {
            $running = Test-SandboxRunning
            if ($running) {
                $everSeenSandbox = $true
            } elseif ($everSeenSandbox) {
                "$(Get-Date -Format o)  sandbox container stopped, self-terminate" | Add-Content $LOG_PATH
                break
            }
            if (([DateTime]::UtcNow - $lastActivity).TotalHours -gt $IDLE_HARD_LIMIT_HOURS) {
                "$(Get-Date -Format o)  idle >${IDLE_HARD_LIMIT_HOURS}h hard limit, exit" | Add-Content $LOG_PATH
                break
            }
            continue
        }

        $ctx = $contextTask.Result
        $contextTask = $null
        $lastActivity = [DateTime]::UtcNow

        try {
            $req = $ctx.Request
            $res = $ctx.Response
            $remote = $req.RemoteEndPoint.Address.ToString()

            # --- 鉴权 ---
            $tok = $req.Headers["X-Notify-Token"]
            if ($tok -ne $expectedToken) {
                $res.StatusCode = 401
                "$(Get-Date -Format o)  401 from $remote" | Add-Content $LOG_PATH
                $res.Close(); continue
            }

            # --- 限流 ---
            if (-not (Test-RateLimit)) {
                $res.StatusCode = 429
                "$(Get-Date -Format o)  429 rate-limited" | Add-Content $LOG_PATH
                $res.Close(); continue
            }

            # --- 读 body & 截长 ---
            $reader = New-Object System.IO.StreamReader($req.InputStream, [System.Text.Encoding]::UTF8)
            $body = $reader.ReadToEnd()
            $reader.Dispose()
            if ($body.Length -gt 200) { $body = $body.Substring(0, 197) + "..." }
            if ([string]::IsNullOrWhiteSpace($body)) { $body = "Sandbox 有更新" }

            # --- 弹 toast(点击跳转 VS Code)---
            $binding = New-BTBinding -Children `
                (New-BTText -Text "Kafdino Sandbox"), `
                (New-BTText -Text $body)
            $content = New-BTContent `
                -Visual (New-BTVisual -BindingGeneric $binding) `
                -Launch $WORKSPACE_URL `
                -ActivationType Protocol
            Submit-BTNotification -Content $content

            $res.StatusCode = 200
            $res.Close()
        } catch {
            "$(Get-Date -Format o)  ERR: $_" | Add-Content $LOG_PATH
            try { $ctx.Response.StatusCode = 500; $ctx.Response.Close() } catch {}
        }
    }
} finally {
    $listener.Stop()
    "$(Get-Date -Format o)  stopped" | Add-Content $LOG_PATH
}
