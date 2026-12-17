[CmdletBinding()]
param(
    [switch]$Repair,
    [switch]$NoNotificationTest,
    [switch]$EnableInsecureTls,
    [switch]$DisableInsecureTls,
    [string]$TlsUrl
)

$ErrorActionPreference = "Continue"
$rootPath = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $PSScriptRoot "Kafdino.psm1") -Force -DisableNameChecking

$script:passCount = 0
$script:warnCount = 0
$script:failCount = 0
$script:results = New-Object System.Collections.Generic.List[object]

function Add-DoctorResult {
    param(
        [ValidateSet("PASS", "WARN", "FAIL")][string]$Status,
        [string]$Name,
        [string]$Detail
    )
    $color = switch ($Status) {
        "PASS" { "Green" }
        "WARN" { "Yellow" }
        "FAIL" { "Red" }
    }
    Write-Host ("[{0}] {1}" -f $Status, $Name) -ForegroundColor $color
    if ($Detail) { Write-Host "       $Detail" -ForegroundColor DarkGray }
    switch ($Status) {
        "PASS" { $script:passCount++ }
        "WARN" { $script:warnCount++ }
        "FAIL" { $script:failCount++ }
    }
    $script:results.Add([pscustomobject]@{
        status = $Status
        name = $Name
        detail = $Detail
    })
}

function Set-TlsMode {
    param([ValidateSet("secure")][string]$Mode)
    $modePath = Join-Path $rootPath ".local\state\tls-mode"
    Write-KfdAtomicText -Path $modePath -Content "$Mode`n" -Encoding Ascii
}

Write-Host ""
Write-Host "Kafdino Sandbox v2 Doctor" -ForegroundColor White
Write-Host "项目位置：$rootPath"
Write-Host ""

try {
    $rootPath = Resolve-KfdRoot $rootPath
    Add-DoctorResult PASS "项目结构" "v2 项目标记有效"
} catch {
    Add-DoctorResult FAIL "项目结构" $_.Exception.Message
    exit 1
}

$instance = Get-KfdInstance $rootPath
if ($null -eq $instance) {
    Add-DoctorResult FAIL "初始化状态" "尚未完成初始化；请打开 Panel.vbs 或运行 maintenance\Setup.cmd"
    exit 1
}
Add-DoctorResult PASS "实例身份" "$($instance.displayName) / $($instance.instanceId)"

if ($Repair) {
    $repairLock = $null
    try {
        $repairLock = Enter-KfdMaintenanceLock -Root $rootPath
        $instance = Initialize-KfdInstallation -Root $rootPath -RefreshCertificates
        Add-DoctorResult PASS "安全修复" "已重建生成配置、隔离设置和缺失 token；容器继续只使用 Debian CA；未删除卷"
    } catch {
        Add-DoctorResult FAIL "安全修复" $_.Exception.Message
    } finally {
        Exit-KfdMaintenanceLock -Lock $repairLock
    }
}

try {
    $generatedPath = Join-Path $rootPath ".devcontainer\devcontainer.json"
    $generated = Get-Content -LiteralPath $generatedPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($generated.name -ne $instance.displayName) {
        throw "生成配置的实例名不匹配"
    }
    if (($generated.runArgs -join " ") -notmatch "--read-only" -or
        ($generated.runArgs -join " ") -notmatch "--cap-drop=ALL" -or
        ($generated.runArgs -join " ") -notmatch "no-new-privileges") {
        throw "生成配置缺少外层安全参数"
    }
    if ($generated.containerEnv.CODEX_HOME -ne "/home/coder/.codex") {
        throw "生成配置没有把 CODEX_HOME 固定到容器 home"
    }
    if ($generated.containerEnv.HTTPS_PROXY -ne "http://127.0.0.1:10809" -or
        $generated.containerEnv.ALL_PROXY -ne "socks5h://127.0.0.1:10808") {
        throw "生成配置没有把联网固定到容器内 Xray 端口"
    }
    if ($null -ne $generated.containerEnv.PSObject.Properties["NODE_EXTRA_CA_CERTS"] -or
        (@($generated.mounts) -join "`n") -match "windows-root-ca") {
        throw "生成配置仍在信任 Windows 根证书"
    }
    if (@($generated.customizations.vscode.extensions) -notcontains "openai.chatgpt") {
        throw "生成配置没有声明容器侧 Codex 扩展"
    }
    $expectedBundledValue = if ([bool]$instance.installBundledExtensions) { "1" } else { "0" }
    if ($generated.containerEnv.KAFDINO_INSTALL_BUNDLED_EXTENSIONS -ne $expectedBundledValue -or
        $generated.postAttachCommand -ne "/usr/local/bin/kafdino-install-vscode-extensions") {
        throw "生成配置没有正确声明附带扩展的容器侧安装策略"
    }
    $codexPort = $generated.portsAttributes."1455"
    if ($null -ne $generated.PSObject.Properties["forwardPorts"] -or
        $null -eq $codexPort -or
        $codexPort.requireLocalPort -ne $true -or
        $codexPort.onAutoForward -ne "silent") {
        throw "生成配置没有采用 v1 式自动发现，或未固定 Codex OAuth 回调端口 1455"
    }
    $expectedRuntimeHash = Get-KfdRuntimeHash -Root $rootPath
    if (($generated.runArgs -join "`n") -notmatch
        "(?m)^--label=kafdino\.runtime=$([regex]::Escape($expectedRuntimeHash))$") {
        throw "生成配置的运行时配方指纹不匹配"
    }
    $unsafeGeneratedBind = @($generated.mounts | Where-Object {
        $_ -match "type=bind" -and $_ -notmatch ",readonly$"
    } | Select-Object -First 1)
    if ($unsafeGeneratedBind.Count -gt 0) {
        throw "生成配置含可写宿主 bind：$($unsafeGeneratedBind[0])"
    }
    Add-DoctorResult PASS "生成配置" "JSON、实例名、容器 Codex 来源、v1 式 OAuth 自动转发与外层安全参数正确"
} catch {
    Add-DoctorResult FAIL "生成配置" "$($_.Exception.Message)；请打开 Panel.vbs 的检查与维护，或运行 maintenance\Repair.cmd"
}

try {
    $settingsPath = Join-Path (Get-KfdVsCodeUserDataPath -Root $rootPath) "User\settings.json"
    $settings = Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $isolated = (
        $settings."dev.containers.copyGitConfig" -eq $false -and
        $settings."dev.containers.gitCredentialHelperConfigLocation" -eq "none" -and
        $settings."dev.containers.dockerCredentialHelper" -eq $false -and
        $settings."dev.containers.forwardWSLServices" -eq $false -and
        $settings."remote.autoForwardPorts" -eq $true -and
        $settings."remote.autoForwardPortsSource" -eq "process" -and
        $settings."remote.localPortHost" -eq "localhost" -and
        $settings."remote.restoreForwardedPorts" -eq $false -and
        $settings."extensions.autoCheckUpdates" -eq $false -and
        $settings."extensions.autoUpdate" -eq $false -and
        @($settings."remote.extensionKind"."openai.chatgpt") -contains "workspace"
    )
    if (-not $isolated) { throw "至少一项凭据转发或 Codex 扩展位置设置不安全" }
    $readableSettingNames = @(
        "editor.fontFamily", "editor.fontSize", "editor.lineHeight", "editor.fontLigatures",
        "markdown.preview.fontFamily", "markdown.preview.fontSize", "markdown.preview.lineHeight",
        "chat.fontFamily", "chat.fontSize", "chat.editor.fontFamily", "chat.editor.fontSize",
        "chat.editor.lineHeight", "terminal.integrated.fontFamily", "terminal.integrated.fontSize",
        "terminal.integrated.lineHeight"
    )
    $presentReadableSettings = @($readableSettingNames | Where-Object {
        $null -ne $settings.PSObject.Properties[$_]
    })
    if ([bool]$instance.applyReadableVsCodeSettings) {
        if ($presentReadableSettings.Count -ne $readableSettingNames.Count -or
            $settings."editor.fontSize" -ne 16 -or
            $settings."markdown.preview.fontSize" -ne 18 -or
            $settings."chat.fontSize" -ne 18 -or
            $settings."terminal.integrated.fontSize" -ne 16) {
            throw "易读显示配置不完整"
        }
    } elseif ($presentReadableSettings.Count -gt 0) {
        throw "已关闭易读显示配置，但专属用户设置仍含受管显示项"
    }
    $readabilityDetail = if ([bool]$instance.applyReadableVsCodeSettings) { "易读显示配置完整" } else { "易读显示配置已关闭" }
    Add-DoctorResult PASS "宿主凭据隔离" "Git/GCM、Docker、WSL 服务不转发；Codex/CodexSwitch 强制为容器 workspace 扩展；$readabilityDetail"
} catch {
    Add-DoctorResult FAIL "宿主凭据隔离" "$($_.Exception.Message)；请打开 Panel.vbs 的检查与维护，或运行 maintenance\Repair.cmd"
}

try {
    $hostCodexHome = Get-KfdHostCodexHomePath -Root $rootPath
    if (-not (Test-Path -LiteralPath $hostCodexHome -PathType Container)) {
        throw "v2 专属 CODEX_HOME 不存在"
    }
    if (Test-Path -LiteralPath (Join-Path $hostCodexHome "auth.json")) {
        throw "v2 宿主侧 CODEX_HOME 出现登录凭据；本地 Codex 扩展可能曾被激活"
    }
    Add-DoctorResult PASS "宿主 Codex 应急隔离" "专属 CODEX_HOME 为空且无登录状态；未复用 %USERPROFILE%\.codex"
} catch {
    Add-DoctorResult FAIL "宿主 Codex 应急隔离" "$($_.Exception.Message)；关闭旧窗口后请打开 Panel.vbs 的检查与维护，或运行 maintenance\Repair.cmd"
}

try {
    $tokenPath = Join-Path $rootPath ".local\secrets\notify-token"
    $token = (Get-Content -LiteralPath $tokenPath -Raw -Encoding ASCII).Trim()
    if ($token.Length -lt 40) { throw "token 长度异常" }
    $acl = Get-Acl -LiteralPath $tokenPath
    $allowedSids = @($acl.Access | Where-Object {
        $_.AccessControlType -eq [System.Security.AccessControl.AccessControlType]::Allow
    } | ForEach-Object {
        try {
            $_.IdentityReference.Translate(
                [System.Security.Principal.SecurityIdentifier]
            ).Value
        } catch {
            $null
        }
    })
    $expectedSid = (Get-KfdUserSidValues | Select-Object -First 1)
    if ($allowedSids -notcontains $expectedSid) {
        throw "ACL 中没有交互用户 SID"
    }
    Add-DoctorResult PASS "通知 token" "自动生成、未写入 Claude/Codex 配置，ACL 已限制"
} catch {
    Add-DoctorResult FAIL "通知 token" "$($_.Exception.Message)；请在 Panel.vbs 的检查与维护中轮换，或运行 maintenance\Rotate-Token.cmd"
}

$modePath = Join-Path $rootPath ".local\state\tls-mode"
$tlsMode = if (Test-Path -LiteralPath $modePath) {
    (Get-Content -LiteralPath $modePath -Raw -Encoding ASCII).Trim()
} else {
    "missing"
}

if ($EnableInsecureTls) {
    Set-TlsMode secure
    $tlsMode = "secure"
    Add-DoctorResult FAIL "TLS 兼容模式" "此版本不允许关闭证书校验；请修复节点、DNS 或防火墙问题"
} elseif ($DisableInsecureTls) {
    Set-TlsMode secure
    $tlsMode = "secure"
    Add-DoctorResult PASS "TLS 模式" "已恢复安全证书校验"
} elseif ($tlsMode -eq "insecure-claude") {
    Set-TlsMode secure
    $tlsMode = "secure"
    Add-DoctorResult PASS "TLS 模式" "已自动迁移旧兼容状态并恢复安全证书校验"
} elseif ($tlsMode -eq "secure") {
    Add-DoctorResult PASS "TLS 模式" "默认安全模式"
} else {
    Add-DoctorResult FAIL "TLS 模式" "状态文件无效；请打开 Panel.vbs 的检查与维护，或运行 maintenance\Repair.cmd"
}

$codeExe = Get-KfdCodeExecutable
$codeCli = Get-KfdCodeCli
if ($codeExe -or $codeCli) {
    Add-DoctorResult PASS "VS Code" $(if ($codeExe) { $codeExe } else { $codeCli })
    try {
        $isolatedUserData = Get-KfdVsCodeUserDataPath -Root $rootPath
        $isolatedExtensions = Get-KfdVsCodeExtensionsPath -Root $rootPath
        $extensionList = @(& $codeCli `
            --user-data-dir $isolatedUserData `
            --extensions-dir $isolatedExtensions `
            --list-extensions 2>$null)
        if ($extensionList -notcontains "ms-vscode-remote.remote-containers") {
            throw "专属本地扩展目录缺少 Dev Containers"
        }
        $expectedDevContainersVersion = [string](Get-KfdVersions -Root $rootPath).DEV_CONTAINERS_VERSION
        $versionedExtensionList = @(& $codeCli `
            --user-data-dir $isolatedUserData `
            --extensions-dir $isolatedExtensions `
            --list-extensions `
            --show-versions 2>$null)
        if ($versionedExtensionList -notcontains "ms-vscode-remote.remote-containers@$expectedDevContainersVersion") {
            throw "Dev Containers 版本不是已验证的 $expectedDevContainersVersion"
        }
        if ($extensionList -contains "openai.chatgpt") {
            throw "openai.chatgpt 错误安装在宿主侧扩展目录"
        }
        if ($extensionList -contains "local.codex-switch") {
            throw "local.codex-switch 错误安装在宿主侧扩展目录"
        }
        $themeInstalled = $extensionList -contains (Get-KfdThemeExtensionId)
        if ([bool]$instance.installBundledExtensions -ne $themeInstalled) {
            throw $(if ($themeInstalled) { "已关闭附带扩展，但宿主侧静潮主题仍存在" } else { "附带的静潮主题尚未安装" })
        }
        $localExtensionDetail = if ($themeInstalled) {
            "专属目录包含 Dev Containers 与静潮主题；Codex/CodexSwitch 不在宿主侧运行"
        } else {
            "专属目录仅承担容器连接；Codex/CodexSwitch 不在宿主侧运行"
        }
        Add-DoctorResult PASS "VS Code 本地扩展边界" $localExtensionDetail
    } catch {
        Add-DoctorResult FAIL "VS Code 本地扩展边界" "$($_.Exception.Message)；请打开 Panel.vbs 的检查与维护，或运行 maintenance\Repair.cmd"
    }

    try {
        $localActivationEvidence = Get-ChildItem `
            -LiteralPath (Join-Path (Get-KfdVsCodeUserDataPath -Root $rootPath) "logs") `
            -Recurse -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -in @("exthost.log", "Codex.log") } |
            Select-String -Pattern @(
                "ExtensionService#_doActivateExtension openai\.chatgpt",
                "file:///C:/Users/.+?/\.codex",
                "authenticatedAccountPresent=true"
            ) -ErrorAction SilentlyContinue |
            Select-Object -First 1
        if ($localActivationEvidence) {
            throw "安全配置的本地日志仍出现宿主侧 Codex 激活：$($localActivationEvidence.Path)"
        }
        Add-DoctorResult PASS "Codex 扩展运行位置" "未发现宿主侧激活或读取宿主 .codex 的证据"
    } catch {
        Add-DoctorResult FAIL "Codex 扩展运行位置" "$($_.Exception.Message)；关闭旧窗口后请运行 maintenance\Repair.cmd，并通过 Panel.vbs 重新启动"
    }
} else {
    Add-DoctorResult FAIL "VS Code" "未找到"
}

try {
    $null = Start-KfdListener -Root $rootPath
    if (Test-KfdListener -Root $rootPath) {
        Add-DoctorResult PASS "通知服务" "127.0.0.1:$($instance.notifyPort)，目标固定为本实例"
    } else {
        throw "健康检查未通过"
    }
} catch {
    Add-DoctorResult FAIL "通知服务" "$($_.Exception.Message)；查看 .local\logs\listener.log"
}

Set-KfdDockerEnvironment -Root $rootPath
$dockerCommand = Get-Command docker -ErrorAction SilentlyContinue
$containerId = $null
$containerRunning = $false
if (-not $dockerCommand) {
    Add-DoctorResult FAIL "Docker" "未找到 Docker Desktop"
} else {
    $dockerInfoResult = Invoke-KfdDockerWithTimeout -Arguments @("info") -TimeoutMilliseconds 5000
    if ($dockerInfoResult.TimedOut -or $dockerInfoResult.ExitCode -ne 0) {
        Add-DoctorResult WARN "Docker 引擎" "当前未运行；启动 Docker Desktop 后重试"
    } else {
        Add-DoctorResult PASS "Docker 引擎" "可连接，使用 v2 专用空白 Docker 凭据目录"
        $containerResult = Invoke-KfdDockerWithTimeout `
            -Arguments @(
                "ps", "-a",
                "--filter", "label=kafdino.instance=$($instance.instanceId)",
                "--format", "{{.ID}}"
            ) `
            -TimeoutMilliseconds 5000
        $containerId = if (-not $containerResult.TimedOut -and $containerResult.ExitCode -eq 0) {
            @(
                ([string]$containerResult.Output -split "`r?`n") |
                    ForEach-Object { $_.Trim() } |
                    Where-Object { $_ } |
                    Select-Object -First 1
            )
        } else {
            $null
        }
        if (-not $containerId) {
            if ($containerResult.TimedOut -or $containerResult.ExitCode -ne 0) {
                Add-DoctorResult WARN "容器实例" "Docker 当前无响应；恢复 Docker 后重试"
            } else {
                Add-DoctorResult WARN "容器实例" "尚未创建；从总览选择《创建并启动工作区》即可自动创建"
            }
        } else {
            try {
                $inspectResult = Invoke-KfdDockerWithTimeout `
                    -Arguments @("inspect", [string]$containerId) `
                    -TimeoutMilliseconds 5000
                if ($inspectResult.TimedOut -or $inspectResult.ExitCode -ne 0) {
                    throw "Docker 当前无响应"
                }
                $inspect = ([string]$inspectResult.Output | ConvertFrom-Json)[0]
                $containerRunning = ($inspect.State.Running -eq $true)
                $securityErrors = New-Object System.Collections.Generic.List[string]
                if (-not $inspect.HostConfig.ReadonlyRootfs) { $securityErrors.Add("根文件系统非只读") }
                if ($inspect.HostConfig.CapDrop -notcontains "ALL") { $securityErrors.Add("未丢弃全部 capabilities") }
                if (($inspect.HostConfig.SecurityOpt -join " ") -notmatch "no-new-privileges") {
                    $securityErrors.Add("缺少 no-new-privileges")
                }
                if ([int64]$inspect.HostConfig.Memory -le 0) { $securityErrors.Add("没有内存上限") }
                if ([int64]$inspect.HostConfig.PidsLimit -le 0) { $securityErrors.Add("没有进程数上限") }
                $expectedRuntimeHash = Get-KfdRuntimeHash -Root $rootPath
                $runtimeLabelProperty = $inspect.Config.Labels.PSObject.Properties["kafdino.runtime"]
                $actualRuntimeHash = if ($null -ne $runtimeLabelProperty) {
                    [string]$runtimeLabelProperty.Value
                } else {
                    ""
                }
                if ($actualRuntimeHash -ne $expectedRuntimeHash) {
                    $securityErrors.Add("容器运行时配方已过期；请打开 Panel.vbs 修复，或运行 maintenance\Repair.cmd 后重新启动")
                }
                if (($inspect.Config.Env -join "`n") -match "(?m)^NODE_TLS_REJECT_UNAUTHORIZED=0$") {
                    $securityErrors.Add("全局关闭了 TLS")
                }
                foreach ($mount in $inspect.Mounts) {
                    if ($mount.Destination -match "docker\.sock") {
                        $securityErrors.Add("挂载了 Docker socket")
                    }
                    if ($mount.Source -match "(?i)[\\/]\.codex([\\/]|$)") {
                        $securityErrors.Add("挂载了宿主 Codex 主目录：$($mount.Source)")
                    }
                    if ($mount.Type -eq "bind" -and $mount.RW) {
                        $securityErrors.Add("存在可写宿主 bind：$($mount.Source)")
                    }
                }
                if ($securityErrors.Count -eq 0) {
                    Add-DoctorResult PASS "运行时安全参数" "只读根、cap-drop、no-new-privileges、资源限制、无可写宿主 bind"
                } else {
                    Add-DoctorResult FAIL "运行时安全参数" ($securityErrors -join "；")
                }
            } catch {
                Add-DoctorResult FAIL "运行时检查" $_.Exception.Message
            }
        }
    }
}

if ($containerId -and $containerRunning) {
    $containerVerifyOutput = @(& docker exec -u coder $containerId /usr/local/bin/kafdino-verify 2>&1)
    $containerVerifyExitCode = $LASTEXITCODE
    foreach ($verifyLine in $containerVerifyOutput) {
        Write-Host ([string]$verifyLine)
    }
    if ($containerVerifyExitCode -eq 0) {
        Add-DoctorResult PASS "容器内部自检" "可写边界与工具链正确"
    } else {
        $verifyFailures = @($containerVerifyOutput | ForEach-Object {
            if ([string]$_ -match '^\[FAIL\]\s*(.+)$') { $Matches[1].Trim() }
        })
        $verifyDetail = if ($verifyFailures.Count -gt 0) {
            $verifyFailures -join "；"
        } else {
            "kafdino-verify 返回错误"
        }
        Add-DoctorResult FAIL "容器内部自检" $verifyDetail
    }

    try {
        $containerCodexConfig = (& docker exec -u coder $containerId `
            cat /home/coder/.codex/config.toml 2>$null | Out-String)
        if ($LASTEXITCODE -ne 0) { throw "无法读取容器 Codex 配置" }
        if ($containerCodexConfig -match "(?i)([a-z]:\\|/mnt/[a-z]/users/|/run/desktop/mnt/host/)") {
            throw "容器 Codex 配置出现宿主路径"
        }
        $containerCodexHome = (& docker exec -u coder $containerId `
            printenv CODEX_HOME 2>$null | Out-String).Trim()
        if ($containerCodexHome -ne "/home/coder/.codex") {
            $actualCodexHome = if ($containerCodexHome) { $containerCodexHome } else { "<未设置>" }
            throw "容器 CODEX_HOME 未固定到 v2 home：$actualCodexHome；必须重建容器"
        }
        Add-DoctorResult PASS "容器 Codex 配置来源" "仅使用容器 home；没有 Windows 路径或宿主 CODEX_HOME"
    } catch {
        Add-DoctorResult FAIL "容器 Codex 配置来源" $_.Exception.Message
    }

    try {
        & docker exec -u coder $containerId grep -Fq -- `
            "--ensure" /usr/local/bin/kafdino-watch-codex-input
        if ($LASTEXITCODE -ne 0) {
            throw "容器内选择题通知组件已过期；请重新启动工作区以自动重建"
        }
        & docker exec -u coder $containerId `
            /usr/local/bin/kafdino-watch-codex-input --ensure
        if ($LASTEXITCODE -ne 0) { throw "选择题通知监听器无法启动" }
        & docker exec -u coder $containerId /bin/sh -c `
            'pid=$(cat /tmp/kafdino-codex-input-watch/watcher.pid) && kill -0 $pid'
        if ($LASTEXITCODE -ne 0) { throw "选择题通知监听器未保持运行" }
        Add-DoctorResult PASS "Codex 待选择通知" "监听器运行中；VS Code 重连时会自动修复"
    } catch {
        Add-DoctorResult FAIL "Codex 待选择通知" $_.Exception.Message
    }

    try {
        $remoteCodexExtension = (& docker exec -u coder $containerId `
            find /home/coder/.vscode-server/extensions `
            -maxdepth 1 -type d -name "openai.chatgpt-*" -print -quit 2>$null |
            Select-Object -First 1)
        if ($remoteCodexExtension) {
            Add-DoctorResult PASS "容器侧 Codex 扩展" $remoteCodexExtension
        } else {
            Add-DoctorResult WARN "容器侧 Codex 扩展" "尚未安装；请用 Panel.vbs 或 maintenance\Start.cmd 重新连接并等待扩展安装完成"
        }
    } catch {
        Add-DoctorResult WARN "容器侧 Codex 扩展" "无法确认远程扩展安装位置"
    }

    try {
        $remoteCodexSwitch = (& docker exec -u coder $containerId `
            find /home/coder/.vscode-server/extensions `
            -maxdepth 1 -type d -name "local.codex-switch-*" -print -quit 2>$null |
            Select-Object -First 1)
        if ([bool]$instance.installBundledExtensions -or [bool]$instance.codexSwitchRequired) {
            if ($remoteCodexSwitch) {
                Add-DoctorResult PASS "附带的容器扩展" $remoteCodexSwitch
            } else {
                $detail = if ([bool]$instance.codexSwitchRequired -and -not [bool]$instance.installBundledExtensions) {
                    "新卷要求保留 CodexSwitch，但当前尚未安装；重新连接 VS Code 后会自动重试"
                } else {
                    "CodexSwitch 尚未安装；重新连接 VS Code 后会自动重试"
                }
                Add-DoctorResult WARN "附带的容器扩展" $detail
            }
        } elseif ($remoteCodexSwitch) {
            Add-DoctorResult WARN "附带的容器扩展" "已关闭自动安装，但旧 CodexSwitch 尚未移除；重新连接 VS Code 后会自动处理"
        } else {
            Add-DoctorResult PASS "附带的容器扩展" "已按设置保持关闭"
        }
    } catch {
        Add-DoctorResult WARN "附带的容器扩展" "无法确认 CodexSwitch 的容器侧安装状态"
    }

    try {
        & docker exec -u coder $containerId /usr/local/bin/kafdino-refresh-ca
        if ($LASTEXITCODE -ne 0) { throw "容器 Debian CA 副本刷新失败" }
        Add-DoctorResult PASS "TLS 信任边界" "仅使用镜像内 Debian CA；未导入 Windows/360/腾讯根证书"
    } catch {
        Add-DoctorResult WARN "TLS 信任边界" $_.Exception.Message
    }

    try {
        $networkRaw = (& docker exec -u coder $containerId `
            /usr/local/bin/kafdino-network --json status 2>$null | Out-String).Trim()
        if ($LASTEXITCODE -ne 0 -or -not $networkRaw) { throw "无法读取 Xray 状态" }
        $networkEnvelope = $networkRaw | ConvertFrom-Json
        if (-not $networkEnvelope.ok -or -not $networkEnvelope.data.running) {
            throw "容器内 Xray 未运行"
        }
        $network = $networkEnvelope.data
        if ($network.nodeCount -eq 0) {
            Add-DoctorResult WARN "容器网络" "Xray 已开机自启，但尚未添加订阅；当前通过同一代理端口直接出网"
        } elseif (-not $network.enabled) {
            Add-DoctorResult WARN "容器网络" "Xray 正在运行，但节点代理已关闭；当前直接出网"
        } else {
            Add-DoctorResult PASS "容器网络" "Xray 运行中；$($network.nodeCount) 个节点，$($network.subscriptionCount) 个订阅，模式：$($network.mode)"
        }
    } catch {
        Add-DoctorResult FAIL "容器网络" "$($_.Exception.Message)；请打开 Panel.vbs 的网络配置，或运行 maintenance\Network.cmd"
    }

    $tlsArguments = @("exec", "-u", "coder", $containerId, "/usr/local/bin/kafdino-tls-doctor")
    if ($TlsUrl) {
        $tlsArguments += @("--url", $TlsUrl)
    }
    & docker @tlsArguments
    $secureTlsOk = ($LASTEXITCODE -eq 0)
    if ($secureTlsOk) {
        Add-DoctorResult PASS "TLS 联网" "经容器内 Xray 的 HTTPS 请求已通过 Debian CA 验证"
    } else {
        Add-DoctorResult FAIL "TLS 联网" "安全连接失败；可能是订阅/节点、DNS、防火墙，或宿主 HTTPS 检查。不会通过导入 Windows CA 或关闭校验绕过"
    }
} elseif ($containerId) {
    Add-DoctorResult PASS "容器内部/TLS 自检" "工作区当前处于停止状态；无需执行运行中自检"
}

if (-not $NoNotificationTest -and (Test-KfdListener -Root $rootPath)) {
    try {
        Send-KfdTestNotification -Root $rootPath
        Add-DoctorResult PASS "点击通知测试" "已发送；点击通知应只切换到 $($instance.displayName)"
    } catch {
        Add-DoctorResult FAIL "点击通知测试" $_.Exception.Message
    }
}

$report = [ordered]@{
    schemaVersion = 1
    checkedAt = [DateTime]::UtcNow.ToString("o")
    instanceId = $instance.instanceId
    summary = [ordered]@{
        pass = $script:passCount
        warn = $script:warnCount
        fail = $script:failCount
    }
    results = $script:results
}
try {
    Write-KfdAtomicText `
        -Path (Join-Path $rootPath ".local\logs\doctor-last.json") `
        -Content (($report | ConvertTo-Json -Depth 8) + "`n")
} catch {}

Write-Host ""
Write-Host "结果：$($script:passCount) 通过，$($script:warnCount) 提醒，$($script:failCount) 失败。" `
    -ForegroundColor $(if ($script:failCount -gt 0) { "Red" } elseif ($script:warnCount -gt 0) { "Yellow" } else { "Green" })
Write-Host "完整结果已保存到 .local\logs\doctor-last.json"

if ($script:failCount -gt 0) { exit 1 } else { exit 0 }
