Set-StrictMode -Version 2.0
$ErrorActionPreference = "Stop"
$script:devContainerProgressCacheKey = $null
$script:devContainerProgressLogPath = $null

function Resolve-KfdRoot {
    param([Parameter(Mandatory = $true)][string]$Root)

    $resolved = [System.IO.Path]::GetFullPath($Root.TrimEnd("\", "/"))
    $marker = Join-Path $resolved "config\project.json"
    if (-not (Test-Path -LiteralPath $marker -PathType Leaf)) {
        throw "这不是有效的 Kafdino v2 目录：$resolved"
    }

    $project = Get-Content -LiteralPath $marker -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($project.schemaVersion -ne 2 -or $project.project -ne "Kafdino Sandbox") {
        throw "项目标记不匹配，拒绝操作：$marker"
    }
    return $resolved
}

function Enter-KfdMaintenanceLock {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [ValidateRange(0, 60000)][int]$TimeoutMilliseconds = 0
    )

    $rootPath = Resolve-KfdRoot $Root
    $stateDirectory = Join-Path $rootPath ".local\state"
    if (-not (Test-Path -LiteralPath $stateDirectory -PathType Container)) {
        New-Item -ItemType Directory -Path $stateDirectory -Force | Out-Null
    }
    $lockPath = Join-Path $stateDirectory "maintenance.lock"
    $lockStream = $null
    $deadline = [DateTime]::UtcNow.AddMilliseconds($TimeoutMilliseconds)
    do {
        try {
            # FileShare.None is released by Windows when the owning process
            # exits, works across login/RDP sessions, and cannot leave a stale
            # held lock.
            $lockStream = [System.IO.File]::Open(
                $lockPath,
                [System.IO.FileMode]::OpenOrCreate,
                [System.IO.FileAccess]::ReadWrite,
                [System.IO.FileShare]::None
            )
            break
        } catch {
            if ($TimeoutMilliseconds -eq 0 -or [DateTime]::UtcNow -ge $deadline) {
                throw "无法取得项目维护锁；另一个启动、初始化、修复、备份、恢复或新工作区操作可能正在进行。请稍后重试。原始错误：$($_.Exception.Message)"
            }
            Start-Sleep -Milliseconds 100
        }
    } while ($null -eq $lockStream)

    try {
        $metadata = "pid=$PID started=$([DateTime]::UtcNow.ToString('o'))`n"
        $metadataBytes = [System.Text.Encoding]::UTF8.GetBytes($metadata)
        $lockStream.SetLength(0)
        $lockStream.Write($metadataBytes, 0, $metadataBytes.Length)
        $lockStream.Flush()
        return $lockStream
    } catch {
        if ($null -ne $lockStream) { $lockStream.Dispose() }
        throw "取得项目维护锁后无法写入锁元数据：$($_.Exception.Message)"
    }
}

function Exit-KfdMaintenanceLock {
    param([System.IO.FileStream]$Lock)

    if ($null -ne $Lock) {
        try { $Lock.Dispose() } catch {}
    }
}

function Write-KfdInfo {
    param([string]$Message)
    Write-Host "[信息] $Message" -ForegroundColor Cyan
}

function Write-KfdOk {
    param([string]$Message)
    Write-Host "[完成] $Message" -ForegroundColor Green
}

function Write-KfdWarn {
    param([string]$Message)
    Write-Host "[注意] $Message" -ForegroundColor Yellow
}

function Write-KfdAtomicText {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Content,
        [ValidateSet("Utf8", "Ascii")][string]$Encoding = "Utf8"
    )

    $parent = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }

    $tempPath = Join-Path $parent (".{0}.{1}.tmp" -f ([System.IO.Path]::GetFileName($Path)), [guid]::NewGuid().ToString("N"))
    try {
        if ($Encoding -eq "Ascii") {
            $textEncoding = New-Object System.Text.ASCIIEncoding
        } else {
            $textEncoding = New-Object System.Text.UTF8Encoding($false)
        }
        [System.IO.File]::WriteAllText($tempPath, $Content, $textEncoding)
        Move-Item -LiteralPath $tempPath -Destination $Path -Force
    } finally {
        if (Test-Path -LiteralPath $tempPath) {
            Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue
        }
    }
}

function Get-KfdVersions {
    param([Parameter(Mandatory = $true)][string]$Root)

    $rootPath = Resolve-KfdRoot $Root
    $versionsPath = Join-Path $rootPath "config\versions.env"
    $result = @{}
    foreach ($line in Get-Content -LiteralPath $versionsPath -Encoding UTF8) {
        $trimmed = $line.Trim()
        if (-not $trimmed -or $trimmed.StartsWith("#")) {
            continue
        }
        $parts = $trimmed.Split(@("="), 2, [System.StringSplitOptions]::None)
        if ($parts.Count -ne 2 -or -not $parts[0]) {
            throw "versions.env 中有无效行：$line"
        }
        $result[$parts[0]] = $parts[1]
    }

    foreach ($required in @(
        "BASE_IMAGE",
        "NPM_REGISTRY_OFFICIAL",
        "NPM_REGISTRY_CHINA",
        "CLAUDE_CODE_VERSION",
        "CODEX_VERSION",
        "PLAYWRIGHT_VERSION",
        "DEV_CONTAINERS_VERSION",
        "XRAY_VERSION",
        "XRAY_LINUX_AMD64_SHA256",
        "BURNTOAST_VERSION"
    )) {
        if (-not $result.ContainsKey($required)) {
            throw "versions.env 缺少 $required"
        }
    }
    return $result
}

function Get-KfdRuntimeHash {
    param([Parameter(Mandatory = $true)][string]$Root)

    $rootPath = Resolve-KfdRoot $Root
    $relativePaths = @(
        ".dockerignore",
        ".devcontainer\Dockerfile",
        ".devcontainer\devcontainer.template.json",
        ".devcontainer\scripts\claude-wrapper",
        ".devcontainer\scripts\container-start.sh",
        ".devcontainer\scripts\kafdino-notify",
        ".devcontainer\scripts\kafdino-watch-codex-input",
        ".devcontainer\scripts\kafdino-network.py",
        ".devcontainer\scripts\kafdino-refresh-ca",
        ".devcontainer\scripts\kafdino-tls-doctor",
        ".devcontainer\scripts\kafdino-install-vscode-extensions",
        ".devcontainer\scripts\kafdino-selective-home-migrate",
        ".devcontainer\scripts\verify-container.sh",
        "attaches\codex-switch-0.1.2.vsix",
        "attaches\still-current-theme-0.2.1.vsix",
        "config\claude-settings.template.json",
        "config\codex-config.template.toml",
        "config\npm-tools\package.json",
        "config\npm-tools\package-lock.json",
        "config\versions.env"
    )

    $stream = New-Object System.IO.MemoryStream
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        foreach ($relativePath in $relativePaths) {
            $fullPath = Join-Path $rootPath $relativePath
            if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) {
                throw "运行时配方缺少文件：$relativePath"
            }
            $nameBytes = [System.Text.Encoding]::UTF8.GetBytes(
                $relativePath.Replace("\", "/").ToLowerInvariant()
            )
            $stream.Write($nameBytes, 0, $nameBytes.Length)
            $stream.WriteByte(0)
            $fileBytes = [System.IO.File]::ReadAllBytes($fullPath)
            $stream.Write($fileBytes, 0, $fileBytes.Length)
            $stream.WriteByte(0)
        }
        $instance = Get-KfdInstance $rootPath
        if ($null -eq $instance) {
            throw "尚未生成实例，无法计算运行时配方指纹。"
        }
        $selectionBytes = [System.Text.Encoding]::UTF8.GetBytes(
            "profile=$([string]$instance.profile)`n" +
            "mirror=$([string]$instance.mirror)`n" +
            "installBundledExtensions=$([bool]$instance.installBundledExtensions)`n" +
            "codexSwitchRequired=$([bool]$instance.codexSwitchRequired)`n"
        )
        $stream.Write($selectionBytes, 0, $selectionBytes.Length)
        $stream.Position = 0
        return ([BitConverter]::ToString($sha.ComputeHash($stream))).Replace("-", "").ToLowerInvariant()
    } finally {
        $sha.Dispose()
        $stream.Dispose()
    }
}

function Test-KfdPortAvailable {
    param([Parameter(Mandatory = $true)][int]$Port)

    $listener = $null
    try {
        $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, $Port)
        $listener.Start()
        return $true
    } catch {
        return $false
    } finally {
        if ($null -ne $listener) {
            try { $listener.Stop() } catch {}
        }
    }
}

function Get-KfdFreePort {
    param([Parameter(Mandatory = $true)][string]$InstanceId)

    $hex = $InstanceId.Replace("-", "").Substring(0, 4)
    $start = 43000 + ([Convert]::ToInt32($hex, 16) % 1000)
    for ($offset = 0; $offset -lt 1000; $offset++) {
        $candidate = 43000 + (($start - 43000 + $offset) % 1000)
        if (Test-KfdPortAvailable $candidate) {
            return $candidate
        }
    }
    throw "43000-43999 范围内没有可用的本机通知端口。"
}

function Get-KfdInstance {
    param([Parameter(Mandatory = $true)][string]$Root)

    $rootPath = Resolve-KfdRoot $Root
    $instancePath = Join-Path $rootPath ".local\instance.json"
    if (-not (Test-Path -LiteralPath $instancePath -PathType Leaf)) {
        return $null
    }
    $instance = Get-Content -LiteralPath $instancePath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($null -eq $instance.PSObject.Properties["powerMode"]) {
        $instance | Add-Member -NotePropertyName "powerMode" -NotePropertyValue "performance"
    }
    foreach ($optionName in @("installBundledExtensions", "applyReadableVsCodeSettings", "codexSwitchRequired", "openVsCodeOnPanelLaunch")) {
        if ($null -eq $instance.PSObject.Properties[$optionName]) {
            $defaultValue = if ($optionName -in @("codexSwitchRequired", "openVsCodeOnPanelLaunch")) { $false } else { $true }
            $instance | Add-Member -NotePropertyName $optionName -NotePropertyValue $defaultValue
        }
    }
    return $instance
}

function New-KfdInstance {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [ValidateSet("standard", "extended")][string]$Profile = "standard",
        [ValidateSet("official", "china")][string]$Mirror = "official",
        [ValidateSet("performance", "balanced", "eco")][string]$PowerMode = "performance",
        [bool]$InstallBundledExtensions = $true,
        [bool]$ApplyReadableVsCodeSettings = $true,
        [bool]$OpenVsCodeOnPanelLaunch = $false,
        [bool]$ForceCodexSwitch = $false
    )

    $rootPath = Resolve-KfdRoot $Root
    $instanceId = [guid]::NewGuid().ToString("D")
    $shortId = $instanceId.Replace("-", "").Substring(0, 8).ToLowerInvariant()
    $port = Get-KfdFreePort $instanceId
    $instance = [pscustomobject][ordered]@{
        schemaVersion = 2
        instanceId = $instanceId
        shortId = $shortId
        displayName = "Kafdino Sandbox v2 [KFD-$($shortId.ToUpperInvariant())]"
        notifyPort = $port
        profile = $Profile
        mirror = $Mirror
        powerMode = $PowerMode
        installBundledExtensions = $InstallBundledExtensions
        codexSwitchRequired = $ForceCodexSwitch
        applyReadableVsCodeSettings = $ApplyReadableVsCodeSettings
        openVsCodeOnPanelLaunch = $OpenVsCodeOnPanelLaunch
        createdAt = [DateTime]::UtcNow.ToString("o")
        volumes = [pscustomobject][ordered]@{
            workspace = "kafdino-v2-$shortId-workspace"
            home = "kafdino-v2-$shortId-home"
        }
    }
    $instancePath = Join-Path $rootPath ".local\instance.json"
    Write-KfdAtomicText -Path $instancePath -Content (($instance | ConvertTo-Json -Depth 6) + "`n")
    return $instance
}

function Set-KfdInstanceOptions {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [ValidateSet("standard", "extended")][string]$Profile,
        [ValidateSet("official", "china")][string]$Mirror,
        [ValidateSet("performance", "balanced", "eco")][string]$PowerMode,
        [Nullable[bool]]$InstallBundledExtensions,
        [Nullable[bool]]$ApplyReadableVsCodeSettings,
        [Nullable[bool]]$OpenVsCodeOnPanelLaunch,
        [Nullable[bool]]$ForceCodexSwitch
    )

    $rootPath = Resolve-KfdRoot $Root
    $instance = Get-KfdInstance $rootPath
    if ($null -eq $instance) {
        $newParameters = @{
            Root = $rootPath
            Profile = $Profile
            Mirror = $Mirror
            PowerMode = $(if ($PowerMode) { $PowerMode } else { "performance" })
        }
        if ($null -ne $InstallBundledExtensions) {
            $newParameters["InstallBundledExtensions"] = [bool]$InstallBundledExtensions
        }
        if ($null -ne $ApplyReadableVsCodeSettings) {
            $newParameters["ApplyReadableVsCodeSettings"] = [bool]$ApplyReadableVsCodeSettings
        }
        if ($null -ne $OpenVsCodeOnPanelLaunch) {
            $newParameters["OpenVsCodeOnPanelLaunch"] = [bool]$OpenVsCodeOnPanelLaunch
        }
        if ($null -ne $ForceCodexSwitch) {
            $newParameters["ForceCodexSwitch"] = [bool]$ForceCodexSwitch
        }
        return (New-KfdInstance @newParameters)
    }
    if ($Profile) { $instance.profile = $Profile }
    if ($Mirror) { $instance.mirror = $Mirror }
    if ($PowerMode) { $instance.powerMode = $PowerMode }
    if ($null -ne $InstallBundledExtensions) {
        $instance.installBundledExtensions = [bool]$InstallBundledExtensions
    }
    if ($null -ne $ApplyReadableVsCodeSettings) {
        $instance.applyReadableVsCodeSettings = [bool]$ApplyReadableVsCodeSettings
    }
    if ($null -ne $OpenVsCodeOnPanelLaunch) {
        $instance.openVsCodeOnPanelLaunch = [bool]$OpenVsCodeOnPanelLaunch
    }
    if ($null -ne $ForceCodexSwitch) {
        $instance.codexSwitchRequired = [bool]$ForceCodexSwitch
    }
    $instancePath = Join-Path $rootPath ".local\instance.json"
    Write-KfdAtomicText -Path $instancePath -Content (($instance | ConvertTo-Json -Depth 6) + "`n")
    return $instance
}

function Get-KfdPowerModeSettings {
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet("performance", "balanced", "eco")]
        [string]$PowerMode
    )

    switch ($PowerMode) {
        "performance" {
            return [pscustomobject][ordered]@{
                Name = "performance"
                DisplayName = "性能"
                Cpu = "1.5"
                Memory = "5g"
            }
        }
        "balanced" {
            return [pscustomobject][ordered]@{
                Name = "balanced"
                DisplayName = "均衡"
                Cpu = "1.0"
                Memory = "5g"
            }
        }
        "eco" {
            return [pscustomobject][ordered]@{
                Name = "eco"
                DisplayName = "极致省电"
                Cpu = "0.5"
                Memory = "4g"
            }
        }
    }
}

function Set-KfdInstanceVolumes {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$WorkspaceVolume,
        [Parameter(Mandatory = $true)][string]$HomeVolume
    )

    if ($WorkspaceVolume -notmatch "^[a-zA-Z0-9][a-zA-Z0-9_.-]+$" -or
        $HomeVolume -notmatch "^[a-zA-Z0-9][a-zA-Z0-9_.-]+$") {
        throw "恢复卷名称包含无效字符。"
    }
    $rootPath = Resolve-KfdRoot $Root
    $instance = Get-KfdInstance $rootPath
    if ($null -eq $instance) { throw "instance.json 不存在。" }
    $instancePath = Join-Path $rootPath ".local\instance.json"
    $devContainerPath = Join-Path $rootPath ".devcontainer\devcontainer.json"
    $previousInstanceContent = Get-Content -LiteralPath $instancePath -Raw -Encoding UTF8
    $previousDevContainerExists = Test-Path -LiteralPath $devContainerPath -PathType Leaf
    $previousDevContainerContent = if ($previousDevContainerExists) {
        Get-Content -LiteralPath $devContainerPath -Raw -Encoding UTF8
    } else {
        $null
    }

    $instance.volumes.workspace = $WorkspaceVolume
    $instance.volumes.home = $HomeVolume
    try {
        Write-KfdAtomicText -Path $instancePath -Content (($instance | ConvertTo-Json -Depth 6) + "`n")
        Write-KfdDevContainerConfig -Root $rootPath
    } catch {
        $switchError = $_
        $rollbackErrors = New-Object System.Collections.Generic.List[string]
        try {
            Write-KfdAtomicText -Path $instancePath -Content $previousInstanceContent
        } catch {
            $rollbackErrors.Add("instance.json：$($_.Exception.Message)")
        }
        try {
            if ($previousDevContainerExists) {
                Write-KfdAtomicText -Path $devContainerPath -Content $previousDevContainerContent
            } elseif (Test-Path -LiteralPath $devContainerPath -PathType Leaf) {
                Remove-Item -LiteralPath $devContainerPath -Force
            }
        } catch {
            $rollbackErrors.Add("devcontainer.json：$($_.Exception.Message)")
        }
        if ($rollbackErrors.Count -gt 0) {
            throw "卷配置切换失败，并且自动回滚不完整（$($rollbackErrors -join '；')）。原始错误：$($switchError.Exception.Message)"
        }
        throw $switchError
    }
    return $instance
}

function New-KfdRandomToken {
    $bytes = New-Object byte[] 32
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $rng.GetBytes($bytes)
    } finally {
        $rng.Dispose()
    }
    return [Convert]::ToBase64String($bytes)
}

function Get-KfdUserSidValues {
    $sidValues = New-Object System.Collections.Generic.List[string]
    try {
        $account = New-Object System.Security.Principal.NTAccount(
            $env:USERDOMAIN,
            $env:USERNAME
        )
        $interactiveSid = $account.Translate(
            [System.Security.Principal.SecurityIdentifier]
        ).Value
        if ($interactiveSid) { $sidValues.Add($interactiveSid) }
    } catch {}

    $currentSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    if ($currentSid -and $sidValues -notcontains $currentSid) {
        $sidValues.Add($currentSid)
    }
    if ($sidValues.Count -eq 0) {
        throw "无法确定当前 Windows 用户 SID。"
    }
    return @($sidValues)
}

function Protect-KfdSecrets {
    param([Parameter(Mandatory = $true)][string]$Root)

    $rootPath = Resolve-KfdRoot $Root
    $secretsPath = Join-Path $rootPath ".local\secrets"
    $tokenPath = Join-Path $secretsPath "notify-token"
    $systemDirectoryGrant = "*S-1-5-18:(OI)(CI)F"
    $systemFileGrant = "*S-1-5-18:F"

    $directoryArguments = @("/inheritance:r", "/grant:r")
    foreach ($sidValue in Get-KfdUserSidValues) {
        $directoryArguments += "*${sidValue}:(OI)(CI)F"
    }
    $directoryArguments += $systemDirectoryGrant
    & icacls.exe $secretsPath @directoryArguments | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "无法限制 secrets 目录权限。请把 v2 放在支持 Windows ACL 的 NTFS 目录中。"
    }

    $fileArguments = @("/inheritance:r", "/grant:r")
    foreach ($sidValue in Get-KfdUserSidValues) {
        $fileArguments += "*${sidValue}:F"
    }
    $fileArguments += $systemFileGrant
    & icacls.exe $tokenPath @fileArguments | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "无法限制通知 token 权限。"
    }
}

function Ensure-KfdToken {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [switch]$Rotate
    )

    $rootPath = Resolve-KfdRoot $Root
    $secretsPath = Join-Path $rootPath ".local\secrets"
    $tokenPath = Join-Path $secretsPath "notify-token"
    if (-not (Test-Path -LiteralPath $secretsPath)) {
        New-Item -ItemType Directory -Path $secretsPath -Force | Out-Null
    }

    if ($Rotate -or -not (Test-Path -LiteralPath $tokenPath -PathType Leaf)) {
        Write-KfdAtomicText -Path $tokenPath -Content (New-KfdRandomToken) -Encoding Ascii
    }

    $token = (Get-Content -LiteralPath $tokenPath -Raw -Encoding ASCII).Trim()
    if ($token.Length -lt 40) {
        throw "通知 token 无效或过短：$tokenPath"
    }
    Protect-KfdSecrets -Root $rootPath
    return $token
}

function Write-KfdDevContainerConfig {
    param([Parameter(Mandatory = $true)][string]$Root)

    $rootPath = Resolve-KfdRoot $Root
    $instance = Get-KfdInstance $rootPath
    if ($null -eq $instance) {
        throw "instance.json 尚未生成。请打开 Panel.vbs 完成初始化，或运行 maintenance\Setup.cmd。"
    }
    $versions = Get-KfdVersions $rootPath
    $templatePath = Join-Path $rootPath ".devcontainer\devcontainer.template.json"
    $targetPath = Join-Path $rootPath ".devcontainer\devcontainer.json"
    $content = Get-Content -LiteralPath $templatePath -Raw -Encoding UTF8
    $registry = if ($instance.mirror -eq "china") {
        $versions["NPM_REGISTRY_CHINA"]
    } else {
        $versions["NPM_REGISTRY_OFFICIAL"]
    }
    $powerSettings = Get-KfdPowerModeSettings -PowerMode ([string]$instance.powerMode)

    $replacements = [ordered]@{
        "@@DISPLAY_NAME@@" = [string]$instance.displayName
        "@@BASE_IMAGE@@" = [string]$versions["BASE_IMAGE"]
        "@@PROFILE@@" = [string]$instance.profile
        "@@MIRROR@@" = [string]$instance.mirror
        "@@CPU_LIMIT@@" = [string]$powerSettings.Cpu
        "@@MEMORY_LIMIT@@" = [string]$powerSettings.Memory
        "@@NPM_REGISTRY@@" = [string]$registry
        "@@XRAY_VERSION@@" = [string]$versions["XRAY_VERSION"]
        "@@XRAY_LINUX_AMD64_SHA256@@" = [string]$versions["XRAY_LINUX_AMD64_SHA256"]
        "@@WORKSPACE_VOLUME@@" = [string]$instance.volumes.workspace
        "@@HOME_VOLUME@@" = [string]$instance.volumes.home
        "@@INSTANCE_ID@@" = [string]$instance.instanceId
        "@@SHORT_ID@@" = [string]$instance.shortId
        "@@NOTIFY_PORT@@" = [string]$instance.notifyPort
        "@@INSTALL_BUNDLED_EXTENSIONS@@" = $(if ([bool]$instance.installBundledExtensions) { "1" } else { "0" })
        "@@FORCE_CODEX_SWITCH@@" = $(if ([bool]$instance.codexSwitchRequired) { "1" } else { "0" })
        "@@RUNTIME_HASH@@" = Get-KfdRuntimeHash -Root $rootPath
    }
    foreach ($placeholder in $replacements.Keys) {
        $content = $content.Replace($placeholder, $replacements[$placeholder])
    }
    if ($content -match "@@[A-Z0-9_]+@@") {
        throw "devcontainer 模板仍含有未替换的占位符：$($Matches[0])"
    }
    $null = $content | ConvertFrom-Json
    Write-KfdAtomicText -Path $targetPath -Content ($content.TrimEnd() + "`n")
}

function Get-KfdVsCodeUserDataPath {
    param([Parameter(Mandatory = $true)][string]$Root)

    $rootPath = Resolve-KfdRoot $Root
    return (Join-Path $rootPath ".local\vscode-v1-compatible-user-data")
}

function Read-KfdSharedFileTail {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [int]$MaxBytes = 131072
    )

    $stream = $null
    try {
        $stream = [System.IO.File]::Open(
            $Path,
            [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::Read,
            [System.IO.FileShare]::ReadWrite
        )
        $byteCount = [int][Math]::Min([long]$MaxBytes, $stream.Length)
        $startOffset = [Math]::Max(0, $stream.Length - $byteCount)
        $null = $stream.Seek($startOffset, [System.IO.SeekOrigin]::Begin)
        $buffer = New-Object byte[] $byteCount
        $totalRead = 0
        while ($totalRead -lt $byteCount) {
            $read = $stream.Read($buffer, $totalRead, $byteCount - $totalRead)
            if ($read -le 0) { break }
            $totalRead += $read
        }
        $text = [System.Text.Encoding]::UTF8.GetString($buffer, 0, $totalRead)
        if ($startOffset -gt 0) {
            $firstNewline = $text.IndexOf("`n")
            if ($firstNewline -ge 0) { $text = $text.Substring($firstNewline + 1) }
        }
        return $text
    } catch {
        return ""
    } finally {
        if ($stream) { $stream.Dispose() }
    }
}

function Get-KfdDevContainerProgress {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][DateTime]$StartedAt
    )

    $rootPath = Resolve-KfdRoot $Root
    $startedAtUtc = $StartedAt.ToUniversalTime()
    $cacheKey = "$rootPath|$($startedAtUtc.ToString('o'))"
    $logPath = $null
    if ($script:devContainerProgressCacheKey -eq $cacheKey -and
        $script:devContainerProgressLogPath -and
        (Test-Path -LiteralPath $script:devContainerProgressLogPath -PathType Leaf)) {
        $logPath = $script:devContainerProgressLogPath
    } else {
        $logsRoot = Join-Path (Get-KfdVsCodeUserDataPath -Root $rootPath) "logs"
        if (-not (Test-Path -LiteralPath $logsRoot -PathType Container)) { return $null }
        $log = Get-ChildItem -LiteralPath $logsRoot -Recurse -File -Filter "remoteContainers-*.log" -ErrorAction SilentlyContinue |
            Where-Object { $_.LastWriteTimeUtc -ge $startedAtUtc.AddSeconds(-15) } |
            Sort-Object LastWriteTimeUtc -Descending |
            Select-Object -First 1
        if (-not $log) { return $null }
        $logPath = $log.FullName
        $script:devContainerProgressCacheKey = $cacheKey
        $script:devContainerProgressLogPath = $logPath
    }

    $tail = Read-KfdSharedFileTail -Path $logPath
    if (-not $tail) { return $null }
    $escape = [string][char]27
    $tail = $tail -replace ($escape + '\[[0-9;?]*[ -/]*[@-~]'), ""
    $buildStart = $tail.LastIndexOf("[+] Building", [StringComparison]::Ordinal)
    if ($buildStart -lt 0) { return $null }
    $buildBlock = $tail.Substring($buildStart)

    $stepPattern = '(?m)^\s*=>\s+\[(?<stage>[^\]]*?)\s+(?<current>\d+)/(?<total>\d+)\]\s+(?<action>.*?)(?:\s{2,}(?<duration>\d+(?:\.\d+)?s))?\s*$'
    $stepMatches = [regex]::Matches($buildBlock, $stepPattern)
    if ($stepMatches.Count -eq 0) { return $null }
    $step = $stepMatches[$stepMatches.Count - 1]
    $current = [int]$step.Groups["current"].Value
    $total = [int]$step.Groups["total"].Value
    $action = ($step.Groups["action"].Value -replace '\s+', ' ').Trim()
    $duration = $step.Groups["duration"].Value
    if ($action.Length -gt 88) { $action = $action.Substring(0, 87).TrimEnd() + "…" }

    $title = "构建步骤 $current/$total · $action"
    if ($duration) { $title += " · $duration" }
    $detail = "VS Code 正在执行这一构建步骤。"

    $downloadMatches = [regex]::Matches(
        $buildBlock,
        '(?m)(?<percent>\d{1,3})%\s+of\s+(?<size>\d+(?:\.\d+)?\s+[KMGT]iB)'
    )
    if ($downloadMatches.Count -gt 0) {
        $download = $downloadMatches[$downloadMatches.Count - 1]
        $detail = "正在下载文件：$($download.Groups['percent'].Value)% / $($download.Groups['size'].Value)"
    } else {
        $detailMatches = [regex]::Matches($buildBlock, '(?m)^\s*=>\s+=>\s+#\s*(?<detail>.+?)\s*$')
        if ($detailMatches.Count -gt 0) {
            $rawDetail = $detailMatches[$detailMatches.Count - 1].Groups["detail"].Value.Trim()
            if ($rawDetail -match '^Preparing to unpack\s+.*?/(?<package>[^/\s]+)') {
                $detail = "正在准备软件包：$($Matches['package'])"
            } elseif ($rawDetail -match '^Unpacking\s+(?<package>[^\s(]+)') {
                $detail = "正在解包：$($Matches['package'])"
            } elseif ($rawDetail -match '^Selecting previously unselected package\s+(?<package>.+?)\.?$') {
                $detail = "正在选择依赖：$($Matches['package'])"
            } elseif ($rawDetail -match '^Setting up\s+(?<package>[^\s(]+)') {
                $detail = "正在配置：$($Matches['package'])"
            } elseif ($rawDetail -and $rawDetail -notmatch '^(\||[■\s]+)$') {
                if ($rawDetail.Length -gt 120) { $rawDetail = $rawDetail.Substring(0, 119).TrimEnd() + "…" }
                $detail = $rawDetail
            }
        }
    }

    return [pscustomobject]@{
        source = "vscode-dev-containers"
        title = $title
        detail = $detail
        step = $current
        totalSteps = $total
        logUpdatedAt = (Get-Item -LiteralPath $logPath).LastWriteTimeUtc.ToString("o")
    }
}

function Get-KfdDevContainerFailure {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][DateTime]$StartedAt
    )

    $rootPath = Resolve-KfdRoot $Root
    $startedAtUtc = $StartedAt.ToUniversalTime()
    $logsRoot = Join-Path (Get-KfdVsCodeUserDataPath -Root $rootPath) "logs"
    if (-not (Test-Path -LiteralPath $logsRoot -PathType Container)) { return $null }
    $log = Get-ChildItem -LiteralPath $logsRoot -Recurse -File -Filter "remoteContainers-*.log" -ErrorAction SilentlyContinue |
        # A failed log must have been updated after this launch marker. This
        # keeps an immediate retry from inheriting the previous attempt's error.
        Where-Object { $_.LastWriteTimeUtc -ge $startedAtUtc } |
        Sort-Object LastWriteTimeUtc -Descending |
        Select-Object -First 1
    if (-not $log) { return $null }

    $tail = Read-KfdSharedFileTail -Path $log.FullName
    if (-not $tail) { return $null }
    $escape = [string][char]27
    $tail = $tail -replace ($escape + '\[[0-9;?]*[ -/]*[@-~]'), ""
    # Dev Containers routinely probes for optional files and tools. Those
    # probes may log non-zero exit codes even when setup ultimately succeeds,
    # so only BuildKit's terminal build error is a failure signal here.
    $buildFailure = [regex]::Match($tail, '(?m)^\s*ERROR:\s+failed to build:\s*(?<message>.*)\s*$')
    if (-not $buildFailure.Success) { return $null }

    $detail = "Dev Containers 构建已经终止。请查看 VS Code 的 Dev Containers 日志后重新尝试。"
    $aptFailure = [regex]::Matches($tail, '(?m)^\s*(?:=>\s+=>\s+#\s*)?E:\s*(?<message>Failed to fetch .+)$')
    if ($aptFailure.Count -gt 0) {
        $message = ($aptFailure[$aptFailure.Count - 1].Groups['message'].Value -replace '\s+', ' ').Trim()
        if ($message.Length -gt 160) { $message = $message.Substring(0, 159).TrimEnd() + "…" }
        $detail = "软件源下载失败：$message"
    } elseif ($buildFailure.Groups['message'].Value) {
        $message = ($buildFailure.Groups['message'].Value -replace '\s+', ' ').Trim()
        if ($message.Length -gt 160) { $message = $message.Substring(0, 159).TrimEnd() + "…" }
        $detail = "容器构建失败：$message"
    }

    return [pscustomobject]@{
        source = "vscode-dev-containers"
        title = "容器构建失败"
        detail = $detail
        logPath = $log.FullName
        logUpdatedAt = $log.LastWriteTimeUtc.ToString("o")
    }
}

function Get-KfdVsCodeExtensionsPath {
    param([Parameter(Mandatory = $true)][string]$Root)

    $rootPath = Resolve-KfdRoot $Root
    return (Join-Path $rootPath ".local\vscode-host-extensions")
}

function Get-KfdHostCodexHomePath {
    param([Parameter(Mandatory = $true)][string]$Root)

    $rootPath = Resolve-KfdRoot $Root
    return (Join-Path $rootPath ".local\host-codex-home")
}

function ConvertFrom-KfdJsonc {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text)

    # VS Code accepts JSON with comments and trailing commas. Convert it to
    # ordinary JSON without treating comment-like text inside quoted strings
    # as syntax, so user settings survive the managed rewrite.
    $commentFree = New-Object System.Text.StringBuilder
    $inString = $false
    $escaped = $false
    $inLineComment = $false
    $inBlockComment = $false
    for ($index = 0; $index -lt $Text.Length; $index++) {
        $character = $Text[$index]
        if ($inLineComment) {
            if ($character -eq [char]10 -or $character -eq [char]13) {
                $inLineComment = $false
                [void]$commentFree.Append($character)
            } else {
                [void]$commentFree.Append([char]32)
            }
            continue
        }
        if ($inBlockComment) {
            if ($character -eq [char]42 -and
                $index + 1 -lt $Text.Length -and
                $Text[$index + 1] -eq [char]47) {
                [void]$commentFree.Append("  ")
                $index++
            } elseif ($character -eq [char]10 -or $character -eq [char]13) {
                [void]$commentFree.Append($character)
            } else {
                [void]$commentFree.Append([char]32)
            }
            continue
        }
        if ($inString) {
            [void]$commentFree.Append($character)
            if ($escaped) {
                $escaped = $false
            } elseif ($character -eq [char]92) {
                $escaped = $true
            } elseif ($character -eq [char]34) {
                $inString = $false
            }
            continue
        }
        if ($character -eq [char]34) {
            $inString = $true
            [void]$commentFree.Append($character)
        } elseif ($character -eq [char]47 -and
                  $index + 1 -lt $Text.Length -and
                  $Text[$index + 1] -eq [char]47) {
            $inLineComment = $true
            [void]$commentFree.Append("  ")
            $index++
        } elseif ($character -eq [char]47 -and
                  $index + 1 -lt $Text.Length -and
                  $Text[$index + 1] -eq [char]42) {
            $inBlockComment = $true
            [void]$commentFree.Append("  ")
            $index++
        } else {
            [void]$commentFree.Append($character)
        }
    }

    $withoutTrailingCommas = New-Object System.Text.StringBuilder
    $normalized = $commentFree.ToString()
    $inString = $false
    $escaped = $false
    for ($index = 0; $index -lt $normalized.Length; $index++) {
        $character = $normalized[$index]
        if ($inString) {
            [void]$withoutTrailingCommas.Append($character)
            if ($escaped) {
                $escaped = $false
            } elseif ($character -eq [char]92) {
                $escaped = $true
            } elseif ($character -eq [char]34) {
                $inString = $false
            }
            continue
        }
        if ($character -eq [char]34) {
            $inString = $true
            [void]$withoutTrailingCommas.Append($character)
            continue
        }
        if ($character -eq [char]44) {
            $nextIndex = $index + 1
            while ($nextIndex -lt $normalized.Length -and
                   [char]::IsWhiteSpace($normalized[$nextIndex])) {
                $nextIndex++
            }
            if ($nextIndex -lt $normalized.Length -and
                ($normalized[$nextIndex] -eq [char]125 -or
                 $normalized[$nextIndex] -eq [char]93)) {
                continue
            }
        }
        [void]$withoutTrailingCommas.Append($character)
    }
    return ($withoutTrailingCommas.ToString() | ConvertFrom-Json)
}

function Get-KfdThemeExtensionId {
    # Resolve the publisher from the locally restored package.
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $file = Join-Path (Split-Path -Parent $PSScriptRoot) "attaches\still-current-theme-0.2.1.vsix"
    $zip = [System.IO.Compression.ZipFile]::OpenRead($file)
    try {
        $reader = [System.IO.StreamReader]::new($zip.GetEntry("extension/package.json").Open())
        try { $manifest = $reader.ReadToEnd() | ConvertFrom-Json }
        finally { $reader.Dispose() }
        if ($manifest.name -ne "still-current-theme" -or $manifest.version -ne "0.2.1" -or
            $manifest.publisher -notmatch '^[a-zA-Z0-9_-]+$') { throw "Unexpected theme package" }
        return "$($manifest.publisher).$($manifest.name)"
    } finally { $zip.Dispose() }
}

function Write-KfdVsCodeSettings {
    param([Parameter(Mandatory = $true)][string]$Root)

    $rootPath = Resolve-KfdRoot $Root
    $instance = Get-KfdInstance $rootPath
    if ($null -eq $instance) { throw "instance.json 不存在。" }
    $settingsPath = Join-Path (Get-KfdVsCodeUserDataPath -Root $rootPath) "User\settings.json"

    # This file is rebuilt on every launch to restore the managed VS Code
    # baseline. Start with the user's settings so a fresh workspace keeps the
    # editor preferences, then overwrite only settings owned by Kafdino's
    # isolation policy below.
    $selectedColorTheme = $null
    $existingSettings = $null
    if (Test-Path -LiteralPath $settingsPath -PathType Leaf) {
        try {
            $existingSettings = ConvertFrom-KfdJsonc -Text (
                Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8
            )
            $themeProperty = $existingSettings.PSObject.Properties["workbench.colorTheme"]
            if ($themeProperty -and $themeProperty.Value -is [string] -and
                -not [string]::IsNullOrWhiteSpace($themeProperty.Value)) {
                $selectedColorTheme = [string]$themeProperty.Value
            }
        } catch {
            # A malformed or JSON-with-comments settings file is replaced by
            # the managed baseline below; it must not prevent the workspace
            # from opening.
        }
    }

    $settings = [ordered]@{}
    if ($existingSettings) {
        foreach ($property in $existingSettings.PSObject.Properties) {
            $settings[$property.Name] = $property.Value
        }
    }
    $managedSettings = [ordered]@{
        "dev.containers.copyGitConfig" = $false
        "dev.containers.gitCredentialHelperConfigLocation" = "none"
        "dev.containers.dockerCredentialHelper" = $false
        "dev.containers.githubCLILoginWithToken" = $false
        "dev.containers.forwardWSLServices" = $false
        "remote.autoForwardPorts" = $true
        "remote.autoForwardPortsSource" = "process"
        "remote.localPortHost" = "localhost"
        "extensions.autoCheckUpdates" = $false
        "extensions.autoUpdate" = $false
        # Do not restore a stale User Forwarded mapping. Older sessions could
        # persist container 1455 as host 1456, which breaks the OAuth callback
        # even when the container is listening on the correct port.
        "remote.restoreForwardedPorts" = $false
        "window.restoreWindows" = "none"
        "window.title" = [string]$instance.displayName
        "remote.extensionKind" = [ordered]@{
            "openai.chatgpt" = @("workspace")
            "local.codex-switch" = @("workspace")
            (Get-KfdThemeExtensionId) = @("ui")
        }
    }
    foreach ($managedSetting in $managedSettings.GetEnumerator()) {
        $settings[$managedSetting.Key] = $managedSetting.Value
    }
    if ($selectedColorTheme) {
        $settings["workbench.colorTheme"] = $selectedColorTheme
    }
    if ([bool]$instance.applyReadableVsCodeSettings) {
        $readableSettings = [ordered]@{
            "editor.fontFamily" = "'IBM Plex Mono', 'Maple Mono NF CN', 'Sarasa Mono SC', Consolas, monospace"
            "editor.fontSize" = 16
            "editor.lineHeight" = 25
            "editor.fontLigatures" = $false
            "markdown.preview.fontFamily" = "'Newsreader', 'LXGW WenKai', '霞鹜文楷', 'Noto Serif SC', serif"
            "markdown.preview.fontSize" = 18
            "markdown.preview.lineHeight" = 1.8
            "chat.fontFamily" = "'Newsreader', 'LXGW WenKai', '霞鹜文楷', 'Noto Serif SC', serif"
            "chat.fontSize" = 18
            "chat.editor.fontFamily" = "'IBM Plex Mono', 'Maple Mono NF CN', Consolas, monospace"
            "chat.editor.fontSize" = 16
            "chat.editor.lineHeight" = 25
            "terminal.integrated.fontFamily" = "'IBM Plex Mono', 'Maple Mono NF CN', Consolas, monospace"
            "terminal.integrated.fontSize" = 16
            "terminal.integrated.lineHeight" = 1.55
        }
        foreach ($settingName in $readableSettings.Keys) {
            $settings[$settingName] = $readableSettings[$settingName]
        }
    }
    Write-KfdAtomicText -Path $settingsPath -Content (($settings | ConvertTo-Json -Depth 20) + "`n")
}

function Ensure-KfdVsCodeHostExtensions {
    param([Parameter(Mandatory = $true)][string]$Root)

    $rootPath = Resolve-KfdRoot $Root
    $instance = Get-KfdInstance $rootPath
    if ($null -eq $instance) { throw "instance.json 不存在。" }
    $codeCli = Get-KfdCodeCli
    if (-not $codeCli) {
        throw "未找到 VS Code 命令行入口。"
    }
    $userDataPath = Get-KfdVsCodeUserDataPath -Root $rootPath
    $extensionsPath = Get-KfdVsCodeExtensionsPath -Root $rootPath
    foreach ($path in @($userDataPath, $extensionsPath)) {
        if (-not (Test-Path -LiteralPath $path)) {
            New-Item -ItemType Directory -Path $path -Force | Out-Null
        }
    }
    $versions = Get-KfdVersions -Root $rootPath
    $devContainersVersion = [string]$versions.DEV_CONTAINERS_VERSION
    $devContainersSpec = "ms-vscode-remote.remote-containers@$devContainersVersion"

    $extensionList = @(& $codeCli `
        --user-data-dir $userDataPath `
        --extensions-dir $extensionsPath `
        --list-extensions 2>$null)
    if ($extensionList -contains "openai.chatgpt") {
        & $codeCli `
            --user-data-dir $userDataPath `
            --extensions-dir $extensionsPath `
            --uninstall-extension "openai.chatgpt" | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "无法从 v2 本地扩展目录移除 openai.chatgpt。"
        }
        $extensionList = @(& $codeCli `
            --user-data-dir $userDataPath `
            --extensions-dir $extensionsPath `
            --list-extensions 2>$null)
    }
    if ($extensionList -contains "local.codex-switch") {
        & $codeCli `
            --user-data-dir $userDataPath `
            --extensions-dir $extensionsPath `
            --uninstall-extension "local.codex-switch" | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "无法从宿主侧扩展目录移除 local.codex-switch。"
        }
        $extensionList = @(& $codeCli `
            --user-data-dir $userDataPath `
            --extensions-dir $extensionsPath `
            --list-extensions 2>$null)
    }
    $versionedExtensionList = @(& $codeCli `
        --user-data-dir $userDataPath `
        --extensions-dir $extensionsPath `
        --list-extensions `
        --show-versions 2>$null)
    if ($versionedExtensionList -notcontains $devContainersSpec) {
        Write-KfdInfo "正在向 v2 专属本地扩展目录安装已验证的 Dev Containers $devContainersVersion……"
        & $codeCli `
            --user-data-dir $userDataPath `
            --extensions-dir $extensionsPath `
            --install-extension $devContainersSpec `
            --force
        if ($LASTEXITCODE -ne 0) {
            throw "Dev Containers 扩展安装失败。"
        }
    }

    $themeExtensionId = (Get-KfdThemeExtensionId)
    if ([bool]$instance.installBundledExtensions) {
        $themeVsixPath = Join-Path $rootPath "attaches\still-current-theme-0.2.1.vsix"
        if (-not (Test-Path -LiteralPath $themeVsixPath -PathType Leaf)) {
            throw "缺少附带的静潮主题安装包：$themeVsixPath"
        }
        $versionedExtensions = @(& $codeCli `
            --user-data-dir $userDataPath `
            --extensions-dir $extensionsPath `
            --list-extensions `
            --show-versions 2>$null)
        if ($versionedExtensions -notcontains "$themeExtensionId@0.2.1") {
            Write-KfdInfo "正在从本地安装附带的静潮主题……"
            & $codeCli `
                --user-data-dir $userDataPath `
                --extensions-dir $extensionsPath `
                --install-extension $themeVsixPath `
                --force
            if ($LASTEXITCODE -ne 0) {
                throw "附带的静潮主题安装失败。"
            }
        }
    } elseif ($extensionList -contains $themeExtensionId) {
        & $codeCli `
            --user-data-dir $userDataPath `
            --extensions-dir $extensionsPath `
            --uninstall-extension $themeExtensionId | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "无法从专属扩展目录移除静潮主题。"
        }
    }

    $verified = @(& $codeCli `
        --user-data-dir $userDataPath `
        --extensions-dir $extensionsPath `
        --list-extensions 2>$null)
    if ($verified -contains "openai.chatgpt") {
        throw "隔离失败：openai.chatgpt 仍存在于宿主侧扩展目录。"
    }
    if ($verified -contains "local.codex-switch") {
        throw "隔离失败：local.codex-switch 错误安装在宿主侧扩展目录。"
    }
    if ($verified -notcontains "ms-vscode-remote.remote-containers") {
        throw "v2 专属扩展目录中缺少 Dev Containers。"
    }
    $verifiedVersions = @(& $codeCli `
        --user-data-dir $userDataPath `
        --extensions-dir $extensionsPath `
        --list-extensions `
        --show-versions 2>$null)
    if ($verifiedVersions -notcontains $devContainersSpec) {
        throw "Dev Containers 版本不匹配；期望 $devContainersVersion。"
    }
    if ([bool]$instance.installBundledExtensions -and $verified -notcontains $themeExtensionId) {
        throw "v2 专属扩展目录中缺少附带的静潮主题。"
    }
    if (-not [bool]$instance.installBundledExtensions -and $verified -contains $themeExtensionId) {
        throw "已关闭附带扩展，但静潮主题仍存在于专属扩展目录。"
    }
    return $verified
}

function Write-KfdDockerConfig {
    param([Parameter(Mandatory = $true)][string]$Root)

    $rootPath = Resolve-KfdRoot $Root
    $dockerConfigPath = Join-Path $rootPath ".local\docker-config\config.json"
    Write-KfdAtomicText -Path $dockerConfigPath -Content "{`n  `"auths`": {}`n}`n"
}

function Get-KfdBurntToastManifest {
    param(
        [Parameter(Mandatory = $true)][string]$Version
    )

    $candidates = New-Object System.Collections.Generic.List[string]
    foreach ($modulePath in @($env:PSModulePath -split ";")) {
        if ($modulePath) {
            $candidates.Add((Join-Path $modulePath "BurntToast\$Version\BurntToast.psd1"))
        }
    }

    # Install-Module can honor a redirected Documents folder even when a new
    # Windows PowerShell process still has the legacy Documents path in
    # PSModulePath. Search each immediate OneDrive document folder explicitly.
    foreach ($oneDriveRoot in @(
        $env:OneDrive,
        $env:OneDriveConsumer,
        $env:OneDriveCommercial
    ) | Select-Object -Unique) {
        if (-not $oneDriveRoot -or -not (Test-Path -LiteralPath $oneDriveRoot -PathType Container)) {
            continue
        }
        foreach ($documentFolder in @(Get-ChildItem -LiteralPath $oneDriveRoot -Directory -ErrorAction SilentlyContinue)) {
            $candidates.Add((Join-Path $documentFolder.FullName "WindowsPowerShell\Modules\BurntToast\$Version\BurntToast.psd1"))
            $candidates.Add((Join-Path $documentFolder.FullName "PowerShell\Modules\BurntToast\$Version\BurntToast.psd1"))
        }
    }

    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            return $candidate
        }
    }
    return $null
}

function Ensure-KfdBurntToast {
    param([Parameter(Mandatory = $true)][string]$Root)

    $versions = Get-KfdVersions -Root $Root
    $version = [string]$versions.BURNTOAST_VERSION
    $manifest = Get-KfdBurntToastManifest -Version $version
    if (-not $manifest) {
        $repository = Get-PSRepository -Name PSGallery -ErrorAction Stop
        if ([string]$repository.SourceLocation -notmatch '^https://www\.powershellgallery\.com/') {
            throw "PSGallery 来源地址异常，拒绝安装通知组件：$($repository.SourceLocation)"
        }
        Install-Module -Name BurntToast -RequiredVersion $version -Repository PSGallery `
            -Scope CurrentUser -Force -ErrorAction Stop
        $manifest = Get-KfdBurntToastManifest -Version $version
    }
    if (-not $manifest) {
        throw "BurntToast $version 已安装但无法定位模块文件。"
    }

    Get-Module BurntToast | Where-Object { $_.Version -ne [version]$version } |
        Remove-Module -Force -ErrorAction SilentlyContinue
    $loadedModule = Import-Module $manifest -Force -PassThru -ErrorAction Stop
    if ($loadedModule.Version -ne [version]$version -or
        -not (Get-Command Submit-BTNotification -ErrorAction SilentlyContinue)) {
        throw "BurntToast $version 缺少 Submit-BTNotification。"
    }
    return $manifest
}

function Set-KfdNotificationProtocol {
    param([Parameter(Mandatory = $true)][string]$Root)

    $rootPath = Resolve-KfdRoot $Root
    $instance = Get-KfdInstance $rootPath
    if ($null -eq $instance) { throw "实例尚未初始化。" }

    $scheme = "kafdino-$($instance.shortId)"
    $registryRoot = "HKCU:\Software\Classes\$scheme"
    $focusScript = Join-Path $rootPath "host\notify\Focus-VSCode.ps1"
    $powerShellExe = Get-KfdPowerShellExecutable
    $command = ('"{0}" -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "{1}" -Root "{2}"' -f `
        $powerShellExe, $focusScript, $rootPath)

    New-Item -Path $registryRoot -Force | Out-Null
    Set-ItemProperty -Path $registryRoot -Name "(default)" -Value "URL:Kafdino Sandbox v2 Focus"
    Set-ItemProperty -Path $registryRoot -Name "URL Protocol" -Value ""
    $commandPath = Join-Path $registryRoot "shell\open\command"
    New-Item -Path $commandPath -Force | Out-Null
    Set-ItemProperty -Path $commandPath -Name "(default)" -Value $command
    return "$scheme`://focus"
}

function Initialize-KfdInstallation {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [ValidateSet("standard", "extended")][string]$Profile,
        [ValidateSet("official", "china")][string]$Mirror,
        [ValidateSet("performance", "balanced", "eco")][string]$PowerMode,
        [ValidateSet("enabled", "disabled")][string]$BundledExtensions,
        [ValidateSet("enabled", "disabled")][string]$ReadableVsCodeSettings,
        [ValidateSet("enabled", "disabled")][string]$OpenVsCodeOnPanelLaunch,
        [switch]$RefreshCertificates
    )

    $rootPath = Resolve-KfdRoot $Root
    foreach ($relativePath in @(
        ".local",
        ".local\generated",
        ".local\logs",
        ".local\secrets",
        ".local\state",
        ".local\vscode-v1-compatible-user-data\User",
        ".local\vscode-host-extensions",
        ".local\host-codex-home",
        ".local\docker-config",
        ".local\backups"
    )) {
        $path = Join-Path $rootPath $relativePath
        if (-not (Test-Path -LiteralPath $path)) {
            New-Item -ItemType Directory -Path $path -Force | Out-Null
        }
    }

    . (Join-Path $PSScriptRoot "SubscriptionDownload.ps1")
    Initialize-SubscriptionMachine -Root $rootPath

    $existing = Get-KfdInstance $rootPath
    if ($null -eq $existing) {
        $selectedProfile = if ($Profile) { $Profile } else { "standard" }
        $selectedMirror = if ($Mirror) { $Mirror } else { "official" }
        $selectedPowerMode = if ($PowerMode) { $PowerMode } else { "performance" }
        $selectedBundledExtensions = if ($BundledExtensions) { $BundledExtensions -eq "enabled" } else { $true }
        $selectedReadableSettings = if ($ReadableVsCodeSettings) { $ReadableVsCodeSettings -eq "enabled" } else { $true }
        $selectedOpenVsCodeOnPanelLaunch = if ($OpenVsCodeOnPanelLaunch) { $OpenVsCodeOnPanelLaunch -eq "enabled" } else { $false }
        $instance = New-KfdInstance `
            -Root $rootPath `
            -Profile $selectedProfile `
            -Mirror $selectedMirror `
            -PowerMode $selectedPowerMode `
            -InstallBundledExtensions $selectedBundledExtensions `
            -ApplyReadableVsCodeSettings $selectedReadableSettings `
            -OpenVsCodeOnPanelLaunch $selectedOpenVsCodeOnPanelLaunch
    } else {
        $selectedProfile = if ($Profile) { $Profile } else { [string]$existing.profile }
        $selectedMirror = if ($Mirror) { $Mirror } else { [string]$existing.mirror }
        $selectedPowerMode = if ($PowerMode) { $PowerMode } else { [string]$existing.powerMode }
        $selectedBundledExtensions = if ($BundledExtensions) {
            $BundledExtensions -eq "enabled"
        } else {
            [bool]$existing.installBundledExtensions
        }
        $selectedReadableSettings = if ($ReadableVsCodeSettings) {
            $ReadableVsCodeSettings -eq "enabled"
        } else {
            [bool]$existing.applyReadableVsCodeSettings
        }
        $selectedOpenVsCodeOnPanelLaunch = if ($OpenVsCodeOnPanelLaunch) {
            $OpenVsCodeOnPanelLaunch -eq "enabled"
        } else {
            [bool]$existing.openVsCodeOnPanelLaunch
        }
        $optionParameters = @{
            Root = $rootPath
            Profile = $selectedProfile
            Mirror = $selectedMirror
            PowerMode = $selectedPowerMode
            InstallBundledExtensions = $selectedBundledExtensions
            ApplyReadableVsCodeSettings = $selectedReadableSettings
            OpenVsCodeOnPanelLaunch = $selectedOpenVsCodeOnPanelLaunch
        }
        # A user explicitly saving the disabled bundled-extension option is
        # also the explicit way to clear a fresh-workspace CodexSwitch force.
        # A normal Start path passes no option, so it must preserve the force
        # flag set by FreshWorkspace.ps1.
        if ($BundledExtensions -eq "disabled") {
            $optionParameters["ForceCodexSwitch"] = $false
        }
        $instance = Set-KfdInstanceOptions @optionParameters
    }

    $null = Ensure-KfdToken -Root $rootPath
    $null = Ensure-KfdBurntToast -Root $rootPath
    $null = Set-KfdNotificationProtocol -Root $rootPath

    $tlsModePath = Join-Path $rootPath ".local\state\tls-mode"
    Write-KfdAtomicText -Path $tlsModePath -Content "secure`n" -Encoding Ascii
    if ($RefreshCertificates) {
        Write-KfdInfo "容器仅使用镜像内 Debian CA；将在容器启动时刷新本地 CA 副本。"
    }

    Write-KfdDevContainerConfig -Root $rootPath
    Write-KfdVsCodeSettings -Root $rootPath
    Write-KfdDockerConfig -Root $rootPath
    return $instance
}

function Get-KfdCodeExecutable {
    $candidates = @(
        (Join-Path $env:LOCALAPPDATA "Programs\Microsoft VS Code\Code.exe"),
        (Join-Path $env:ProgramFiles "Microsoft VS Code\Code.exe")
    )
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            return $candidate
        }
    }
    $command = Get-Command code -ErrorAction SilentlyContinue
    if ($command) {
        return $command.Source
    }
    return $null
}

function Get-KfdCodeCli {
    $candidates = @(
        (Join-Path $env:LOCALAPPDATA "Programs\Microsoft VS Code\bin\code.cmd"),
        (Join-Path $env:ProgramFiles "Microsoft VS Code\bin\code.cmd")
    )
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            return $candidate
        }
    }
    $command = Get-Command code -ErrorAction SilentlyContinue
    if ($command) {
        return $command.Source
    }
    return $null
}

function Get-KfdPowerShellExecutable {
    $systemPowerShell = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
    if (Test-Path -LiteralPath $systemPowerShell) {
        return $systemPowerShell
    }
    return "powershell.exe"
}

function Invoke-KfdLocalRequest {
    param(
        [Parameter(Mandatory = $true)][ValidateSet("GET", "POST")][string]$Method,
        [Parameter(Mandatory = $true)][string]$Url,
        [hashtable]$Headers,
        [string]$Body,
        [int]$TimeoutMilliseconds = 2500
    )

    $request = [System.Net.HttpWebRequest]::Create($Url)
    $request.Method = $Method
    $request.Proxy = $null
    $request.Timeout = $TimeoutMilliseconds
    $request.ReadWriteTimeout = $TimeoutMilliseconds
    if ($Headers) {
        foreach ($name in $Headers.Keys) {
            $request.Headers[$name] = [string]$Headers[$name]
        }
    }
    if ($Method -eq "POST") {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes([string]$Body)
        $request.ContentType = "text/plain; charset=utf-8"
        $request.ContentLength = $bytes.Length
        $stream = $request.GetRequestStream()
        try {
            $stream.Write($bytes, 0, $bytes.Length)
        } finally {
            $stream.Dispose()
        }
    }

    $response = $request.GetResponse()
    try {
        $reader = New-Object System.IO.StreamReader($response.GetResponseStream(), [System.Text.Encoding]::UTF8)
        try {
            return $reader.ReadToEnd()
        } finally {
            $reader.Dispose()
        }
    } finally {
        $response.Dispose()
    }
}

function ConvertTo-KfdCommandLine {
    param([AllowEmptyCollection()][string[]]$Arguments)

    return (@($Arguments | ForEach-Object {
        $value = [string]$_
        if ($value.Length -eq 0) { '""' }
        elseif ($value -notmatch '[\s"]') { $value }
        else {
            '"' + (($value -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1') + '"'
        }
    }) -join " ")
}

function Invoke-KfdProcessWithTimeout {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [ValidateRange(100, 60000)][int]$TimeoutMilliseconds = 5000,
        [AllowNull()][string]$InputText = $null
    )

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = New-Object System.Diagnostics.ProcessStartInfo
    $process.StartInfo.FileName = $FilePath
    $process.StartInfo.Arguments = ConvertTo-KfdCommandLine $Arguments
    $process.StartInfo.UseShellExecute = $false
    $process.StartInfo.CreateNoWindow = $true
    $process.StartInfo.RedirectStandardOutput = $true
    $process.StartInfo.RedirectStandardError = $true
    $process.StartInfo.RedirectStandardInput = ($null -ne $InputText)
    try {
        if (-not $process.Start()) { throw "无法启动子进程。" }
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        if ($null -ne $InputText) {
            $process.StandardInput.Write($InputText)
            $process.StandardInput.Close()
        }
        if (-not $process.WaitForExit($TimeoutMilliseconds)) {
            try { $process.Kill() } catch {}
            try { $null = $process.WaitForExit(1000) } catch {}
            return [pscustomobject]@{ TimedOut = $true; ExitCode = $null; Output = ""; Error = "" }
        }
        $streamsCompleted = $false
        try {
            $outputTasks = [System.Threading.Tasks.Task[]]@($stdoutTask, $stderrTask)
            $streamsCompleted = [System.Threading.Tasks.Task]::WaitAll($outputTasks, 1000)
        } catch {}
        if (-not $streamsCompleted) {
            try { $process.Kill() } catch {}
            return [pscustomobject]@{ TimedOut = $true; ExitCode = $null; Output = ""; Error = "" }
        }
        return [pscustomobject]@{
            TimedOut = $false
            ExitCode = $process.ExitCode
            Output = $stdoutTask.Result
            Error = $stderrTask.Result
        }
    } finally {
        $process.Dispose()
    }
}

function Get-KfdDockerPath {
    $dockerCommand = Get-Command docker -ErrorAction SilentlyContinue
    if (-not $dockerCommand) { throw "Docker CLI 尚未安装。" }
    $dockerPath = [string]$dockerCommand.Source
    if ([string]::IsNullOrWhiteSpace($dockerPath)) { $dockerPath = [string]$dockerCommand.Path }
    if ([string]::IsNullOrWhiteSpace($dockerPath)) { throw "无法确定 Docker CLI 路径。" }
    return $dockerPath
}

function Invoke-KfdDockerWithTimeout {
    param(
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [ValidateRange(100, 60000)][int]$TimeoutMilliseconds = 5000,
        [AllowNull()][string]$InputText = $null
    )

    return Invoke-KfdProcessWithTimeout `
        -FilePath (Get-KfdDockerPath) `
        -Arguments $Arguments `
        -InputText $InputText `
        -TimeoutMilliseconds $TimeoutMilliseconds
}

function Get-KfdListenerCodeHash {
    param([Parameter(Mandatory = $true)][string]$Root)

    $rootPath = Resolve-KfdRoot $Root
    $listenerPath = Join-Path $rootPath "host\notify\Listener.ps1"
    $focusPath = Join-Path $rootPath "host\notify\Focus-VSCode.ps1"
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $listenerBytes = [System.IO.File]::ReadAllBytes($listenerPath)
        $focusBytes = [System.IO.File]::ReadAllBytes($focusPath)
        $combined = New-Object byte[] ($listenerBytes.Length + $focusBytes.Length)
        [Array]::Copy($listenerBytes, 0, $combined, 0, $listenerBytes.Length)
        [Array]::Copy($focusBytes, 0, $combined, $listenerBytes.Length, $focusBytes.Length)
        return ([BitConverter]::ToString($sha.ComputeHash($combined))).Replace("-", "").ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

function Get-KfdListenerHealth {
    param([Parameter(Mandatory = $true)][string]$Root)

    $rootPath = Resolve-KfdRoot $Root
    $instance = Get-KfdInstance $rootPath
    if ($null -eq $instance) { return $null }
    $url = "http://127.0.0.1:$($instance.notifyPort)/health/$($instance.shortId)"
    try {
        $body = Invoke-KfdLocalRequest -Method GET -Url $url -TimeoutMilliseconds 800
        return ($body | ConvertFrom-Json)
    } catch {
        return $null
    }
}

function Test-KfdListener {
    param([Parameter(Mandatory = $true)][string]$Root)

    $rootPath = Resolve-KfdRoot $Root
    $instance = Get-KfdInstance $rootPath
    if ($null -eq $instance) { return $false }
    try {
        $health = Get-KfdListenerHealth -Root $rootPath
        if ($null -eq $health) { return $false }
        $expectedHash = Get-KfdListenerCodeHash -Root $rootPath
        return (
            $health.instanceId -eq $instance.instanceId -and
            [string]$health.codeHash -eq $expectedHash
        )
    } catch {
        return $false
    }
}

function Start-KfdListener {
    param([Parameter(Mandatory = $true)][string]$Root)

    $rootPath = Resolve-KfdRoot $Root
    if (Test-KfdListener -Root $rootPath) {
        return $true
    }

    $existingHealth = Get-KfdListenerHealth -Root $rootPath
    $readyPath = Join-Path $rootPath ".local\listener.ready.json"
    if ($existingHealth -and
        $existingHealth.instanceId -eq (Get-KfdInstance $rootPath).instanceId -and
        (Test-Path -LiteralPath $readyPath -PathType Leaf)) {
        try {
            $ready = Get-Content -LiteralPath $readyPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ([int]$ready.pid -eq [int]$existingHealth.pid) {
                $oldProcess = Get-Process -Id ([int]$ready.pid) -ErrorAction Stop
                if ($oldProcess.ProcessName -in @("powershell", "pwsh")) {
                    Stop-Process -Id $oldProcess.Id -Force
                    Start-Sleep -Milliseconds 500
                }
            }
        } catch {}
    }

    $listenerScript = Join-Path $rootPath "host\notify\Listener.ps1"
    $powerShellExe = Get-KfdPowerShellExecutable
    Start-Process -FilePath $powerShellExe -WindowStyle Hidden -ArgumentList @(
        "-NoProfile",
        "-ExecutionPolicy", "Bypass",
        "-File", "`"$listenerScript`"",
        "-Root", "`"$rootPath`""
    ) | Out-Null

    $deadline = [DateTime]::UtcNow.AddSeconds(8)
    while ([DateTime]::UtcNow -lt $deadline) {
        Start-Sleep -Milliseconds 200
        if (Test-KfdListener -Root $rootPath) {
            return $true
        }
    }
    throw "通知服务未能启动。请打开 Panel.vbs 的检查与维护，或运行 maintenance\Doctor.cmd 查看 .local\logs\listener.log。"
}

function Get-KfdNoSshAgentCodeHash {
    param([Parameter(Mandatory = $true)][string]$Root)

    $rootPath = Resolve-KfdRoot $Root
    $scriptPath = Join-Path $rootPath "host\NoSshAgent.ps1"
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.IO.File]::ReadAllBytes($scriptPath)
        return ([BitConverter]::ToString($sha.ComputeHash($bytes))).Replace("-", "").ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

function Test-KfdNoSshAgentPipe {
    param([Parameter(Mandatory = $true)][string]$PipeName)

    $pipe = $null
    try {
        $pipe = New-Object System.IO.Pipes.NamedPipeClientStream(
            ".",
            $PipeName,
            [System.IO.Pipes.PipeDirection]::InOut,
            [System.IO.Pipes.PipeOptions]::None
        )
        $pipe.Connect(300)
        $request = [byte[]](0, 0, 0, 1, 11)
        $writeTask = $pipe.WriteAsync($request, 0, $request.Length)
        if (-not $writeTask.Wait(300)) { return $false }

        $response = New-Object byte[] 9
        $offset = 0
        $readDeadline = [DateTime]::UtcNow.AddMilliseconds(500)
        while ($offset -lt $response.Length) {
            $remainingMilliseconds = [int]($readDeadline - [DateTime]::UtcNow).TotalMilliseconds
            if ($remainingMilliseconds -le 0) { return $false }
            $readTask = $pipe.ReadAsync($response, $offset, $response.Length - $offset)
            if (-not $readTask.Wait($remainingMilliseconds)) { return $false }
            $read = $readTask.Result
            if ($read -le 0) { return $false }
            $offset += $read
        }
        $expected = [byte[]](0, 0, 0, 5, 12, 0, 0, 0, 0)
        for ($index = 0; $index -lt $expected.Length; $index++) {
            if ($response[$index] -ne $expected[$index]) { return $false }
        }
        return $true
    } catch {
        return $false
    } finally {
        if ($null -ne $pipe) { $pipe.Dispose() }
    }
}

function Test-KfdNoSshAgentProcessStartTime {
    param(
        [Parameter(Mandatory = $true)][System.Diagnostics.Process]$Process,
        [Parameter(Mandatory = $true)]$Ready
    )

    $readyStartedAt = [DateTime]::Parse(
        [string]$Ready.startedAt,
        [System.Globalization.CultureInfo]::InvariantCulture,
        [System.Globalization.DateTimeStyles]::RoundtripKind
    ).ToUniversalTime()
    $processStartedAt = $Process.StartTime.ToUniversalTime()
    return (
        $processStartedAt -ge $readyStartedAt.AddMinutes(-2) -and
        $processStartedAt -le $readyStartedAt.AddSeconds(2)
    )
}

function Test-KfdNoSshAgentCommandLine {
    param(
        [string]$CommandLine,
        [Parameter(Mandatory = $true)][string]$ScriptPath,
        [Parameter(Mandatory = $true)][string]$RootPath
    )

    if ([string]::IsNullOrWhiteSpace($CommandLine)) { return $false }
    $quotedScriptPath = '"' + $ScriptPath + '"'
    $quotedRootPath = '"' + $RootPath + '"'
    return (
        $CommandLine.IndexOf("-File", [StringComparison]::OrdinalIgnoreCase) -ge 0 -and
        $CommandLine.IndexOf($quotedScriptPath, [StringComparison]::OrdinalIgnoreCase) -ge 0 -and
        $CommandLine.IndexOf("-Root", [StringComparison]::OrdinalIgnoreCase) -ge 0 -and
        $CommandLine.IndexOf($quotedRootPath, [StringComparison]::OrdinalIgnoreCase) -ge 0
    )
}

function Test-KfdNoSshAgentProcessIdentity {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)]$Ready
    )

    $process = $null
    try {
        $process = Get-Process -Id ([int]$Ready.pid) -ErrorAction Stop
        if ($process.ProcessName -notin @("powershell", "pwsh")) { return $false }
        if (-not (Test-KfdNoSshAgentProcessStartTime -Process $process -Ready $Ready)) { return $false }

        $rootPath = Resolve-KfdRoot $Root
        $scriptPath = Join-Path $rootPath "host\NoSshAgent.ps1"
        try {
            $processInfo = Get-CimInstance Win32_Process `
                -Filter "ProcessId = $([int]$Ready.pid)" -ErrorAction Stop |
                Select-Object -First 1
        } catch {
            # Some locked-down Windows environments disable CIM. In that case
            # a bounded protocol response is the health fallback. This fallback
            # is never sufficient for terminating the PID; termination below
            # requires an exact CIM command-line match and a captured handle.
            return (Test-KfdNoSshAgentPipe -PipeName ([string]$Ready.pipeName))
        }
        # If CIM worked, a missing or mismatched command line is authoritative;
        # do not let an unrelated process borrow trust from a pipe with this name.
        return (Test-KfdNoSshAgentCommandLine `
            -CommandLine ([string]$processInfo.CommandLine) `
            -ScriptPath $scriptPath `
            -RootPath $rootPath)
    } catch {
        return $false
    } finally {
        if ($null -ne $process) { $process.Dispose() }
    }
}

function Stop-KfdVerifiedNoSshAgentProcess {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)]$Ready
    )

    $process = $null
    try {
        $process = Get-Process -Id ([int]$Ready.pid) -ErrorAction Stop
        if ($process.ProcessName -notin @("powershell", "pwsh") -or
            -not (Test-KfdNoSshAgentProcessStartTime -Process $process -Ready $Ready)) {
            return $false
        }
        $capturedStartTime = $process.StartTime.ToUniversalTime()
        $rootPath = Resolve-KfdRoot $Root
        $scriptPath = Join-Path $rootPath "host\NoSshAgent.ps1"
        $processInfo = Get-CimInstance Win32_Process `
            -Filter "ProcessId = $([int]$Ready.pid)" -ErrorAction Stop |
            Select-Object -First 1
        if (-not (Test-KfdNoSshAgentCommandLine `
            -CommandLine ([string]$processInfo.CommandLine) `
            -ScriptPath $scriptPath `
            -RootPath $rootPath)) {
            return $false
        }
        if ($process.HasExited -or
            $process.StartTime.ToUniversalTime() -ne $capturedStartTime) {
            return $false
        }
        # Kill through the validated Process object/handle rather than looking
        # the PID up again, so PID reuse cannot redirect the termination.
        $process.Kill()
        $null = $process.WaitForExit(1000)
        return $process.HasExited
    } catch {
        return $false
    } finally {
        if ($null -ne $process) { $process.Dispose() }
    }
}

function Test-KfdNoSshAgent {
    param([Parameter(Mandatory = $true)][string]$Root)

    $rootPath = Resolve-KfdRoot $Root
    $instance = Get-KfdInstance $rootPath
    if ($null -eq $instance) { return $false }
    $readyPath = Join-Path $rootPath ".local\state\no-ssh-agent.json"
    try {
        $ready = Get-Content -LiteralPath $readyPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($ready.instanceId -ne $instance.instanceId -or
            $ready.pipeName -ne "kafdino-no-ssh-agent-$($instance.shortId)" -or
            $ready.codeHash -ne (Get-KfdNoSshAgentCodeHash -Root $rootPath)) {
            return $false
        }
        return (Test-KfdNoSshAgentProcessIdentity -Root $rootPath -Ready $ready)
    } catch {
        return $false
    }
}

function Start-KfdNoSshAgent {
    param([Parameter(Mandatory = $true)][string]$Root)

    $rootPath = Resolve-KfdRoot $Root
    if (Test-KfdNoSshAgent -Root $rootPath) { return $true }

    $readyPath = Join-Path $rootPath ".local\state\no-ssh-agent.json"
    if (Test-Path -LiteralPath $readyPath -PathType Leaf) {
        try {
            $ready = Get-Content -LiteralPath $readyPath -Raw -Encoding UTF8 | ConvertFrom-Json
            $instance = Get-KfdInstance $rootPath
            if ($null -ne $instance -and
                $ready.instanceId -eq $instance.instanceId -and
                $ready.pipeName -eq "kafdino-no-ssh-agent-$($instance.shortId)" -and
                $ready.codeHash -eq (Get-KfdNoSshAgentCodeHash -Root $rootPath)) {
                if (Stop-KfdVerifiedNoSshAgentProcess -Root $rootPath -Ready $ready) {
                    Start-Sleep -Milliseconds 300
                }
            }
        } catch {}
        Remove-Item -LiteralPath $readyPath -Force -ErrorAction SilentlyContinue
    }

    $scriptPath = Join-Path $rootPath "host\NoSshAgent.ps1"
    $powerShellExe = Get-KfdPowerShellExecutable
    Start-Process -FilePath $powerShellExe -WindowStyle Hidden -ArgumentList @(
        "-NoProfile",
        "-ExecutionPolicy", "Bypass",
        "-File", "`"$scriptPath`"",
        "-Root", "`"$rootPath`""
    ) | Out-Null

    $deadline = [DateTime]::UtcNow.AddSeconds(5)
    while ([DateTime]::UtcNow -lt $deadline) {
        Start-Sleep -Milliseconds 100
        if (Test-KfdNoSshAgent -Root $rootPath) { return $true }
    }
    throw "SSH 凭据隔离端点未能启动。"
}

function Send-KfdTestNotification {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [string]$Message = "Kafdino v2 通知测试：点击这里切换到对应的 VS Code 窗口"
    )

    $rootPath = Resolve-KfdRoot $Root
    $instance = Get-KfdInstance $rootPath
    $tokenPath = Join-Path $rootPath ".local\secrets\notify-token"
    $token = (Get-Content -LiteralPath $tokenPath -Raw -Encoding ASCII).Trim()
    $url = "http://127.0.0.1:$($instance.notifyPort)/notify/$($instance.shortId)"
    $null = Invoke-KfdLocalRequest -Method POST -Url $url -Headers @{
        "X-Notify-Token" = $token
    } -Body $Message
}

function New-KfdPanelShortcut {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$ShortcutPath
    )

    $rootPath = Resolve-KfdRoot $Root
    $instance = Get-KfdInstance $rootPath
    $panelPath = Join-Path $rootPath "Panel.vbs"
    $wscriptPath = Join-Path $env:SystemRoot "System32\wscript.exe"
    $shortcutDirectory = Split-Path -Parent $ShortcutPath
    if (-not (Test-Path -LiteralPath $shortcutDirectory -PathType Container)) {
        New-Item -ItemType Directory -Path $shortcutDirectory -Force | Out-Null
    }
    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $shell.CreateShortcut($ShortcutPath)
    $shortcut.TargetPath = $wscriptPath
    $shortcut.Arguments = "`"$panelPath`""
    $shortcut.WorkingDirectory = $rootPath
    $iconPath = Join-Path $rootPath "assets\kafdino-icon-18px.ico"
    if (Test-Path -LiteralPath $iconPath -PathType Leaf) {
        $shortcut.IconLocation = "$iconPath,0"
    } else {
        $codeExe = Get-KfdCodeExecutable
        if ($codeExe -and $codeExe.EndsWith(".exe", [StringComparison]::OrdinalIgnoreCase)) {
            $shortcut.IconLocation = "$codeExe,0"
        } else {
            $shortcut.IconLocation = "$env:SystemRoot\System32\shell32.dll,13"
        }
    }
    $shortcut.Description = "Kafdino 控制面板"
    $shortcut.Save()
    return $ShortcutPath
}

function Get-KfdPanelShortcutName {
    return "Kafdino Sandbox v2.lnk"
}

function Remove-KfdPanelShortcutIfMatches {
    param(
        [Parameter(Mandatory = $true)][object]$Shell,
        [Parameter(Mandatory = $true)][string]$ShortcutPath,
        [Parameter(Mandatory = $true)][string]$PanelPath
    )

    if (-not (Test-Path -LiteralPath $ShortcutPath -PathType Leaf)) { return }
    try {
        $existingShortcut = $Shell.CreateShortcut($ShortcutPath)
        if ($existingShortcut.Arguments.Trim('"') -eq $PanelPath) {
            Remove-Item -LiteralPath $ShortcutPath -Force
        }
    } catch {}
}

function New-KfdDesktopShortcut {
    param([Parameter(Mandatory = $true)][string]$Root)

    $rootPath = Resolve-KfdRoot $Root
    $instance = Get-KfdInstance $rootPath
    $desktopPath = [Environment]::GetFolderPath("Desktop")
    $shortcutPath = Join-Path $desktopPath (Get-KfdPanelShortcutName)
    $shell = New-Object -ComObject WScript.Shell
    $panelPath = Join-Path $rootPath "Panel.vbs"
    $legacyShortcutPaths = @(
        (Join-Path $desktopPath "Kafdino - KFD-$($instance.shortId.ToUpperInvariant()).lnk")
        (Join-Path $desktopPath "Kafdino Sandbox v2 - KFD-$($instance.shortId.ToUpperInvariant()).lnk")
    )
    foreach ($legacyShortcutPath in $legacyShortcutPaths) {
        Remove-KfdPanelShortcutIfMatches `
            -Shell $shell `
            -ShortcutPath $legacyShortcutPath `
            -PanelPath $panelPath
    }
    return New-KfdPanelShortcut -Root $rootPath -ShortcutPath $shortcutPath
}

function New-KfdStartMenuShortcut {
    param([Parameter(Mandatory = $true)][string]$Root)

    $rootPath = Resolve-KfdRoot $Root
    $instance = Get-KfdInstance $rootPath
    $programsPath = [Environment]::GetFolderPath("Programs")
    if ([string]::IsNullOrWhiteSpace($programsPath)) {
        throw "无法定位当前用户的 Windows 开始菜单目录。"
    }
    $menuDirectory = Join-Path $programsPath "Kafdino"
    $shortcutPath = Join-Path $menuDirectory (Get-KfdPanelShortcutName)
    $shell = New-Object -ComObject WScript.Shell
    $panelPath = Join-Path $rootPath "Panel.vbs"
    $legacyShortcutPaths = @(
        (Join-Path $menuDirectory "Kafdino - KFD-$($instance.shortId.ToUpperInvariant()).lnk")
        (Join-Path $menuDirectory "Kafdino Sandbox v2 - KFD-$($instance.shortId.ToUpperInvariant()).lnk")
    )
    foreach ($legacyShortcutPath in $legacyShortcutPaths) {
        Remove-KfdPanelShortcutIfMatches `
            -Shell $shell `
            -ShortcutPath $legacyShortcutPath `
            -PanelPath $panelPath
    }
    return New-KfdPanelShortcut -Root $rootPath -ShortcutPath $shortcutPath
}

function Set-KfdDockerEnvironment {
    param([Parameter(Mandatory = $true)][string]$Root)

    $rootPath = Resolve-KfdRoot $Root
    $env:DOCKER_CONFIG = Join-Path $rootPath ".local\docker-config"
}

function Get-KfdInstanceContainerIds {
    param([Parameter(Mandatory = $true)][string]$InstanceId)

    # Retry only this read. A successful info probe does not guarantee that
    # the next container query will complete during Desktop startup/resume.
    $timeouts = @(5000, 10000, 15000)
    for ($attempt = 0; $attempt -lt $timeouts.Count; $attempt++) {
        $result = Invoke-KfdDockerWithTimeout -Arguments @(
            "ps", "-a",
            "--filter", "label=kafdino.instance=$InstanceId",
            "--format", "{{.ID}}"
        ) -TimeoutMilliseconds $timeouts[$attempt]
        if (-not $result.TimedOut -and $result.ExitCode -eq 0) {
            if ($attempt -gt 0) { Write-KfdInfo "Docker 容器查询已恢复，正在继续……" }
            return @(
                ([string]$result.Output -split "`r?`n") |
                    ForEach-Object { $_.Trim() } |
                    Where-Object { $_ }
            )
        }

        $detail = ([string]$result.Error).Trim()
        if (-not $detail) { $detail = ([string]$result.Output).Trim() }
        $reason = if ($result.TimedOut) {
            "Docker 容器查询在 $($timeouts[$attempt] / 1000) 秒内未响应"
        } else {
            "Docker 容器查询失败（退出码 $($result.ExitCode)）"
        }
        if ($detail) { $reason += "：$detail" }

        $permanentFailure = $detail -match '(?i)permission denied|access is denied|access denied|拒绝访问|权限不足|unknown flag|unknown shorthand flag|invalid (argument|filter)|client version|API version|context .*not found'
        $transientFailure = $result.TimedOut -or $detail -match '(?i)\bEOF\b|cannot connect|connection (refused|reset|closed)|actively refused|pipe.*(not found|cannot find|being closed)|system cannot find the file|系统找不到指定的文件|daemon is not running|docker desktop is (starting|stopped)|timed? out|timeout|context deadline exceeded|internal server error|service unavailable|bad gateway|gateway timeout|\b(500|502|503|504)\b'
        if ($permanentFailure -or -not $transientFailure -or $attempt -eq $timeouts.Count - 1) {
            $hint = if ($permanentFailure) {
                "请根据上述 Docker 错误检查当前用户权限或连接配置。"
            } else {
                "请确认 Docker Desktop 引擎已就绪后重试；持续失败时运行 maintenance\Doctor.cmd。"
            }
            throw "无法读取本实例的容器列表（已尝试 $($attempt + 1) 次）。$reason`n$hint"
        }

        Write-KfdWarn "$reason；正在自动重试（$($attempt + 2)/$($timeouts.Count)）……"
        Start-Sleep -Milliseconds (1000 * ($attempt + 1))
    }
}

function Set-KfdContainerPowerMode {
    param([Parameter(Mandatory = $true)][string]$Root)

    $rootPath = Resolve-KfdRoot $Root
    $instance = Get-KfdInstance $rootPath
    if ($null -eq $instance) { throw "instance.json 不存在。" }
    Set-KfdDockerEnvironment -Root $rootPath

    $containerIds = @(Get-KfdInstanceContainerIds -InstanceId ([string]$instance.instanceId))
    if ($containerIds.Count -eq 0) { return $false }
    if ($containerIds.Count -ne 1) {
        throw "同一实例存在多个容器，拒绝应用运行档位。"
    }

    $powerSettings = Get-KfdPowerModeSettings -PowerMode ([string]$instance.powerMode)
    $updateResult = Invoke-KfdDockerWithTimeout `
        -Arguments @(
            "update",
            "--cpus", [string]$powerSettings.Cpu,
            "--memory", [string]$powerSettings.Memory,
            [string]$containerIds[0]
        ) `
        -TimeoutMilliseconds 30000
    if ($updateResult.TimedOut -or $updateResult.ExitCode -ne 0) {
        $detail = ([string]$updateResult.Error).Trim()
        if (-not $detail) { $detail = ([string]$updateResult.Output).Trim() }
        throw "无法应用运行档位 $($powerSettings.DisplayName)：$detail"
    }
    return $true
}

function Remove-KfdStaleContainers {
    param([Parameter(Mandatory = $true)][string]$Root)

    $rootPath = Resolve-KfdRoot $Root
    $instance = Get-KfdInstance $rootPath
    if ($null -eq $instance) { throw "instance.json 不存在。" }
    Set-KfdDockerEnvironment -Root $rootPath
    $expectedRuntimeHash = Get-KfdRuntimeHash -Root $rootPath
    $containerIds = @(Get-KfdInstanceContainerIds -InstanceId ([string]$instance.instanceId))
    $duplicateContainers = $containerIds.Count -gt 1
    if ($duplicateContainers) {
        Write-KfdWarn "发现同一实例的多个容器；为避免共享卷被并发使用，将只删除容器本体并由 Start 重建一个。"
    }

    $removed = 0
    foreach ($containerId in $containerIds) {
        if (-not $containerId) { continue }
        $inspectResult = Invoke-KfdDockerWithTimeout `
            -Arguments @("inspect", [string]$containerId) `
            -TimeoutMilliseconds 5000
        if ($inspectResult.TimedOut -or $inspectResult.ExitCode -ne 0) {
            throw "无法读取容器身份，拒绝删除：$containerId"
        }
        try {
            $inspect = ([string]$inspectResult.Output | ConvertFrom-Json)
            if ($inspect -is [array]) { $inspect = $inspect[0] }
        } catch {
            throw "容器身份校验失败，拒绝删除：$containerId"
        }
        if ($null -eq $inspect -or
            [string]$inspect.Config.Labels."kafdino.instance" -ne [string]$instance.instanceId) {
            throw "容器身份校验失败，拒绝删除：$containerId"
        }
        $runtimeLabelProperty = $inspect.Config.Labels.PSObject.Properties["kafdino.runtime"]
        $actualRuntimeHash = if ($null -ne $runtimeLabelProperty) {
            [string]$runtimeLabelProperty.Value
        } else {
            ""
        }

        $securityCurrent = (
            $actualRuntimeHash -eq $expectedRuntimeHash -and
            $inspect.HostConfig.ReadonlyRootfs -eq $true -and
            $inspect.HostConfig.CapDrop -contains "ALL" -and
            ($inspect.HostConfig.SecurityOpt -join " ") -match "no-new-privileges" -and
            ($inspect.Config.Env -join "`n") -match "(?m)^CODEX_HOME=/home/coder/\.codex$"
        )
        if ($securityCurrent) {
            $workspaceMountCurrent = $false
            $homeMountCurrent = $false
            foreach ($mount in $inspect.Mounts) {
                if ($mount.Type -eq "volume" -and
                    $mount.Destination -eq "/workspace" -and
                    [string]$mount.Name -eq [string]$instance.volumes.workspace) {
                    $workspaceMountCurrent = $true
                }
                if ($mount.Type -eq "volume" -and
                    $mount.Destination -eq "/home/coder" -and
                    [string]$mount.Name -eq [string]$instance.volumes.home) {
                    $homeMountCurrent = $true
                }
                if ($mount.Destination -match "docker\.sock" -or
                    $mount.Source -match "(?i)[\\/]\.codex([\\/]|$)" -or
                    ($mount.Type -eq "bind" -and $mount.RW)) {
                    $securityCurrent = $false
                    break
                }
            }
            if (-not $workspaceMountCurrent -or -not $homeMountCurrent) {
                $securityCurrent = $false
            }
        }
        if ($duplicateContainers) {
            $securityCurrent = $false
        }
        if ($securityCurrent) { continue }

        Write-KfdWarn "发现过期或不符合安全基线的容器 $containerId；正在保留数据卷并重建容器本体。"
        $removeResult = Invoke-KfdDockerWithTimeout `
            -Arguments @("rm", "--force", [string]$containerId) `
            -TimeoutMilliseconds 30000
        if ($removeResult.TimedOut -or $removeResult.ExitCode -ne 0) {
            throw "无法移除过期容器：$containerId"
        }
        $removed++
    }
    return $removed
}

Export-ModuleMember -Function @(
    "Get-KfdThemeExtensionId",
    "Resolve-KfdRoot",
    "Enter-KfdMaintenanceLock",
    "Exit-KfdMaintenanceLock",
    "Write-KfdInfo",
    "Write-KfdOk",
    "Write-KfdWarn",
    "Write-KfdAtomicText",
    "Get-KfdVersions",
    "Get-KfdRuntimeHash",
    "Get-KfdUserSidValues",
    "Get-KfdInstance",
    "Set-KfdInstanceOptions",
    "Set-KfdInstanceVolumes",
    "Initialize-KfdInstallation",
    "Ensure-KfdToken",
    "Get-KfdBurntToastManifest",
    "Ensure-KfdBurntToast",
    "Set-KfdNotificationProtocol",
    "Write-KfdDevContainerConfig",
    "Write-KfdVsCodeSettings",
    "Get-KfdVsCodeUserDataPath",
    "Get-KfdDevContainerProgress",
    "Get-KfdDevContainerFailure",
    "Get-KfdVsCodeExtensionsPath",
    "Get-KfdHostCodexHomePath",
    "Ensure-KfdVsCodeHostExtensions",
    "Write-KfdDockerConfig",
    "Get-KfdCodeExecutable",
    "Get-KfdCodeCli",
    "Get-KfdPowerShellExecutable",
    "Invoke-KfdProcessWithTimeout",
    "Get-KfdDockerPath",
    "Invoke-KfdDockerWithTimeout",
    "Get-KfdListenerCodeHash",
    "Get-KfdListenerHealth",
    "Test-KfdListener",
    "Start-KfdListener",
    "Get-KfdNoSshAgentCodeHash",
    "Test-KfdNoSshAgent",
    "Start-KfdNoSshAgent",
    "Send-KfdTestNotification",
    "New-KfdDesktopShortcut",
    "New-KfdStartMenuShortcut",
    "Set-KfdDockerEnvironment",
    "Get-KfdInstanceContainerIds",
    "Get-KfdPowerModeSettings",
    "Set-KfdContainerPowerMode",
    "Remove-KfdStaleContainers"
)
