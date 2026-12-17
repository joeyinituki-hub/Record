[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Root
)

$ErrorActionPreference = "Stop"
$modulePath = Join-Path (Split-Path -Parent $PSScriptRoot) "Kafdino.psm1"
Import-Module $modulePath -Force -DisableNameChecking

$rootPath = Resolve-KfdRoot $Root
$instance = Get-KfdInstance $rootPath
$logPath = Join-Path $rootPath ".local\logs\focus.log"
$userDataPath = [System.IO.Path]::GetFullPath((Get-KfdVsCodeUserDataPath -Root $rootPath))
$titleMarker = "[KFD-$($instance.shortId.ToUpperInvariant())]"

function Write-FocusLog {
    param([string]$Message)
    try {
        if ((Test-Path -LiteralPath $logPath) -and (Get-Item -LiteralPath $logPath).Length -gt 1MB) {
            Move-Item -LiteralPath $logPath -Destination "$logPath.1" -Force
        }
        "$(Get-Date -Format o) $Message" | Add-Content -LiteralPath $logPath -Encoding UTF8
    } catch {}
}

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace KafdinoV2 {
    public static class NativeWindow {
        [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
        [DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr hWnd, int nCmdShow);
        [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
        [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, IntPtr processId);
        [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool attach);
        [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
        [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr hWnd);
    }
}
'@

function Test-ProcessBelongsToUserData {
    param(
        [Parameter(Mandatory = $true)][int]$ProcessId,
        [Parameter(Mandatory = $true)][hashtable]$ProcessTable
    )

    $currentId = $ProcessId
    for ($depth = 0; $depth -lt 12 -and $currentId -gt 0; $depth++) {
        if (-not $ProcessTable.ContainsKey($currentId)) { return $false }
        $processInfo = $ProcessTable[$currentId]
        if ($processInfo.CommandLine -and
            $processInfo.CommandLine.IndexOf($userDataPath, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
            return $true
        }
        $currentId = [int]$processInfo.ParentProcessId
    }
    return $false
}

try {
    $windowed = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
        $_.ProcessName -like "Code*" -and $_.MainWindowHandle -ne 0 -and $_.MainWindowTitle
    })

    $target = $windowed | Where-Object {
        $_.MainWindowTitle.IndexOf($titleMarker, [StringComparison]::OrdinalIgnoreCase) -ge 0
    } | Select-Object -First 1

    if (-not $target) {
        $processTable = @{}
        try {
            foreach ($processInfo in Get-CimInstance Win32_Process -Filter "Name LIKE 'Code%.exe'") {
                $processTable[[int]$processInfo.ProcessId] = $processInfo
            }
            $target = $windowed | Where-Object {
                Test-ProcessBelongsToUserData -ProcessId $_.Id -ProcessTable $processTable
            } | Select-Object -First 1
        } catch {
            Write-FocusLog "CIM fallback unavailable: $($_.Exception.Message)"
        }
    }

    if (-not $target) {
        Write-FocusLog "no matching VS Code window; marker=$titleMarker userData=$userDataPath"
        exit 2
    }

    $handle = $target.MainWindowHandle
    if ([KafdinoV2.NativeWindow]::IsIconic($handle)) {
        [KafdinoV2.NativeWindow]::ShowWindowAsync($handle, 9) | Out-Null
    }

    $foreground = [KafdinoV2.NativeWindow]::GetForegroundWindow()
    $foregroundThread = [KafdinoV2.NativeWindow]::GetWindowThreadProcessId(
        $foreground,
        [IntPtr]::Zero
    )
    $currentThread = [KafdinoV2.NativeWindow]::GetCurrentThreadId()
    $attached = $false
    if ($foregroundThread -and $foregroundThread -ne $currentThread) {
        $attached = [KafdinoV2.NativeWindow]::AttachThreadInput(
            $currentThread,
            $foregroundThread,
            $true
        )
    }

    [KafdinoV2.NativeWindow]::BringWindowToTop($handle) | Out-Null
    $focused = [KafdinoV2.NativeWindow]::SetForegroundWindow($handle)

    if ($attached) {
        [KafdinoV2.NativeWindow]::AttachThreadInput(
            $currentThread,
            $foregroundThread,
            $false
        ) | Out-Null
    }

    Write-FocusLog "focused=$focused pid=$($target.Id) title=$($target.MainWindowTitle)"
    if ($focused) { exit 0 } else { exit 3 }
} catch {
    Write-FocusLog "fatal: $($_.Exception.Message)"
    exit 1
}
