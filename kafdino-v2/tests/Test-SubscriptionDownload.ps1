$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'host\SubscriptionDownload.ps1')
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('kafdino-download-' + [Guid]::NewGuid().ToString('N'))
function Get-SubscriptionMachineId { 'machine-a' }
try {
    $settings = Get-SubscriptionDownloadSettings -Root $fixture
    if ($settings.mode -ne 'auto') { throw 'Fresh install must default to auto' }
    Set-SubscriptionDownloadSettings -Root $fixture -Mode local -Address '7897'
    $settings = Get-SubscriptionDownloadSettings -Root $fixture
    if ($settings.endpoint -ne 'http://host.docker.internal:7897' -or $settings.needsConfirmation) { throw 'Local proxy must round-trip on the same machine' }
    function Get-SubscriptionMachineId { 'machine-b' }
    if (-not (Get-SubscriptionDownloadSettings -Root $fixture).needsConfirmation) { throw 'Moved machine must require confirmation' }
    Set-SubscriptionDownloadSettings -Root $fixture -Mode custom -Address 'http://proxy.example:8080'
    if ((Get-SubscriptionDownloadSettings -Root $fixture).needsConfirmation) { throw 'Explicit save must confirm this machine' }
    foreach ($address in @('http://user:pass@proxy.example:8080', 'https://proxy.example:8080', 'http://proxy.example:8080/path')) {
        $rejected = $false
        try { Set-SubscriptionDownloadSettings -Root $fixture -Mode custom -Address $address } catch { $rejected = $true }
        if (-not $rejected) { throw 'Invalid or credential-bearing proxy accepted' }
    }
    $rejected = $false
    try { Set-SubscriptionDownloadSettings -Root $fixture -Mode local -Address '65536' } catch { $rejected = $true }
    if (-not $rejected) { throw 'Invalid port accepted' }
    Write-Output 'Subscription settings validation and machine migration checks passed'
} finally {
    foreach ($name in @('subscription-download.json','subscription-machine.json')) {
        $path = Join-Path $fixture ".local\state\$name"
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    }
    foreach ($relative in @('.local\state','.local','')) {
        $path = if ($relative) { Join-Path $fixture $relative } else { $fixture }
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path }
    }
}
