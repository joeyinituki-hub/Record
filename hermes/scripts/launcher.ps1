Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

Add-Type -ReferencedAssemblies System.Windows.Forms,System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;

public class HermesRoundedPanel : Panel {
    public int Radius { get; set; }
    public Color BorderColor { get; set; }
    public HermesRoundedPanel() {
        Radius = 18;
        BorderColor = Color.Transparent;
    }
    protected override void OnPaint(PaintEventArgs e) {
        base.OnPaint(e);
        e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
        Rectangle r = new Rectangle(0, 0, Width - 1, Height - 1);
        using (GraphicsPath p = Path(r, Radius)) {
            Region = new Region(p);
            if (BorderColor.A > 0) using (Pen pen = new Pen(BorderColor)) e.Graphics.DrawPath(pen, p);
        }
    }
    private static GraphicsPath Path(Rectangle r, int radius) {
        int d = radius * 2;
        GraphicsPath p = new GraphicsPath();
        p.AddArc(r.X, r.Y, d, d, 180, 90);
        p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }
}

public class HermesRoundedButton : Button {
    public int Radius { get; set; }
    public Color HoverColor { get; set; }
    private Color normalColor;
    public HermesRoundedButton() {
        Radius = 18;
        HoverColor = Color.Empty;
        FlatStyle = FlatStyle.Flat;
        FlatAppearance.BorderSize = 0;
        Cursor = Cursors.Hand;
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer, true);
    }
    protected override void OnCreateControl() {
        base.OnCreateControl();
        normalColor = BackColor;
    }
    protected override void OnMouseEnter(EventArgs e) {
        base.OnMouseEnter(e);
        normalColor = BackColor;
        if (HoverColor != Color.Empty) BackColor = HoverColor;
    }
    protected override void OnMouseLeave(EventArgs e) {
        base.OnMouseLeave(e);
        BackColor = normalColor;
    }
    protected override void OnPaint(PaintEventArgs e) {
        e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
        Rectangle r = new Rectangle(0, 0, Width - 1, Height - 1);
        using (GraphicsPath p = Path(r, Radius)) {
            Region = new Region(p);
            using (SolidBrush brush = new SolidBrush(BackColor)) e.Graphics.FillPath(brush, p);
            TextRenderer.DrawText(e.Graphics, Text, Font, r, ForeColor,
                TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis);
        }
    }
    private static GraphicsPath Path(Rectangle r, int radius) {
        int d = radius * 2;
        GraphicsPath p = new GraphicsPath();
        p.AddArc(r.X, r.Y, d, d, 180, 90);
        p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }
}
'@

[System.Windows.Forms.Application]::EnableVisualStyles()
[System.Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false)

$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$CliPath = Join-Path $PSScriptRoot 'hermes-v2.ps1'
if ($env:HERMES_V2_DATA_ROOT) {
    $DataRoot = [System.IO.Path]::GetFullPath($env:HERMES_V2_DATA_ROOT)
}
else {
    $DataRoot = Join-Path $env:LOCALAPPDATA 'HermesSecure\v2'
}
$InstanceRoot = Join-Path $DataRoot 'instances\default'
$RuntimeEnv = Join-Path $InstanceRoot 'compose.env'
$SecretsFile = Join-Path $InstanceRoot 'secrets\hermes.env'
$InboxDir = Join-Path $InstanceRoot 'inbox'
$BackupDir = Join-Path $InstanceRoot 'backups'
$DashboardCredentialFile = Join-Path $InstanceRoot 'dashboard-credential.json'
$GuiLogDir = Join-Path $InstanceRoot 'logs'
$DashboardPort = 9119
if (Test-Path -LiteralPath $RuntimeEnv) {
    foreach ($line in [System.IO.File]::ReadAllLines($RuntimeEnv)) {
        if ($line -match '^DASHBOARD_PORT=(\d+)$') {
            $candidate = [int]$Matches[1]
            if ($candidate -ge 1024 -and $candidate -le 65535) { $DashboardPort = $candidate }
            break
        }
    }
}
$DashboardUrl = "http://127.0.0.1:$DashboardPort"

$Color = @{
    Canvas = [System.Drawing.Color]::FromArgb(245, 245, 247)
    White = [System.Drawing.Color]::White
    Ink = [System.Drawing.Color]::FromArgb(29, 29, 31)
    Muted = [System.Drawing.Color]::FromArgb(110, 110, 115)
    Blue = [System.Drawing.Color]::FromArgb(0, 102, 204)
    BlueHover = [System.Drawing.Color]::FromArgb(0, 113, 227)
    Dark = [System.Drawing.Color]::FromArgb(39, 39, 41)
    Hairline = [System.Drawing.Color]::FromArgb(224, 224, 224)
    Soft = [System.Drawing.Color]::FromArgb(250, 250, 252)
    Danger = [System.Drawing.Color]::FromArgb(180, 42, 42)
    Green = [System.Drawing.Color]::FromArgb(36, 138, 61)
    Orange = [System.Drawing.Color]::FromArgb(190, 103, 0)
}
$FontUi = 'Microsoft YaHei UI'

function Quote-Argument([string]$Value) {
    return '"' + $Value.Replace('"', '\"') + '"'
}

function Refresh-DashboardLocation {
    $selectedPort = 9119
    if (Test-Path -LiteralPath $RuntimeEnv) {
        foreach ($line in [System.IO.File]::ReadAllLines($RuntimeEnv)) {
            if ($line -match '^DASHBOARD_PORT=(\d+)$') {
                $candidate = [int]$Matches[1]
                if ($candidate -ge 1024 -and $candidate -le 65535) {
                    $selectedPort = $candidate
                }
                break
            }
        }
    }
    $script:DashboardPort = $selectedPort
    $script:DashboardUrl = "http://127.0.0.1:$selectedPort"
}

function New-Label {
    param(
        [string]$Text, [int]$X, [int]$Y, [int]$Width, [int]$Height,
        [float]$Size = 10, [System.Drawing.FontStyle]$Style = [System.Drawing.FontStyle]::Regular,
        [System.Drawing.Color]$ForeColor = $Color.Ink
    )
    $label = [System.Windows.Forms.Label]::new()
    $label.Text = $Text
    $label.Location = [System.Drawing.Point]::new($X, $Y)
    $label.Size = [System.Drawing.Size]::new($Width, $Height)
    $label.Font = [System.Drawing.Font]::new($FontUi, $Size, $Style)
    $label.ForeColor = $ForeColor
    $label.BackColor = [System.Drawing.Color]::Transparent
    return $label
}

function New-Button {
    param(
        [string]$Text, [int]$X, [int]$Y, [int]$Width = 150, [int]$Height = 40,
        [ValidateSet('Primary','Secondary','Dark','Danger','Nav')] [string]$Kind = 'Secondary'
    )
    $button = [HermesRoundedButton]::new()
    $button.Text = $Text
    $button.Location = [System.Drawing.Point]::new($X, $Y)
    $button.Size = [System.Drawing.Size]::new($Width, $Height)
    $button.Font = [System.Drawing.Font]::new($FontUi, 9.5, [System.Drawing.FontStyle]::Regular)
    $button.Radius = if ($Kind -eq 'Nav') { 11 } else { [math]::Min(20, [int]($Height / 2)) }
    switch ($Kind) {
        'Primary' {
            $button.BackColor = $Color.Blue; $button.HoverColor = $Color.BlueHover
            $button.ForeColor = $Color.White
        }
        'Dark' {
            $button.BackColor = $Color.White; $button.HoverColor = [System.Drawing.Color]::FromArgb(235, 235, 237)
            $button.ForeColor = $Color.Ink
        }
        'Danger' {
            $button.BackColor = [System.Drawing.Color]::FromArgb(255, 240, 240)
            $button.HoverColor = [System.Drawing.Color]::FromArgb(255, 228, 228)
            $button.ForeColor = $Color.Danger
        }
        'Nav' {
            $button.BackColor = $Color.Canvas; $button.HoverColor = [System.Drawing.Color]::FromArgb(232, 232, 235)
            $button.ForeColor = $Color.Ink
            $button.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
        }
        default {
            $button.BackColor = $Color.Soft; $button.HoverColor = [System.Drawing.Color]::FromArgb(237, 237, 240)
            $button.ForeColor = $Color.Ink
        }
    }
    return $button
}

function New-Card {
    param([System.Windows.Forms.Control]$Parent, [int]$X, [int]$Y, [int]$Width, [int]$Height)
    $card = [HermesRoundedPanel]::new()
    $card.Location = [System.Drawing.Point]::new($X, $Y)
    $card.Size = [System.Drawing.Size]::new($Width, $Height)
    $card.BackColor = $Color.White
    $card.BorderColor = [System.Drawing.Color]::FromArgb(238, 238, 240)
    $card.Radius = 18
    $Parent.Controls.Add($card)
    return $card
}

function Add-CardHeading {
    param([System.Windows.Forms.Control]$Card, [string]$Title, [string]$Subtitle = '')
    $Card.Controls.Add((New-Label $Title 24 20 ($Card.Width - 48) 28 13 ([System.Drawing.FontStyle]::Bold)))
    if ($Subtitle) {
        $Card.Controls.Add((New-Label $Subtitle 24 50 ($Card.Width - 48) 38 9 ([System.Drawing.FontStyle]::Regular) $Color.Muted))
    }
}

function Read-KeyValueFile([string]$TargetPath) {
    $map = [ordered]@{}
    if (-not (Test-Path -LiteralPath $TargetPath)) { return $map }
    foreach ($raw in [System.IO.File]::ReadAllLines($TargetPath)) {
        $line = $raw.Trim()
        if (-not $line -or $line.StartsWith('#') -or -not $line.Contains('=')) { continue }
        $index = $line.IndexOf('=')
        $map[$line.Substring(0, $index).Trim()] = $line.Substring($index + 1).Trim()
    }
    return $map
}

function Set-KeyValue([string]$TargetPath, [string]$Key, [string]$ItemValue) {
    if ($ItemValue.Contains("`n") -or $ItemValue.Contains("`r") -or $ItemValue.Contains([char]0)) {
        throw 'API Key 不能包含换行符。'
    }
    $lines = [System.Collections.Generic.List[string]]::new()
    if (Test-Path -LiteralPath $TargetPath) {
        foreach ($line in [System.IO.File]::ReadAllLines($TargetPath)) { $lines.Add($line) }
    }
    $found = $false
    for ($index = 0; $index -lt $lines.Count; $index++) {
        if ($lines[$index] -match "^\s*$([regex]::Escape($Key))=") {
            $lines[$index] = "$Key=$ItemValue"; $found = $true; break
        }
    }
    if (-not $found) { $lines.Add("$Key=$ItemValue") }
    [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($TargetPath)) | Out-Null
    [System.IO.File]::WriteAllText($TargetPath, (($lines -join "`n") + "`n"), [System.Text.UTF8Encoding]::new($false))
}

function Show-Error([string]$Message) {
    [System.Windows.Forms.MessageBox]::Show(
        $Message, 'Hermes v2', [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Error
    ) | Out-Null
}

function Show-Output([string]$Title, [string]$Text) {
    $dialog = [System.Windows.Forms.Form]::new()
    $dialog.Text = $Title
    $dialog.Size = [System.Drawing.Size]::new(760, 520)
    $dialog.StartPosition = 'CenterParent'
    $dialog.BackColor = $Color.Canvas
    $dialog.Font = [System.Drawing.Font]::new($FontUi, 10)
    $box = [System.Windows.Forms.TextBox]::new()
    $box.Multiline = $true; $box.ReadOnly = $true; $box.ScrollBars = 'Both'
    $box.WordWrap = $false; $box.Dock = 'Fill'; $box.BorderStyle = 'None'
    $box.Font = [System.Drawing.Font]::new('Consolas', 9.5)
    $box.BackColor = $Color.White; $box.ForeColor = $Color.Ink
    $box.Text = $Text.Trim()
    $box.Margin = [System.Windows.Forms.Padding]::new(24)
    $dialog.Padding = [System.Windows.Forms.Padding]::new(24)
    $dialog.Controls.Add($box)
    [void]$dialog.ShowDialog($Form)
}

function Start-CliConsole([string]$Command, [string[]]$Extra = @()) {
    $arguments = @('-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-NoExit',
        '-File', (Quote-Argument $CliPath), $Command)
    foreach ($item in $Extra) { $arguments += Quote-Argument $item }
    Start-Process -FilePath 'powershell.exe' -ArgumentList $arguments -WorkingDirectory $ProjectRoot
}

$script:CurrentTask = $null
$script:TaskTitle = ''
$script:TaskCommand = ''
$script:TaskShowOutput = $false
$script:TaskOut = ''
$script:TaskErr = ''

function Set-Activity([string]$Text, [System.Drawing.Color]$Tone = $Color.Muted) {
    $Activity.Text = $Text
    $Activity.ForeColor = $Tone
}

function Start-CliTask {
    param([string]$Command, [string[]]$Extra = @(), [string]$Title = '正在处理', [switch]$ShowOutput)
    if ($script:CurrentTask -and -not $script:CurrentTask.HasExited) {
        [System.Windows.Forms.MessageBox]::Show('已有一项操作正在进行，请稍候。', 'Hermes v2') | Out-Null
        return
    }
    [System.IO.Directory]::CreateDirectory($GuiLogDir) | Out-Null
    $stamp = [DateTime]::Now.ToString('yyyyMMdd-HHmmss-fff')
    $script:TaskOut = Join-Path $GuiLogDir "gui-$stamp.out.log"
    $script:TaskErr = Join-Path $GuiLogDir "gui-$stamp.err.log"
    $script:TaskTitle = $Title
    $script:TaskCommand = $Command
    $script:TaskShowOutput = [bool]$ShowOutput
    $arguments = @('-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass',
        '-File', (Quote-Argument $CliPath), $Command, '-GuiTask')
    foreach ($item in $Extra) { $arguments += Quote-Argument $item }
    try {
        $script:CurrentTask = Start-Process -FilePath 'powershell.exe' -ArgumentList $arguments `
            -WorkingDirectory $ProjectRoot -WindowStyle Hidden -PassThru `
            -RedirectStandardOutput $script:TaskOut -RedirectStandardError $script:TaskErr
        $Form.UseWaitCursor = $true
        Set-Activity "$Title…" $Color.Blue
        $TaskTimer.Start()
    }
    catch {
        $Form.UseWaitCursor = $false
        Show-Error $_.Exception.Message
    }
}

function Refresh-Status {
    Refresh-DashboardLocation
    $installed = Test-Path -LiteralPath $RuntimeEnv
    $v2ray = Get-Process -Name 'v2rayN' -ErrorAction SilentlyContinue
    if ($v2ray) {
        $StatusDot.BackColor = $Color.Green
        $StatusText.Text = if ($installed) { "环境就绪 · 端口 $DashboardPort · v2rayN 运行中" } else { '等待安装 · v2rayN 正在运行' }
        $StatusText.ForeColor = $Color.Ink
    }
    else {
        $StatusDot.BackColor = $Color.Orange
        $StatusText.Text = if ($installed) { '环境就绪 · 未检测到 v2rayN' } else { '等待安装 · 未检测到 v2rayN' }
        $StatusText.ForeColor = $Color.Ink
    }
}

function Show-ApiDialog {
    if (-not (Test-Path -LiteralPath $SecretsFile)) {
        [System.Windows.Forms.MessageBox]::Show('请先完成安装 / 修复。', 'Hermes v2') | Out-Null
        return
    }
    $dialog = [System.Windows.Forms.Form]::new()
    $dialog.Text = '添加 API Key'
    $dialog.Size = [System.Drawing.Size]::new(560, 310)
    $dialog.StartPosition = 'CenterParent'
    $dialog.FormBorderStyle = 'FixedDialog'
    $dialog.MaximizeBox = $false; $dialog.MinimizeBox = $false
    $dialog.BackColor = $Color.Canvas
    $dialog.Font = [System.Drawing.Font]::new($FontUi, 10)
    $dialog.Controls.Add((New-Label '添加 API Key' 32 26 480 34 17 ([System.Drawing.FontStyle]::Bold)))
    $dialog.Controls.Add((New-Label '凭据保存在当前用户的本地数据目录中。' 32 64 480 24 9 ([System.Drawing.FontStyle]::Regular) $Color.Muted))
    $provider = [System.Windows.Forms.ComboBox]::new()
    $provider.Location = [System.Drawing.Point]::new(32, 105)
    $provider.Size = [System.Drawing.Size]::new(478, 32)
    $provider.DropDownStyle = 'DropDownList'
    [void]$provider.Items.AddRange(@('OPENROUTER_API_KEY','ANTHROPIC_API_KEY','OPENAI_API_KEY',
        'DEEPSEEK_API_KEY','TAVILY_API_KEY','FIRECRAWL_API_KEY','GEMINI_API_KEY','XAI_API_KEY','GITHUB_TOKEN'))
    $provider.SelectedIndex = 0
    $dialog.Controls.Add($provider)
    $valueBox = [System.Windows.Forms.TextBox]::new()
    $valueBox.Location = [System.Drawing.Point]::new(32, 153)
    $valueBox.Size = [System.Drawing.Size]::new(478, 30)
    $valueBox.UseSystemPasswordChar = $true
    $dialog.Controls.Add($valueBox)
    $save = New-Button '保存' 330 211 86 38 'Primary'
    $save.Add_Click({
        try {
            if (-not $valueBox.Text) { return }
            Set-KeyValue $SecretsFile ([string]$provider.SelectedItem) $valueBox.Text
            $dialog.Close()
            $answer = [System.Windows.Forms.MessageBox]::Show(
                '已保存。是否现在重启 Hermes 以加载新 Key？', 'Hermes v2',
                [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Information)
            if ($answer -eq [System.Windows.Forms.DialogResult]::Yes) {
                Start-CliTask 'restart' -Title '正在重启 Hermes'
            }
        }
        catch { Show-Error $_.Exception.Message }
    })
    $cancel = New-Button '取消' 424 211 86 38 'Secondary'
    $cancel.Add_Click({ $dialog.Close() })
    $dialog.Controls.Add($save); $dialog.Controls.Add($cancel)
    [void]$dialog.ShowDialog($Form)
}

$Form = [System.Windows.Forms.Form]::new()
$Form.Text = 'Hermes v2'
$Form.ClientSize = [System.Drawing.Size]::new(1000, 700)
$Form.MinimumSize = [System.Drawing.Size]::new(1016, 739)
$Form.StartPosition = 'CenterScreen'
$Form.BackColor = $Color.Canvas
$Form.Font = [System.Drawing.Font]::new($FontUi, 10)
$Form.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::None

$Sidebar = [System.Windows.Forms.Panel]::new()
$Sidebar.Dock = 'Left'; $Sidebar.Width = 220; $Sidebar.BackColor = $Color.Canvas
$Form.Controls.Add($Sidebar)
$Sidebar.Controls.Add((New-Label 'Hermes' 28 28 170 38 21 ([System.Drawing.FontStyle]::Bold)))
$Sidebar.Controls.Add((New-Label 'Secure v2' 30 67 150 20 9 ([System.Drawing.FontStyle]::Regular) $Color.Muted))

$NavOverview = New-Button '概览' 20 124 180 42 'Nav'
$NavAccount = New-Button '账户与模型' 20 174 180 42 'Nav'
$NavFiles = New-Button '文件与终端' 20 224 180 42 'Nav'
$NavMaintenance = New-Button '维护与安全' 20 274 180 42 'Nav'
$Sidebar.Controls.AddRange(@($NavOverview, $NavAccount, $NavFiles, $NavMaintenance))
$Sidebar.Controls.Add((New-Label '数据位置与程序目录分离，可自由移动。' 28 620 165 44 8.5 ([System.Drawing.FontStyle]::Regular) $Color.Muted))

$Main = [System.Windows.Forms.Panel]::new()
$Main.Dock = 'Fill'; $Main.BackColor = $Color.Canvas
$Form.Controls.Add($Main)
$Main.BringToFront()

$Header = [System.Windows.Forms.Panel]::new()
$Header.Location = [System.Drawing.Point]::new(0, 0)
$Header.Size = [System.Drawing.Size]::new(780, 102)
$Header.BackColor = $Color.Canvas
$Main.Controls.Add($Header)
$PageTitle = New-Label '概览' 28 26 390 38 20 ([System.Drawing.FontStyle]::Bold)
$Header.Controls.Add($PageTitle)
$StatusPill = [HermesRoundedPanel]::new()
$StatusPill.Location = [System.Drawing.Point]::new(467, 25)
$StatusPill.Size = [System.Drawing.Size]::new(280, 42)
$StatusPill.BackColor = $Color.White; $StatusPill.BorderColor = $Color.Hairline; $StatusPill.Radius = 18
$StatusDot = [System.Windows.Forms.Panel]::new()
$StatusDot.Location = [System.Drawing.Point]::new(16, 16)
$StatusDot.Size = [System.Drawing.Size]::new(10, 10)
$StatusText = New-Label '正在检查…' 36 10 230 24 9
$StatusPill.Controls.Add($StatusDot); $StatusPill.Controls.Add($StatusText)
$Header.Controls.Add($StatusPill)

$ContentHost = [System.Windows.Forms.Panel]::new()
$ContentHost.Location = [System.Drawing.Point]::new(0, 102)
$ContentHost.Size = [System.Drawing.Size]::new(780, 542)
$ContentHost.BackColor = $Color.Canvas
$Main.Controls.Add($ContentHost)

$Activity = New-Label '就绪' 30 656 710 24 8.5 ([System.Drawing.FontStyle]::Regular) $Color.Muted
$Main.Controls.Add($Activity)

$Pages = @{}
foreach ($name in @('overview','account','files','maintenance')) {
    $page = [System.Windows.Forms.Panel]::new()
    $page.Dock = 'Fill'; $page.BackColor = $Color.Canvas; $page.Visible = $false
    $ContentHost.Controls.Add($page); $Pages[$name] = $page
}

# Overview
$Hero = New-Card $Pages.overview 28 0 719 250
$Hero.BackColor = $Color.Dark; $Hero.BorderColor = $Color.Dark
$Hero.Controls.Add((New-Label '你的 Hermes，随时可用。' 30 30 650 44 24 ([System.Drawing.FontStyle]::Bold) $Color.White))
$Hero.Controls.Add((New-Label '使用 ChatGPT Plus 额度，并透明接入 Windows 上的 v2rayN TUN。' 32 80 650 52 11 ([System.Drawing.FontStyle]::Regular) ([System.Drawing.Color]::FromArgb(204,204,204))))
$StartButton = New-Button '启动并打开' 32 164 150 44 'Primary'
$OpenButton = New-Button '打开聊天' 194 164 130 44 'Dark'
$StopButton = New-Button '停止' 336 164 100 44 'Danger'
$Hero.Controls.AddRange(@($StartButton,$OpenButton,$StopButton))
$Quick = New-Card $Pages.overview 28 270 719 220
Add-CardHeading $Quick '快速操作' '常用入口保持在一屏内，其余设置按用途分组。'
$QTerminal = New-Button '打开 Hermes 终端' 24 104 202 42 'Secondary'
$QLogin = New-Button '登录 ChatGPT Plus' 238 104 202 42 'Secondary'
$QImport = New-Button '导入文件' 452 104 202 42 'Secondary'
$QInstall = New-Button '安装 / 修复' 24 158 202 42 'Secondary'
$QDiagnose = New-Button '运行安全诊断' 238 158 202 42 'Secondary'
$QPassword = New-Button '复制面板密码' 452 158 202 42 'Secondary'
$Quick.Controls.AddRange(@($QTerminal,$QLogin,$QImport,$QInstall,$QDiagnose,$QPassword))

# Account
$AuthCard = New-Card $Pages.account 28 0 719 218
Add-CardHeading $AuthCard 'ChatGPT Plus' '通过 Hermes 内置的 openai-codex 登录，使用订阅提供的模型额度。'
$PlusButton = New-Button '登录 ChatGPT Plus' 24 120 180 42 'Primary'
$AuthStatusButton = New-Button '查看登录状态' 216 120 160 42 'Secondary'
$AuthCard.Controls.AddRange(@($PlusButton,$AuthStatusButton))
$ApiCard = New-Card $Pages.account 28 238 719 224
Add-CardHeading $ApiCard '外部 API' '按需添加搜索、抓取或其他模型服务；仅导入允许的凭据名称。'
$ApiButton = New-Button '添加 API Key' 24 120 160 42 'Primary'
$ApiImportButton = New-Button '从 .env 导入' 196 120 160 42 'Secondary'
$ApiCard.Controls.AddRange(@($ApiButton,$ApiImportButton))

# Files
$WorkspaceCard = New-Card $Pages.files 28 0 719 222
Add-CardHeading $WorkspaceCard '工作空间' '终端运行在隔离容器中；Windows 文件通过明确的导入与导出边界流转。'
$TerminalButton = New-Button '打开 Hermes 终端' 24 122 185 42 'Primary'
$FileImportButton = New-Button '导入文件' 221 122 140 42 'Secondary'
$InboxButton = New-Button '打开导入目录' 373 122 160 42 'Secondary'
$WorkspaceCard.Controls.AddRange(@($TerminalButton,$FileImportButton,$InboxButton))
$ExportCard = New-Card $Pages.files 28 242 719 192
Add-CardHeading $ExportCard '成果导出' '从 /opt/data/outbox 安全导出到 Windows；会拒绝链接和设备文件。'
$ExportButton = New-Button '导出成果' 24 112 150 42 'Primary'
$DataButton = New-Button '打开数据目录' 186 112 160 42 'Secondary'
$ExportCard.Controls.AddRange(@($ExportButton,$DataButton))

# Maintenance
$LifecycleCard = New-Card $Pages.maintenance 28 0 719 204
Add-CardHeading $LifecycleCard '生命周期' '日常操作在后台运行，结果会回到当前窗口。'
$InstallButton = New-Button '安装 / 修复' 24 112 145 42 'Primary'
$UpdateButton = New-Button '安全更新' 181 112 130 42 'Secondary'
$BackupButton = New-Button '备份' 323 112 110 42 'Secondary'
$RestoreButton = New-Button '恢复' 445 112 110 42 'Danger'
$LifecycleCard.Controls.AddRange(@($InstallButton,$UpdateButton,$BackupButton,$RestoreButton))
$SecurityCard = New-Card $Pages.maintenance 28 224 719 238
Add-CardHeading $SecurityCard '诊断与访问' '查看网络隔离、运行日志、面板凭据和便携入口。'
$DiagnoseButton = New-Button '网络 / 安全诊断' 24 112 175 42 'Primary'
$LogsButton = New-Button '查看日志' 211 112 130 42 'Secondary'
$PasswordButton = New-Button '复制面板密码' 353 112 160 42 'Secondary'
$ShortcutButton = New-Button '创建桌面快捷方式' 24 166 188 42 'Secondary'
$OpenDataButton = New-Button '打开数据目录' 224 166 160 42 'Secondary'
$SecurityCard.Controls.AddRange(@($DiagnoseButton,$LogsButton,$PasswordButton,$ShortcutButton,$OpenDataButton))

function Import-Files {
    try {
        [System.IO.Directory]::CreateDirectory($InboxDir) | Out-Null
        $picker = [System.Windows.Forms.OpenFileDialog]::new()
        $picker.Title = '选择要交给 Hermes 的文件'
        $picker.Multiselect = $true; $picker.Filter = '所有文件 (*.*)|*.*'
        if ($picker.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            foreach ($source in $picker.FileNames) {
                [System.IO.File]::Copy($source, (Join-Path $InboxDir ([System.IO.Path]::GetFileName($source))), $true)
            }
            Set-Activity "已导入 $($picker.FileNames.Count) 个文件。" $Color.Green
        }
    }
    catch { Show-Error $_.Exception.Message }
}

function Import-ApiEnv {
    $picker = [System.Windows.Forms.OpenFileDialog]::new()
    $picker.Title = '选择要导入的 .env 文件'
    $picker.Filter = '环境文件 (*.env)|*.env|文本文件 (*.txt)|*.txt|所有文件 (*.*)|*.*'
    if ($picker.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        Start-CliTask 'api-import' @('-Path',$picker.FileName) '正在导入 API 凭据'
    }
}

function Copy-DashboardPassword {
    try {
        if (-not (Test-Path -LiteralPath $DashboardCredentialFile)) {
            [System.Windows.Forms.MessageBox]::Show('尚未生成面板密码，请先安装。', 'Hermes v2') | Out-Null
            return
        }
        $credential = [System.IO.File]::ReadAllText($DashboardCredentialFile, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        [System.Windows.Forms.Clipboard]::SetText("Username: $($credential.username)`r`nPassword: $($credential.password)")
        Set-Activity '面板用户名和密码已复制到剪贴板。' $Color.Green
    }
    catch { Show-Error $_.Exception.Message }
}

function Restore-Backup {
    $picker = [System.Windows.Forms.OpenFileDialog]::new()
    $picker.Title = '选择 Hermes 备份'
    if (Test-Path -LiteralPath $BackupDir) { $picker.InitialDirectory = $BackupDir }
    $picker.Filter = 'Hermes 备份 (*.tar.gz)|*.tar.gz'
    if ($picker.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $answer = [System.Windows.Forms.MessageBox]::Show(
            '恢复会替换当前 Hermes 状态，并自动建立恢复前备份。继续吗？', 'Hermes v2',
            [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Warning)
        if ($answer -eq [System.Windows.Forms.DialogResult]::Yes) {
            Start-CliTask 'restore' @('-Path',$picker.FileName,'-Force') '正在恢复备份'
        }
    }
}

function Show-Page([string]$Name, [string]$Title) {
    foreach ($key in $Pages.Keys) { $Pages[$key].Visible = ($key -eq $Name) }
    foreach ($button in @($NavOverview,$NavAccount,$NavFiles,$NavMaintenance)) {
        $button.BackColor = $Color.Canvas; $button.ForeColor = $Color.Ink
    }
    $selected = switch ($Name) {
        'overview' { $NavOverview } 'account' { $NavAccount }
        'files' { $NavFiles } default { $NavMaintenance }
    }
    $selected.BackColor = $Color.White; $selected.ForeColor = $Color.Blue
    $PageTitle.Text = $Title
    $Pages[$Name].BringToFront()
}

$NavOverview.Add_Click({ Show-Page 'overview' '概览' })
$NavAccount.Add_Click({ Show-Page 'account' '账户与模型' })
$NavFiles.Add_Click({ Show-Page 'files' '文件与终端' })
$NavMaintenance.Add_Click({ Show-Page 'maintenance' '维护与安全' })

$StartAction = { Start-CliTask 'start' @('-Open') '正在启动 Hermes' }
$OpenAction = {
    Refresh-DashboardLocation
    Start-Process $DashboardUrl
}
$StopAction = { Start-CliTask 'stop' -Title '正在停止 Hermes' }
$TerminalAction = { Start-CliConsole 'terminal' }
$LoginAction = { Start-CliConsole 'login-plus' }
$ImportAction = { Import-Files }
$InstallAction = { Start-CliTask 'init' -Title '正在安装 / 修复' }
$DiagnoseAction = { Start-CliTask 'diagnose' -Title '正在运行安全诊断' -ShowOutput }
$PasswordAction = { Copy-DashboardPassword }

$StartButton.Add_Click($StartAction); $OpenButton.Add_Click($OpenAction); $StopButton.Add_Click($StopAction)
$QTerminal.Add_Click($TerminalAction); $QLogin.Add_Click($LoginAction); $QImport.Add_Click($ImportAction)
$QInstall.Add_Click($InstallAction); $QDiagnose.Add_Click($DiagnoseAction); $QPassword.Add_Click($PasswordAction)
$PlusButton.Add_Click($LoginAction)
$AuthStatusButton.Add_Click({ Start-CliTask 'auth-status' -Title '正在检查登录状态' -ShowOutput })
$ApiButton.Add_Click({ Show-ApiDialog })
$ApiImportButton.Add_Click({ Import-ApiEnv })
$TerminalButton.Add_Click($TerminalAction); $FileImportButton.Add_Click($ImportAction)
$InboxButton.Add_Click({ Start-CliTask 'inbox' -Title '正在打开导入目录' })
$ExportButton.Add_Click({ Start-CliTask 'export' -Title '正在导出成果' })
$DataButton.Add_Click({ Start-CliTask 'data' -Title '正在打开数据目录' })
$InstallButton.Add_Click($InstallAction)
$UpdateButton.Add_Click({ Start-CliTask 'update' -Title '正在安全更新' -ShowOutput })
$BackupButton.Add_Click({ Start-CliTask 'backup' -Title '正在备份' })
$RestoreButton.Add_Click({ Restore-Backup })
$DiagnoseButton.Add_Click($DiagnoseAction)
$LogsButton.Add_Click({ Start-CliTask 'logs' -Title '正在读取日志' -ShowOutput })
$PasswordButton.Add_Click($PasswordAction)
$ShortcutButton.Add_Click({ Start-CliTask 'shortcut' -Title '正在创建桌面快捷方式' })
$OpenDataButton.Add_Click({ Start-CliTask 'data' -Title '正在打开数据目录' })

$TaskTimer = [System.Windows.Forms.Timer]::new()
$TaskTimer.Interval = 350
$TaskTimer.Add_Tick({
    if (-not $script:CurrentTask -or -not $script:CurrentTask.HasExited) { return }
    $TaskTimer.Stop()
    $Form.UseWaitCursor = $false
    $script:CurrentTask.Refresh()
    $stdout = if (Test-Path -LiteralPath $script:TaskOut) { [System.IO.File]::ReadAllText($script:TaskOut) } else { '' }
    $stderr = if (Test-Path -LiteralPath $script:TaskErr) { [System.IO.File]::ReadAllText($script:TaskErr) } else { '' }
    $combined = (($stdout.Trim(), $stderr.Trim() | Where-Object { $_ }) -join "`r`n`r`n").Trim()
    $explicitGuiSuccess = $stdout -match '(?m)^\[GUI-SUCCESS\]\s*$'
    $legacySemanticSuccess = (
        $script:TaskCommand -in @('start', 'restart', 'update') -and
        $stdout -match '\[OK\] Hermes v2 is ready at http://127\.0\.0\.1:\d+'
    ) -or (
        $script:TaskCommand -eq 'stop' -and
        $stdout -match '\[OK\] Hermes v2 (?:stopped|is not installed or is already stopped)\.'
    )
    if ($script:CurrentTask.ExitCode -eq 0 -or $explicitGuiSuccess -or $legacySemanticSuccess) {
        $displayOutput = ($combined -replace '(?m)^\[GUI-SUCCESS\]\s*(?:\r?\n)?', '').Trim()
        if ($stdout -match 'Diagnostics completed with \d+ warning') {
            Set-Activity "$($script:TaskTitle)完成，但网络诊断有提示。" $Color.Orange
        }
        elseif ($script:TaskCommand -eq 'stop') {
            Set-Activity 'Hermes 已停止；数据已保留。' $Color.Green
        }
        else {
            Set-Activity "$($script:TaskTitle)完成。" $Color.Green
        }
        if ($script:TaskShowOutput) { Show-Output $script:TaskTitle $displayOutput }
    }
    else {
        Set-Activity "$($script:TaskTitle)失败。" $Color.Danger
        Show-Error $(if ($combined) { $combined } else { '操作失败，未返回详细信息。' })
    }
    $script:CurrentTask.Dispose()
    $script:CurrentTask = $null
    Refresh-DashboardLocation
    Refresh-Status
})

$Form.Add_Shown({
    Show-Page 'overview' '概览'
    Refresh-Status
})
$Form.Add_FormClosing({
    if ($script:CurrentTask -and -not $script:CurrentTask.HasExited) {
        $answer = [System.Windows.Forms.MessageBox]::Show(
            '后台操作仍在进行。关闭窗口不会终止该操作，确定关闭吗？', 'Hermes v2',
            [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Question)
        if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) { $_.Cancel = $true }
    }
})

[void]$Form.ShowDialog()
