[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"
$rootPath = Split-Path -Parent $PSScriptRoot
$modulePath = Join-Path $rootPath "host\Kafdino.psm1"
Import-Module $modulePath -Force -DisableNameChecking

function Assert-HostSafety {
    param(
        [Parameter(Mandatory = $true)][bool]$Condition,
        [Parameter(Mandatory = $true)][string]$Message
    )

    if (-not $Condition) { throw "[FAIL] $Message" }
    Write-Host "[PASS] $Message" -ForegroundColor Green
}

function Write-FixtureText {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Content
    )

    $parent = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Content, $encoding)
}

$tempBase = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath())
$fixtureRoot = Join-Path $tempBase ("kafdino-host-safety-" + [guid]::NewGuid().ToString("N"))
$fixtureRoot = [System.IO.Path]::GetFullPath($fixtureRoot)
if (-not $fixtureRoot.StartsWith($tempBase, [StringComparison]::OrdinalIgnoreCase)) {
    throw "临时测试目录不在系统临时目录中：$fixtureRoot"
}

try {
    New-Item -ItemType Directory -Path $fixtureRoot | Out-Null
    $runtimeFiles = @(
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
        "config\versions.env",
        "host\NoSshAgent.ps1"
    )
    foreach ($relativePath in $runtimeFiles) {
        Write-FixtureText -Path (Join-Path $fixtureRoot $relativePath) -Content "fixture`n"
    }

    Write-FixtureText -Path (Join-Path $fixtureRoot "config\project.json") -Content @'
{"schemaVersion":2,"project":"Kafdino Sandbox"}
'@
    Write-FixtureText -Path (Join-Path $fixtureRoot "config\versions.env") -Content @'
BASE_IMAGE=node:24-bookworm-slim
NPM_REGISTRY_OFFICIAL=https://registry.npmjs.org
NPM_REGISTRY_CHINA=https://registry.npmmirror.com
CLAUDE_CODE_VERSION=2.1.241
CODEX_VERSION=0.149.0
PLAYWRIGHT_VERSION=1.62.1
DEV_CONTAINERS_VERSION=0.466.0
XRAY_VERSION=26.3.27
XRAY_LINUX_AMD64_SHA256=fixture
BURNTOAST_VERSION=0.8.5
'@

    $instance = [ordered]@{
        schemaVersion = 2
        instanceId = "11111111-2222-3333-4444-555555555555"
        shortId = "11111111"
        displayName = "Kafdino Host Safety Fixture"
        notifyPort = 43999
        profile = "standard"
        mirror = "official"
        installBundledExtensions = $true
        codexSwitchRequired = $false
        applyReadableVsCodeSettings = $true
        createdAt = [DateTime]::UtcNow.ToString("o")
        volumes = [ordered]@{
            workspace = "kafdino-fixture-workspace-old"
            home = "kafdino-fixture-home-old"
        }
    }
    $instancePath = Join-Path $fixtureRoot ".local\instance.json"
    Write-FixtureText -Path $instancePath -Content (($instance | ConvertTo-Json -Depth 6) + "`n")

    $firstMaintenanceLock = Enter-KfdMaintenanceLock -Root $fixtureRoot
    try {
        $secondLockRejected = $false
        try {
            $unexpectedLock = Enter-KfdMaintenanceLock -Root $fixtureRoot
            Exit-KfdMaintenanceLock -Lock $unexpectedLock
        } catch {
            $secondLockRejected = $true
        }
        Assert-HostSafety $secondLockRejected "跨进程文件锁拒绝并发配置或容器变更"
    } finally {
        Exit-KfdMaintenanceLock -Lock $firstMaintenanceLock
    }

    $devContainerPath = Join-Path $fixtureRoot ".devcontainer\devcontainer.json"
    Write-FixtureText -Path $devContainerPath -Content "{`"name`":`"known-good`"}`n"
    # The template participates in the runtime hash but is invalid JSON, so
    # config generation fails after Set-KfdInstanceVolumes writes its candidate.
    Write-FixtureText `
        -Path (Join-Path $fixtureRoot ".devcontainer\devcontainer.template.json") `
        -Content "{`"name`":`"@@DISPLAY_NAME@@`",`"broken`":`n"

    $beforeInstance = Get-Content -LiteralPath $instancePath -Raw -Encoding UTF8
    $beforeDevContainer = Get-Content -LiteralPath $devContainerPath -Raw -Encoding UTF8
    $switchFailed = $false
    try {
        $null = Set-KfdInstanceVolumes `
            -Root $fixtureRoot `
            -WorkspaceVolume "kafdino-fixture-workspace-new" `
            -HomeVolume "kafdino-fixture-home-new"
    } catch {
        $switchFailed = $true
    }
    Assert-HostSafety $switchFailed "无效配置会中止卷切换"
    Assert-HostSafety `
        ((Get-Content -LiteralPath $instancePath -Raw -Encoding UTF8) -ceq $beforeInstance) `
        "卷切换失败后原样恢复 instance.json"
    Assert-HostSafety `
        ((Get-Content -LiteralPath $devContainerPath -Raw -Encoding UTF8) -ceq $beforeDevContainer) `
        "卷切换失败后原样恢复 devcontainer.json"

    $readyPath = Join-Path $fixtureRoot ".local\state\no-ssh-agent.json"
    $ready = [ordered]@{
        schemaVersion = 1
        pid = $PID
        instanceId = $instance.instanceId
        pipeName = "kafdino-no-ssh-agent-$($instance.shortId)"
        codeHash = Get-KfdNoSshAgentCodeHash -Root $fixtureRoot
        startedAt = [DateTime]::UtcNow.ToString("o")
    }
    Write-FixtureText -Path $readyPath -Content (($ready | ConvertTo-Json) + "`n")
    Assert-HostSafety `
        (-not (Test-KfdNoSshAgent -Root $fixtureRoot)) `
        "同名 PowerShell 的复用 PID 不会被当作 SSH 隔离服务"

    Write-Host "宿主安全行为测试全部通过。" -ForegroundColor Green
    exit 0
} catch {
    Write-Host "宿主安全行为测试失败：$($_.Exception.Message)" -ForegroundColor Red
    exit 1
} finally {
    if (Test-Path -LiteralPath $fixtureRoot -PathType Container) {
        Remove-Item -LiteralPath $fixtureRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
