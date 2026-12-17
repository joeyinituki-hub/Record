[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet(
        'help', 'init', 'start', 'stop', 'restart', 'status', 'open',
        'terminal', 'logs', 'login-plus', 'auth-status',
        'api-set', 'api-import', 'inbox', 'data',
        'export', 'backup', 'restore', 'diagnose', 'update',
        'dashboard-password', 'dashboard-port', 'shortcut'
    )]
    [string]$Command = 'help',

    [Parameter(Position = 1)]
    [string]$Name,

    [string]$Path,
    [string]$Instance = 'default',
    [switch]$Open,
    [switch]$Force,
    [switch]$GuiTask
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
try {
    [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
    $OutputEncoding = [System.Text.UTF8Encoding]::new($false)
}
catch {
    # A redirected or non-interactive host may not expose a console.
}

if ($Instance -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]{0,31}$') {
    throw 'Instance must contain only letters, digits, underscore, and hyphen.'
}

$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$ComposeFile = Join-Path $ProjectRoot 'compose.yaml'
$VersionsFile = Join-Path $ProjectRoot 'versions.env'
$SecretsExample = Join-Path $ProjectRoot 'secrets\hermes.env.example'
$ScriptPath = $MyInvocation.MyCommand.Path

if ($env:HERMES_V2_DATA_ROOT) {
    $DataRoot = [System.IO.Path]::GetFullPath($env:HERMES_V2_DATA_ROOT)
}
else {
    $DataRoot = Join-Path $env:LOCALAPPDATA 'HermesSecure\v2'
}

$InstanceSlug = $Instance.ToLowerInvariant()
$ProjectName = "hermes-v2-$InstanceSlug"
$InstanceRoot = Join-Path $DataRoot "instances\$InstanceSlug"
$RuntimeEnv = Join-Path $InstanceRoot 'compose.env'
$SecretsFile = Join-Path $InstanceRoot 'secrets\hermes.env'
$DashboardCredentialFile = Join-Path $InstanceRoot 'dashboard-credential.json'
$InboxDir = Join-Path $InstanceRoot 'inbox'
$ExportDir = Join-Path $InstanceRoot 'exports'
$BackupDir = Join-Path $InstanceRoot 'backups'
$LogDir = Join-Path $InstanceRoot 'logs'
$DashboardPort = 9119
if (Test-Path -LiteralPath $RuntimeEnv) {
    foreach ($rawLine in [System.IO.File]::ReadAllLines($RuntimeEnv)) {
        if ($rawLine -match '^DASHBOARD_PORT=(\d+)$') {
            $candidatePort = [int]$Matches[1]
            if ($candidatePort -ge 1024 -and $candidatePort -le 65535) {
                $DashboardPort = $candidatePort
            }
            break
        }
    }
}
$DashboardUrl = "http://127.0.0.1:$DashboardPort"

$AllowedSecretKeys = @(
    'OPENROUTER_API_KEY',
    'ANTHROPIC_API_KEY',
    'OPENAI_API_KEY',
    'DEEPSEEK_API_KEY',
    'TAVILY_API_KEY',
    'FIRECRAWL_API_KEY',
    'GEMINI_API_KEY',
    'GOOGLE_API_KEY',
    'XAI_API_KEY',
    'GITHUB_TOKEN',
    'TELEGRAM_BOT_TOKEN',
    'DISCORD_BOT_TOKEN',
    'SLACK_BOT_TOKEN',
    'SLACK_APP_TOKEN'
)

function Write-Info([string]$Message) {
    Write-Host "[Hermes v2] $Message" -ForegroundColor Cyan
}

function Write-Ok([string]$Message) {
    Write-Host "[OK] $Message" -ForegroundColor Green
}

function Write-Warn([string]$Message) {
    Write-Warning $Message
}

function Write-Utf8NoBom([string]$TargetPath, [string]$Text) {
    $encoding = [System.Text.UTF8Encoding]::new($false)
    [System.IO.File]::WriteAllText($TargetPath, $Text, $encoding)
}

function Convert-ToComposePath([string]$TargetPath) {
    return [System.IO.Path]::GetFullPath($TargetPath).Replace('\', '/')
}

function Read-KeyValueFile([string]$TargetPath) {
    $map = [ordered]@{}
    if (-not (Test-Path -LiteralPath $TargetPath)) {
        return $map
    }
    foreach ($raw in [System.IO.File]::ReadAllLines($TargetPath)) {
        $line = $raw.Trim()
        if (-not $line -or $line.StartsWith('#') -or -not $line.Contains('=')) {
            continue
        }
        $index = $line.IndexOf('=')
        $key = $line.Substring(0, $index).Trim()
        $itemValue = $line.Substring($index + 1).Trim()
        if ($key) {
            $map[$key] = $itemValue
        }
    }
    return $map
}

function Set-KeyValue([string]$TargetPath, [string]$Key, [string]$ItemValue) {
    if ($Key -notmatch '^[A-Za-z_][A-Za-z0-9_]*$') {
        throw "Invalid environment key: $Key"
    }
    if ($ItemValue.Contains("`n") -or $ItemValue.Contains("`r") -or $ItemValue.Contains([char]0)) {
        throw 'Values must be a single line and cannot contain NUL.'
    }

    $lines = [System.Collections.Generic.List[string]]::new()
    if (Test-Path -LiteralPath $TargetPath) {
        foreach ($line in [System.IO.File]::ReadAllLines($TargetPath)) {
            $lines.Add($line)
        }
    }

    $replacement = "$Key=$ItemValue"
    $found = $false
    for ($index = 0; $index -lt $lines.Count; $index++) {
        if ($lines[$index] -match "^\s*$([regex]::Escape($Key))=") {
            $lines[$index] = $replacement
            $found = $true
            break
        }
    }
    if (-not $found) {
        if ($lines.Count -gt 0 -and $lines[$lines.Count - 1] -ne '') {
            $lines.Add('')
        }
        $lines.Add($replacement)
    }
    Write-Utf8NoBom -TargetPath $TargetPath -Text (($lines -join "`n") + "`n")
}

function Update-DashboardLocation {
    $selectedPort = 9119
    if (Test-Path -LiteralPath $RuntimeEnv) {
        foreach ($rawLine in [System.IO.File]::ReadAllLines($RuntimeEnv)) {
            if ($rawLine -match '^DASHBOARD_PORT=(\d+)$') {
                $candidatePort = [int]$Matches[1]
                if ($candidatePort -ge 1024 -and $candidatePort -le 65535) {
                    $selectedPort = $candidatePort
                }
                break
            }
        }
    }
    $script:DashboardPort = $selectedPort
    $script:DashboardUrl = "http://127.0.0.1:$selectedPort"
}

function Test-LoopbackPortAvailable([int]$Port) {
    $listener = $null
    try {
        $listener = [System.Net.Sockets.TcpListener]::new(
            [System.Net.IPAddress]::Loopback,
            $Port
        )
        $listener.Start()
        return $true
    }
    catch [System.Net.Sockets.SocketException] {
        return $false
    }
    finally {
        if ($listener) {
            try { $listener.Stop() } catch { }
        }
    }
}

function Test-DashboardPortOwnedByThisInstance {
    if (-not (Test-ServiceRunning 'egress-guard')) {
        return $false
    }
    $container = Get-ServiceContainerId 'egress-guard'
    if (-not $container) {
        return $false
    }
    try {
        $published = Invoke-Docker -Arguments @('port', $container, '9119/tcp') -Capture
        return $published -match "^127\.0\.0\.1:$DashboardPort$"
    }
    catch {
        return $false
    }
}

function Ensure-DashboardPortAvailable {
    Update-DashboardLocation
    if ((Test-LoopbackPortAvailable $DashboardPort) -or (Test-DashboardPortOwnedByThisInstance)) {
        return
    }

    $replacement = $null
    foreach ($candidatePort in 9120..9199) {
        if (Test-LoopbackPortAvailable $candidatePort) {
            $replacement = $candidatePort
            break
        }
    }
    if (-not $replacement) {
        foreach ($candidatePort in 9200..9299) {
            if (Test-LoopbackPortAvailable $candidatePort) {
                $replacement = $candidatePort
                break
            }
        }
    }
    if (-not $replacement) {
        throw "Dashboard port $DashboardPort is occupied and no free fallback port was found from 9120 through 9299."
    }

    $previousPort = $DashboardPort
    Set-KeyValue -TargetPath $RuntimeEnv -Key 'DASHBOARD_PORT' -ItemValue ([string]$replacement)
    Update-DashboardLocation
    Write-Warn "Dashboard port $previousPort is occupied; this instance was moved to $DashboardPort."
}

function New-RandomHex([int]$Bytes = 32) {
    $buffer = New-Object byte[] $Bytes
    $generator = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $generator.GetBytes($buffer)
    }
    finally {
        $generator.Dispose()
    }
    return -join ($buffer | ForEach-Object { $_.ToString('x2') })
}

function New-FriendlyPassword {
    $buffer = New-Object byte[] 18
    $generator = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $generator.GetBytes($buffer)
    }
    finally {
        $generator.Dispose()
    }
    return [Convert]::ToBase64String($buffer).TrimEnd('=').Replace('+', 'A').Replace('/', 'B')
}

function Convert-SecureStringToPlain([Security.SecureString]$Secure) {
    $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
    try {
        return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer)
    }
    finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer)
    }
}

function Protect-InstanceDirectory {
    try {
        $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        $sid = $identity.User.Value
        $output = & icacls.exe $InstanceRoot `
            '/inheritance:r' `
            '/grant:r' "*${sid}:(OI)(CI)F" '*S-1-5-18:(OI)(CI)F' 2>&1
        if ($LASTEXITCODE -ne 0) {
            Write-Warn "Could not tighten the instance ACL: $($output | Out-String)"
        }
    }
    catch {
        Write-Warn "Could not tighten the instance ACL: $($_.Exception.Message)"
    }
}

function Initialize-Layout {
    foreach ($directory in @(
        $InstanceRoot,
        (Split-Path -Parent $SecretsFile),
        $InboxDir,
        $ExportDir,
        $BackupDir,
        $LogDir
    )) {
        [System.IO.Directory]::CreateDirectory($directory) | Out-Null
    }

    if (-not (Test-Path -LiteralPath $SecretsFile)) {
        Copy-Item -LiteralPath $SecretsExample -Destination $SecretsFile
    }

    if (-not (Test-Path -LiteralPath $RuntimeEnv)) {
        $versions = Read-KeyValueFile $VersionsFile
        $runtime = @(
            "# Generated for Hermes v2 instance '$InstanceSlug'.",
            "COMPOSE_PROJECT_NAME=$ProjectName",
            "HERMES_RELEASE=$($versions['HERMES_RELEASE'])",
            "HERMES_SOURCE_IMAGE=$($versions['HERMES_SOURCE_IMAGE'])",
            "NETGUARD_SOURCE_IMAGE=$($versions['NETGUARD_SOURCE_IMAGE'])",
            "STATE_INIT_SOURCE_IMAGE=$($versions['STATE_INIT_SOURCE_IMAGE'])",
            'HERMES_IMAGE_REF=',
            'NETGUARD_IMAGE_REF=',
            'STATE_INIT_IMAGE_REF=',
            "HERMES_RUNTIME_IMAGE=${ProjectName}-hermes:local",
            "EGRESS_RUNTIME_IMAGE=${ProjectName}-egress:local",
            "HERMES_HOME_VOLUME=${ProjectName}-home",
            "HERMES_WORKSPACE_VOLUME=${ProjectName}-workspace",
            "HERMES_SECRETS_FILE=$(Convert-ToComposePath $SecretsFile)",
            "HERMES_INBOX_DIR=$(Convert-ToComposePath $InboxDir)",
            "HERMES_EXPORT_DIR=$(Convert-ToComposePath $ExportDir)",
            "HERMES_BACKUP_DIR=$(Convert-ToComposePath $BackupDir)",
            'DASHBOARD_PORT=9119',
            'HERMES_MEMORY_LIMIT=6g',
            'HERMES_CPU_LIMIT=4.0',
            'HERMES_SHM_SIZE=1g',
            'TZ=Asia/Shanghai'
        )
        Write-Utf8NoBom -TargetPath $RuntimeEnv -Text (($runtime -join "`n") + "`n")
    }

    Write-Utf8NoBom -TargetPath (Join-Path $InstanceRoot 'installation.path') -Text "$ProjectRoot`n"
    Protect-InstanceDirectory
}

function Invoke-Docker([string[]]$Arguments, [switch]$Capture) {
    if ($Capture) {
        $previousPreference = $ErrorActionPreference
        try {
            $ErrorActionPreference = 'Continue'
            $output = & docker @Arguments 2>&1
            $exitCode = $LASTEXITCODE
        }
        finally {
            $ErrorActionPreference = $previousPreference
        }
        if ($exitCode -ne 0) {
            throw "docker $($Arguments -join ' ') failed:`n$($output | Out-String)"
        }
        return (($output | Out-String).Trim())
    }
    $previousPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        & docker @Arguments
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousPreference
    }
    if ($exitCode -ne 0) {
        throw "docker $($Arguments -join ' ') failed with exit code $exitCode"
    }
}

function Invoke-DockerWithRetry([string[]]$Arguments, [int]$Attempts = 4) {
    $lastOutput = ''
    for ($attempt = 1; $attempt -le $Attempts; $attempt++) {
        $previousPreference = $ErrorActionPreference
        try {
            $ErrorActionPreference = 'Continue'
            $output = & docker @Arguments 2>&1
            $exitCode = $LASTEXITCODE
        }
        finally {
            $ErrorActionPreference = $previousPreference
        }
        $lastOutput = ($output | Out-String).Trim()
        if ($exitCode -eq 0) {
            return
        }
        if ($attempt -lt $Attempts) {
            $delay = [Math]::Min(20, [Math]::Pow(2, $attempt))
            Write-Warn "Docker operation failed ($attempt/$Attempts); retrying in $delay seconds."
            Start-Sleep -Seconds $delay
        }
    }
    throw "Docker operation failed after $Attempts attempts:`n$lastOutput"
}

function Get-ComposePrefix {
    return @(
        'compose',
        '--project-name', $ProjectName,
        '--env-file', $RuntimeEnv,
        '--file', $ComposeFile
    )
}

function Invoke-Compose([string[]]$Arguments, [switch]$Capture) {
    Initialize-Layout
    $allArguments = @(Get-ComposePrefix) + $Arguments
    return Invoke-Docker -Arguments $allArguments -Capture:$Capture
}

function Ensure-Docker {
    try {
        $null = Invoke-Docker -Arguments @('version', '--format', '{{.Server.Version}}') -Capture
        $null = Invoke-Docker -Arguments @('compose', 'version', '--short') -Capture
    }
    catch {
        throw 'Docker Desktop is not running, or the current Windows user cannot access it.'
    }
}

function Test-ImageDigestRef([string]$Reference) {
    return $Reference -match '@sha256:[0-9a-f]{64}$'
}

function Resolve-ImageDigest([string]$SourceImage, [string]$ExistingReference, [switch]$ForcePull) {
    if (-not $ForcePull -and (Test-ImageDigestRef $ExistingReference)) {
        return $ExistingReference
    }

    Write-Info "Pulling stable image $SourceImage"
    Invoke-DockerWithRetry -Arguments @('pull', $SourceImage)
    $digests = Invoke-Docker -Arguments @(
        'image', 'inspect', '--format',
        '{{range .RepoDigests}}{{println .}}{{end}}',
        $SourceImage
    ) -Capture
    $reference = @($digests -split "`r?`n" | Where-Object { Test-ImageDigestRef $_ })[0]
    if (-not $reference) {
        throw "Docker did not return an immutable digest for $SourceImage"
    }
    return $reference
}

function Lock-Images([switch]$ForcePull) {
    Initialize-Layout
    $runtime = Read-KeyValueFile $RuntimeEnv
    foreach ($pair in @(
        @('HERMES_SOURCE_IMAGE', 'HERMES_IMAGE_REF'),
        @('NETGUARD_SOURCE_IMAGE', 'NETGUARD_IMAGE_REF'),
        @('STATE_INIT_SOURCE_IMAGE', 'STATE_INIT_IMAGE_REF')
    )) {
        $sourceKey = $pair[0]
        $referenceKey = $pair[1]
        $existing = if ($runtime.Contains($referenceKey)) { $runtime[$referenceKey] } else { '' }
        $reference = Resolve-ImageDigest `
            -SourceImage $runtime[$sourceKey] `
            -ExistingReference $existing `
            -ForcePull:$ForcePull
        Set-KeyValue -TargetPath $RuntimeEnv -Key $referenceKey -ItemValue $reference
        $runtime[$referenceKey] = $reference
        Write-Ok "$sourceKey locked to an immutable digest."
    }
}

function Assert-Initialized {
    Initialize-Layout
    $runtime = Read-KeyValueFile $RuntimeEnv
    foreach ($key in @('HERMES_IMAGE_REF', 'NETGUARD_IMAGE_REF', 'STATE_INIT_IMAGE_REF')) {
        if (-not $runtime.Contains($key) -or -not (Test-ImageDigestRef $runtime[$key])) {
            throw 'Hermes v2 is not installed. Run the Install/Repair action first.'
        }
    }
}

function Validate-Compose {
    Write-Info 'Validating the effective container configuration.'
    Invoke-Compose -Arguments @('config', '--quiet')
    Write-Ok 'Container configuration is valid.'
}

function Build-Images {
    Validate-Compose
    Write-Info 'Building the Hermes runtime and minimal egress guard.'
    Invoke-Compose -Arguments @('build', 'egress-guard', 'hermes')
    Write-Ok 'Runtime images built.'
}

function Set-DashboardPassword([string]$PlainPassword, [switch]$Generated) {
    Assert-Initialized
    if (-not $PlainPassword) {
        $first = Read-Host 'Dashboard password (at least 10 characters)' -AsSecureString
        $second = Read-Host 'Confirm dashboard password' -AsSecureString
        $PlainPassword = Convert-SecureStringToPlain $first
        $confirmation = Convert-SecureStringToPlain $second
        try {
            if ($PlainPassword -cne $confirmation) {
                throw 'Dashboard passwords do not match.'
            }
        }
        finally {
            $confirmation = $null
        }
    }
    if ($PlainPassword.Length -lt 10) {
        throw 'Dashboard password must contain at least 10 characters.'
    }

    $runtime = Read-KeyValueFile $RuntimeEnv
    $image = $runtime['HERMES_RUNTIME_IMAGE']
    $hashOutput = $PlainPassword | & docker run --rm -i `
        --network none `
        --user 10000:10000 `
        --entrypoint python `
        $image `
        -c "import sys; from plugins.dashboard_auth.basic import hash_password; print(hash_password(sys.stdin.read().rstrip('\r\n')))" 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "Could not hash the dashboard password:`n$($hashOutput | Out-String)"
    }
    $hash = (($hashOutput | Out-String).Trim())
    if (-not $hash.StartsWith('scrypt$')) {
        throw "Unexpected dashboard hash format: $hash"
    }

    Set-KeyValue $SecretsFile 'HERMES_DASHBOARD_BASIC_AUTH_USERNAME' 'admin'
    Set-KeyValue $SecretsFile 'HERMES_DASHBOARD_BASIC_AUTH_PASSWORD_HASH' $hash
    Set-KeyValue $SecretsFile 'HERMES_DASHBOARD_BASIC_AUTH_SECRET' (New-RandomHex 32)

    $credential = [ordered]@{
        username = 'admin'
        password = $PlainPassword
        generated = [bool]$Generated
        updated_at = (Get-Date).ToString('o')
    } | ConvertTo-Json
    Write-Utf8NoBom -TargetPath $DashboardCredentialFile -Text ($credential + "`n")
    Protect-InstanceDirectory
    Write-Ok 'Dashboard credentials updated.'
}

function Ensure-DashboardCredentials {
    $secrets = Read-KeyValueFile $SecretsFile
    $ready = $secrets.Contains('HERMES_DASHBOARD_BASIC_AUTH_USERNAME') `
        -and $secrets.Contains('HERMES_DASHBOARD_BASIC_AUTH_PASSWORD_HASH') `
        -and $secrets.Contains('HERMES_DASHBOARD_BASIC_AUTH_SECRET') `
        -and $secrets['HERMES_DASHBOARD_BASIC_AUTH_PASSWORD_HASH'].StartsWith('scrypt$')
    if (-not $ready) {
        $password = New-FriendlyPassword
        Set-DashboardPassword -PlainPassword $password -Generated
        Write-Host ''
        Write-Host 'Dashboard username: admin' -ForegroundColor Yellow
        Write-Host "Dashboard password: $password" -ForegroundColor Yellow
        Write-Host 'The launcher can copy this password later.' -ForegroundColor Yellow
    }
}

function Get-ServiceContainerId([string]$Service) {
    try {
        return Invoke-Compose -Arguments @('ps', '-q', $Service) -Capture
    }
    catch {
        return ''
    }
}

function Test-ServiceRunning([string]$Service) {
    $container = Get-ServiceContainerId $Service
    if (-not $container) {
        return $false
    }
    try {
        return (Invoke-Docker -Arguments @(
            'inspect', '--format', '{{.State.Running}}', $container
        ) -Capture) -eq 'true'
    }
    catch {
        return $false
    }
}

function Wait-ServiceHealthy([string]$Service, [int]$Seconds = 150) {
    $container = Get-ServiceContainerId $Service
    if (-not $container) {
        throw "Service $Service has no container."
    }
    $deadline = (Get-Date).AddSeconds($Seconds)
    do {
        $status = Invoke-Docker -Arguments @(
            'inspect', '--format',
            '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}',
            $container
        ) -Capture
        if ($status -eq 'healthy' -or $status -eq 'running') {
            return
        }
        if ($status -in @('unhealthy', 'exited', 'dead')) {
            throw "$Service entered state '$status'."
        }
        Start-Sleep -Seconds 2
    } while ((Get-Date) -lt $deadline)
    throw "Timed out waiting for $Service."
}

function Invoke-SecurityAudit {
    $failures = [System.Collections.Generic.List[string]]::new()
    $warnings = [System.Collections.Generic.List[string]]::new()

    function Pass([string]$Message) {
        Write-Host "[PASS] $Message" -ForegroundColor Green
    }
    function Fail([string]$Message) {
        $failures.Add($Message)
        Write-Host "[FAIL] $Message" -ForegroundColor Red
    }
    function Warn([string]$Message) {
        $warnings.Add($Message)
        Write-Host "[WARN] $Message" -ForegroundColor Yellow
    }

    Validate-Compose
    $hermesContainer = Get-ServiceContainerId 'hermes'
    $guardContainer = Get-ServiceContainerId 'egress-guard'
    if (-not $hermesContainer -or -not $guardContainer) {
        throw 'Hermes and egress-guard must be running before diagnostics.'
    }

    $inspection = (Invoke-Docker -Arguments @('inspect', $hermesContainer) -Capture | ConvertFrom-Json)[0]
    if ($inspection.Config.User -eq '10000:10000') { Pass 'Hermes runs as UID/GID 10000.' } else { Fail "Hermes user is $($inspection.Config.User)." }
    if ($inspection.HostConfig.ReadonlyRootfs) { Pass 'Hermes root filesystem is read-only.' } else { Fail 'Hermes root filesystem is writable.' }
    if (@($inspection.HostConfig.CapDrop) -contains 'ALL') { Pass 'Hermes drops all Linux capabilities.' } else { Fail 'Hermes does not drop all capabilities.' }
    if (-not $inspection.HostConfig.Privileged) { Pass 'Hermes is not privileged.' } else { Fail 'Hermes is privileged.' }

    $mountText = ($inspection.Mounts | ConvertTo-Json -Compress)
    if ($mountText -notmatch 'docker.sock|docker_engine') { Pass 'Docker control socket is absent.' } else { Fail 'Docker control socket is exposed.' }
    $environmentText = @($inspection.Config.Env) -join "`n"
    if ($environmentText -notmatch '(?m)^(HTTP_PROXY|HTTPS_PROXY|ALL_PROXY)=') {
        Pass 'No in-container proxy contract or mihomo dependency remains.'
    }
    else {
        Fail 'Legacy proxy environment variables are still present.'
    }

    $uid = Invoke-Docker -Arguments @('exec', $hermesContainer, 'id', '-u') -Capture
    if ($uid -eq '10000') { Pass 'Live Hermes process is non-root.' } else { Fail "Live Hermes UID is $uid." }

    $guardRule = & docker exec $guardContainer iptables -w -C OUTPUT `
        -m owner --uid-owner 10000 -d 192.168.0.0/16 `
        -j REJECT --reject-with icmp-port-unreachable 2>&1
    if ($LASTEXITCODE -eq 0) { Pass 'LAN access is blocked by the namespace firewall.' } else { Fail "LAN firewall rule is missing: $($guardRule | Out-String)" }

    $published = Invoke-Docker -Arguments @('port', $guardContainer, '9119/tcp') -Capture
    if ($published -match '^127\.0\.0\.1:') { Pass 'Dashboard is published on Windows loopback only.' } else { Fail "Dashboard publication is unsafe: $published" }

    try {
        $status = Invoke-RestMethod -Uri "$DashboardUrl/api/status" -TimeoutSec 5
        if ($status.auth_required -eq $true -and @($status.auth_providers) -contains 'basic') {
            Pass 'Dashboard basic authentication is active.'
        }
        else {
            Fail 'Dashboard authentication is not active.'
        }
    }
    catch {
        Fail "Dashboard status endpoint failed: $($_.Exception.Message)"
    }

    $containerIp = ''
    $publicIpSources = @(
        'https://ifconfig.me/ip',
        'https://icanhazip.com',
        'https://api.ipify.org'
    )
    foreach ($source in $publicIpSources) {
        try {
            $candidateIp = Invoke-Docker -Arguments @(
                'exec', $hermesContainer,
                'curl', '-4', '-fsS',
                '--connect-timeout', '6',
                '--max-time', '12',
                $source
            ) -Capture
            $candidateIp = $candidateIp.Trim()
            $parsedIp = $null
            if (
                [System.Net.IPAddress]::TryParse($candidateIp, [ref]$parsedIp) -and
                $parsedIp.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork
            ) {
                $containerIp = $candidateIp
                break
            }
        }
        catch {
            # Public diagnostic endpoints occasionally reject or throttle a route.
            # A later independent source can still prove that public egress works.
        }
    }
    if ($containerIp) {
        Pass "Public network works through Docker Desktop (egress $containerIp)."
    }
    else {
        Warn 'Public network test failed against three independent endpoints. Check Docker Desktop and v2rayN TUN.'
    }

    $v2ray = Get-Process -Name 'v2rayN' -ErrorAction SilentlyContinue
    if ($v2ray) {
        Pass 'v2rayN is running on Windows.'
    }
    else {
        Warn 'v2rayN process was not detected; transparent TUN routing cannot be confirmed.'
    }

    if ($containerIp) {
        $hostIp = ''
        foreach ($source in $publicIpSources) {
            try {
                $candidateHostIp = [string](Invoke-RestMethod -Uri $source -TimeoutSec 12)
                $candidateHostIp = $candidateHostIp.Trim()
                $parsedHostIp = $null
                if (
                    [System.Net.IPAddress]::TryParse($candidateHostIp, [ref]$parsedHostIp) -and
                    $parsedHostIp.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork
                ) {
                    $hostIp = $candidateHostIp
                    break
                }
            }
            catch { }
        }
        if ($hostIp -and $hostIp -eq $containerIp) {
            Pass 'Container and Windows use the same current public egress.'
        }
        elseif ($hostIp) {
            Warn "Container egress ($containerIp) differs from Windows ($hostIp). Check TUN routing."
        }
        else {
            Warn 'Could not compare Windows and container public egress.'
        }
    }

    if ($warnings.Count -gt 0) {
        Write-Host "`nDiagnostics completed with $($warnings.Count) warning(s)." -ForegroundColor Yellow
    }
    if ($failures.Count -gt 0) {
        throw "Security audit failed with $($failures.Count) issue(s)."
    }
    Write-Ok 'Security audit passed.'
}

function Start-Stack([switch]$LaunchBrowser) {
    Ensure-Docker
    Assert-Initialized
    Ensure-DashboardCredentials
    Ensure-DashboardPortAvailable

    Write-Info 'Preparing persistent state.'
    Invoke-Compose -Arguments @('run', '--rm', '--no-deps', 'state-init')
    Write-Info 'Starting the minimal egress guard.'
    Invoke-Compose -Arguments @('up', '-d', '--no-deps', 'egress-guard')
    Wait-ServiceHealthy 'egress-guard'
    Write-Info 'Starting Hermes.'
    Invoke-Compose -Arguments @('up', '-d', '--no-deps', 'hermes')
    Wait-ServiceHealthy 'hermes'

    try {
        Invoke-SecurityAudit
    }
    catch {
        Write-Warn 'A hard security check failed; stopping the v2 stack.'
        Invoke-Compose -Arguments @('down', '--remove-orphans')
        throw
    }

    Write-Ok "Hermes v2 is ready at $DashboardUrl"
    if ($LaunchBrowser) {
        Start-Process $DashboardUrl
    }
}

function Stop-Stack {
    Initialize-Layout
    Ensure-Docker
    try {
        Assert-Initialized
    }
    catch {
        Write-Ok 'Hermes v2 is not installed or is already stopped.'
        return
    }
    Invoke-Compose -Arguments @('down', '--remove-orphans')
    Write-Ok 'Hermes v2 stopped. Persistent volumes were kept.'
}

function Invoke-Init {
    Initialize-Layout
    Ensure-Docker
    Lock-Images
    Build-Images
    Ensure-DashboardCredentials
    Invoke-Compose -Arguments @('run', '--rm', '--no-deps', 'state-init')
    Write-Ok 'Hermes v2 installation is ready.'
}

function Open-Dashboard {
    Update-DashboardLocation
    Start-Process $DashboardUrl
}

function Open-Terminal {
    Ensure-Docker
    Assert-Initialized
    if (-not (Test-ServiceRunning 'hermes')) {
        Start-Stack
    }
    Invoke-Compose -Arguments @('exec', '--user', '10000:10000', 'hermes', 'bash')
}

function Show-Logs {
    Ensure-Docker
    Assert-Initialized
    Invoke-Compose -Arguments @('logs', '--tail', '200', 'hermes', 'egress-guard')
}

function Login-ChatGptPlus {
    Ensure-Docker
    Assert-Initialized
    if (-not (Test-ServiceRunning 'hermes')) {
        Start-Stack
    }
    Start-Process 'https://auth.openai.com/codex/device'
    Write-Host ''
    Write-Host 'Complete the device-code flow in the browser.' -ForegroundColor Yellow
    Write-Host 'This uses the ChatGPT/Codex subscription, not OPENAI_API_KEY billing.' -ForegroundColor Yellow
    Write-Host ''
    Invoke-Compose -Arguments @(
        'exec', '--user', '10000:10000', 'hermes',
        'hermes', 'auth', 'add', 'openai-codex', '--no-browser'
    )
    Invoke-Compose -Arguments @('exec', '-T', '--user', '10000:10000', 'hermes', 'hermes', 'auth', 'status', 'openai-codex')
    Write-Ok 'ChatGPT Plus/Codex authentication completed.'
}

function Show-AuthStatus {
    Ensure-Docker
    Assert-Initialized
    Invoke-Compose -Arguments @('exec', '-T', '--user', '10000:10000', 'hermes', 'hermes', 'auth', 'status', 'openai-codex')
}

function Restart-HermesIfRunning {
    if (Test-ServiceRunning 'hermes') {
        Invoke-Compose -Arguments @('restart', 'hermes')
        Wait-ServiceHealthy 'hermes'
    }
}

function Set-ApiSecret([string]$Key) {
    Initialize-Layout
    if ($AllowedSecretKeys -notcontains $Key) {
        throw "Unsupported credential name: $Key"
    }
    $secure = Read-Host "Value for $Key" -AsSecureString
    $plain = Convert-SecureStringToPlain $secure
    try {
        if (-not $plain) {
            throw 'Credential value cannot be empty.'
        }
        Set-KeyValue -TargetPath $SecretsFile -Key $Key -ItemValue $plain
        Protect-InstanceDirectory
    }
    finally {
        $plain = $null
    }
    Restart-HermesIfRunning
    Write-Ok "$Key was stored and will be loaded by Hermes."
}

function Import-ApiFile([string]$SourcePath) {
    Initialize-Layout
    if (-not $SourcePath) {
        throw 'Specify an .env file with -Path.'
    }
    $fullPath = [System.IO.Path]::GetFullPath($SourcePath)
    if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) {
        throw "Credential file not found: $fullPath"
    }
    $incoming = Read-KeyValueFile $fullPath
    $imported = [System.Collections.Generic.List[string]]::new()
    $ignored = [System.Collections.Generic.List[string]]::new()
    foreach ($key in $incoming.Keys) {
        if ($AllowedSecretKeys -contains $key) {
            if ($incoming[$key]) {
                Set-KeyValue -TargetPath $SecretsFile -Key $key -ItemValue $incoming[$key]
                $imported.Add($key)
            }
        }
        else {
            $ignored.Add($key)
        }
    }
    Protect-InstanceDirectory
    Restart-HermesIfRunning
    Write-Ok "Imported: $($imported -join ', ')"
    if ($ignored.Count -gt 0) {
        Write-Warn "Ignored non-credential or unsupported keys: $($ignored -join ', ')"
    }
}

function Export-Outbox {
    Ensure-Docker
    Assert-Initialized
    $wasRunning = Test-ServiceRunning 'hermes'
    if ($wasRunning) {
        Invoke-Compose -Arguments @('stop', 'hermes')
    }
    $exportName = 'hermes-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
    $previous = $env:EXPORT_NAME
    try {
        $env:EXPORT_NAME = $exportName
        Invoke-Compose -Arguments @('--profile', 'tools', 'run', '--rm', '--no-deps', 'exporter')
    }
    finally {
        $env:EXPORT_NAME = $previous
        if ($wasRunning) {
            Invoke-Compose -Arguments @('up', '-d', '--no-deps', 'hermes')
            Wait-ServiceHealthy 'hermes'
        }
    }
    Write-Ok "Export created under $ExportDir\$exportName"
    Start-Process explorer.exe -ArgumentList $ExportDir
}

function Backup-State([string]$BackupName) {
    Ensure-Docker
    Assert-Initialized
    if (-not $BackupName) {
        $BackupName = 'hermes-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
    }
    if ($BackupName -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,95}$') {
        throw 'Invalid backup name.'
    }

    $wasRunning = Test-ServiceRunning 'hermes'
    if ($wasRunning) {
        Invoke-Compose -Arguments @('stop', 'hermes')
    }
    $previous = $env:BACKUP_NAME
    try {
        $env:BACKUP_NAME = $BackupName
        Invoke-Compose -Arguments @('--profile', 'tools', 'run', '--rm', '--no-deps', 'backup')
    }
    finally {
        $env:BACKUP_NAME = $previous
        if ($wasRunning) {
            Invoke-Compose -Arguments @('up', '-d', '--no-deps', 'hermes')
            Wait-ServiceHealthy 'hermes'
        }
    }
    Write-Ok "Backup created: $BackupDir\$BackupName.tar.gz"
}

function Restore-State([string]$ArchivePath, [switch]$Confirmed) {
    Ensure-Docker
    Assert-Initialized
    if (-not $ArchivePath) {
        throw 'Specify a backup archive with -Path.'
    }
    $fullPath = [System.IO.Path]::GetFullPath($ArchivePath)
    $backupRootFull = [System.IO.Path]::GetFullPath($BackupDir).TrimEnd('\')
    if (-not $fullPath.StartsWith(
        $backupRootFull + '\',
        [System.StringComparison]::OrdinalIgnoreCase
    )) {
        throw 'Restore archives must be selected from this instance backup directory.'
    }
    if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf) -or $fullPath -notmatch '\.tar\.gz$') {
        throw 'The selected backup archive is invalid.'
    }
    if (-not $Confirmed) {
        throw 'Restore replaces current state. Re-run with -Force after confirming the selected archive.'
    }

    $runtime = Read-KeyValueFile $RuntimeEnv
    $archiveName = [System.IO.Path]::GetFileName($fullPath)
    if ($archiveName -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,95}\.tar\.gz$') {
        throw 'Backup filename is unsafe.'
    }

    Write-Info 'Validating backup contents before restore.'
    $archiveSha256 = Invoke-Docker -Arguments @(
        'run', '--rm',
        '--network', 'none',
        '--read-only',
        '--tmpfs', '/tmp:rw,nosuid,nodev,noexec,size=32m',
        '--cap-drop', 'ALL',
        '--security-opt', 'no-new-privileges',
        '--user', '10000:10000',
        '--entrypoint', 'python',
        '--env', "ARCHIVE_NAME=$archiveName",
        '--volume', "${BackupDir}:/backup:ro",
        $runtime['HERMES_RUNTIME_IMAGE'],
        '/opt/hermes-v2/validate_backup.py'
    ) -Capture
    $archiveSha256 = $archiveSha256.Trim()
    if ($archiveSha256 -notmatch '^[0-9a-f]{64}$') {
        throw 'Backup validator returned an invalid digest.'
    }

    Backup-State -BackupName ('pre-restore-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    Invoke-Compose -Arguments @('down', '--remove-orphans')

    $restoreScript = @'
printf '%s  %s\n' "$ARCHIVE_SHA256" "/backup/$ARCHIVE_NAME" | sha256sum -c -
find /restore/home -mindepth 1 -maxdepth 1 -exec rm -rf -- {} +
find /restore/workspace -mindepth 1 -maxdepth 1 -exec rm -rf -- {} +
tar -xzf "/backup/$ARCHIVE_NAME" -C /restore
chown -R 10000:10000 /restore/home /restore/workspace
'@
    Invoke-Docker -Arguments @(
        'run', '--rm',
        '--network', 'none',
        '--read-only',
        '--tmpfs', '/tmp:rw,nosuid,nodev,noexec,size=32m',
        '--cap-drop', 'ALL',
        '--cap-add', 'CHOWN',
        '--cap-add', 'DAC_OVERRIDE',
        '--cap-add', 'FOWNER',
        '--security-opt', 'no-new-privileges',
        '--user', '0:0',
        '--env', "ARCHIVE_NAME=$archiveName",
        '--env', "ARCHIVE_SHA256=$archiveSha256",
        '--volume', "$($runtime['HERMES_HOME_VOLUME']):/restore/home",
        '--volume', "$($runtime['HERMES_WORKSPACE_VOLUME']):/restore/workspace",
        '--volume', "${BackupDir}:/backup:ro",
        $runtime['STATE_INIT_IMAGE_REF'],
        '/bin/sh', '-ec', $restoreScript
    )
    Start-Stack
    Write-Ok 'State restored. API keys were kept; ChatGPT Plus must be logged in again.'
}

function Update-Runtime {
    Ensure-Docker
    Assert-Initialized
    Backup-State -BackupName ('pre-update-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    Lock-Images -ForcePull
    Build-Images
    Start-Stack
    Write-Ok 'The pinned Hermes v2 release was refreshed and verified.'
}

function Show-Status {
    Initialize-Layout
    Ensure-Docker
    Update-DashboardLocation
    try {
        Assert-Initialized
    }
    catch {
        Write-Host 'Hermes v2 is not installed yet.'
        Write-Host "Data: $InstanceRoot"
        return
    }
    Invoke-Compose -Arguments @('ps')
    Write-Host "Data: $InstanceRoot"
    Write-Host "Dashboard: $DashboardUrl"
}

function New-DesktopShortcut {
    Initialize-Layout
    $desktop = [Environment]::GetFolderPath('Desktop')
    $shortcutPath = Join-Path $desktop 'Hermes v2.lnk'
    $launcher = Join-Path $ProjectRoot 'Hermes-V2.vbs'
    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $shell.CreateShortcut($shortcutPath)
    $shortcut.TargetPath = Join-Path $env:SystemRoot 'System32\wscript.exe'
    $shortcut.Arguments = "`"$launcher`""
    $shortcut.WorkingDirectory = $ProjectRoot
    $shortcut.Description = 'Hermes v2'
    $shortcut.IconLocation = "$env:SystemRoot\System32\shell32.dll,167"
    $shortcut.Save()
    Write-Ok "Desktop shortcut created: $shortcutPath"
}

function Set-DashboardPort([string]$PortText) {
    Initialize-Layout
    $parsedPort = 0
    if (-not [int]::TryParse($PortText, [ref]$parsedPort) -or $parsedPort -lt 1024 -or $parsedPort -gt 65535) {
        throw 'Dashboard port must be an integer from 1024 through 65535.'
    }
    if (Test-ServiceRunning 'hermes') {
        throw 'Stop Hermes before changing the Dashboard port.'
    }
    Set-KeyValue -TargetPath $RuntimeEnv -Key 'DASHBOARD_PORT' -ItemValue ([string]$parsedPort)
    Update-DashboardLocation
    Write-Ok "Dashboard port set to $parsedPort. It takes effect on the next start."
}

function Show-Help {
    @"
Hermes v2

Double-click Hermes-V2.vbs for the graphical launcher without a console window.

Useful commands:
  .\scripts\hermes-v2.ps1 init
  .\scripts\hermes-v2.ps1 start -Open
  .\scripts\hermes-v2.ps1 terminal
  .\scripts\hermes-v2.ps1 login-plus
  .\scripts\hermes-v2.ps1 api-set TAVILY_API_KEY
  .\scripts\hermes-v2.ps1 api-import -Path C:\path\keys.env
  .\scripts\hermes-v2.ps1 backup
  .\scripts\hermes-v2.ps1 diagnose
"@ | Write-Host
}

try {
    switch ($Command) {
        'help' { Show-Help }
        'init' { Invoke-Init }
        'start' { Start-Stack -LaunchBrowser:$Open }
        'stop' { Stop-Stack }
        'restart' { Stop-Stack; Start-Stack -LaunchBrowser:$Open }
        'status' { Show-Status }
        'open' { Open-Dashboard }
        'terminal' { Open-Terminal }
        'logs' { Show-Logs }
        'login-plus' { Login-ChatGptPlus }
        'auth-status' { Show-AuthStatus }
        'api-set' {
            if (-not $Name) { throw 'Specify the credential name, for example TAVILY_API_KEY.' }
            Set-ApiSecret -Key $Name.ToUpperInvariant()
        }
        'api-import' { Import-ApiFile -SourcePath $Path }
        'inbox' { Initialize-Layout; Start-Process explorer.exe -ArgumentList $InboxDir }
        'data' { Initialize-Layout; Start-Process explorer.exe -ArgumentList $InstanceRoot }
        'export' { Export-Outbox }
        'backup' { Backup-State }
        'restore' { Restore-State -ArchivePath $Path -Confirmed:$Force }
        'diagnose' { Ensure-Docker; Assert-Initialized; Invoke-SecurityAudit }
        'update' { Update-Runtime }
        'dashboard-password' { Initialize-Layout; Set-DashboardPassword }
        'dashboard-port' {
            if (-not $Name) { throw 'Specify the port, for example: dashboard-port 9129' }
            Set-DashboardPort -PortText $Name
        }
        'shortcut' { New-DesktopShortcut }
    }
}
catch {
    if ($GuiTask) {
        [Console]::Error.WriteLine($_.Exception.Message)
        exit 1
    }
    throw
}

if ($GuiTask) {
    # Native diagnostic commands may intentionally return non-zero while testing
    # blocked traffic. Reaching this point means the requested GUI action succeeded.
    Write-Output '[GUI-SUCCESS]'
    exit 0
}
