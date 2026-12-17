[CmdletBinding()]
param(
    [switch]$RequireWindowsScriptHost
)

$ErrorActionPreference = "Stop"
$rootPath = Split-Path -Parent $PSScriptRoot
$failures = New-Object System.Collections.Generic.List[string]

function Assert-PanelTest {
    param([bool]$Condition, [string]$Message)
    if ($Condition) {
        Write-Host "[PASS] $Message" -ForegroundColor Green
    } else {
        Write-Host "[FAIL] $Message" -ForegroundColor Red
        $failures.Add($Message)
    }
}

Write-Host "Kafdino 控制面板检查" -ForegroundColor White

$panelLauncher = Get-Content -LiteralPath (Join-Path $rootPath "Panel.vbs") -Raw -Encoding UTF8
$panelScript = Get-Content -LiteralPath (Join-Path $rootPath "host\Panel.ps1") -Raw -Encoding UTF8
$taskScript = Get-Content -LiteralPath (Join-Path $rootPath "host\PanelTask.ps1") -Raw -Encoding UTF8
$moduleScript = Get-Content -LiteralPath (Join-Path $rootPath "host\Kafdino.psm1") -Raw -Encoding UTF8
$restoreScript = Get-Content -LiteralPath (Join-Path $rootPath "host\Restore.ps1") -Raw -Encoding UTF8
$freshWorkspaceScript = Get-Content -LiteralPath (Join-Path $rootPath "host\FreshWorkspace.ps1") -Raw -Encoding UTF8
$backupCoreScript = Get-Content -LiteralPath (Join-Path $rootPath "host\BackupCore.ps1") -Raw -Encoding UTF8
$doctorScript = Get-Content -LiteralPath (Join-Path $rootPath "host\Doctor.ps1") -Raw -Encoding UTF8

$taskTokens = $null
$taskParseErrors = $null
$taskAst = [System.Management.Automation.Language.Parser]::ParseFile(
    (Join-Path $rootPath "host\PanelTask.ps1"),
    [ref]$taskTokens,
    [ref]$taskParseErrors
)
$timeoutFunctionAst = $taskAst.Find({
    param($node)
    $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
        $node.Name -eq "Invoke-PanelProcessWithTimeout"
}, $true)
$vsCodeProcessStatusFunctionAst = $taskAst.Find({
    param($node)
    $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
        $node.Name -eq "Get-PanelVsCodeProcessStatus"
}, $true)
Assert-PanelTest `
    ($taskParseErrors.Count -eq 0 -and
     $null -ne $timeoutFunctionAst -and
     $null -ne $vsCodeProcessStatusFunctionAst) `
    "面板状态 helper 可由 Windows PowerShell 解析"
Invoke-Expression $timeoutFunctionAst.Extent.Text
Invoke-Expression $vsCodeProcessStatusFunctionAst.Extent.Text
$quickProcess = Invoke-PanelProcessWithTimeout `
    -FilePath $env:ComSpec `
    -Arguments '/d /c echo panel-timeout-ok' `
    -TimeoutMilliseconds 3000
Assert-PanelTest `
    (-not $quickProcess.TimedOut -and $quickProcess.ExitCode -eq 0 -and
     $quickProcess.Output -match 'panel-timeout-ok') `
    "网络子进程 helper 可完整读取正常输出"
$timeoutTimer = [System.Diagnostics.Stopwatch]::StartNew()
$slowProcess = Invoke-PanelProcessWithTimeout `
    -FilePath (Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe") `
    -Arguments '-NoProfile -Command "Start-Sleep -Seconds 5"' `
    -TimeoutMilliseconds 300
$timeoutTimer.Stop()
Assert-PanelTest `
    ($slowProcess.TimedOut -and $timeoutTimer.Elapsed.TotalSeconds -lt 3) `
    "网络子进程超时及清理路径保持有界"

$missingVsCodeStatus = $null
function Get-Process {
    [CmdletBinding()]
    param([string]$Name)
    return @()
}
try {
    $missingVsCodeStatus = Get-PanelVsCodeProcessStatus
} finally {
    Remove-Item -LiteralPath Function:\Get-Process -Force
}
Assert-PanelTest `
    ($missingVsCodeStatus.checked -and -not $missingVsCodeStatus.running) `
    "VS Code 进程不存在时返回可确认的终止状态"

$matchingVsCodeStatus = $null
function Get-Process {
    [CmdletBinding()]
    param([string]$Name)
    return [pscustomobject]@{ Id = 4242 }
}
function Get-KfdVsCodeUserDataPath {
    param([string]$Root)
    return "C:\fixture\isolated-user-data"
}
function Get-CimInstance {
    [CmdletBinding()]
    param([string]$ClassName, [string]$Filter)
    return [pscustomobject]@{
        CommandLine = 'Code.exe --user-data-dir "C:\fixture\isolated-user-data"'
    }
}
try {
    $matchingVsCodeStatus = Get-PanelVsCodeProcessStatus
} finally {
    Remove-Item -LiteralPath Function:\Get-Process -Force
    Remove-Item -LiteralPath Function:\Get-KfdVsCodeUserDataPath -Force
    Remove-Item -LiteralPath Function:\Get-CimInstance -Force
}
Assert-PanelTest `
    ($matchingVsCodeStatus.checked -and $matchingVsCodeStatus.running) `
    "只有使用本实例隔离用户目录的 VS Code 才保持构建进度"

Assert-PanelTest `
    ($panelLauncher -match 'WScript\.Shell' -and
     $panelLauncher -match '-STA -WindowStyle Hidden -File' -and
     $panelLauncher -match 'shell\.Run\(command, 0, True\)') `
    "Panel.vbs 隐藏 PowerShell 控制台并以 STA 模式启动面板"
Assert-PanelTest `
    ($panelScript -match 'assets\\kafdino-icon\.ico' -and
     $panelScript -match 'IconBitmapDecoder' -and
     $panelScript -match '\$window\.Icon\s*=\s*\$panelIconFrame' -and
     (Test-Path -LiteralPath (Join-Path $rootPath "assets\kafdino-icon.ico") -PathType Leaf)) `
    "运行时面板从项目资源加载 Kafdino 窗口图标"
Assert-PanelTest `
    ($panelScript -match 'SetCurrentProcessExplicitAppUserModelID' -and
     $panelScript -match 'Kafdino\.Sandbox\.v2\.ControlPanel' -and
     $panelScript -match 'Add_SourceInitialized' -and
     $panelScript -match 'ApplyWindowIcons') `
    "面板使用独立任务栏身份并在原生窗口创建后设置大小图标"
$taskbarIconValidationOutput = & powershell.exe -NoProfile -ExecutionPolicy Bypass -STA `
    -File (Join-Path $rootPath "host\Panel.ps1") -ValidateOnly 2>&1
$taskbarIconValidationExitCode = $LASTEXITCODE
Assert-PanelTest `
    ($taskbarIconValidationExitCode -eq 0 -and
     ($taskbarIconValidationOutput -join "`n") -match "应用身份与窗口图标有效") `
    "面板任务栏身份和原生窗口图标可实际创建"
Assert-PanelTest (-not (Test-Path -LiteralPath (Join-Path $rootPath "Panel.cmd") -PathType Leaf)) `
    "根目录不再提供重复的 Panel.cmd 入口"
foreach ($maintenanceCommand in @(
    "Backup.cmd", "Doctor.cmd", "Network.cmd", "Repair.cmd",
    "Restore.cmd", "Fresh-Workspace.cmd", "Rotate-Token.cmd", "Setup.cmd", "Start.cmd"
)) {
    $maintenancePath = Join-Path $rootPath (Join-Path "maintenance" $maintenanceCommand)
    $maintenanceText = if (Test-Path -LiteralPath $maintenancePath -PathType Leaf) {
        Get-Content -LiteralPath $maintenancePath -Raw -Encoding UTF8
    } else {
        ""
    }
    Assert-PanelTest `
        ((Test-Path -LiteralPath $maintenancePath -PathType Leaf) -and
         $maintenanceText -match 'KAFDINO_ROOT=%~dp0\.\.' -and
         $maintenanceText -match 'host\\') `
        "维护入口已收拢：maintenance\$maintenanceCommand"
}
Assert-PanelTest `
    ($moduleScript -match '\$panelPath\s*=\s*Join-Path\s+\$rootPath\s+"Panel\.vbs"' -and
     $moduleScript -match '\$shortcut\.TargetPath\s*=\s*\$wscriptPath' -and
     $moduleScript -match '\$shortcut\.Arguments\s*=' -and
     $moduleScript -match 'function New-KfdStartMenuShortcut' -and
     $moduleScript -match '\$programsPath\s*=\s*\[Environment\]::GetFolderPath\("Programs"\)' -and
     $moduleScript -match 'assets\\kafdino-icon-18px\.ico' -and
     $moduleScript -match '\$shortcut\.IconLocation\s*=\s*"\$iconPath,0"' -and
     $moduleScript -match 'return "Kafdino Sandbox v2\.lnk"') `
    "桌面和开始菜单快捷方式均通过 wscript.exe 打开无控制台面板"

$cscriptOutput = & cscript.exe //nologo (Join-Path $rootPath "Panel.vbs") /validate 2>&1
$cscriptExitCode = $LASTEXITCODE
if ($cscriptExitCode -ne 0 -and
    ($cscriptOutput -join "`n") -match "Loading your settings failed|Access is denied|拒绝访问") {
    if ($RequireWindowsScriptHost) {
        Assert-PanelTest $false "Windows CI 必须能够运行 Windows Script Host"
    } else {
        Write-Host "[SKIP] 当前沙盒禁止 Windows Script Host；宿主侧验证单独执行" -ForegroundColor Yellow
    }
} else {
    Assert-PanelTest ($cscriptExitCode -eq 0) "Panel.vbs 可由 Windows Script Host 正常解析"
}
Assert-PanelTest ($panelScript -match '<PasswordBox x:Name="SubscriptionUrl"') `
    "订阅地址使用不回显输入控件"
Assert-PanelTest `
    ($taskScript -match '\[Console\]::In\.ReadToEnd\(\)' -and
     $taskScript -match 'dockerArguments \+= "-i"' -and
     $taskScript -notmatch 'NetworkUrl') `
    "订阅地址只经标准输入传给网络控制器"
Assert-PanelTest `
    ($panelScript -match '#F6F7F3' -and
     $panelScript -match '#17465F' -and
     $panelScript -match '#C2552C') `
    "面板使用 DESIGN.md 的 Mist Shore 语义色"
Assert-PanelTest ($panelScript -match 'IsKeyboardFocused' -and $panelScript -match 'PersimmonBrush') `
    "键盘焦点具有明确的柿色结构提示"
Assert-PanelTest `
    ($panelScript -match 'x:Name="InstallBundledExtensions"[^>]+IsChecked="True"' -and
     $panelScript -match 'x:Name="ApplyReadableVsCodeSettings"[^>]+IsChecked="True"' -and
     $panelScript -match 'BundledExtensions = if \(\$controls\.InstallBundledExtensions\.IsChecked\)' -and
     $panelScript -match 'ReadableVsCodeSettings = if \(\$controls\.ApplyReadableVsCodeSettings\.IsChecked\)' -and
     $taskScript -match '\[ValidateSet\("enabled", "disabled"\)\]\[string\]\$BundledExtensions') `
    "环境设置提供默认开启的附带扩展与可读性配置开关，并传入初始化任务"
Assert-PanelTest `
    ($panelScript -match 'x:Name="OpenVsCodeOnPanelLaunch"[^>]+IsChecked="False"' -and
     $panelScript -match 'OpenVsCodeOnPanelLaunch = if \(\$controls\.OpenVsCodeOnPanelLaunch\.IsChecked\)' -and
     $panelScript -match 'OpenVsCodeOnPanelLaunch\.IsChecked = \[bool\]\$State\.instance\.openVsCodeOnPanelLaunch' -and
     $panelScript -match '\$script:currentState -and \$script:currentState\.launch' -and
     $panelScript -match '\$automaticLaunch = \[bool\]\$Automatic' -and
     $panelScript -match '\}\.GetNewClosure\(\)\s*Start-PanelTask -Action "Start"' -and
     $panelScript -match '(?s)Add_ContentRendered.+?Get-KfdInstance.+?if \(\$autoLaunch\).+?& \$startWorkspace -Automatic.+?else \{\s*Refresh-PanelState -Quiet' -and
     $taskScript -match '\[ValidateSet\("enabled", "disabled"\)\]\[string\]\$OpenVsCodeOnPanelLaunch' -and
     $taskScript -match 'parameters\["OpenVsCodeOnPanelLaunch"\] = \$OpenVsCodeOnPanelLaunch' -and
     $moduleScript -match 'openVsCodeOnPanelLaunch.+?\$false' -and
     $moduleScript -match 'instance\.openVsCodeOnPanelLaunch = \[bool\]\$OpenVsCodeOnPanelLaunch') `
    "面板自动打开 VS Code 选项默认关闭、可持久保存，并在首次完整状态检查前启动"
Assert-PanelTest `
    ($panelScript -match 'x:Name="PowerPerformance"[^>]+IsChecked="True"' -and
     $panelScript -match 'x:Name="PowerBalanced"' -and
     $panelScript -match 'x:Name="PowerEco"' -and
     $panelScript -match 'PowerMode = if \(\$controls\.PowerEco\.IsChecked\)' -and
     $panelScript -match 'PowerModeState\.Text = switch' -and
     $taskScript -match '\[ValidateSet\("performance", "balanced", "eco"\)\]\[string\]\$PowerMode' -and
     $taskScript -match 'if \(\$PowerMode\) \{ \$parameters\["PowerMode"\] = \$PowerMode \}') `
    "面板默认性能档，可持久选择均衡或极致省电，普通启动不会覆盖已保存档位"
Assert-PanelTest `
    ($panelScript -match 'x:Name="OverviewDoctorCard"' -and
     $panelScript -match 'OverviewDoctorCard\.Add_Click' -and
     $panelScript -match 'Set-Page "Maintenance"') `
    "最近检查卡片可点击并跳转到检查详情"
Assert-PanelTest `
    ($panelScript -match 'function Get-DoctorOverviewDetail' -and
     $panelScript -match '@\(\$Issues\)\.Count -ne 1' -and
     $panelScript -match 'OverviewDoctorDetail\.Text = \$overviewDoctorDetail' -and
     $panelScript -match 'TextTrimming="CharacterEllipsis"') `
    "只有一项提醒或失败时，总览直接显示简短问题摘要"
Assert-PanelTest `
    ($doctorScript -match 'Add-DoctorResult PASS "容器内部/TLS 自检" "工作区当前处于停止状态；无需执行运行中自检"' -and
     $taskScript -match '\$normalizedDoctorResults' -and
     $taskScript -match '\$_\.detail -eq "容器存在但未运行"' -and
     $taskScript -match '\$doctorWarnCount') `
    "工作区正常停止不计为提醒，旧检查报告也会兼容归一化"
Assert-PanelTest `
    ($taskScript -match 'isStale\s*=.+AddDays\(-7\)' -and
     $taskScript -match 'issues\s*=.+normalizedDoctorResults' -and
     $panelScript -match 'FromSeconds\(30\)' -and
     $panelScript -match 'Refresh-PanelState -Quiet -Background') `
    "超过 7 天的检查会标为过期，面板定时同步最新报告"
Assert-PanelTest `
    ($taskScript -match 'function Get-PanelRepairableFailures' -and
     $taskScript -match '"AutoMaintain"' -and
     $taskScript -match '"DoctorAndAutoRepair"' -and
     $taskScript -match '"RepairAndRecheck"' -and
     $taskScript -match '修复完成，正在自动复检' -and
    $panelScript -match 'Invoke-AutoMaintenanceIfDue') `
    "定期检查仅自动修复白名单项目，并在修复后复检"
Assert-PanelTest `
    ($panelScript -match 'Content="网络配置"' -and
     $panelScript -notmatch 'Content="网络与节点"' -and
     $panelScript -match '首次启动会自动创建工作区' -and
     $panelScript -match '未添加配置也可正常使用') `
    "面板明确首次启动会自动创建、无配置时直连，并使用中性的网络入口名称"
Assert-PanelTest `
    ($taskScript -match '"NetworkTest"' -and
     $taskScript -match 'function Invoke-PanelNetworkTest' -and
     $taskScript -match 'Arguments @\("restart"\)' -and
     $taskScript -match '已收到 \$completed / \$total 个节点的测速结果' -and
     $panelScript -match 'x:Name="TestNodesButton"' -and
     $panelScript -match 'Action "NetworkTest"') `
    "网络面板可立即并发重测全部节点并显示实时完成数量"
Assert-PanelTest `
    ($panelScript -match 'x:Name="UpdateSelectedSubscriptionButton"' -and
     $panelScript -match 'UpdateSelectedSubscriptionButton\.Add_Click' -and
     $panelScript -match 'Action "NetworkUpdate" -Parameters @\{ NetworkId = \$selected\.Id; NetworkClientProfile = ' -and
     $taskScript -match '\$updateArguments = if \(\$NetworkId\) \{ @\("update", \$NetworkId\) \} else \{ @\("update"\) \}') `
    "网络面板可手动更新所选订阅提供的节点，且不会刷新其他订阅"
Assert-PanelTest `
    ($panelScript -match 'x:Name="NodesList"' -and
     $panelScript -match 'PropertyGroupDescription.+SourceName' -and
     $panelScript -match 'Binding Name' -and
     $panelScript -match 'Binding ItemCount,\s*Mode=OneWay' -and
     $panelScript -notmatch 'x:Name="NodesGrid"' -and
     $panelScript -match 'delayValue -lt 60000') `
    "节点按订阅分组展示，分组计数只读绑定，异常延迟不会作为有效毫秒数显示"
Assert-PanelTest `
    ($panelScript -match 'x:Name="NetworkScrollViewer"' -and
     $panelScript -match 'Focusable="False"' -and
     $panelScript -match 'NetworkScrollViewer\.Add_PreviewMouseWheel' -and
     $panelScript -match 'ScrollToVerticalOffset') `
    "网络页统一接管鼠标滚轮，嵌套列表不会阻塞页面滚动"
Assert-PanelTest `
    ($panelScript -match 'x:Name="MaintenanceScrollViewer"[^>]+HorizontalContentAlignment="Stretch"[^>]+Focusable="False"[^>]+FocusVisualStyle="\{x:Null\}"' -and
     $panelScript -match 'MaintenanceScrollViewer\.ScrollToTop\(\)' -and
     $panelScript -notmatch '<StackPanel MaxWidth="1120" HorizontalAlignment="Left">\s*<Border x:Name="DoctorReportPanel"') `
    "维护页不显示滚动容器虚线焦点框，并在全屏下自适应可用宽度"
Assert-PanelTest `
    ($panelScript -match 'x:Name="SetupScrollViewer"[^>]+HorizontalContentAlignment="Stretch"[^>]+Focusable="False"[^>]+FocusVisualStyle="\{x:Null\}"' -and
     $panelScript -match 'SetupScrollViewer\.ScrollToTop\(\)' -and
     $panelScript -notmatch '<StackPanel MaxWidth="1120" HorizontalAlignment="Left">\s*<TextBlock Text="工具组合"') `
    "环境设置页在全屏下自适应可用宽度，并在重新进入时回到顶部"
Assert-PanelTest `
    ($panelScript -match 'function Write-PanelErrorLog' -and
     $panelScript -match 'panel-last-error\.log' -and
     $panelScript -match 'Dispatcher\.Add_UnhandledException' -and
     $panelScript -match '\$eventArgs\.Handled = \$true') `
    "网络页或其他 WPF 事件异常会写入日志并被隔离，不再关闭整个面板"
Assert-PanelTest `
    ($panelScript -match 'function Get-OperationFailureMessage' -and
     $panelScript -match '容器已恢复运行' -and
     $panelScript -match '\$OperationName完成' -and
     $panelScript -match '\$OperationName失败' -and
     $panelScript -match 'Complete-StandardOperation \$exitCode \$output "备份已完成并通过完整性检查。" "备份"') `
    "备份失败提示优先显示真实失败原因，不会把容器恢复运行当成错误"
Assert-PanelTest `
    ($taskScript -match 'manifest\.json' -and
     $taskScript -match 'workspace\.tgz' -and
     $taskScript -match 'home\.tgz' -and
     $taskScript -match 'latestBackup') `
    "面板只把包含完整三件套的目录显示为最近备份"
Assert-PanelTest `
    ($panelScript -match 'x:Name="OpenBackupFolderButton"' -and
     $panelScript -match 'OpenBackupFolderButton\.Add_Click' -and
     $panelScript -match 'Join-Path \$rootPath "\.local\\backups"' -and
     $panelScript -match 'Start-Process -FilePath "explorer\.exe"' -and
     $panelScript -match 'ConvertTo-CommandLineArgument \$backupDirectory') `
    "维护页可直接打开备份文件夹，并在目录不存在时创建"
Assert-PanelTest `
    ($panelScript -match 'Content="恢复并切换"' -and
     $panelScript -match '保存到 \.local\\backups' -and
     $panelScript -match '未能自动打开' -and
     $restoreScript -match 'BackupCore\.ps1' -and
     $restoreScript -match 'Purpose "before-restore"' -and
     $restoreScript -match 'docker rm --force' -and
     $restoreScript -match '--cap-add=CHOWN' -and
     $restoreScript -match '--cap-add=FOWNER' -and
     $backupCoreScript -match 'before-restore-\$stamp') `
    "恢复备份先保存恢复前状态，再切换新卷并保留失败反馈"
Assert-PanelTest `
    ($panelScript -match 'x:Name="FreshWorkspaceButton"' -and
     $panelScript -match 'Content="备份并创建新卷"' -and
     $panelScript -match 'CodexSwitch 已保存账户' -and
     $taskScript -match '"FreshWorkspace"' -and
     $freshWorkspaceScript -match 'Purpose "before-fresh-workspace"' -and
     $freshWorkspaceScript -match 'kafdino-selective-home-migrate' -and
     $freshWorkspaceScript -match 'workspace-fresh-\$suffix' -and
     $freshWorkspaceScript -match 'home-fresh-\$suffix' -and
     $freshWorkspaceScript -match 'host-vscode-user-data' -and
     $freshWorkspaceScript -match 'ForceCodexSwitch' -and
     $freshWorkspaceScript -match 'Set-KfdInstanceVolumes' -and
     $freshWorkspaceScript -match '\$homeVolume') `
    "备份并创建新卷只迁移白名单状态，并切换到新的 workspace 与 home 卷"
Assert-PanelTest `
    ($taskScript -match 'callbackPortBusy' -and
     $panelScript -match 'callbackPortBusy' -and
     $panelScript -match 'codex login --device-auth') `
    "OAuth 回调端口冲突以非阻塞状态提示呈现"
Assert-PanelTest `
    ($panelScript -match 'x:Name="LaunchProgressPanel"' -and
     $panelScript -match 'x:Name="LaunchProgressElapsed"' -and
     $panelScript -match 'FromSeconds\(1\)' -and
     $panelScript -match 'launchPollTick % 3' -and
     $panelScript -match '正在创建，请稍候' -and
     $panelScript -match 'PrimaryAction\.IsEnabled = \$false') `
    "首次构建每秒更新耗时、每 3 秒核对实际状态，并阻止重复启动"
Assert-PanelTest `
    ($taskScript -match 'workspace-launch\.json' -and
     $taskScript -match 'elapsedSeconds\s+-ge\s+3600' -and
     $taskScript -match '阶段 2/3 · 正在构建首次环境' -and
     $taskScript -match '阶段 3/3 · 容器已创建，正在启动') `
    "状态快照跟踪真实容器阶段，并在超时后允许人工重试"
Assert-PanelTest `
    ($taskScript -match 'function Get-PanelVsCodeLaunchFailure' -and
     $taskScript -match 'Code is currently being updated' -and
     $taskScript -match 'VS Code 窗口未能打开' -and
     $panelScript -match 'State\.launch\.failed') `
    "VS Code 延迟启动失败会终止伪进度并恢复重试入口"
Assert-PanelTest `
    ($taskScript -match 'function Get-PanelVsCodeProcessStatus' -and
     $taskScript -match 'Get-Process -Name "Code"' -and
     $taskScript -match 'Get-CimInstance Win32_Process' -and
     $taskScript -match 'elapsedSeconds -ge 20' -and
     $taskScript -match 'VS Code 已提前退出' -and
     $taskScript -match '已下载的 Docker 构建缓存会继续复用' -and
     $panelScript -match 'Show-Toast -Title \(\[string\]\$State\.launch\.phaseTitle\)') `
    "VS Code 在构建完成前退出会清除伪进度、保留缓存提示并恢复重试入口"
Assert-PanelTest `
    ($moduleScript -match 'function Get-KfdDevContainerFailure' -and
     $moduleScript -match 'BuildKit.+terminal build error' -and
     $taskScript -match 'Get-KfdDevContainerFailure' -and
     $taskScript -match 'devContainerFailure\.title') `
    "Dev Containers 构建失败会清除持久状态并恢复重试入口"

$failureFixtureRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("kafdino-devcontainer-failure-test-" + [guid]::NewGuid().ToString("N"))
$failureFixtureModule = $null
$failureFixtureError = $null
$successfulProbeResult = $null
$terminalFailureResult = $null
try {
    $failureFixtureConfig = Join-Path $failureFixtureRoot "config"
    $failureFixtureLogs = Join-Path $failureFixtureRoot ".local\vscode-v1-compatible-user-data\logs\fixture\window1"
    New-Item -ItemType Directory -Path $failureFixtureConfig -Force | Out-Null
    New-Item -ItemType Directory -Path $failureFixtureLogs -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $failureFixtureConfig "project.json") `
        -Value '{"schemaVersion":2,"project":"Kafdino Sandbox"}' -Encoding UTF8

    $failureFixtureLog = Join-Path $failureFixtureLogs "remoteContainers-fixture.log"
    $failureFixtureStartedAt = [DateTime]::UtcNow.AddSeconds(-10)
    $successfulProbeLog = @'
[2026-08-23T01:00:00.000Z] Start: Run in container: test -e /var/devcontainer/.patchEtcEnvironmentMarker
[2026-08-23T01:00:00.010Z] Exit code 1
[2026-08-23T01:00:00.020Z] Start: Run in container: command -v systemctl
[2026-08-23T01:00:00.030Z] Exit code 1
[2026-08-23T01:00:00.040Z] Stop: Run in container: mkdir -p '/home/coder/.vscode-server'
'@
    Set-Content -LiteralPath $failureFixtureLog -Value $successfulProbeLog -Encoding UTF8
    (Get-Item -LiteralPath $failureFixtureLog).LastWriteTimeUtc = [DateTime]::UtcNow

    $failureFixtureModule = Import-Module (Join-Path $rootPath "host\Kafdino.psm1") -Force -PassThru -DisableNameChecking -ErrorAction Stop
    $successfulProbeResult = Get-KfdDevContainerFailure -Root $failureFixtureRoot -StartedAt $failureFixtureStartedAt

    $terminalFailureLog = @'
[+] Building 8.2s (9/12)
 => [dev_container_auto_added_stage_label 5/8] RUN apt-get update  8.0s
 => => # E: Failed to fetch https://deb.example.invalid/package  Temporary failure resolving host
ERROR: failed to build: failed to solve: process "/bin/sh -c apt-get update" did not complete successfully: exit code: 100
[2026-08-23T01:00:08.300Z] Exit code 1
'@
    Set-Content -LiteralPath $failureFixtureLog -Value $terminalFailureLog -Encoding UTF8
    (Get-Item -LiteralPath $failureFixtureLog).LastWriteTimeUtc = [DateTime]::UtcNow
    $terminalFailureResult = Get-KfdDevContainerFailure -Root $failureFixtureRoot -StartedAt $failureFixtureStartedAt
} catch {
    $failureFixtureError = $_.Exception.Message
} finally {
    if ($failureFixtureModule) {
        Remove-Module -ModuleInfo $failureFixtureModule -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path -LiteralPath $failureFixtureRoot) {
        Remove-Item -LiteralPath $failureFixtureRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
Assert-PanelTest `
    ($null -eq $failureFixtureError -and $null -eq $successfulProbeResult) `
    "Dev Containers 正常探测中的 Exit code 1 不会被误判为构建失败"
Assert-PanelTest `
    ($null -eq $failureFixtureError -and
     $null -ne $terminalFailureResult -and
     $terminalFailureResult.title -eq "容器构建失败" -and
     $terminalFailureResult.detail -match '^软件源下载失败：.*Temporary failure') `
    "Dev Containers 明确的终止构建错误会返回可操作的失败详情"
Assert-PanelTest `
    ($moduleScript -match 'function Get-KfdDevContainerProgress' -and
     $moduleScript -match 'remoteContainers-\*\.log' -and
     $moduleScript -match '构建步骤 \$current/\$total' -and
     $taskScript -match 'progressTitle\s*=\s*\$liveProgress\.title' -and
     $panelScript -match 'function Update-LiveLaunchProgress' -and
     $panelScript -match '正在执行：\$\(\$progress\.title\)') `
    "面板按秒读取 VS Code Dev Containers 日志并显示真实构建步骤"
Assert-PanelTest `
    ($taskScript -match 'function Invoke-PanelProcessWithTimeout' -and
     $taskScript -match 'WaitForExit\(\$TimeoutMilliseconds\)' -and
     $taskScript -match 'Task\]::WaitAll\(\$outputTasks, 1000\)' -and
     $taskScript -notmatch '\$process\.WaitForExit\(\)' -and
     $taskScript -match '\$process\.Kill\(\)' -and
     $taskScript -match 'kafdino-network --json status' -and
     $taskScript -match 'TimeoutMilliseconds 5000') `
    "网络状态快照使用五秒超时，不会无限阻塞面板"
$inputProcess = Invoke-PanelProcessWithTimeout `
    -FilePath $env:ComSpec `
    -Arguments '/d /c more' `
    -InputText "panel-input`r`n" `
    -TimeoutMilliseconds 3000
Assert-PanelTest `
    (-not $inputProcess.TimedOut -and $inputProcess.ExitCode -eq 0 -and
     $inputProcess.Output -match 'panel-input') `
    "面板 Docker 子进程支持安全传入标准输入"
Assert-PanelTest `
    ($taskScript -match 'function Invoke-PanelDockerWithTimeout' -and
     $taskScript -match 'Arguments @\("info"\)' -and
     $taskScript -match '"ps", "-a"' -and
     $taskScript -match '"inspect", "--format"' -and
     $taskScript -notmatch '(?m)^\s*& docker') `
    "面板所有 Docker 状态读取均经过有界子进程"
Assert-PanelTest `
    ($panelScript -match '\$script:activeAction\s*=\s*\$Action' -and
     $panelScript -match '\$script:activeAction -eq "Snapshot"' -and
     $panelScript -match '@\("Snapshot", "Start"\) -contains' -and
     $panelScript -match 'function Stop-ActivePanelTask' -and
     $panelScript -match 'Stop-ActivePanelTask -TerminateProcessTree' -and
     $panelScript -match 'TotalSeconds -ge 30') `
    "状态轮询和启动等待超时会解除占用，面板始终可以关闭"

$validationOutput = & powershell.exe -NoProfile -ExecutionPolicy Bypass -STA `
    -File (Join-Path $rootPath "host\Panel.ps1") -ValidateHandlersOnly 2>&1
Assert-PanelTest `
    ($LASTEXITCODE -eq 0 -and ($validationOutput -join "`n") -match "事件处理器映射有效") `
    "WPF XAML、控件和事件处理器可加载"

$networkValidationOutput = & powershell.exe -NoProfile -ExecutionPolicy Bypass -STA `
    -File (Join-Path $rootPath "host\Panel.ps1") -ValidateNetworkView 2>&1
Assert-PanelTest `
    ($LASTEXITCODE -eq 0 -and ($networkValidationOutput -join "`n") -match "网络页真实状态与布局有效") `
    "网络页分组节点可完成真实布局且没有未处理 WPF 异常"

Assert-PanelTest `
    ($panelScript -match 'MinWidth="820"' -and
     $panelScript -match 'MinHeight="540"' -and
     ([regex]::Matches($panelScript, '<ScrollViewer').Count -ge 4)) `
    "窗口支持高 DPI 缩放、小尺寸与分页面滚动"

$snapshotRaw = & powershell.exe -NoProfile -ExecutionPolicy Bypass `
    -File (Join-Path $rootPath "host\PanelTask.ps1") -Action Snapshot 2>&1
try {
    $snapshot = ($snapshotRaw -join "`n") | ConvertFrom-Json
    $snapshotValid = (
        $LASTEXITCODE -eq 0 -and
        $snapshot.schemaVersion -eq 1 -and
        $null -ne $snapshot.docker -and
        $null -ne $snapshot.container
    )
} catch {
    $snapshotValid = $false
}
Assert-PanelTest $snapshotValid "状态快照在 Docker 不可用时仍返回稳定结构"

Write-Host ""
if ($failures.Count -gt 0) {
    Write-Host "控制面板检查失败：$($failures.Count) 项" -ForegroundColor Red
    exit 1
}
Write-Host "控制面板检查全部通过。" -ForegroundColor Green
exit 0
