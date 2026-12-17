function Get-SubscriptionMachineId {
    $identity = (Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Cryptography' -Name MachineGuid -ErrorAction Stop).MachineGuid
    $hash = [System.Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes($identity)))).Replace('-', '').ToLowerInvariant() }
    finally { $hash.Dispose() }
}

function Write-SubscriptionJson {
    param([string]$Path, $Value)
    $directory = Split-Path -Parent $Path
    New-Item -ItemType Directory -Path $directory -Force | Out-Null
    $temporary = "$Path.$([Guid]::NewGuid().ToString('N')).tmp"
    try {
        [IO.File]::WriteAllText($temporary, ($Value | ConvertTo-Json -Compress), (New-Object Text.UTF8Encoding($false)))
        Move-Item -LiteralPath $temporary -Destination $Path -Force
    } finally { if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force } }
}

function Initialize-SubscriptionMachine {
    param([string]$Root)
    Write-SubscriptionJson -Path (Join-Path $Root '.local\state\subscription-machine.json') -Value @{ machineId = Get-SubscriptionMachineId }
}

function Get-SubscriptionDownloadSettings {
    param([string]$Root)
    $path = Join-Path $Root '.local\state\subscription-download.json'
    if (-not (Test-Path -LiteralPath $path)) { return [pscustomobject]@{ mode = 'auto'; endpoint = ''; needsConfirmation = $false } }
    $settings = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
    $settings | Add-Member -NotePropertyName needsConfirmation -NotePropertyValue ($settings.mode -ne 'auto' -and $settings.machineId -ne (Get-SubscriptionMachineId)) -Force
    return $settings
}

function Set-SubscriptionDownloadSettings {
    param([string]$Root, [ValidateSet('auto','local','custom')][string]$Mode, [string]$Address)
    $endpoint = ''
    if ($Mode -eq 'local') {
        $port = 0
        if (-not [int]::TryParse($Address, [ref]$port) -or $port -lt 1 -or $port -gt 65535) { throw '请输入 1 到 65535 之间的本机代理端口。' }
        $endpoint = "http://host.docker.internal:$port"
    } elseif ($Mode -eq 'custom') {
        $uri = $null
        if (-not [Uri]::TryCreate($Address.Trim(), [UriKind]::Absolute, [ref]$uri) -or $uri.Scheme -ne 'http' -or
            -not $uri.Host -or $uri.UserInfo -or $uri.Query -or $uri.Fragment -or $uri.AbsolutePath -ne '/' -or $uri.Port -lt 1) {
            throw '请输入不含账号密码、路径或查询参数的 HTTP 代理地址。'
        }
        $endpoint = $uri.GetLeftPart([UriPartial]::Authority)
    }
    Initialize-SubscriptionMachine -Root $Root
    Write-SubscriptionJson -Path (Join-Path $Root '.local\state\subscription-download.json') -Value @{
        schemaVersion = 1; mode = $Mode; endpoint = $endpoint; machineId = Get-SubscriptionMachineId
    }
}
