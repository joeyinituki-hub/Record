[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Image,
    [string]$ExpectedProfile = ""
)

$ErrorActionPreference = "Stop"
$rootPath = (Resolve-Path (Split-Path -Parent $PSScriptRoot)).Path
$suffix = [guid]::NewGuid().ToString("N").Substring(0, 8)
$containerName = "kafdino-v2-runtime-test-$suffix"
$workspaceVolume = "$containerName-workspace"
$homeVolume = "$containerName-home"
$tempBase = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath())
$fixtureRoot = [System.IO.Path]::GetFullPath(
    (Join-Path $tempBase "kafdino-runtime-test-$suffix")
)
if (-not $fixtureRoot.StartsWith($tempBase, [StringComparison]::OrdinalIgnoreCase) -or
    (Split-Path -Leaf $fixtureRoot) -ne "kafdino-runtime-test-$suffix") {
    throw "临时测试目录不在系统临时目录中：$fixtureRoot"
}
$createdVolumes = New-Object System.Collections.Generic.List[string]
$containerCreated = $false

function Get-Sha256Hex {
    param([Parameter(Mandatory = $true)][byte[]]$Bytes)

    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        return ([BitConverter]::ToString($sha.ComputeHash($Bytes))).Replace("-", "").ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

function Get-KafdinoImageSourceFingerprint {
    param([Parameter(Mandatory = $true)][string]$Root)

    # Keep this list identical to the allowlisted source-fingerprint stage in
    # .devcontainer/Dockerfile. Paths and file bytes are both authenticated.
    [string[]]$relativePaths = @(
        ".dockerignore",
        ".devcontainer/Dockerfile",
        ".devcontainer/devcontainer.template.json",
        ".devcontainer/scripts/claude-wrapper",
        ".devcontainer/scripts/container-start.sh",
        ".devcontainer/scripts/kafdino-install-vscode-extensions",
        ".devcontainer/scripts/kafdino-network.py",
        ".devcontainer/scripts/kafdino-notify",
        ".devcontainer/scripts/kafdino-refresh-ca",
        ".devcontainer/scripts/kafdino-selective-home-migrate",
        ".devcontainer/scripts/kafdino-tls-doctor",
        ".devcontainer/scripts/kafdino-watch-codex-input",
        ".devcontainer/scripts/verify-container.sh",
        "attaches/codex-switch-0.1.2.vsix",
        "attaches/still-current-theme-0.2.1.vsix",
        "config/claude-settings.template.json",
        "config/codex-config.template.toml",
        "config/npm-tools/package-lock.json",
        "config/npm-tools/package.json",
        "config/versions.env"
    )
    [Array]::Sort($relativePaths, [System.StringComparer]::Ordinal)

    $manifestLines = New-Object System.Collections.Generic.List[string]
    foreach ($relativePath in $relativePaths) {
        $fullPath = Join-Path $Root ($relativePath.Replace("/", [System.IO.Path]::DirectorySeparatorChar))
        if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) {
            throw "镜像来源指纹缺少文件：$relativePath"
        }
        $fileHash = Get-Sha256Hex -Bytes ([System.IO.File]::ReadAllBytes($fullPath))
        $manifestLines.Add("$fileHash  $relativePath")
    }

    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $manifestBytes = $utf8.GetBytes(($manifestLines -join "`n") + "`n")
    return Get-Sha256Hex -Bytes $manifestBytes
}

function Read-KafdinoVersions {
    param([Parameter(Mandatory = $true)][string]$Path)

    $result = @{}
    foreach ($line in [System.IO.File]::ReadAllLines($Path)) {
        if ($line -match '^([A-Z0-9_]+)=(.*)$') {
            $result[$matches[1]] = $matches[2]
        }
    }
    return $result
}

function ConvertFrom-KafdinoEnvText {
    param([Parameter(Mandatory = $true)][string]$Text)

    $result = @{}
    foreach ($line in ($Text -split "`r?`n")) {
        if ($line -match '^([A-Z0-9_]+)=(.*)$') {
            $result[$matches[1]] = $matches[2]
        }
    }
    return $result
}

function Assert-ContainerVersion {
    param(
        [Parameter(Mandatory = $true)][string]$Label,
        [Parameter(Mandatory = $true)][string]$Expected,
        [Parameter(Mandatory = $true)][string[]]$Command
    )

    $output = (& docker exec -u coder $containerName @Command 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) {
        throw "工具版本检查失败：$($Command -join ' ')"
    }
    $pattern = "(?<![0-9])$([regex]::Escape($Expected))(?![0-9])"
    if ($output -notmatch $pattern) {
        throw "$Label 版本不匹配：期望 $Expected，实际 $output"
    }
}

try {
    if ($ExpectedProfile -and $ExpectedProfile -notin @("standard", "extended")) {
        throw "ExpectedProfile 只支持 standard 或 extended。"
    }
    if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
        throw "找不到 docker 命令。"
    }

    & docker image inspect $Image *> $null
    if ($LASTEXITCODE -ne 0) { throw "镜像不存在：$Image" }

    $versions = Read-KafdinoVersions -Path (Join-Path $rootPath "config/versions.env")
    $expectedFingerprint = Get-KafdinoImageSourceFingerprint -Root $rootPath

    # Read the fingerprint directly from the immutable image before adding any
    # test labels or mounts. The image created this value during docker build.
    $imageFingerprint = (& docker run --rm --pull=never --network=none `
        --read-only --cap-drop=ALL --security-opt=no-new-privileges:true `
        --entrypoint /bin/cat $Image /opt/kafdino/image-source.sha256 2>&1 `
        | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) {
        throw "镜像没有可读取的构建来源指纹；请用当前 Dockerfile 重新构建。"
    }
    if ($imageFingerprint -notmatch '^[a-f0-9]{64}$') {
        throw "镜像构建来源指纹格式无效：$imageFingerprint"
    }
    if ($imageFingerprint -ne $expectedFingerprint) {
        throw "镜像不是由当前工作区运行时配方构建：期望 $expectedFingerprint，实际 $imageFingerprint"
    }

    $buildMetadataText = (& docker run --rm --pull=never --network=none `
        --read-only --cap-drop=ALL --security-opt=no-new-privileges:true `
        --entrypoint /bin/cat $Image /opt/kafdino/image-build.env 2>&1 `
        | Out-String)
    if ($LASTEXITCODE -ne 0) { throw "镜像缺少构建参数元数据。" }
    $buildMetadata = ConvertFrom-KafdinoEnvText -Text $buildMetadataText
    foreach ($requiredMetadata in @(
        "BASE_IMAGE", "KAFDINO_PROFILE", "APT_MIRROR", "NPM_REGISTRY",
        "XRAY_VERSION", "XRAY_LINUX_AMD64_SHA256"
    )) {
        if (-not $buildMetadata.ContainsKey($requiredMetadata)) {
            throw "镜像构建参数元数据缺少 $requiredMetadata。"
        }
    }
    if ($buildMetadata.BASE_IMAGE -ne $versions.BASE_IMAGE) {
        throw "镜像基础镜像参数不是当前版本清单值。"
    }
    if ($buildMetadata.NPM_REGISTRY -notin @(
        $versions.NPM_REGISTRY_OFFICIAL, $versions.NPM_REGISTRY_CHINA
    )) {
        throw "镜像 npm registry 不是版本清单允许的公开源。"
    }
    if ($buildMetadata.APT_MIRROR -notin @("official", "china")) {
        throw "镜像 APT mirror 不是支持的构建值。"
    }
    if ($buildMetadata.XRAY_VERSION -ne $versions.XRAY_VERSION -or
        $buildMetadata.XRAY_LINUX_AMD64_SHA256 -ne $versions.XRAY_LINUX_AMD64_SHA256) {
        throw "镜像 Xray 构建参数不是当前版本清单值。"
    }
    if ($buildMetadata.KAFDINO_PROFILE -notin @("standard", "extended")) {
        throw "镜像构建档位无效：$($buildMetadata.KAFDINO_PROFILE)"
    }
    if ($ExpectedProfile -and $buildMetadata.KAFDINO_PROFILE -ne $ExpectedProfile) {
        throw "镜像构建档位不匹配：期望 $ExpectedProfile，实际 $($buildMetadata.KAFDINO_PROFILE)"
    }

    $configFixture = Join-Path $fixtureRoot "config"
    $secretsFixture = Join-Path $fixtureRoot "secrets"
    $stateFixture = Join-Path $fixtureRoot "state"
    foreach ($directory in @($configFixture, $secretsFixture, $stateFixture)) {
        [void](New-Item -ItemType Directory -Path $directory -Force)
    }
    foreach ($configName in @("claude-settings.template.json", "codex-config.template.toml")) {
        [System.IO.File]::Copy(
            (Join-Path $rootPath "config/$configName"),
            (Join-Path $configFixture $configName),
            $false
        )
    }

    foreach ($volumeName in @($workspaceVolume, $homeVolume)) {
        & docker volume create `
            --label "kafdino.project=v2-test" `
            --label "kafdino.test=$suffix" `
            $volumeName *> $null
        if ($LASTEXITCODE -ne 0) { throw "无法创建测试卷：$volumeName" }
        $createdVolumes.Add($volumeName)
    }

    $configPath = (Resolve-Path $configFixture).Path
    $secretsPath = (Resolve-Path $secretsFixture).Path
    $statePath = (Resolve-Path $stateFixture).Path
    $arguments = @(
        "run", "--detach", "--name", $containerName,
        "--pull=never", "--read-only", "--cap-drop=ALL",
        "--security-opt=no-new-privileges:true", "--memory=5g", "--cpus=1.5",
        "--pids-limit=512", "--tmpfs=/tmp:rw,noexec,nosuid,nodev,size=512m",
        "--tmpfs=/var/tmp:rw,noexec,nosuid,nodev,size=128m",
        "--label=kafdino.project=v2-test", "--label=kafdino.test=$suffix",
        "--mount", "type=volume,source=$workspaceVolume,target=/workspace",
        "--mount", "type=volume,source=$homeVolume,target=/home/coder",
        "--mount", "type=bind,source=$configPath,target=/opt/kafdino-config,readonly",
        "--mount", "type=bind,source=$secretsPath,target=/opt/kafdino-runtime/secrets,readonly",
        "--mount", "type=bind,source=$statePath,target=/opt/kafdino-runtime/state,readonly",
        "--env", "KAFDINO_INSTANCE_ID=runtime-test-$suffix",
        "--env", "KAFDINO_SHORT_ID=$suffix",
        "--env", "CODEX_HOME=/home/coder/.codex",
        "--env", "HTTP_PROXY=http://127.0.0.1:10809",
        "--env", "HTTPS_PROXY=http://127.0.0.1:10809",
        "--env", "ALL_PROXY=socks5h://127.0.0.1:10808",
        "--env", "NO_PROXY=127.0.0.1,localhost,::1",
        "--env", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1",
        $Image, "sleep", "infinity"
    )
    & docker @arguments *> $null
    if ($LASTEXITCODE -ne 0) { throw "测试容器启动失败。" }
    $containerCreated = $true

    & docker exec -u coder $containerName /usr/local/bin/kafdino-container-start
    if ($LASTEXITCODE -ne 0) { throw "容器启动初始化失败。" }

    & docker exec -u coder $containerName kafdino-watch-codex-input --ensure
    if ($LASTEXITCODE -ne 0) { throw "Codex 选择题通知监听器无法启动。" }
    & docker exec -u coder $containerName /bin/sh -c `
        'pid=$(cat /tmp/kafdino-codex-input-watch/watcher.pid) && kill -0 $pid'
    if ($LASTEXITCODE -ne 0) { throw "Codex 选择题通知监听器启动后未保持运行。" }

    # The choice watcher must recover one pending startup request, react to a
    # newly appended request, deduplicate it, and remain idle without spawning
    # one jq process per historical transcript line.
    $watchTestRoot = "/home/coder/kafdino-watch-test"
    $watchSessionRoot = "$watchTestRoot/sessions/2026/08/28"
    $watchStateRoot = "$watchTestRoot/state"
    $watchRuntimeRoot = "$watchTestRoot/runtime"
    $watchNotifyLog = "$watchTestRoot/notify.log"
    $watchNotifyPath = "$watchTestRoot/fake-kafdino-notify"
    & docker exec -u coder $containerName mkdir -p `
        $watchSessionRoot $watchStateRoot $watchRuntimeRoot
    if ($LASTEXITCODE -ne 0) { throw "无法准备 Codex 增量监听器测试目录。" }

    $fakeNotifyFixture = (Resolve-Path `
        (Join-Path $rootPath "tests/fixtures/fake-kafdino-notify.sh")).Path
    $fakeNotifyBase64 = [Convert]::ToBase64String(
        [System.IO.File]::ReadAllBytes($fakeNotifyFixture)
    )
    $decodeFakeNotify = "printf '%s' '$fakeNotifyBase64' | base64 --decode > '$watchNotifyPath'"
    & docker exec -u coder $containerName /bin/sh -c $decodeFakeNotify
    if ($LASTEXITCODE -ne 0) { throw "无法写入 Codex 通知测试替身。" }
    & docker exec -u coder $containerName chmod 0755 $watchNotifyPath
    if ($LASTEXITCODE -ne 0) { throw "无法启用 Codex 通知测试替身。" }

    $watchFile = "$watchSessionRoot/rollout-test.jsonl"
    $startupJsonl = @(
        '{"payload":{"type":"tool_output","text":"request_user_input is only text"}}',
        '{"payload":{"name":"request_user_input","call_id":"completed-1"}}',
        '{"payload":{"type":"function_call_output","call_id":"completed-1"}}',
        '{"payload":{"name":"request_user_input","call_id":"startup-1"}}'
    ) -join "`n"
    $startupBase64 = [Convert]::ToBase64String(
        [System.Text.Encoding]::UTF8.GetBytes($startupJsonl + "`n")
    )
    & docker exec -u coder $containerName /bin/sh -c `
        "printf '%s' '$startupBase64' | base64 --decode > '$watchFile'"
    if ($LASTEXITCODE -ne 0) { throw "无法准备 Codex 会话监听测试记录。" }

    $watchEnvironment = @(
        "exec", "-u", "coder",
        "--env", "KAFDINO_CODEX_SESSION_ROOT=$watchTestRoot/sessions",
        "--env", "KAFDINO_CODEX_WATCH_STATE_ROOT=$watchStateRoot",
        "--env", "KAFDINO_CODEX_WATCH_RUNTIME_ROOT=$watchRuntimeRoot",
        "--env", "KAFDINO_CODEX_NOTIFY=$watchNotifyPath",
        "--env", "KAFDINO_FAKE_NOTIFY_LOG=$watchNotifyLog"
    )
    & docker @watchEnvironment $containerName kafdino-watch-codex-input --ensure
    if ($LASTEXITCODE -ne 0) { throw "Codex 增量监听器隔离测试无法启动。" }

    $deadline = [DateTime]::UtcNow.AddSeconds(5)
    do {
        Start-Sleep -Milliseconds 100
        $startupNotifyCount = (& docker exec -u coder $containerName /bin/sh -c `
            "test -f '$watchNotifyLog' && wc -l < '$watchNotifyLog' || printf 0" | Out-String).Trim()
    } while ([int]$startupNotifyCount -lt 1 -and [DateTime]::UtcNow -lt $deadline)
    if ([int]$startupNotifyCount -ne 1) {
        throw "Codex 增量监听器没有只恢复一个尚未完成的启动请求。"
    }

    $liveLine = '{"method":"item/tool/requestUserInput","id":"live-1"}' + "`n"
    $liveBase64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($liveLine))
    & docker exec -u coder $containerName /bin/sh -c `
        "printf '%s' '$liveBase64' | base64 --decode >> '$watchFile'"
    if ($LASTEXITCODE -ne 0) { throw "无法追加 Codex 实时选择请求。" }
    $deadline = [DateTime]::UtcNow.AddSeconds(3)
    do {
        Start-Sleep -Milliseconds 100
        $liveNotifyCount = (& docker exec -u coder $containerName /bin/sh -c `
            "wc -l < '$watchNotifyLog'" | Out-String).Trim()
    } while ([int]$liveNotifyCount -lt 2 -and [DateTime]::UtcNow -lt $deadline)
    if ([int]$liveNotifyCount -ne 2) {
        throw "Codex 增量监听器未在 3 秒内转发新选择请求。"
    }

    & docker exec -u coder $containerName /bin/sh -c `
        "printf '%s' '$liveBase64' | base64 --decode >> '$watchFile'"
    Start-Sleep -Seconds 1
    $deduplicatedCount = (& docker exec -u coder $containerName /bin/sh -c `
        "wc -l < '$watchNotifyLog'" | Out-String).Trim()
    if ([int]$deduplicatedCount -ne 2) {
        throw "Codex 增量监听器重复转发了同一个选择请求。"
    }

    $idleTicks = (& docker exec -u coder $containerName /bin/sh -c `
        'pid=$(cat /home/coder/kafdino-watch-test/runtime/watcher.pid); before=$(awk ''{print $14+$15}'' /proc/$pid/stat); sleep 2; after=$(awk ''{print $14+$15}'' /proc/$pid/stat); printf ''%s'' "$((after-before))"' | Out-String).Trim()
    if ([int]$idleTicks -gt 5) {
        throw "Codex 增量监听器空闲 2 秒消耗了 $idleTicks 个 CPU tick。"
    }
    & docker exec -u coder $containerName /bin/sh -c `
        'kill $(cat /home/coder/kafdino-watch-test/runtime/watcher.pid)'

    & docker exec -u coder $containerName /usr/local/bin/kafdino-verify
    if ($LASTEXITCODE -ne 0) { throw "容器内部安全/工具自检失败。" }

    & docker exec -u coder $containerName bash -n /usr/local/bin/kafdino-install-vscode-extensions
    if ($LASTEXITCODE -ne 0) { throw "附带扩展安装器存在 Bash 语法错误。" }
    foreach ($bundledVsix in @(
        "/opt/kafdino/vscode-extensions/codex-switch-0.1.2.vsix",
        "/opt/kafdino/vscode-extensions/still-current-theme-0.2.1.vsix"
    )) {
        & docker exec -u coder $containerName test -r $bundledVsix
        if ($LASTEXITCODE -ne 0) { throw "镜像缺少可读的附带扩展：$bundledVsix" }
    }

    $fakeHome = "/home/coder/kafdino-vscode-cli-test"
    $fakeCliDirectory = "$fakeHome/.vscode-server/bin/current/bin"
    $fakeCliPath = "$fakeCliDirectory/code-server"
    $fakeStatePath = "$fakeHome/extension-state"
    $fakeLogPath = "$fakeHome/code-server.log"
    & docker exec -u coder $containerName mkdir -p $fakeCliDirectory
    if ($LASTEXITCODE -ne 0) { throw "无法准备 VS Code Server CLI 测试目录。" }
    $fakeCliFixture = (Resolve-Path (Join-Path $rootPath "tests/fixtures/fake-code-server.sh")).Path
    $fakeCliBase64 = [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($fakeCliFixture))
    $decodeFakeCli = "printf '%s' '$fakeCliBase64' | base64 --decode > '$fakeCliPath'"
    & docker exec -u coder $containerName /bin/sh -c $decodeFakeCli
    if ($LASTEXITCODE -ne 0) { throw "无法以 coder 身份写入 VS Code Server CLI 测试替身。" }
    & docker exec -u coder $containerName chmod 0755 $fakeCliPath
    if ($LASTEXITCODE -ne 0) { throw "无法启用 VS Code Server CLI 测试替身。" }

    $installerEnvironment = @(
        "exec", "-u", "coder", "--env", "HOME=$fakeHome",
        "--env", "KAFDINO_FAKE_EXTENSION_STATE=$fakeStatePath",
        "--env", "KAFDINO_FAKE_EXTENSION_LOG=$fakeLogPath"
    )
    & docker @installerEnvironment --env KAFDINO_INSTALL_BUNDLED_EXTENSIONS=1 `
        $containerName /usr/local/bin/kafdino-install-vscode-extensions
    if ($LASTEXITCODE -ne 0) { throw "附带扩展安装器未能通过独立 Server CLI 安装。" }
    & docker exec -u coder $containerName test -f $fakeStatePath
    if ($LASTEXITCODE -ne 0) { throw "附带扩展安装器没有确认 CodexSwitch 安装结果。" }

    & docker @installerEnvironment --env KAFDINO_INSTALL_BUNDLED_EXTENSIONS=0 `
        $containerName /usr/local/bin/kafdino-install-vscode-extensions
    if ($LASTEXITCODE -ne 0) { throw "附带扩展安装器未能通过独立 Server CLI 移除。" }
    & docker exec -u coder $containerName test ! -f $fakeStatePath
    if ($LASTEXITCODE -ne 0) { throw "附带扩展安装器没有确认 CodexSwitch 移除结果。" }

    $fakeCliLog = (& docker exec -u coder $containerName cat $fakeLogPath | Out-String)
    if ($fakeCliLog -notmatch [regex]::Escape("--server-data-dir $fakeHome/.vscode-server") -or
        $fakeCliLog -notmatch [regex]::Escape("--extensions-dir $fakeHome/.vscode-server/extensions") -or
        $fakeCliLog -notmatch '--install-extension .+codex-switch-0\.1\.2\.vsix --force' -or
        $fakeCliLog -notmatch '--uninstall-extension local\.codex-switch') {
        throw "附带扩展安装器没有把 Server 数据、扩展目录或开关操作传给独立 CLI。"
    }

    Assert-ContainerVersion -Label "Claude Code" -Expected $versions.CLAUDE_CODE_VERSION -Command @("claude", "--version")
    Assert-ContainerVersion -Label "Codex" -Expected $versions.CODEX_VERSION -Command @("codex", "--version")
    Assert-ContainerVersion -Label "Playwright" -Expected $versions.PLAYWRIGHT_VERSION -Command @("playwright", "--version")
    Assert-ContainerVersion -Label "Xray" -Expected $versions.XRAY_VERSION -Command @("xray", "version")
    if ($versions.BASE_IMAGE -notmatch '^node:([0-9]+)') {
        throw "无法从 BASE_IMAGE 解析 Node 主版本。"
    }
    Assert-ContainerVersion -Label "Node" -Expected $matches[1] -Command @("node", "--version")
    foreach ($commandLine in @(
        @("python3", "--version"), @("gcc", "--version"),
        @("kafdino-network", "--json", "self-test")
    )) {
        & docker exec -u coder $containerName @commandLine
        if ($LASTEXITCODE -ne 0) { throw "工具检查失败：$($commandLine -join ' ')" }
    }
    if ($buildMetadata.KAFDINO_PROFILE -eq "extended") {
        & docker exec -u coder $containerName soffice --headless --version
        if ($LASTEXITCODE -ne 0) { throw "LibreOffice 无界面命令检查失败。" }
    }

    $inspect = (& docker inspect $containerName | Out-String | ConvertFrom-Json)[0]
    if (-not $inspect.HostConfig.ReadonlyRootfs) { throw "实际根文件系统不是只读。" }
    if ($inspect.HostConfig.CapDrop -notcontains "ALL") { throw "实际容器没有 cap-drop=ALL。" }
    if (($inspect.HostConfig.SecurityOpt -join " ") -notmatch "no-new-privileges") {
        throw "实际容器缺少 no-new-privileges。"
    }
    if (($inspect.Config.Env -join "`n") -match "(?m)^NODE_TLS_REJECT_UNAUTHORIZED=0$") {
        throw "实际容器全局关闭了 TLS。"
    }
    if (($inspect.Config.Env -join "`n") -notmatch "(?m)^CODEX_HOME=/home/coder/\.codex$") {
        throw "实际容器 CODEX_HOME 未固定到 v2 home 卷。"
    }
    if (($inspect.Config.Env -join "`n") -notmatch "(?m)^HTTPS_PROXY=http://127\.0\.0\.1:10809$") {
        throw "实际容器没有使用容器内 Xray HTTP 端口。"
    }
    if (($inspect.Config.Env -join "`n") -match "(?m)^NODE_EXTRA_CA_CERTS=") {
        throw "实际容器仍在额外信任宿主 CA。"
    }
    foreach ($destination in @(
        "/opt/kafdino-config", "/opt/kafdino-runtime/secrets", "/opt/kafdino-runtime/state"
    )) {
        $mount = @($inspect.Mounts | Where-Object { $_.Destination -eq $destination })
        if ($mount.Count -ne 1 -or $mount[0].RW) {
            throw "测试 fixture 没有以只读方式挂载：$destination"
        }
        if ([string]$mount[0].Source -match '[\\/]\.local[\\/]') {
            throw "运行时测试意外挂载了真实 .local：$destination"
        }
    }

    $runningFingerprint = (& docker exec -u coder $containerName `
        cat /opt/kafdino/image-source.sha256 | Out-String).Trim()
    if ($runningFingerprint -ne $expectedFingerprint) {
        throw "运行中容器的镜像来源指纹发生变化。"
    }

    $containerCodexConfig = (& docker exec -u coder $containerName `
        cat /home/coder/.codex/config.toml | Out-String)
    if ($containerCodexConfig -match "(?i)([a-z]:\\|/mnt/[a-z]/users/|/run/desktop/mnt/host/)") {
        throw "实际容器 Codex 配置出现宿主路径。"
    }
    $networkStatus = (& docker exec -u coder $containerName `
        kafdino-network --json status | Out-String | ConvertFrom-Json)
    if (-not $networkStatus.ok -or -not $networkStatus.data.running) {
        throw "Xray 没有随容器初始化自动运行。"
    }

    # CI intentionally has no host notification bridge or token. This must
    # fail closed and must not contact any real desktop notification service.
    & docker exec -u coder $containerName kafdino-notify "runtime test" *> $null
    if ($LASTEXITCODE -eq 0) { throw "缺少通知 token 时命令意外成功。" }

    Write-Host "运行时测试全部通过：$Image（source $expectedFingerprint）" -ForegroundColor Green
    exit 0
} catch {
    Write-Host "运行时测试失败：$($_.Exception.Message)" -ForegroundColor Red
    exit 1
} finally {
    if ($containerCreated) {
        & docker rm --force $containerName *> $null
    }
    foreach ($volumeName in $createdVolumes) {
        & docker volume rm $volumeName *> $null
    }
    if (Test-Path -LiteralPath $fixtureRoot) {
        $cleanupPath = [System.IO.Path]::GetFullPath($fixtureRoot)
        if ($cleanupPath.StartsWith($tempBase, [StringComparison]::OrdinalIgnoreCase) -and
            (Split-Path -Leaf $cleanupPath) -eq "kafdino-runtime-test-$suffix") {
            Remove-Item -LiteralPath $cleanupPath -Recurse -Force
        }
    }
}
