# Run once to create the "Claude Sandbox" desktop shortcut.
# Right-click the file in Explorer -> Run with PowerShell.

$scriptPath   = Join-Path $PSScriptRoot "launch-sandbox.ps1"
$shortcutPath = Join-Path ([Environment]::GetFolderPath("Desktop")) "Claude Sandbox.lnk"

if (-not (Test-Path $scriptPath)) {
    Write-Host "launch-sandbox.ps1 missing at $scriptPath" -ForegroundColor Red
    exit 1
}

# Prefer VS Code's own icon; fall back to shell32 if not installed there.
$vscodeExe = "$env:LOCALAPPDATA\Programs\Microsoft VS Code\Code.exe"
if (Test-Path $vscodeExe) {
    $iconLocation = "$vscodeExe,0"
} else {
    $iconLocation = "$env:SystemRoot\System32\shell32.dll,13"  # Generic "app" icon
}

$shell = New-Object -ComObject WScript.Shell
$sc = $shell.CreateShortcut($shortcutPath)
$sc.TargetPath       = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
$sc.Arguments        = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Minimized -File `"$scriptPath`""
$sc.WorkingDirectory = $PSScriptRoot
$sc.IconLocation     = $iconLocation
$sc.Description      = "Launch Claude Code Sandbox dev container"
$sc.WindowStyle      = 7  # 7 = Minimized (taskbar blip, no big window)
$sc.Save()

Write-Host "Shortcut created: $shortcutPath" -ForegroundColor Green
Write-Host "Double-click it to launch the sandbox."
