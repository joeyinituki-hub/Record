# Kafdino Sandbox Launcher
# Ensures Docker Desktop is up, then opens VS Code directly inside the dev container.
# Invoked by the desktop shortcut created by install-shortcut.ps1.

$ErrorActionPreference = "Stop"

# --- Config (path-relative; works wherever this folder lives) ---
# launch-sandbox.ps1 在 <Workspace>/notify-bridge/,父目录就是工作区根
$WORKSPACE           = Split-Path -Parent $PSScriptRoot
$CONTAINER_WORKSPACE = "/home/coder/workspace"
$DOCKER_EXE          = "$env:ProgramFiles\Docker\Docker\Docker Desktop.exe"
$READY_TIMEOUT_SEC   = 120
$POLL_INTERVAL_SEC   = 2
$LOG_PATH            = Join-Path $PSScriptRoot "launcher.log"

function Rotate-Log($path) {
    if ((Test-Path $path) -and (Get-Item $path).Length -gt 1MB) {
        $lines = Get-Content $path
        $keep  = $lines[([int]($lines.Count / 2))..($lines.Count - 1)]
        $keep | Set-Content $path
        "$(Get-Date -Format o)  [log rotated, kept $($keep.Count)/$($lines.Count) lines]" | Add-Content $path
    }
}

function Log($msg) {
    Rotate-Log $LOG_PATH
    "$(Get-Date -Format o)  $msg" | Add-Content $LOG_PATH
}

function Show-Error($text) {
    Add-Type -AssemblyName System.Windows.Forms
    [System.Windows.Forms.MessageBox]::Show($text, "Kafdino Sandbox", "OK", "Error") | Out-Null
}

Log "=== launcher start ==="
Log "WORKSPACE = $WORKSPACE"

# --- 1. Sanity: workspace exists ---
if (-not (Test-Path (Join-Path $WORKSPACE ".devcontainer\devcontainer.json"))) {
    Log "FATAL: devcontainer.json not found under $WORKSPACE"
    Show-Error "devcontainer.json not found under:`n$WORKSPACE`n`n请确认 launch-sandbox.ps1 所在的 notify-bridge\ 目录,父目录是否含有 .devcontainer\devcontainer.json"
    exit 1
}

# --- 2. Ensure Docker Desktop process is running ---
$dockerProc = Get-Process "Docker Desktop" -ErrorAction SilentlyContinue
if (-not $dockerProc) {
    if (-not (Test-Path $DOCKER_EXE)) {
        Log "FATAL: Docker Desktop not installed at $DOCKER_EXE"
        Show-Error "Docker Desktop not found at:`n$DOCKER_EXE"
        exit 1
    }
    Log "Starting Docker Desktop..."
    Start-Process $DOCKER_EXE | Out-Null
} else {
    Log "Docker Desktop process already running (pid=$($dockerProc.Id))"
}

# --- 3. Wait for docker engine to respond ---
Log "Polling docker engine (timeout ${READY_TIMEOUT_SEC}s)..."
$deadline = (Get-Date).AddSeconds($READY_TIMEOUT_SEC)
$ready = $false
while ((Get-Date) -lt $deadline) {
    docker info 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0) { $ready = $true; break }
    Start-Sleep -Seconds $POLL_INTERVAL_SEC
}
if (-not $ready) {
    Log "FATAL: docker engine did not become ready within ${READY_TIMEOUT_SEC}s"
    Show-Error "Docker engine did not become ready in ${READY_TIMEOUT_SEC}s.`nOpen Docker Desktop manually, wait for the whale icon to stop animating, then try again."
    exit 1
}
Log "Docker engine ready"

# --- 4. Build dev-container URI ---
# VS Code convention: hex-encode UTF-8 bytes of the local workspace path.
$hex = -join ([System.Text.Encoding]::UTF8.GetBytes($WORKSPACE) | ForEach-Object { $_.ToString("x2") })
$uri = "vscode-remote://dev-container+$hex$CONTAINER_WORKSPACE"
Log "URI: $uri"

# --- 5. Locate code CLI ---
$codeCli = $null
$cmd = Get-Command "code" -ErrorAction SilentlyContinue
if ($cmd) {
    $codeCli = $cmd.Source
} else {
    $candidates = @(
        "$env:LOCALAPPDATA\Programs\Microsoft VS Code\bin\code.cmd",
        "$env:ProgramFiles\Microsoft VS Code\bin\code.cmd"
    )
    foreach ($c in $candidates) {
        if (Test-Path $c) { $codeCli = $c; break }
    }
}
if (-not $codeCli) {
    Log "FATAL: code CLI not found"
    Show-Error "VS Code CLI not found.`nMake sure VS Code is installed and 'code' is on PATH."
    exit 1
}
Log "Using code CLI: $codeCli"

# --- 6. Launch VS Code into the dev container ---
Start-Process -FilePath $codeCli -ArgumentList @("--folder-uri", $uri) -WindowStyle Hidden
Log "VS Code launched, exiting"
