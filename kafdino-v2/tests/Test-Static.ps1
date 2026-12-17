[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"
$rootPath = Split-Path -Parent $PSScriptRoot
$failures = New-Object System.Collections.Generic.List[string]

function Assert-Test {
    param([bool]$Condition, [string]$Message)
    if ($Condition) {
        Write-Host "[PASS] $Message" -ForegroundColor Green
    } else {
        Write-Host "[FAIL] $Message" -ForegroundColor Red
        $failures.Add($Message)
    }
}

function Get-VersionMap {
    $map = @{}
    foreach ($line in Get-Content -LiteralPath (Join-Path $rootPath "config\versions.env") -Encoding UTF8) {
        $trimmed = $line.Trim()
        if (-not $trimmed -or $trimmed.StartsWith("#")) { continue }
        $parts = $trimmed.Split(@("="), 2, [StringSplitOptions]::None)
        $map[$parts[0]] = $parts[1]
    }
    return $map
}

function Get-VersionedFiles {
    $files = New-Object System.Collections.Generic.List[System.IO.FileInfo]
    $gitPaths = @(& git -C $rootPath ls-files --cached --others --exclude-standard -- . 2>$null)
    if ($LASTEXITCODE -eq 0 -and $gitPaths.Count -gt 0) {
        foreach ($relativePath in $gitPaths) {
            $fullPath = Join-Path $rootPath ([string]$relativePath)
            if (Test-Path -LiteralPath $fullPath -PathType Leaf) {
                $files.Add((Get-Item -LiteralPath $fullPath))
            }
        }
    } else {
        foreach ($child in Get-ChildItem -LiteralPath $rootPath -Force) {
            if ($child.Name -in @(".git", ".local")) { continue }
            if ($child.PSIsContainer) {
                foreach ($file in Get-ChildItem -LiteralPath $child.FullName -Recurse -File) {
                    $files.Add($file)
                }
            } else {
                $files.Add($child)
            }
        }
    }
    return @($files)
}

Write-Host "Kafdino v2 静态检查" -ForegroundColor White

$versionedFiles = Get-VersionedFiles
$powerShellFiles = $versionedFiles |
    Where-Object { $_.Extension -in @(".ps1", ".psm1") }
foreach ($file in $powerShellFiles) {
    $bytes = [System.IO.File]::ReadAllBytes($file.FullName)
    $hasBom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
    Assert-Test $hasBom "Windows PowerShell UTF-8 BOM：$($file.Name)"

    $tokens = $null
    $parseErrors = $null
    [System.Management.Automation.Language.Parser]::ParseFile(
        $file.FullName,
        [ref]$tokens,
        [ref]$parseErrors
    ) | Out-Null
    Assert-Test ($parseErrors.Count -eq 0) "PowerShell 语法：$($file.Name)"
}

$jsonFiles = $versionedFiles | Where-Object { $_.Extension -eq ".json" }
foreach ($file in $jsonFiles) {
    try {
        if ($file.Name -eq "package-lock.json") {
            & node -e "JSON.parse(require('fs').readFileSync(process.argv[1], 'utf8'))" $file.FullName
            if ($LASTEXITCODE -ne 0) { throw "Node JSON.parse 失败" }
        } else {
            $null = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
        }
        Assert-Test $true "JSON 语法：$($file.Name)"
    } catch {
        Assert-Test $false "JSON 语法：$($file.FullName)"
    }
}

$versions = Get-VersionMap
$package = Get-Content -LiteralPath (Join-Path $rootPath "config\npm-tools\package.json") `
    -Raw -Encoding UTF8 | ConvertFrom-Json
Assert-Test `
    ($package.dependencies."@anthropic-ai/claude-code" -eq $versions["CLAUDE_CODE_VERSION"]) `
    "Claude Code 版本清单与 package.json 一致"
Assert-Test `
    ($package.dependencies."@openai/codex" -eq $versions["CODEX_VERSION"]) `
    "Codex 版本清单与 package.json 一致"
Assert-Test `
    ($package.dependencies.playwright -eq $versions["PLAYWRIGHT_VERSION"]) `
    "Playwright 版本清单与 package.json 一致"
Assert-Test ($versions["DEV_CONTAINERS_VERSION"] -eq "0.466.0") `
    "宿主侧 Dev Containers 扩展固定为已验证版本"
Assert-Test ($versions["XRAY_VERSION"] -eq "26.3.27") "Xray Core 固定为已验证稳定版"
Assert-Test `
    ($versions["XRAY_LINUX_AMD64_SHA256"] -eq "23cd9af937744d97776ee35ecad4972cf4b2109d1e0fe6be9930467608f7c8ae") `
    "Xray Linux amd64 发布包校验值已固定"
Assert-Test ($versions["BURNTOAST_VERSION"] -eq "0.8.5") `
    "Windows Toast 固定为兼容当前 listener 启动方式的 BurntToast 0.8.5"

$lockPath = Join-Path $rootPath "config\npm-tools\package-lock.json"
Assert-Test (Test-Path -LiteralPath $lockPath -PathType Leaf) "npm lockfile 存在"
if (Test-Path -LiteralPath $lockPath) {
    $lockSummary = & node -e "const p=JSON.parse(require('fs').readFileSync(process.argv[1],'utf8')); const d=p.packages[''].dependencies; console.log([p.lockfileVersion,d['@anthropic-ai/claude-code'],d['@openai/codex'],d.playwright].join('|'))" $lockPath
    $lockParts = ([string]$lockSummary).Trim().Split('|')
    Assert-Test ([int]$lockParts[0] -ge 3) "npm lockfile 使用含 integrity 的现代格式"
    Assert-Test `
        ($lockParts.Count -eq 4 -and
         $lockParts[1] -eq $versions["CLAUDE_CODE_VERSION"] -and
         $lockParts[2] -eq $versions["CODEX_VERSION"] -and
         $lockParts[3] -eq $versions["PLAYWRIGHT_VERSION"]) `
        "npm lockfile 根依赖与版本清单一致"
}

$textExtensions = @(
    ".cmd", ".cs", ".dockerignore", ".env", ".gitignore", ".json", ".md", ".ps1",
    ".psd1", ".psm1", ".py", ".sh", ".template", ".toml", ".txt",
    ".vbs", ".xml", ".yaml", ".yml"
)
$trackedText = $versionedFiles |
    Where-Object {
        $_.Name -eq "Dockerfile" -or
        [string]::IsNullOrWhiteSpace($_.Extension) -or
        $_.Extension.ToLowerInvariant() -in $textExtensions
    } |
    ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw -Encoding UTF8 } |
    Out-String
Assert-Test ($trackedText -notmatch "sk-[A-Za-z0-9_-]{20,}") "版本化文件不含常见真实 API key"
Assert-Test ($trackedText -notmatch "X-Notify-Token:\s*[A-Za-z0-9+/]{32,}={0,2}") "版本化文件不含真实通知 token"

$dockerfile = Get-Content -LiteralPath (Join-Path $rootPath ".devcontainer\Dockerfile") -Raw -Encoding UTF8
$escapedBaseImage = [regex]::Escape($versions["BASE_IMAGE"])
Assert-Test `
    ($versions["BASE_IMAGE"] -match '^node:24-bookworm-slim@sha256:[a-f0-9]{64}$' -and
     $dockerfile -match "(?m)^ARG BASE_IMAGE=$escapedBaseImage\s*$") `
    "基础镜像固定到版本清单中的不可变摘要"
$dockerIgnorePath = Join-Path $rootPath ".dockerignore"
$dockerIgnore = if (Test-Path -LiteralPath $dockerIgnorePath -PathType Leaf) {
    Get-Content -LiteralPath $dockerIgnorePath -Raw -Encoding UTF8
} else {
    ""
}
Assert-Test `
    ($dockerIgnore -match '(?m)^\*\*\s*$' -and
     $dockerIgnore -match '(?m)^!\.devcontainer/Dockerfile\s*$' -and
     $dockerIgnore -match '(?m)^!config/npm-tools/package-lock\.json\s*$' -and
     $dockerIgnore -notmatch '(?m)^!\.local(?:/|\s*$)') `
    "Docker 构建上下文使用严格 allowlist，且不会发送 .local"
$backupScript = Get-Content -LiteralPath (Join-Path $rootPath "host\Backup.ps1") -Raw -Encoding UTF8
$backupCoreScript = Get-Content -LiteralPath (Join-Path $rootPath "host\BackupCore.ps1") -Raw -Encoding UTF8
$restoreScript = Get-Content -LiteralPath (Join-Path $rootPath "host\Restore.ps1") -Raw -Encoding UTF8
$freshWorkspaceScript = Get-Content -LiteralPath (Join-Path $rootPath "host\FreshWorkspace.ps1") -Raw -Encoding UTF8
$moduleScript = Get-Content -LiteralPath (Join-Path $rootPath "host\Kafdino.psm1") -Raw -Encoding UTF8
$devContainerTemplate = Get-Content -LiteralPath (Join-Path $rootPath ".devcontainer\devcontainer.template.json") -Raw -Encoding UTF8
$startScript = Get-Content -LiteralPath (Join-Path $rootPath "host\Start.ps1") -Raw -Encoding UTF8
$dockerProbeScripts = @(
    "BackupCore.ps1", "Doctor.ps1", "FreshWorkspace.ps1", "Network.ps1", "Repair.ps1", "Restore.ps1"
) | ForEach-Object {
    [pscustomobject]@{
        Name = $_
        Text = Get-Content -LiteralPath (Join-Path $rootPath "host\$_") -Raw -Encoding UTF8
    }
}
$mutationEntryScripts = @(
    "Backup.ps1", "Restore.ps1", "FreshWorkspace.ps1", "Start.ps1",
    "Setup.ps1", "Repair.ps1", "Initialize.ps1", "Rotate-Token.ps1"
) | ForEach-Object {
    [pscustomobject]@{
        Name = $_
        Text = Get-Content -LiteralPath (Join-Path $rootPath "host\$_") -Raw -Encoding UTF8
    }
}
$selectiveMigrationScript = Get-Content -LiteralPath (Join-Path $rootPath ".devcontainer\scripts\kafdino-selective-home-migrate") -Raw -Encoding UTF8
$extensionInstallerScript = Get-Content -LiteralPath (Join-Path $rootPath ".devcontainer\scripts\kafdino-install-vscode-extensions") -Raw -Encoding UTF8
Assert-Test ($dockerfile -notmatch "(?i)godot") "所有工具档均不含 Godot"
Assert-Test `
    ($devContainerTemplate -match '"--memory=@@MEMORY_LIMIT@@"' -and
     $devContainerTemplate -match '"--cpus=@@CPU_LIMIT@@"' -and
     $moduleScript -match 'powerMode.+performance' -and
     $moduleScript -match '(?s)"performance".+?Cpu = "1\.5"' -and
     $moduleScript -match '(?s)"balanced".+?Cpu = "1\.0"' -and
     $moduleScript -match '(?s)"eco".+?Cpu = "0\.5"' -and
     $startScript -match '\[ValidateSet\("performance", "balanced", "eco"\)\]\[string\]\$PowerMode' -and
     $startScript -match 'Set-KfdContainerPowerMode') `
    "运行档位默认性能，并可在启动时为现有或新容器应用三档资源限制"
Assert-Test `
    ($moduleScript -match '\[bool\]\$OpenVsCodeOnPanelLaunch = \$false' -and
     $moduleScript -match 'openVsCodeOnPanelLaunch = \$OpenVsCodeOnPanelLaunch' -and
     $moduleScript -match '\[Nullable\[bool\]\]\$OpenVsCodeOnPanelLaunch' -and
     $moduleScript -match '\[bool\]\$existing\.openVsCodeOnPanelLaunch') `
    "自动打开 VS Code 偏好对新旧实例都默认关闭，并在普通初始化时保留"
Assert-Test ($dockerfile -match "npm ci") "npm 工具使用 lockfile 安装"
Assert-Test ($dockerfile -match "--ignore-scripts") "npm 依赖安装禁用生命周期脚本"
Assert-Test `
    ($dockerfile -match "node /opt/kafdino/npm-tools/node_modules/@anthropic-ai/claude-code/install\.cjs") `
    "仅显式运行锁定版 Claude 安装入口"
Assert-Test `
    ($dockerfile -match "XTLS/Xray-core/releases/download/v\$\{XRAY_VERSION\}" -and
     $dockerfile -match "sha256sum --check --strict") `
    "Xray 从官方发布页下载并强制校验 SHA-256"
Assert-Test ($dockerfile -match "kafdino-network\.py") "镜像包含统一网络控制器"
Assert-Test `
    (($backupScript + $backupCoreScript) -match '--cap-drop=ALL' -and
     ($backupScript + $backupCoreScript) -match '--cap-add=DAC_READ_SEARCH' -and
     ($backupScript + $backupCoreScript) -match '--read-only' -and
     ($backupScript + $backupCoreScript) -match 'no-new-privileges') `
    "备份 helper 仅额外授予读取私有卷所需的 DAC capability"
Assert-Test `
    (@($mutationEntryScripts | Where-Object {
        $_.Text -notmatch 'Enter-KfdMaintenanceLock' -or
        $_.Text -notmatch 'Exit-KfdMaintenanceLock'
    }).Count -eq 0 -and
     $moduleScript -match '\[System\.IO\.FileShare\]::None' -and
     $backupCoreScript -match 'Get-KfdSingleInstanceContainerId' -and
     $backupCoreScript -match 'containerIds\.Count\s+-ne\s+1' -and
     ($restoreScript + $freshWorkspaceScript) -match '\[guid\]::NewGuid' -and
     $restoreScript -match 'kafdino\.restore\.kind' -and
     $freshWorkspaceScript -match 'kafdino\.fresh\.kind' -and
     ($restoreScript + $freshWorkspaceScript) -match 'actualLabels\s+-cne\s+\$expectedLabels') `
    "所有配置/容器变更入口使用跨会话独占锁、唯一名称并拒绝容器或卷歧义"
Assert-Test `
    ($dockerfile -match 'kafdino-selective-home-migrate' -and
     $freshWorkspaceScript -match 'before-fresh-workspace' -and
     $freshWorkspaceScript -match 'home-fresh-\$suffix' -and
     $freshWorkspaceScript -match 'host-vscode-user-data' -and
     $selectiveMigrationScript -match '\.codex/auth\.json' -and
     $selectiveMigrationScript -match '\.codex/skills' -and
     $selectiveMigrationScript -match 'local\.codex-switch' -and
     $selectiveMigrationScript -match '/host-vscode-user-data' -and
     $selectiveMigrationScript -match 'settings\.json' -and
     $selectiveMigrationScript -match 'image_home = Path\("/home/coder"\)') `
    "创建新卷只迁移 Codex、CodexSwitch、skills 与 VS Code settings.json 白名单"
foreach ($bundledVsix in @(
    "attaches\codex-switch-0.1.2.vsix",
    "attaches\still-current-theme-0.2.1.vsix"
)) {
    Assert-Test (Test-Path -LiteralPath (Join-Path $rootPath $bundledVsix) -PathType Leaf) `
        "附带扩展安装包存在：$bundledVsix"
    Assert-Test ($dockerfile -match [regex]::Escape($bundledVsix.Replace("\", "/"))) `
        "镜像包含附带扩展：$bundledVsix"
}
Assert-Test `
    ($dockerfile -match "kafdino-install-vscode-extensions") `
    "镜像包含附带扩展的容器侧安装器"

$template = Get-Content -LiteralPath (Join-Path $rootPath ".devcontainer\devcontainer.template.json") `
    -Raw -Encoding UTF8
$templateObject = $template | ConvertFrom-Json
Assert-Test ($template -match "--read-only") "模板启用只读根"
Assert-Test ($template -match "--cap-drop=ALL") "模板丢弃全部 capabilities"
Assert-Test ($template -match "no-new-privileges") "模板启用 no-new-privileges"
Assert-Test ($template -match "--label=kafdino\.runtime=@@RUNTIME_HASH@@") "模板记录运行时配方指纹"
Assert-Test ($template -notmatch "docker\.sock") "模板不挂载 Docker socket"
Assert-Test ($template -notmatch "NODE_TLS_REJECT_UNAUTHORIZED.{0,10}0") "模板不全局关闭 TLS"
Assert-Test `
    ($templateObject.containerEnv.HTTPS_PROXY -eq "http://127.0.0.1:10809" -and
     $templateObject.containerEnv.ALL_PROXY -eq "socks5h://127.0.0.1:10808") `
    "容器应用默认只使用容器内 Xray 代理端口"
Assert-Test `
    ($template -notmatch "windows-root-ca" -and
     $null -eq $templateObject.containerEnv.PSObject.Properties["NODE_EXTRA_CA_CERTS"]) `
    "模板不导入或额外信任 Windows 根证书"
Assert-Test `
    ($null -eq $templateObject.PSObject.Properties["forwardPorts"] -and
     $templateObject.portsAttributes.'1455'.requireLocalPort -eq $true -and
     $templateObject.portsAttributes.'1455'.onAutoForward -eq "silent") `
    "采用 v1 式端口自动发现，并强制 OAuth 使用宿主 1455"
Assert-Test `
    (@($templateObject.customizations.vscode.extensions) -contains "openai.chatgpt") `
    "Codex 扩展声明为容器侧扩展"
Assert-Test `
    ($templateObject.postAttachCommand -eq "/usr/local/bin/kafdino-install-vscode-extensions" -and
     $templateObject.containerEnv.KAFDINO_INSTALL_BUNDLED_EXTENSIONS -eq "@@INSTALL_BUNDLED_EXTENSIONS@@" -and
     $templateObject.containerEnv.KAFDINO_FORCE_CODEX_SWITCH -eq "@@FORCE_CODEX_SWITCH@@" -and
     $extensionInstallerScript -match 'KAFDINO_FORCE_CODEX_SWITCH') `
    "容器连接时按面板选项安装附带的 CodexSwitch"
Assert-Test `
    ($templateObject.containerEnv.CODEX_HOME -eq "/home/coder/.codex") `
    "容器 CODEX_HOME 固定为 v2 home 卷"

$startScript = Get-Content -LiteralPath (Join-Path $rootPath "host\Start.ps1") -Raw -Encoding UTF8
$noSshAgentScript = Get-Content -LiteralPath (Join-Path $rootPath "host\NoSshAgent.ps1") -Raw -Encoding UTF8
$doctorScript = Get-Content -LiteralPath (Join-Path $rootPath "host\Doctor.ps1") -Raw -Encoding UTF8
$listenerScript = Get-Content -LiteralPath (Join-Path $rootPath "host\notify\Listener.ps1") -Raw -Encoding UTF8
$vsCodeIconHelperSource = Get-Content -LiteralPath (Join-Path $rootPath "host\VsCodeWindowIcon.cs") -Raw -Encoding UTF8
Assert-Test ($startScript -match "--extensions-dir") "Start 使用 v2 专属本地扩展目录"
Assert-Test `
    ($startScript -match 'kafdino-vscode-window-icon\.exe' -and
     $startScript -match 'kafdino-vscode-icon\.ico' -and
     $startScript -match 'Kafdino\.Sandbox\.v2\.VSCode\.\$\(\$instance\.shortId\)' -and
     $startScript -match 'Start-Process\s+-FilePath\s+\$vsCodeIconHelperPath[\s\S]+?-WindowStyle Hidden -PassThru' -and
     $startScript -match '\$vsCodeIconHelperHandedOff\s*=\s*\$true') `
    "Start 只为隔离 VS Code 启动隐藏的运行时图标助手"
Assert-Test `
    ($vsCodeIconHelperSource -match 'SetWinEventHook' -and
     $vsCodeIconHelperSource -match 'WineventOutOfContext' -and
     $vsCodeIconHelperSource -match 'SHGetPropertyStoreForWindow' -and
     $vsCodeIconHelperSource -match 'WmSetIcon' -and
     $vsCodeIconHelperSource -match 'HandleDestroyedWindow' -and
     $vsCodeIconHelperSource -match 'GetMessage' -and
     $vsCodeIconHelperSource -notmatch 'Thread\.Sleep') `
    "VS Code 图标助手由窗口事件驱动、无轮询，并在目标窗口关闭后退出"
$vsCodeIconHelperPath = Join-Path $rootPath "assets\kafdino-vscode-window-icon.exe"
$vsCodeIconPath = Join-Path $rootPath "assets\kafdino-vscode-icon.ico"
$vsCodeIconHelperValid = $false
if ((Test-Path -LiteralPath $vsCodeIconHelperPath -PathType Leaf) -and
    (Test-Path -LiteralPath $vsCodeIconPath -PathType Leaf)) {
    $vsCodeIconValidationProcess = Start-Process -FilePath $vsCodeIconHelperPath -ArgumentList @(
        "--validate-only", "--icon", "`"$vsCodeIconPath`""
    ) -WindowStyle Hidden -PassThru -Wait
    $vsCodeIconHelperValid = ($vsCodeIconValidationProcess.ExitCode -eq 0)
    $vsCodeIconValidationProcess.Dispose()
}
Assert-Test $vsCodeIconHelperValid "VS Code 运行时图标助手可加载多尺寸图标资源"
Assert-Test `
    ($moduleScript -match '"remote\.localPortHost"\s*=\s*"localhost"') `
    "VS Code 自动转发端口只绑定宿主回环地址"
Assert-Test `
    ($moduleScript -match 'DEV_CONTAINERS_VERSION' -and
     $moduleScript -match 'ms-vscode-remote\.remote-containers@\$devContainersVersion' -and
     $moduleScript -match '"extensions\.autoCheckUpdates"\s*=\s*\$false' -and
     $moduleScript -match '"extensions\.autoUpdate"\s*=\s*\$false' -and
     $doctorScript -match 'versionedExtensionList' -and
     $doctorScript -match 'Enter-KfdMaintenanceLock') `
    "宿主侧 Dev Containers 使用固定版本并由 Doctor 校验"
Assert-Test `
    ($moduleScript -match 'previousInstanceContent' -and
     $moduleScript -match 'previousDevContainerContent' -and
     $moduleScript -match '自动回滚不完整') `
    "卷配置切换失败时原样回滚实例和 devcontainer 配置"
Assert-Test `
    ($moduleScript -match '(?s)function Get-KfdRuntimeHash.+?"\.dockerignore"') `
    "Docker allowlist 参与运行时哈希，变更后会淘汰旧容器"
Assert-Test `
    ($listenerScript -match '\$notificationTitle\s*=\s*"Kafdino Sandbox v2"' -and
     $listenerScript -match 'Submit-BTNotification -Content \$content' -and
     $listenerScript -match 'ActivationType Protocol' -and
     $listenerScript -notmatch 'ShowBalloonTip') `
    "通知使用根项目同款 Windows Toast，而不是可能被系统抑制的托盘气泡"
Assert-Test `
    ($moduleScript -match 'BURNTOAST_VERSION' -and
     $moduleScript -match 'Install-Module -Name BurntToast -RequiredVersion \$version' -and
     $moduleScript -match 'Set-KfdNotificationProtocol') `
    "BurntToast 版本固定，并为点击通知注册实例专属协议"
Assert-Test ($startScript -match '\$env:CODEX_HOME\s*=') "Start 隔离宿主侧 CODEX_HOME"
Assert-Test `
    ($startScript -match 'Get-NetTCPConnection[\s\S]+?-LocalPort 1455' -and
     $startScript -match 'codex login --device-auth' -and
     $startScript -match 'Write-KfdWarn\s+\$portMessage' -and
     $startScript -notmatch 'throw\s+\$portMessage') `
    "Start 遇到 OAuth 1455 冲突时继续启动，并提供设备码登录兜底"
Assert-Test `
    ($startScript -match 'workspace-launch\.json' -and
     $startScript -match 'Write-KfdAtomicText\s+-Path\s+\$launchStatePath' -and
     $startScript -match 'VS Code 已接管工作区准备任务') `
    "Start 在交给 VS Code 后保留可跨面板恢复的启动状态"
Assert-Test `
    ($startScript -match 'function Test-KfdVsCodeUpdateInProgress' -and
     $startScript -match 'OpenExisting\("vscode-updating"\)' -and
     ([regex]::Matches($startScript, 'Wait-KfdVsCodeReady').Count -ge 3) -and
     $startScript -match 'Start-Process[\s\S]+?-PassThru') `
    "Start 等待 VS Code 更新锁释放，并检查启动进程是否立即失败"
Assert-Test `
    ($moduleScript -match '"remote\.autoForwardPorts"\s*=\s*\$true' -and
     $moduleScript -match '"remote\.autoForwardPortsSource"\s*=\s*"process"' -and
     $moduleScript -match '"remote\.restoreForwardedPorts"\s*=\s*\$false') `
    "隔离 VS Code 使用进程端口自动发现且不恢复旧端口映射"
Assert-Test `
    ($moduleScript -match '"openai\.chatgpt"\s*=\s*@\("workspace"\)') `
    "VS Code 强制 Codex 在远程 workspace 扩展宿主运行"
Assert-Test `
    ($moduleScript -match '"local\.codex-switch"\s*=\s*@\("workspace"\)' -and
     $moduleScript -match '\(Get-KfdThemeExtensionId\)\s*=\s*@\("ui"\)') `
    "附带扩展按能力固定在正确的 VS Code 扩展宿主"
Assert-Test `
    ($moduleScript -match '"workbench\.colorTheme"' -and
     $moduleScript -match '\$existingSettings[\s\S]+?ConvertFrom-Json' -and
     $moduleScript -match '\$selectedColorTheme[\s\S]+?settings\["workbench\.colorTheme"\]') `
    "每次生成 VS Code 设置时保留用户选择的主题"
Assert-Test `
    ($moduleScript -match '"editor\.fontFamily"' -and
     $moduleScript -match '"markdown\.preview\.fontFamily"' -and
     $moduleScript -match '"chat\.editor\.fontFamily"' -and
     $moduleScript -match '"terminal\.integrated\.lineHeight"') `
    "可读性开关覆盖编辑器、Markdown、聊天与终端设置"
Assert-Test `
    ($moduleScript -match '--uninstall-extension "openai\.chatgpt"') `
    "本地扩展目录发现 Codex 时会移除并失败关闭"
Assert-Test `
    ($moduleScript -notmatch '\.local\\vscode-user-data\\User\\settings\.json') `
    "安全配置不再复用旧 v2 VS Code 用户目录"
Assert-Test `
    ($moduleScript -match 'function Remove-KfdStaleContainers') `
    "运行时可自动移除过期容器并保留命名卷"
Assert-Test `
    ($startScript -match 'Remove-KfdStaleContainers') `
    "Start 在连接前检查并淘汰过期容器"
Assert-Test `
    ($moduleScript -match 'function Invoke-KfdProcessWithTimeout' -and
     $moduleScript -match 'function Invoke-KfdDockerWithTimeout' -and
     $moduleScript -match 'WaitForExit\(\$TimeoutMilliseconds\)' -and
     $startScript -match 'Invoke-KfdProcessWithTimeout' -and
     $startScript -notmatch '(?m)^\s*& docker info' -and
     $startScript -match 'workspace-launch\.json' -and
     $startScript -match 'TotalSeconds -ge 3600') `
    "Start 与过期容器清理的 Docker 探测均有界，失败重试不会遗留旧状态"
Assert-Test `
    (($dockerProbeScripts | Where-Object {
        $_.Text -match '(?m)^\s*& docker info' -or $_.Text -notmatch 'Invoke-KfdDockerWithTimeout'
    }).Count -eq 0) `
    "其它维护入口的 Docker 前置探测均有界，不会再次锁死面板"
Assert-Test `
    ($startScript -match 'Start-KfdNoSshAgent' -and
     $startScript -match 'SSH_AUTH_SOCK\s*=\s*"\\\\\.\\pipe\\kafdino-no-ssh-agent-' -and
     $moduleScript -match 'function Start-KfdNoSshAgent' -and
     $noSshAgentScript -match 'NamedPipeServerStream' -and
     $noSshAgentScript -match '\[byte\[\]\]\(0, 0, 0, 5, 12, 0, 0, 0, 0\)') `
    "VS Code 使用真实的零身份 SSH agent 端点，不转发宿主密钥且不产生断连提示"
Assert-Test `
    ($moduleScript -match 'function Test-KfdNoSshAgentProcessIdentity' -and
     $moduleScript -match 'Get-CimInstance Win32_Process' -and
     $moduleScript -match 'Test-KfdNoSshAgentPipe' -and
     $moduleScript -match '\.ReadAsync\(' -and
     $moduleScript -match '\$readDeadline' -and
     $moduleScript -match 'function Stop-KfdVerifiedNoSshAgentProcess' -and
     $moduleScript -match '\$process\.Kill\(\)' -and
     $moduleScript -match 'StartTime\.ToUniversalTime') `
    "SSH 隔离端点以有界协议探测验证进程启动时间、命令行或管道身份后才信任 PID"
Assert-Test `
    ($moduleScript -match 'return "Kafdino Sandbox v2\.lnk"' -and
     $moduleScript -match 'function New-KfdStartMenuShortcut' -and
     $moduleScript -match '\[Environment\]::GetFolderPath\("Programs"\)' -and
     $moduleScript -match 'assets\\kafdino-icon-18px\.ico') `
    "桌面和开始菜单快捷方式包含实例 ID，不会被另一份沙盒覆盖"
Assert-Test `
    ($moduleScript -match '\$duplicateContainers\s*=\s*\$containerIds\.Count\s+-gt\s+1') `
    "同一实例出现多个容器时自动消除共享卷并发风险"
Assert-Test `
    ($doctorScript -match '\$containerCodexHome\s+-ne\s+"/home/coder/\.codex"') `
    "Doctor 要求运行容器的 CODEX_HOME 精确匹配"
Assert-Test `
    ($doctorScript -match 'kafdino-watch-codex-input --ensure' -and
     $doctorScript -match 'kafdino-codex-input-watch/watcher\.pid' -and
     $doctorScript -match 'Codex 待选择通知') `
    "Doctor 会修复并验证 Codex 待选择通知监听器"
Assert-Test `
    ($doctorScript -match '\$containerVerifyOutput' -and
     $doctorScript -match "'\^\\\[FAIL\\\]\\s\*\(\.\+\)\$'" -and
     $doctorScript -match 'Add-DoctorResult FAIL "容器内部自检" \$verifyDetail') `
    "Doctor 面板直接显示容器自检的具体失败项"
Assert-Test `
    ($doctorScript -match 'pid=\$\(cat /tmp/kafdino-codex-input-watch/watcher\.pid\) && kill -0 \$pid') `
    "Windows Docker 检查使用不会被 PowerShell 拆分的 PID 命令"
Assert-Test `
    ($listenerScript -notmatch '(?s)\$health\s*=\s*\[ordered\]@\{.*?\broot\s*=') `
    "通知健康接口不返回宿主项目路径"

$claudeTemplate = Get-Content -LiteralPath (Join-Path $rootPath "config\claude-settings.template.json") `
    -Raw -Encoding UTF8
Assert-Test ($claudeTemplate -match "kafdino-notify") "Claude hook 使用 token wrapper"
Assert-Test ($claudeTemplate -notmatch "X-Notify-Token") "Claude 配置不内嵌 token"

$codexTemplate = Get-Content -LiteralPath (Join-Path $rootPath "config\codex-config.template.toml") `
    -Raw -Encoding UTF8
Assert-Test ($codexTemplate -match 'sandbox_mode = "danger-full-access"') "Codex 采用确认的容器内权限模式"
Assert-Test ($codexTemplate -match 'approval_policy = "never"') "Codex 采用确认的不弹批准策略"
Assert-Test ($codexTemplate -match '(?s)\[features\].*?hooks\s*=\s*true' -and
    $codexTemplate -match '(?s)\[\[hooks\.PermissionRequest\]\].*?kafdino-notify') `
    "Codex 审批请求使用宿主通知桥"

$notifyScript = Get-Content -LiteralPath `
    (Join-Path $rootPath ".devcontainer\scripts\kafdino-notify") -Raw -Encoding UTF8
Assert-Test ($codexTemplate -match 'notify\s*=\s*\["kafdino-notify",\s*"--codex"\]' -and
    $notifyScript -match '--codex-input' -and
    $notifyScript -match "--noproxy '\*'" -and
    $notifyScript -match '(?s)KAFDINO_NOTIFY_PATH.*?exit 1') `
    "Codex 完成通知使用外部 notify 命令，并绕过容器代理直连宿主 listener"
Assert-Test `
    ($notifyScript -match 'notification_json="\$\{2:-\}"' -and
     $notifyScript -match 'state_5\.sqlite' -and
     $notifyScript -match 'select thread_source, agent_role, agent_path from threads' -and
     $notifyScript -match 'row\[0\] == "subagent"' -and
     $notifyScript -match 'if not row:' -and
     $notifyScript -match 'except Exception:') `
    "Codex 完成通知只允许已知主任务，抑制子代理和未知线程的提前通知"
$codexInputWatcher = Get-Content -LiteralPath `
    (Join-Path $rootPath ".devcontainer\scripts\kafdino-watch-codex-input") -Raw -Encoding UTF8
Assert-Test `
    ($codexInputWatcher -match '#!/usr/bin/env python3' -and
     $codexInputWatcher -match 'request_user_input' -and
     $codexInputWatcher -match 'item/tool/requestUserInput' -and
     $codexInputWatcher -match 'inotify_init1' -and
     $codexInputWatcher -match 'class FileState' -and
     $codexInputWatcher -match 'state\.offset' -and
     $codexInputWatcher -match 'json\.loads' -and
     $codexInputWatcher -match 'kafdino-notify' -and
     $codexInputWatcher -match 'watcher_is_running' -and
     $codexInputWatcher -match 'watcher\.pid' -and
     $codexInputWatcher -match 'fcntl\.LOCK_EX \| fcntl\.LOCK_NB' -and
     $codexInputWatcher -match 'notification failed.*will retry' -and
     $codexInputWatcher -notmatch '\bjq\b' -and
     $codexInputWatcher -notmatch 'tail -n') `
    "Codex request_user_input 由单进程增量监听器转发，不重复解析历史记录"
$devcontainerTemplate = Get-Content -LiteralPath `
    (Join-Path $rootPath ".devcontainer\devcontainer.template.json") -Raw -Encoding UTF8
Assert-Test ($devcontainerTemplate -match '"NO_PROXY"\s*:\s*"host\.docker\.internal,') `
    "容器通知宿主地址加入 NO_PROXY"

$readme = Get-Content -LiteralPath (Join-Path $rootPath "README.md") -Raw -Encoding UTF8
$guide = Get-Content -LiteralPath (Join-Path $rootPath "docs\GUIDE.md") -Raw -Encoding UTF8
Assert-Test `
    ($readme -match 'codex login --device-auth' -and $guide -match 'codex login --device-auth') `
    "容器登录指引使用设备码，避免 localhost OAuth 回调跨边界失败"

$containerStart = Get-Content -LiteralPath `
    (Join-Path $rootPath ".devcontainer\scripts\container-start.sh") -Raw -Encoding UTF8
$extensionInstaller = Get-Content -LiteralPath `
    (Join-Path $rootPath ".devcontainer\scripts\kafdino-install-vscode-extensions") -Raw -Encoding UTF8
Assert-Test `
    ($containerStart -match 'install_baseline' -and
     $containerStart -notmatch 'if \[\[ ! -e "\$\{HOME\}/\.codex/config\.toml"') `
    "每次启动都从只读 master 恢复 Claude/Codex 配置基线"
Assert-Test ($containerStart -match 'kafdino-network start') "Xray 随容器启动并保持本地代理端口可用"
Assert-Test `
    ($containerStart -match 'kafdino-watch-codex-input --ensure' -and
     $extensionInstaller -match 'kafdino-watch-codex-input --ensure') `
    "容器启动及 VS Code 重连时都会修复 Codex 选择题监听器"
Assert-Test `
    ($moduleScript -match 'kafdino-watch-codex-input' -and
     $moduleScript -match 'kafdino-selective-home-migrate') `
    "运行时配方哈希包含 Codex 监听器和白名单迁移器"

Assert-Test `
    ($extensionInstaller -match 'local\.codex-switch' -and
     $extensionInstaller -match 'bin/code-server' -and
     $extensionInstaller -match '--server-data-dir' -and
     $extensionInstaller -match '--extensions-dir' -and
     $extensionInstaller -match '--install-extension' -and
     $extensionInstaller -match '--uninstall-extension' -and
     $extensionInstaller -notmatch 'remote-cli/code' -and
     $extensionInstaller -match 'KAFDINO_INSTALL_BUNDLED_EXTENSIONS' -and
     $extensionInstaller -match 'sha256sum' -and
     $extensionInstaller -match 'bundle_marker' -and
     $extensionInstaller -match 'extension_bundle_hash') `
    "CodexSwitch 使用独立 Server CLI 按开关从镜像内 VSIX 自动安装或移除"

$networkController = Join-Path $rootPath ".devcontainer\scripts\kafdino-network.py"
Assert-Test (Test-Path -LiteralPath $networkController -PathType Leaf) "网络控制器源码存在"
if (Get-Command python -ErrorAction SilentlyContinue) {
    $networkSelfTest = (& python $networkController --json self-test | Out-String | ConvertFrom-Json)
    Assert-Test ($LASTEXITCODE -eq 0 -and $networkSelfTest.ok -and $networkSelfTest.data.passed) `
        "Xray 分享链接、订阅与切换配置自检通过"
} else {
    Write-Host "[SKIP] Windows 未安装 Python；容器运行时测试会执行网络自检" -ForegroundColor Yellow
}

$claudeWrapper = Get-Content -LiteralPath `
    (Join-Path $rootPath ".devcontainer\scripts\claude-wrapper") -Raw -Encoding UTF8
Assert-Test ($claudeWrapper -notmatch "NODE_TLS_REJECT_UNAUTHORIZED") `
    "Claude wrapper 不再提供关闭证书校验的兼容模式"

$verifyContainer = Get-Content -LiteralPath `
    (Join-Path $rootPath ".devcontainer\scripts\verify-container.sh") -Raw -Encoding UTF8
Assert-Test `
    ($verifyContainer -match 'readUInt32BE\(5\)\s*>\s*0') `
    "SSH 自检只在宿主 agent 实际暴露可用身份时失败"

foreach ($compatibilityPackage in @(
    "texlive-fonts-extra",
    "librsvg2-bin",
    "fontconfig",
    "libx11-6",
    "libgl1",
    "libasound2",
    "libreoffice"
)) {
    Assert-Test ($dockerfile -match [regex]::Escape($compatibilityPackage)) `
        "extended 包含 v1 兼容依赖：$compatibilityPackage"
}
Assert-Test `
    ($dockerfile -match '\blibreoffice\b' -and
     $verifyContainer -match 'soffice --headless --version') `
    "extended 提供可运行的 LibreOffice 无界面命令"

Assert-Test `
    ($dockerfile -match '--mount=type=cache,id=kafdino-v2-apt-archives-v1' -and
     $dockerfile -match 'apt_cache_version=v1') `
    "APT 大包下载使用 BuildKit 缓存，可在构建重试时复用"
Assert-Test `
    ($dockerfile -match 'Acquire::Retries=3' -and $dockerfile -match 'apt_install\(\)') `
    "APT 同时启用传输重试和整段安装重试"
Assert-Test `
    ($dockerfile -match 'prefetch_large_deb\(\)' -and
     $dockerfile -match '--print-uris.*--reinstall' -and
     $dockerfile -match '--range "\$\{start\}-\$\{end\}"' -and
     $dockerfile -match 'prefetch_large_deb texlive-fonts-extra') `
    "509 MB TeX 字体包使用可缓存、可重试的分段下载，并能识别已缓存包"
Assert-Test `
    ($dockerfile -match 'mirrors\.tuna\.tsinghua\.edu\.cn' -and
     $dockerfile -match 'mirrors\.aliyun\.com' -and
     $dockerfile -match 'official Debian mirrors') `
    "china 档可从清华依次回退到阿里云和 Debian 官方源"
Assert-Test `
    ($dockerfile -match 'for dependency_attempt in 1 2 3' -and
     $dockerfile -match 'Playwright dependency download failed; switching to the Aliyun mirror' -and
     $dockerfile -match 'playwright install-deps chromium') `
    "Playwright 系统依赖安装失败时也会切换镜像并重试"
Assert-Test `
    ($dockerfile -notmatch "Acquire::https::Verify-Peer=false" -and
     $dockerfile -notmatch '\[trusted=yes\]') `
    "APT 镜像容错没有关闭 TLS 验证"

$generatedPath = Join-Path $rootPath ".devcontainer\devcontainer.json"
if (Test-Path -LiteralPath $generatedPath) {
    $generated = Get-Content -LiteralPath $generatedPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $bindMounts = @($generated.mounts | Where-Object { $_ -match "type=bind" })
    Assert-Test (($bindMounts | Where-Object { $_ -notmatch ",readonly$" }).Count -eq 0) `
        "生成配置中的宿主 bind 全部只读"
    Assert-Test (($generated.mounts -join "`n") -notmatch "(?i)Users/.+(\\.ssh|\\.gitconfig|\\.docker)") `
        "生成配置不挂载宿主凭据目录"
    Assert-Test `
        ($null -eq $generated.PSObject.Properties["forwardPorts"] -and
         $generated.portsAttributes.'1455'.requireLocalPort -eq $true) `
        "生成配置不预占端口，并要求自动转发保持 OAuth 1455"
} else {
    Write-Host "[SKIP] 生成配置尚不存在；运行 maintenance\Setup.cmd 后会检查" -ForegroundColor Yellow
}

Write-Host ""
if ($failures.Count -gt 0) {
    Write-Host "静态检查失败：$($failures.Count) 项" -ForegroundColor Red
    exit 1
}
Write-Host "静态检查全部通过。" -ForegroundColor Green
exit 0
