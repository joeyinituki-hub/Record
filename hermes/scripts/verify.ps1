[CmdletBinding()]
param(
    [switch]$SkipDocker
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$env:PYTHONDONTWRITEBYTECODE = '1'

foreach ($relative in @('scripts\hermes-v2.ps1', 'scripts\launcher.ps1')) {
    $target = Join-Path $ProjectRoot $relative
    $tokens = $null
    $errors = $null
    [System.Management.Automation.Language.Parser]::ParseFile(
        $target,
        [ref]$tokens,
        [ref]$errors
    ) | Out-Null
    if ($errors.Count -gt 0) {
        $errors | ForEach-Object { Write-Error "$relative`: $($_.Message)" }
        throw "PowerShell syntax check failed for $relative"
    }
    Write-Host "[PASS] PowerShell syntax: $relative" -ForegroundColor Green
}

$ui = Join-Path $ProjectRoot 'scripts\ui.zh-CN.json'
$null = [System.IO.File]::ReadAllText($ui, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
Write-Host '[PASS] Launcher translation JSON.' -ForegroundColor Green

& python (Join-Path $ProjectRoot 'tests\static_check.py')
if ($LASTEXITCODE -ne 0) {
    throw 'Static checks failed.'
}

& python (Join-Path $ProjectRoot 'tests\test_runtime.py')
if ($LASTEXITCODE -ne 0) {
    throw 'Runtime unit tests failed.'
}

if (-not $SkipDocker) {
    $temporaryRoot = Join-Path $ProjectRoot '.runtime\verify'
    [System.IO.Directory]::CreateDirectory($temporaryRoot) | Out-Null
    foreach ($directory in @('inbox', 'exports', 'backups', 'secrets')) {
        [System.IO.Directory]::CreateDirectory((Join-Path $temporaryRoot $directory)) | Out-Null
    }
    $secretPath = Join-Path $temporaryRoot 'secrets\hermes.env'
    if (-not (Test-Path -LiteralPath $secretPath)) {
        [System.IO.File]::WriteAllText($secretPath, "# verification only`n")
    }
    $environmentPath = Join-Path $temporaryRoot 'compose.env'
    $environment = @(
        'HERMES_IMAGE_REF=nousresearch/hermes-agent@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        'NETGUARD_IMAGE_REF=debian@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
        'STATE_INIT_IMAGE_REF=busybox@sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc',
        'HERMES_RUNTIME_IMAGE=hermes-v2-verify-hermes:local',
        'EGRESS_RUNTIME_IMAGE=hermes-v2-verify-egress:local',
        'HERMES_HOME_VOLUME=hermes-v2-verify-home',
        'HERMES_WORKSPACE_VOLUME=hermes-v2-verify-workspace',
        "HERMES_SECRETS_FILE=$($secretPath.Replace('\', '/'))",
        "HERMES_INBOX_DIR=$((Join-Path $temporaryRoot 'inbox').Replace('\', '/'))",
        "HERMES_EXPORT_DIR=$((Join-Path $temporaryRoot 'exports').Replace('\', '/'))",
        "HERMES_BACKUP_DIR=$((Join-Path $temporaryRoot 'backups').Replace('\', '/'))",
        'DASHBOARD_PORT=9119'
    )
    [System.IO.File]::WriteAllText($environmentPath, (($environment -join "`n") + "`n"))

    & docker compose `
        --project-name hermes-v2-verify `
        --env-file $environmentPath `
        --file (Join-Path $ProjectRoot 'compose.yaml') `
        config --quiet
    if ($LASTEXITCODE -ne 0) {
        throw 'Docker Compose validation failed.'
    }
    Write-Host '[PASS] Docker Compose renders successfully.' -ForegroundColor Green
}

Write-Host "`nHermes v2 verification passed." -ForegroundColor Green
