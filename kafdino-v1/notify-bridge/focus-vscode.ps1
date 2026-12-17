# Focus an existing VS Code dev container window without triggering any VS Code command.
$logFile = Join-Path $PSScriptRoot 'focus.log'

function Rotate-Log($path) {
    if ((Test-Path $path) -and (Get-Item $path).Length -gt 1MB) {
        $lines = Get-Content $path
        $keep  = $lines[([int]($lines.Count / 2))..($lines.Count - 1)]
        $keep | Set-Content $path
        "$(Get-Date -Format o)  [log rotated, kept $($keep.Count)/$($lines.Count) lines]" | Add-Content $path
    }
}

function Log($msg) {
    try {
        Rotate-Log $logFile
        "$(Get-Date -Format 'HH:mm:ss.fff') $msg" | Out-File -FilePath $logFile -Append -Encoding UTF8
    } catch {}
}

Log "---- invoked pid=$PID ----"

try {
    Add-Type -Name W -Namespace N -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
[DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr hWnd, int nCmdShow);
[DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, IntPtr ProcessId);
[DllImport("user32.dll")] public static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool fAttach);
[DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
[DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr hWnd);
'@ -ErrorAction Stop
} catch {
    Log "Add-Type failed: $_"
    exit 1
}

# Enumerate all top-level windowed processes (process name may vary: Code, Code - Insiders, etc.)
$windowed = Get-Process | Where-Object { $_.MainWindowHandle -ne 0 -and $_.MainWindowTitle }
Log "total windowed processes: $($windowed.Count)"

# Primary: match Code process whose title contains the dev container name.
# devcontainer.json 的 "name" 字段是 "Kafdino Sandbox",VS Code 把它显示在窗口标题里。
$target = $windowed | Where-Object {
    $_.ProcessName -eq "Code" -and
    $_.MainWindowTitle -match "Kafdino Sandbox"
} | Select-Object -First 1

# Fallback 1: 兼容旧的 "Claude Code Sandbox" 容器名(迁移期间可能并存)
if (-not $target) {
    $target = $windowed | Where-Object {
        $_.ProcessName -eq "Code" -and $_.MainWindowTitle -match "Claude Code Sandbox"
    } | Select-Object -First 1
}

# Fallback 2: any Code process whose title mentions Dev Container.
if (-not $target) {
    $target = $windowed | Where-Object {
        $_.ProcessName -eq "Code" -and $_.MainWindowTitle -match "Dev Container"
    } | Select-Object -First 1
}

if (-not $target) {
    Log "no target found. Dumping Code processes only:"
    $windowed | Where-Object { $_.ProcessName -eq "Code" } | ForEach-Object {
        Log ("  PID={0} Title=[{1}]" -f $_.Id, $_.MainWindowTitle)
    }
    exit 0
}

Log ("target: PID={0} Name={1} Title={2}" -f $target.Id, $target.ProcessName, $target.MainWindowTitle)
$h = $target.MainWindowHandle

# Restore if minimized.
if ([N.W]::IsIconic($h)) {
    Log "window minimized, restoring"
    [N.W]::ShowWindowAsync($h, 9) | Out-Null   # SW_RESTORE
}

# AttachThreadInput trick to bypass Windows foreground lock.
$fg       = [N.W]::GetForegroundWindow()
$fgThread = [N.W]::GetWindowThreadProcessId($fg, [IntPtr]::Zero)
$myThread = [N.W]::GetCurrentThreadId()
Log "fgHwnd=$fg fgThread=$fgThread myThread=$myThread"

$attached = $false
if ($fgThread -and $fgThread -ne $myThread) {
    $attached = [N.W]::AttachThreadInput($myThread, $fgThread, $true)
    Log "AttachThreadInput attach: $attached"
}

[N.W]::BringWindowToTop($h) | Out-Null
$sfw = [N.W]::SetForegroundWindow($h)
Log "SetForegroundWindow returned: $sfw"

if ($attached) {
    [N.W]::AttachThreadInput($myThread, $fgThread, $false) | Out-Null
}

Log "done"
