[CmdletBinding()]
param(
    [switch]$ValidateOnly,
    [switch]$ValidateHandlersOnly,
    [switch]$ValidateNetworkView
)

$ErrorActionPreference = "Stop"
$rootPath = Split-Path -Parent $PSScriptRoot
$taskPath = Join-Path $PSScriptRoot "PanelTask.ps1"
$modulePath = Join-Path $PSScriptRoot "Kafdino.psm1"
Import-Module $modulePath -Force -DisableNameChecking

. (Join-Path $PSScriptRoot "SubscriptionDownload.ps1")

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Windows.Forms

if (-not ("Kafdino.Panel.ShellIdentity" -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

namespace Kafdino.Panel {
    public static class ShellIdentity {
        private const uint WmSetIcon = 0x0080;

        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        private static extern int SetCurrentProcessExplicitAppUserModelID(string appID);

        [DllImport("user32.dll", CharSet = CharSet.Auto)]
        private static extern IntPtr SendMessage(IntPtr windowHandle, uint message, IntPtr parameter, IntPtr value);

        public static bool SetCurrentProcessAppUserModelId(string appID) {
            return SetCurrentProcessExplicitAppUserModelID(appID) == 0;
        }

        public static void ApplyWindowIcons(IntPtr windowHandle, IntPtr smallIcon, IntPtr largeIcon) {
            SendMessage(windowHandle, WmSetIcon, IntPtr.Zero, smallIcon);
            SendMessage(windowHandle, WmSetIcon, new IntPtr(1), largeIcon);
        }
    }
}
"@
}

# A PowerShell-hosted WPF window otherwise inherits powershell.exe's taskbar
# grouping identity even when Window.Icon is set.
$panelTaskbarIdentityApplied = $false
try {
    $panelTaskbarIdentityApplied = [Kafdino.Panel.ShellIdentity]::SetCurrentProcessAppUserModelId(
        "Kafdino.Sandbox.v2.ControlPanel"
    )
} catch {}

if (-not ("Kafdino.Panel.CapturedProcess" -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Diagnostics;
using System.Text;

namespace Kafdino.Panel {
    public sealed class CapturedProcess : IDisposable {
        private readonly object gate = new object();
        private readonly StringBuilder output = new StringBuilder();
        public Process Process { get; private set; }

        public static CapturedProcess Start(string fileName, string arguments, string workingDirectory, string input) {
            var capture = new CapturedProcess();
            var startInfo = new ProcessStartInfo {
                FileName = fileName,
                Arguments = arguments,
                WorkingDirectory = workingDirectory,
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                RedirectStandardInput = input != null,
                StandardOutputEncoding = Encoding.UTF8,
                StandardErrorEncoding = Encoding.UTF8
            };
            capture.Process = new Process { StartInfo = startInfo };
            capture.Process.OutputDataReceived += delegate(object sender, DataReceivedEventArgs args) {
                if (args.Data != null) capture.Append(args.Data);
            };
            capture.Process.ErrorDataReceived += delegate(object sender, DataReceivedEventArgs args) {
                if (args.Data != null) capture.Append(args.Data);
            };
            capture.Process.Start();
            capture.Process.BeginOutputReadLine();
            capture.Process.BeginErrorReadLine();
            if (input != null) {
                capture.Process.StandardInput.Write(input);
                capture.Process.StandardInput.Close();
            }
            return capture;
        }

        private void Append(string line) {
            lock (gate) output.AppendLine(line);
        }

        public bool IsComplete {
            get { return Process != null && Process.HasExited; }
        }

        public int Finish() {
            Process.WaitForExit();
            return Process.ExitCode;
        }

        public string ReadOutput() {
            lock (gate) return output.ToString();
        }

        public void Dispose() {
            if (Process != null) Process.Dispose();
        }
    }
}
"@
}

[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        x:Name="Window"
        Title="Kafdino 控制面板"
        Width="1180" Height="780" MinWidth="820" MinHeight="540"
        WindowStartupLocation="CenterScreen"
        Background="#F6F7F3"
        FontFamily="Microsoft YaHei UI, Segoe UI"
        FontSize="14"
        TextOptions.TextFormattingMode="Display">
  <Window.Resources>
    <SolidColorBrush x:Key="CanvasBrush" Color="#F6F7F3" />
    <SolidColorBrush x:Key="SurfaceBrush" Color="#FCFDFB" />
    <SolidColorBrush x:Key="RaisedBrush" Color="#FFFFFF" />
    <SolidColorBrush x:Key="SunkenBrush" Color="#EBF0EF" />
    <SolidColorBrush x:Key="SelectedBrush" Color="#E3EDF0" />
    <SolidColorBrush x:Key="InkBrush" Color="#142A38" />
    <SolidColorBrush x:Key="SecondaryInkBrush" Color="#425D68" />
    <SolidColorBrush x:Key="MutedInkBrush" Color="#60747B" />
    <SolidColorBrush x:Key="SeaBrush" Color="#17465F" />
    <SolidColorBrush x:Key="SeaHoverBrush" Color="#0F3A51" />
    <SolidColorBrush x:Key="SeaSoftBrush" Color="#DCE9EC" />
    <SolidColorBrush x:Key="PersimmonBrush" Color="#C2552C" />
    <SolidColorBrush x:Key="PersimmonSoftBrush" Color="#F3D8CA" />
    <SolidColorBrush x:Key="BorderBrush" Color="#D5DEDD" />
    <SolidColorBrush x:Key="StrongBorderBrush" Color="#AABBBB" />
    <SolidColorBrush x:Key="DividerBrush" Color="#E2E8E6" />
    <SolidColorBrush x:Key="SuccessBrush" Color="#2F7258" />
    <SolidColorBrush x:Key="WarningBrush" Color="#A96518" />
    <SolidColorBrush x:Key="DangerBrush" Color="#A9433D" />
    <SolidColorBrush x:Key="InfoBrush" Color="#2D6885" />

    <Style TargetType="TextBlock">
      <Setter Property="Foreground" Value="{StaticResource InkBrush}" />
      <Setter Property="TextWrapping" Value="Wrap" />
    </Style>

    <Style x:Key="PageTitle" TargetType="TextBlock">
      <Setter Property="FontSize" Value="30" />
      <Setter Property="FontWeight" Value="SemiBold" />
    </Style>

    <Style x:Key="SectionTitle" TargetType="TextBlock">
      <Setter Property="FontSize" Value="18" />
      <Setter Property="FontWeight" Value="SemiBold" />
    </Style>

    <Style x:Key="Eyebrow" TargetType="TextBlock">
      <Setter Property="FontSize" Value="12" />
      <Setter Property="FontWeight" Value="SemiBold" />
      <Setter Property="Foreground" Value="{StaticResource MutedInkBrush}" />
    </Style>

    <Style x:Key="BaseButton" TargetType="Button">
      <Setter Property="MinHeight" Value="42" />
      <Setter Property="Padding" Value="16,9" />
      <Setter Property="FontWeight" Value="SemiBold" />
      <Setter Property="Cursor" Value="Hand" />
      <Setter Property="BorderThickness" Value="1" />
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="ButtonBorder"
                    Background="{TemplateBinding Background}"
                    BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="{TemplateBinding BorderThickness}"
                    CornerRadius="8"
                    Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center" />
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="ButtonBorder" Property="Opacity" Value="0.9" />
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="ButtonBorder" Property="RenderTransform">
                  <Setter.Value><ScaleTransform ScaleX="0.985" ScaleY="0.985" /></Setter.Value>
                </Setter>
                <Setter TargetName="ButtonBorder" Property="RenderTransformOrigin" Value="0.5,0.5" />
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="ButtonBorder" Property="BorderBrush" Value="{StaticResource PersimmonBrush}" />
                <Setter TargetName="ButtonBorder" Property="BorderThickness" Value="2" />
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="ButtonBorder" Property="Opacity" Value="0.5" />
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="PrimaryButton" TargetType="Button" BasedOn="{StaticResource BaseButton}">
      <Setter Property="Background" Value="{StaticResource SeaBrush}" />
      <Setter Property="Foreground" Value="White" />
      <Setter Property="BorderBrush" Value="{StaticResource SeaBrush}" />
    </Style>

    <Style x:Key="SecondaryButton" TargetType="Button" BasedOn="{StaticResource BaseButton}">
      <Setter Property="Background" Value="{StaticResource RaisedBrush}" />
      <Setter Property="Foreground" Value="{StaticResource SeaBrush}" />
      <Setter Property="BorderBrush" Value="{StaticResource BorderBrush}" />
    </Style>

    <Style x:Key="GhostButton" TargetType="Button" BasedOn="{StaticResource BaseButton}">
      <Setter Property="Background" Value="Transparent" />
      <Setter Property="Foreground" Value="{StaticResource SeaBrush}" />
      <Setter Property="BorderBrush" Value="Transparent" />
    </Style>

    <Style x:Key="DangerButton" TargetType="Button" BasedOn="{StaticResource BaseButton}">
      <Setter Property="Background" Value="{StaticResource RaisedBrush}" />
      <Setter Property="Foreground" Value="{StaticResource DangerBrush}" />
      <Setter Property="BorderBrush" Value="#DDBAB6" />
    </Style>

    <Style x:Key="NavItem" TargetType="RadioButton">
      <Setter Property="Height" Value="46" />
      <Setter Property="Margin" Value="0,2" />
      <Setter Property="Foreground" Value="{StaticResource SecondaryInkBrush}" />
      <Setter Property="FontWeight" Value="SemiBold" />
      <Setter Property="Cursor" Value="Hand" />
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="RadioButton">
            <Border x:Name="NavBorder" Background="Transparent" CornerRadius="8" Padding="14,0">
              <Grid>
                <Grid.ColumnDefinitions>
                  <ColumnDefinition Width="4" />
                  <ColumnDefinition Width="*" />
                </Grid.ColumnDefinitions>
                <Border x:Name="NavEdge" Width="3" Height="22" CornerRadius="2" Background="Transparent" />
                <ContentPresenter Grid.Column="1" Margin="12,0,0,0" VerticalAlignment="Center" />
              </Grid>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="NavBorder" Property="Background" Value="#F1F5F3" />
              </Trigger>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="NavBorder" Property="Background" Value="{StaticResource SelectedBrush}" />
                <Setter TargetName="NavEdge" Property="Background" Value="{StaticResource SeaBrush}" />
                <Setter Property="Foreground" Value="{StaticResource SeaBrush}" />
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="NavBorder" Property="BorderBrush" Value="{StaticResource PersimmonBrush}" />
                <Setter TargetName="NavBorder" Property="BorderThickness" Value="2" />
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="{StaticResource SurfaceBrush}" />
      <Setter Property="BorderBrush" Value="{StaticResource BorderBrush}" />
      <Setter Property="BorderThickness" Value="1" />
      <Setter Property="CornerRadius" Value="12" />
    </Style>

    <Style x:Key="CardActionButton" TargetType="Button">
      <Setter Property="Background" Value="{StaticResource SurfaceBrush}" />
      <Setter Property="BorderBrush" Value="{StaticResource BorderBrush}" />
      <Setter Property="BorderThickness" Value="1" />
      <Setter Property="Padding" Value="18" />
      <Setter Property="HorizontalContentAlignment" Value="Stretch" />
      <Setter Property="VerticalContentAlignment" Value="Stretch" />
      <Setter Property="Cursor" Value="Hand" />
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="CardBorder"
                    Background="{TemplateBinding Background}"
                    BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="{TemplateBinding BorderThickness}"
                    CornerRadius="12"
                    Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}"
                                VerticalAlignment="{TemplateBinding VerticalContentAlignment}" />
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="CardBorder" Property="Background" Value="#F8FBF9" />
                <Setter TargetName="CardBorder" Property="BorderBrush" Value="{StaticResource StrongBorderBrush}" />
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="CardBorder" Property="Background" Value="{StaticResource SunkenBrush}" />
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="CardBorder" Property="BorderBrush" Value="{StaticResource PersimmonBrush}" />
                <Setter TargetName="CardBorder" Property="BorderThickness" Value="2" />
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="CardBorder" Property="Opacity" Value="0.55" />
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="TextBox">
      <Setter Property="MinHeight" Value="42" />
      <Setter Property="Padding" Value="11,8" />
      <Setter Property="Background" Value="{StaticResource RaisedBrush}" />
      <Setter Property="BorderBrush" Value="{StaticResource BorderBrush}" />
      <Setter Property="BorderThickness" Value="1" />
      <Setter Property="VerticalContentAlignment" Value="Center" />
    </Style>

    <Style TargetType="PasswordBox">
      <Setter Property="MinHeight" Value="42" />
      <Setter Property="Padding" Value="11,8" />
      <Setter Property="Background" Value="{StaticResource RaisedBrush}" />
      <Setter Property="BorderBrush" Value="{StaticResource BorderBrush}" />
      <Setter Property="BorderThickness" Value="1" />
    </Style>

    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="{StaticResource InkBrush}" />
      <Setter Property="Margin" Value="0,4" />
    </Style>

    <Style TargetType="DataGrid">
      <Setter Property="Background" Value="Transparent" />
      <Setter Property="BorderThickness" Value="0" />
      <Setter Property="GridLinesVisibility" Value="Horizontal" />
      <Setter Property="HorizontalGridLinesBrush" Value="{StaticResource DividerBrush}" />
      <Setter Property="RowBackground" Value="Transparent" />
      <Setter Property="AlternatingRowBackground" Value="#F8FAF8" />
      <Setter Property="HeadersVisibility" Value="Column" />
      <Setter Property="ColumnHeaderHeight" Value="40" />
      <Setter Property="RowHeight" Value="44" />
      <Setter Property="SelectionMode" Value="Single" />
      <Setter Property="SelectionUnit" Value="FullRow" />
      <Setter Property="AutoGenerateColumns" Value="False" />
      <Setter Property="IsReadOnly" Value="True" />
    </Style>

    <Style x:Key="NodeListItem" TargetType="ListBoxItem">
      <Setter Property="HorizontalContentAlignment" Value="Stretch" />
      <Setter Property="Background" Value="Transparent" />
      <Setter Property="BorderBrush" Value="Transparent" />
      <Setter Property="BorderThickness" Value="3,0,0,0" />
      <Setter Property="Padding" Value="0" />
      <Setter Property="Focusable" Value="True" />
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ListBoxItem">
            <Border x:Name="NodeRow"
                    Background="{TemplateBinding Background}"
                    BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="{TemplateBinding BorderThickness}"
                    CornerRadius="7">
              <ContentPresenter />
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="NodeRow" Property="Background" Value="#F1F5F3" />
              </Trigger>
              <Trigger Property="IsSelected" Value="True">
                <Setter TargetName="NodeRow" Property="Background" Value="{StaticResource SelectedBrush}" />
                <Setter TargetName="NodeRow" Property="BorderBrush" Value="{StaticResource SeaBrush}" />
              </Trigger>
              <Trigger Property="IsKeyboardFocusWithin" Value="True">
                <Setter TargetName="NodeRow" Property="BorderBrush" Value="{StaticResource PersimmonBrush}" />
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>

  <Grid>
    <Grid.ColumnDefinitions>
      <ColumnDefinition Width="226" />
      <ColumnDefinition Width="*" />
    </Grid.ColumnDefinitions>

    <Border Grid.Column="0" Background="{StaticResource SurfaceBrush}" BorderBrush="{StaticResource DividerBrush}" BorderThickness="0,0,1,0">
      <Grid Margin="22,26,18,20">
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto" />
          <RowDefinition Height="44" />
          <RowDefinition Height="*" />
          <RowDefinition Height="Auto" />
        </Grid.RowDefinitions>
        <Grid>
          <Grid.ColumnDefinitions><ColumnDefinition Width="42" /><ColumnDefinition Width="*" /></Grid.ColumnDefinitions>
          <Border Width="38" Height="38" CornerRadius="10" Background="{StaticResource SeaBrush}">
            <Grid>
              <Path Data="M8,21 C12,10 22,29 30,14" Stroke="#F8FAF7" StrokeThickness="2.4" StrokeStartLineCap="Round" StrokeEndLineCap="Round" />
              <Ellipse Width="5" Height="5" Fill="#E37A46" HorizontalAlignment="Right" VerticalAlignment="Top" Margin="0,8,8,0" />
            </Grid>
          </Border>
          <StackPanel Grid.Column="1" Margin="10,0,0,0" VerticalAlignment="Center">
            <TextBlock Text="Kafdino" FontSize="18" FontWeight="SemiBold" />
            <TextBlock Text="控制面板" FontSize="12" Foreground="{StaticResource MutedInkBrush}" />
          </StackPanel>
        </Grid>

        <StackPanel Grid.Row="2">
          <TextBlock Text="工作区" Style="{StaticResource Eyebrow}" Margin="14,0,0,8" />
          <RadioButton x:Name="NavOverview" Content="总览" GroupName="Navigation" Style="{StaticResource NavItem}" IsChecked="True" />
          <RadioButton x:Name="NavSetup" Content="环境设置" GroupName="Navigation" Style="{StaticResource NavItem}" />
          <RadioButton x:Name="NavNetwork" Content="网络配置" GroupName="Navigation" Style="{StaticResource NavItem}" />
          <RadioButton x:Name="NavMaintenance" Content="检查与维护" GroupName="Navigation" Style="{StaticResource NavItem}" />
        </StackPanel>

        <StackPanel Grid.Row="3">
          <Border Background="{StaticResource SunkenBrush}" CornerRadius="8" Padding="12,10" Margin="0,0,0,12">
            <StackPanel>
              <TextBlock x:Name="SidebarState" Text="正在读取状态" FontWeight="SemiBold" FontSize="13" />
              <TextBlock x:Name="SidebarDetail" Text="请稍候…" Foreground="{StaticResource MutedInkBrush}" FontSize="11" Margin="0,3,0,0" />
            </StackPanel>
          </Border>
          <TextBlock Text="Still Current · functional" Foreground="{StaticResource MutedInkBrush}" FontSize="10" HorizontalAlignment="Center" />
        </StackPanel>
      </Grid>
    </Border>

    <Grid Grid.Column="1">
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto" />
        <RowDefinition Height="*" />
      </Grid.RowDefinitions>

      <Border x:Name="BusyBar" Grid.Row="0" Background="{StaticResource SeaSoftBrush}" BorderBrush="#BCD2D8" BorderThickness="0,0,0,1" Visibility="Collapsed">
        <Grid Margin="34,10">
          <Grid.ColumnDefinitions><ColumnDefinition Width="Auto" /><ColumnDefinition Width="*" /></Grid.ColumnDefinitions>
          <ProgressBar Width="66" Height="4" IsIndeterminate="True" Foreground="{StaticResource SeaBrush}" />
          <TextBlock x:Name="BusyText" Grid.Column="1" Text="正在处理…" Margin="14,0,0,0" Foreground="{StaticResource SeaBrush}" FontWeight="SemiBold" />
        </Grid>
      </Border>

      <Grid Grid.Row="1">
        <Grid x:Name="PageOverview" Margin="38,30,38,34">
          <Grid.RowDefinitions><RowDefinition Height="Auto" /><RowDefinition Height="*" /></Grid.RowDefinitions>
          <Grid>
            <Grid.ColumnDefinitions><ColumnDefinition Width="*" /><ColumnDefinition Width="Auto" /></Grid.ColumnDefinitions>
            <StackPanel>
              <TextBlock Text="工作区总览" Style="{StaticResource PageTitle}" />
              <TextBlock Text="一眼看清环境状态，从这里开始日常使用。" Foreground="{StaticResource SecondaryInkBrush}" Margin="0,6,0,0" />
            </StackPanel>
            <Button x:Name="RefreshButton" Grid.Column="1" Content="刷新状态" Style="{StaticResource SecondaryButton}" VerticalAlignment="Top" />
          </Grid>

          <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto" Focusable="False" FocusVisualStyle="{x:Null}" Margin="0,24,0,0">
            <StackPanel>
              <Border CornerRadius="14" BorderBrush="#C9D7D6" BorderThickness="1" Padding="28">
                <Border.Background>
                  <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
                    <GradientStop Color="#FCFDFB" Offset="0" />
                    <GradientStop Color="#E7F0F0" Offset="1" />
                  </LinearGradientBrush>
                </Border.Background>
                <Grid>
                  <Grid.ColumnDefinitions><ColumnDefinition Width="*" /><ColumnDefinition Width="270" /></Grid.ColumnDefinitions>
                  <StackPanel VerticalAlignment="Center" Margin="0,0,34,0">
                    <TextBlock x:Name="StateEyebrow" Text="正在确认环境" Style="{StaticResource Eyebrow}" />
                    <TextBlock x:Name="StateHeadline" Text="稍候，我们正在读取当前状态" FontSize="26" FontWeight="SemiBold" Margin="0,9,0,0" />
                    <TextBlock x:Name="StateCopy" Text="面板会把初始化、Docker 和容器状态汇总在这里。" Foreground="{StaticResource SecondaryInkBrush}" FontSize="15" LineHeight="24" Margin="0,10,0,20" MaxWidth="560" HorizontalAlignment="Left" />
                    <Border x:Name="LaunchProgressPanel" Visibility="Collapsed" Background="#F8FBF9" BorderBrush="#BCD2D8" BorderThickness="1" CornerRadius="9" Padding="14,12" Margin="0,0,0,18" MaxWidth="620" HorizontalAlignment="Stretch">
                      <Grid>
                        <Grid.RowDefinitions><RowDefinition Height="Auto" /><RowDefinition Height="Auto" /><RowDefinition Height="Auto" /></Grid.RowDefinitions>
                        <Grid>
                          <Grid.ColumnDefinitions><ColumnDefinition Width="*" /><ColumnDefinition Width="Auto" /></Grid.ColumnDefinitions>
                          <TextBlock x:Name="LaunchProgressTitle" Text="正在准备工作区" FontWeight="SemiBold" Foreground="{StaticResource SeaBrush}" />
                          <TextBlock x:Name="LaunchProgressElapsed" Grid.Column="1" Text="已等待 00:00" Foreground="{StaticResource MutedInkBrush}" FontSize="12" Margin="16,0,0,0" />
                        </Grid>
                        <ProgressBar x:Name="LaunchProgressBar" Grid.Row="1" Height="5" IsIndeterminate="True" Foreground="{StaticResource SeaBrush}" Background="{StaticResource SunkenBrush}" Margin="0,10,0,9" />
                        <TextBlock x:Name="LaunchProgressDetail" Grid.Row="2" Text="首次构建期间请保持 VS Code 与 Docker Desktop 运行。" Foreground="{StaticResource SecondaryInkBrush}" FontSize="12" TextWrapping="Wrap" />
                      </Grid>
                    </Border>
                    <StackPanel Orientation="Horizontal">
                      <Button x:Name="PrimaryAction" Content="正在读取…" Style="{StaticResource PrimaryButton}" MinWidth="138" />
                      <Button x:Name="OverviewDoctorButton" Content="运行检查" Style="{StaticResource SecondaryButton}" Margin="10,0,0,0" />
                    </StackPanel>
                  </StackPanel>
                  <Border Grid.Column="1" Background="#F8FBF9" BorderBrush="{StaticResource DividerBrush}" BorderThickness="1" CornerRadius="10" Padding="18">
                    <StackPanel>
                      <TextBlock Text="环境状态" Style="{StaticResource Eyebrow}" Margin="0,0,0,10" />
                      <Grid Margin="0,5"><Grid.ColumnDefinitions><ColumnDefinition /><ColumnDefinition Width="Auto" /></Grid.ColumnDefinitions><TextBlock Text="项目初始化" /><TextBlock x:Name="InitState" Grid.Column="1" Text="读取中" FontWeight="SemiBold" /></Grid>
                      <Separator Background="{StaticResource DividerBrush}" Margin="0,7" />
                      <Grid Margin="0,5"><Grid.ColumnDefinitions><ColumnDefinition /><ColumnDefinition Width="Auto" /></Grid.ColumnDefinitions><TextBlock Text="Docker Desktop" /><TextBlock x:Name="DockerState" Grid.Column="1" Text="读取中" FontWeight="SemiBold" /></Grid>
                      <Separator Background="{StaticResource DividerBrush}" Margin="0,7" />
                      <Grid Margin="0,5"><Grid.ColumnDefinitions><ColumnDefinition /><ColumnDefinition Width="Auto" /></Grid.ColumnDefinitions><TextBlock Text="工作区容器" /><TextBlock x:Name="ContainerState" Grid.Column="1" Text="读取中" FontWeight="SemiBold" /></Grid>
                      <Separator Background="{StaticResource DividerBrush}" Margin="0,7" />
                      <Grid Margin="0,5"><Grid.ColumnDefinitions><ColumnDefinition /><ColumnDefinition Width="Auto" /></Grid.ColumnDefinitions><TextBlock Text="运行档位" /><TextBlock x:Name="PowerModeState" Grid.Column="1" Text="性能" FontWeight="SemiBold" /></Grid>
                    </StackPanel>
                  </Border>
                </Grid>
              </Border>

              <Grid Margin="0,20,0,0">
                <Grid.ColumnDefinitions><ColumnDefinition /><ColumnDefinition /><ColumnDefinition /></Grid.ColumnDefinitions>
                <Border Grid.Column="0" Style="{StaticResource Card}" Padding="18" Margin="0,0,8,0">
                  <StackPanel><TextBlock Text="网络模式" Style="{StaticResource Eyebrow}" /><TextBlock x:Name="OverviewNetworkValue" Text="尚不可用" FontSize="18" FontWeight="SemiBold" Margin="0,8,0,2" /><TextBlock x:Name="OverviewNetworkDetail" Text="启动容器后显示" Foreground="{StaticResource MutedInkBrush}" FontSize="12" /></StackPanel>
                </Border>
                <Button x:Name="OverviewDoctorCard" Grid.Column="1" Style="{StaticResource CardActionButton}" Margin="8,0" ToolTip="查看检查详情">
                  <StackPanel>
                    <Grid>
                      <Grid.ColumnDefinitions><ColumnDefinition /><ColumnDefinition Width="Auto" /></Grid.ColumnDefinitions>
                      <TextBlock Text="最近检查" Style="{StaticResource Eyebrow}" />
                      <TextBlock Grid.Column="1" Text="查看 →" Foreground="{StaticResource SeaBrush}" FontSize="12" FontWeight="SemiBold" />
                    </Grid>
                    <TextBlock x:Name="OverviewDoctorValue" Text="尚未检查" FontSize="18" FontWeight="SemiBold" Margin="0,8,0,2" />
                    <TextBlock x:Name="OverviewDoctorDetail" Text="点击查看并运行检查" Foreground="{StaticResource MutedInkBrush}" FontSize="12" TextTrimming="CharacterEllipsis" />
                  </StackPanel>
                </Button>
                <Border Grid.Column="2" Style="{StaticResource Card}" Padding="18" Margin="8,0,0,0">
                  <StackPanel><TextBlock Text="最近备份" Style="{StaticResource Eyebrow}" /><TextBlock x:Name="OverviewBackupValue" Text="尚无备份" FontSize="18" FontWeight="SemiBold" Margin="0,8,0,2" /><TextBlock x:Name="OverviewBackupDetail" Text="工作稳定后建议备份" Foreground="{StaticResource MutedInkBrush}" FontSize="12" TextTrimming="CharacterEllipsis" /></StackPanel>
                </Border>
              </Grid>

              <TextBlock Text="常用操作" Style="{StaticResource SectionTitle}" Margin="0,28,0,12" />
              <Border Style="{StaticResource Card}" Padding="20,8">
                <Grid>
                  <Grid.ColumnDefinitions><ColumnDefinition /><ColumnDefinition Width="Auto" /><ColumnDefinition /><ColumnDefinition Width="Auto" /><ColumnDefinition /></Grid.ColumnDefinitions>
                  <Button x:Name="OverviewSetupButton" Grid.Column="0" Content="调整环境设置" Style="{StaticResource GhostButton}" />
                  <Separator Grid.Column="1" Width="1" Background="{StaticResource DividerBrush}" Margin="12,8" />
                  <Button x:Name="OverviewNetworkButton" Grid.Column="2" Content="管理网络配置" Style="{StaticResource GhostButton}" />
                  <Separator Grid.Column="3" Width="1" Background="{StaticResource DividerBrush}" Margin="12,8" />
                  <Button x:Name="OverviewBackupButton" Grid.Column="4" Content="立即创建备份" Style="{StaticResource GhostButton}" />
                </Grid>
              </Border>
            </StackPanel>
          </ScrollViewer>
        </Grid>

        <Grid x:Name="PageSetup" Margin="38,30,38,34" Visibility="Collapsed">
          <Grid.RowDefinitions><RowDefinition Height="Auto" /><RowDefinition Height="*" /></Grid.RowDefinitions>
          <StackPanel>
            <TextBlock Text="环境设置" Style="{StaticResource PageTitle}" />
            <TextBlock Text="选择适合你的工具组合与下载源。保存后可随时回来调整。" Foreground="{StaticResource SecondaryInkBrush}" Margin="0,6,0,0" />
          </StackPanel>
          <ScrollViewer x:Name="SetupScrollViewer" Grid.Row="1" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" HorizontalContentAlignment="Stretch" Focusable="False" FocusVisualStyle="{x:Null}" Margin="0,24,0,0">
            <StackPanel>
              <TextBlock Text="工具组合" Style="{StaticResource SectionTitle}" />
              <TextBlock Text="常用开发工具已经包含在标准版中；扩展版体积更大，适合特定编译与排版需求。" Foreground="{StaticResource MutedInkBrush}" Margin="0,5,0,13" />
              <Grid>
                <Grid.ColumnDefinitions><ColumnDefinition /><ColumnDefinition /></Grid.ColumnDefinitions>
                <Border Grid.Column="0" Style="{StaticResource Card}" Padding="18" Margin="0,0,8,0">
                  <StackPanel>
                    <RadioButton x:Name="ProfileStandard" GroupName="Profile" IsChecked="True" Content="标准工具 · 推荐" FontWeight="SemiBold" Foreground="{StaticResource SeaBrush}" />
                    <TextBlock Text="Claude、Codex、Git、Node、Python、C/C++、Playwright 与 Chromium。" Foreground="{StaticResource SecondaryInkBrush}" Margin="22,9,0,0" LineHeight="22" />
                  </StackPanel>
                </Border>
                <Border Grid.Column="1" Style="{StaticResource Card}" Padding="18" Margin="8,0,0,0">
                  <StackPanel>
                    <RadioButton x:Name="ProfileExtended" GroupName="Profile" Content="扩展工具" FontWeight="SemiBold" Foreground="{StaticResource SeaBrush}" />
                    <TextBlock Text="额外加入 QEMU、NASM、32 位 GCC、XeLaTeX、字体与图形/音频运行库。" Foreground="{StaticResource SecondaryInkBrush}" Margin="22,9,0,0" LineHeight="22" />
                  </StackPanel>
                </Border>
              </Grid>

              <TextBlock Text="运行档位" Style="{StaticResource SectionTitle}" Margin="0,28,0,0" />
              <TextBlock Text="默认性能档；三个档位都保留即时通知、Xray 与完整工具，只限制容器可用资源。" Foreground="{StaticResource MutedInkBrush}" Margin="0,5,0,13" />
              <Grid>
                <Grid.ColumnDefinitions><ColumnDefinition /><ColumnDefinition /><ColumnDefinition /></Grid.ColumnDefinitions>
                <Border Grid.Column="0" Style="{StaticResource Card}" Padding="18" Margin="0,0,8,0">
                  <StackPanel>
                    <RadioButton x:Name="PowerPerformance" GroupName="PowerMode" IsChecked="True" Content="性能 · 默认" FontWeight="SemiBold" Foreground="{StaticResource SeaBrush}" />
                    <TextBlock Text="1.5 CPU / 5 GB；编译、索引与浏览器自动化最快。" Foreground="{StaticResource SecondaryInkBrush}" Margin="22,9,0,0" TextWrapping="Wrap" LineHeight="22" />
                  </StackPanel>
                </Border>
                <Border Grid.Column="1" Style="{StaticResource Card}" Padding="18" Margin="8,0,8,0">
                  <StackPanel>
                    <RadioButton x:Name="PowerBalanced" GroupName="PowerMode" Content="均衡" FontWeight="SemiBold" Foreground="{StaticResource SeaBrush}" />
                    <TextBlock Text="1.0 CPU / 5 GB；CPU 密集任务稍慢，日常远程 Agent 体验接近。" Foreground="{StaticResource SecondaryInkBrush}" Margin="22,9,0,0" TextWrapping="Wrap" LineHeight="22" />
                  </StackPanel>
                </Border>
                <Border Grid.Column="2" Style="{StaticResource Card}" Padding="18" Margin="8,0,0,0">
                  <StackPanel>
                    <RadioButton x:Name="PowerEco" GroupName="PowerMode" Content="极致省电" FontWeight="SemiBold" Foreground="{StaticResource SeaBrush}" />
                    <TextBlock Text="0.5 CPU / 4 GB；长编译、索引、Playwright 与重型工具会明显变慢。" Foreground="{StaticResource SecondaryInkBrush}" Margin="22,9,0,0" TextWrapping="Wrap" LineHeight="22" />
                  </StackPanel>
                </Border>
              </Grid>

              <TextBlock Text="下载源" Style="{StaticResource SectionTitle}" Margin="0,28,0,0" />
              <TextBlock Text="选择与你当前网络更稳定的来源。切换后，下次启动会按需重建。" Foreground="{StaticResource MutedInkBrush}" Margin="0,5,0,13" />
              <Border Style="{StaticResource Card}" Padding="18">
                <StackPanel>
                  <RadioButton x:Name="MirrorOfficial" GroupName="Mirror" IsChecked="True" Content="官方源 · 默认" FontWeight="SemiBold" />
                  <TextBlock Text="使用 Debian 与 npm 官方源，适合大多数网络。" Foreground="{StaticResource MutedInkBrush}" Margin="22,5,0,12" />
                  <Separator Background="{StaticResource DividerBrush}" Margin="0,2,0,12" />
                  <RadioButton x:Name="MirrorChina" GroupName="Mirror" Content="中国大陆镜像" FontWeight="SemiBold" />
                  <TextBlock Text="依次尝试清华、阿里云与官方源，并使用 npmmirror。" Foreground="{StaticResource MutedInkBrush}" Margin="22,5,0,0" />
                </StackPanel>
              </Border>

              <TextBlock Text="便捷选项" Style="{StaticResource SectionTitle}" Margin="0,28,0,10" />
              <Border Style="{StaticResource Card}" Padding="18">
                <Grid>
                  <Grid.ColumnDefinitions><ColumnDefinition /><ColumnDefinition Width="1" /><ColumnDefinition /></Grid.ColumnDefinitions>
                  <StackPanel Grid.Column="0" Margin="0,0,18,0">
                    <TextBlock Text="VS Code 增强" FontWeight="SemiBold" Foreground="{StaticResource SeaBrush}" Margin="0,0,0,5" />
                    <CheckBox x:Name="InstallBundledExtensions" IsChecked="True"><TextBlock Text="安装附带的两个 VS Code 扩展" /></CheckBox>
                    <TextBlock Text="本地安装静潮主题，容器侧启用 CodexSwitch；无需访问扩展商店。" Foreground="{StaticResource MutedInkBrush}" Margin="22,1,0,8" />
                    <CheckBox x:Name="ApplyReadableVsCodeSettings" IsChecked="True"><TextBlock Text="使用更易读的字体与字号" /></CheckBox>
                    <TextBlock Text="优化编辑器、Markdown、聊天和终端的中英文字体、字号与行距。" Foreground="{StaticResource MutedInkBrush}" Margin="22,1,0,8" />
                    <CheckBox x:Name="OpenVsCodeOnPanelLaunch" IsChecked="False"><TextBlock Text="打开面板时自动打开 VS Code" /></CheckBox>
                    <TextBlock Text="优先启动工作区，不等待面板首次状态检查；默认关闭。" Foreground="{StaticResource MutedInkBrush}" Margin="22,1,0,0" />
                  </StackPanel>
                  <Border Grid.Column="1" Width="1" Background="{StaticResource DividerBrush}" />
                  <StackPanel Grid.Column="2" Margin="18,0,0,0">
                    <TextBlock Text="桌面与通知" FontWeight="SemiBold" Foreground="{StaticResource SeaBrush}" Margin="0,0,0,5" />
                    <CheckBox x:Name="CreateShortcut" IsChecked="True"><TextBlock Text="创建桌面和开始菜单快捷方式" /></CheckBox>
                    <CheckBox x:Name="StartListener" Content="启动本机通知服务" IsChecked="True" />
                  </StackPanel>
                </Grid>
              </Border>

              <StackPanel Orientation="Horizontal" Margin="0,24,0,0">
                <Button x:Name="SaveSetupButton" Content="保存并初始化" Style="{StaticResource PrimaryButton}" MinWidth="138" />
                <TextBlock Text="不会删除现有工作区或登录状态。" Foreground="{StaticResource MutedInkBrush}" VerticalAlignment="Center" Margin="14,0,0,0" />
              </StackPanel>
            </StackPanel>
          </ScrollViewer>
        </Grid>

        <Grid x:Name="PageNetwork" Margin="38,30,38,34" Visibility="Collapsed">
          <Grid.RowDefinitions><RowDefinition Height="Auto" /><RowDefinition Height="*" /></Grid.RowDefinitions>
          <Grid>
            <Grid.ColumnDefinitions><ColumnDefinition Width="*" /><ColumnDefinition Width="Auto" /></Grid.ColumnDefinitions>
            <StackPanel>
              <TextBlock Text="网络配置" Style="{StaticResource PageTitle}" />
              <TextBlock Text="连接信息只保存在容器的 home 卷中。" Foreground="{StaticResource SecondaryInkBrush}" Margin="0,6,0,0" />
            </StackPanel>
            <Button x:Name="RefreshNetworkButton" Grid.Column="1" Content="刷新状态" Style="{StaticResource SecondaryButton}" VerticalAlignment="Top" />
          </Grid>
          <ScrollViewer x:Name="NetworkScrollViewer" Grid.Row="1" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" CanContentScroll="False" Focusable="False" FocusVisualStyle="{x:Null}" PanningMode="VerticalOnly" Margin="0,24,0,0">
            <StackPanel>
              <Border x:Name="NetworkUnavailable" Style="{StaticResource Card}" Padding="22" Visibility="Visible">
                <StackPanel Orientation="Horizontal">
                  <Border Width="10" Height="10" CornerRadius="5" Background="{StaticResource WarningBrush}" Margin="0,5,12,0" VerticalAlignment="Top" />
                  <StackPanel>
                    <TextBlock x:Name="NetworkUnavailableTitle" Text="网络面板暂不可用" FontWeight="SemiBold" FontSize="16" />
                    <TextBlock x:Name="NetworkUnavailableCopy" Text="请先完成初始化并启动工作区容器。" Foreground="{StaticResource SecondaryInkBrush}" Margin="0,4,0,0" />
                  </StackPanel>
                </StackPanel>
              </Border>

              <Grid x:Name="NetworkContent" Visibility="Collapsed">
                <Grid.RowDefinitions><RowDefinition Height="Auto" /><RowDefinition Height="Auto" /><RowDefinition Height="Auto" /></Grid.RowDefinitions>
                <Border Grid.Row="0" Style="{StaticResource Card}" Padding="20">
                  <Grid>
                    <Grid.ColumnDefinitions><ColumnDefinition Width="*" /><ColumnDefinition Width="Auto" /></Grid.ColumnDefinitions>
                    <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                      <Border x:Name="NetworkStatusDot" Width="10" Height="10" CornerRadius="5" Background="{StaticResource SuccessBrush}" Margin="0,0,12,0" />
                      <StackPanel>
                        <TextBlock x:Name="NetworkStatusTitle" Text="节点隧道运行中" FontSize="17" FontWeight="SemiBold" />
                        <TextBlock x:Name="NetworkStatusDetail" Text="自动选择 · 0 个节点" Foreground="{StaticResource MutedInkBrush}" Margin="0,3,0,0" />
                      </StackPanel>
                    </StackPanel>
                    <StackPanel Grid.Column="1" Orientation="Horizontal">
                      <Button x:Name="NetworkAutoButton" Content="使用自动选择" Style="{StaticResource SecondaryButton}" Margin="0,0,8,0" />
                      <Button x:Name="NetworkToggleButton" Content="暂停节点隧道" Style="{StaticResource SecondaryButton}" />
                    </StackPanel>
                  </Grid>
                </Border>

                <Grid Grid.Row="1" Margin="0,18,0,0">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="1.05*" /><ColumnDefinition Width="0.95*" /></Grid.ColumnDefinitions>
                  <Border Grid.Column="0" Style="{StaticResource Card}" Padding="20" Margin="0,0,9,0">
                    <StackPanel>
                      <TextBlock Text="添加订阅" Style="{StaticResource SectionTitle}" />
                      <TextBlock Text="地址使用密码框输入，提交后立即清空，不会写入命令行或面板日志。" Foreground="{StaticResource MutedInkBrush}" FontSize="12" Margin="0,5,0,14" />
                      <TextBlock Text="订阅名称" FontWeight="SemiBold" FontSize="12" Margin="0,0,0,6" />
                      <TextBox x:Name="SubscriptionName" Text="家庭订阅" />
                      <TextBlock Text="订阅地址" FontWeight="SemiBold" FontSize="12" Margin="0,12,0,6" />
                      <PasswordBox x:Name="SubscriptionUrl" />
                      <TextBlock Text="订阅客户端模式" FontWeight="SemiBold" Margin="0,12,0,6" />
                      <ComboBox x:Name="SubscriptionClientMode" SelectedIndex="0">
                        <ComboBoxItem Content="默认" />
                        <ComboBoxItem Content="v2rayN 兼容（分享链接格式）" />
                      </ComboBox>
                      <TextBlock Text="仅影响本条订阅；模式随订阅保存和迁移。遇到 403 时可尝试兼容模式。" TextWrapping="Wrap" Foreground="{StaticResource MutedInkBrush}" FontSize="12" Margin="0,6,0,0" />
                      <Button x:Name="AddSubscriptionButton" Content="添加或更新订阅" Style="{StaticResource PrimaryButton}" HorizontalAlignment="Left" Margin="0,14,0,0" />
                      <Separator Margin="0,18,0,14" />
                      <TextBlock Text="订阅下载方式" Style="{StaticResource SectionTitle}" />
                      <TextBlock x:Name="DownloadRouteStatus" TextWrapping="Wrap" Foreground="{StaticResource MutedInkBrush}" Margin="0,6,0,8" />
                      <ComboBox x:Name="DownloadMode" SelectedIndex="0">
                        <ComboBoxItem Content="自动：容器节点，失败后直连" />
                        <ComboBoxItem Content="本机 HTTP / Mixed 代理" />
                        <ComboBoxItem Content="自定义 HTTP 代理" />
                      </ComboBox>
                      <TextBlock x:Name="DownloadAddressLabel" Text="本机代理端口" Margin="0,10,0,5" />
                      <TextBox x:Name="DownloadAddress" />
                      <TextBlock Text="用于添加、手动更新和启动时自动更新。指定代理不可用时不会切换为直连；换电脑后请重新确认。" TextWrapping="Wrap" Foreground="{StaticResource MutedInkBrush}" FontSize="12" Margin="0,8,0,8" />
                      <WrapPanel>
                        <Button x:Name="SaveDownloadSettings" Content="保存下载设置" Style="{StaticResource SecondaryButton}" Margin="0,0,8,8" />
                        <Button x:Name="TestDownloadSettings" Content="检测已保存设置" Style="{StaticResource SecondaryButton}" Margin="0,0,0,8" />
                      </WrapPanel>
                    </StackPanel>
                  </Border>
                  <Border Grid.Column="1" Style="{StaticResource Card}" Padding="20" Margin="9,0,0,0">
                    <Grid>
                      <Grid.RowDefinitions><RowDefinition Height="Auto" /><RowDefinition Height="*" /><RowDefinition Height="Auto" /></Grid.RowDefinitions>
                      <Grid>
                        <Grid.ColumnDefinitions><ColumnDefinition /><ColumnDefinition Width="Auto" /></Grid.ColumnDefinitions>
                        <TextBlock Text="已有订阅" Style="{StaticResource SectionTitle}" />
                        <Button x:Name="UpdateSubscriptionsButton" Grid.Column="1" Content="全部更新" Style="{StaticResource GhostButton}" Padding="10,5" MinHeight="34" />
                      </Grid>
                      <DataGrid x:Name="SubscriptionsGrid" Grid.Row="1" Margin="0,12,0,0" MinHeight="142">
                        <DataGrid.Columns>
                          <DataGridTextColumn Header="名称" Binding="{Binding Name}" Width="*" />
                          <DataGridTextColumn Header="节点" Binding="{Binding NodeCount}" Width="58" />
                          <DataGridTextColumn Header="状态" Binding="{Binding Status}" Width="72" />
                        </DataGrid.Columns>
                      </DataGrid>
                      <StackPanel Grid.Row="2" Margin="0,12,0,0">
                        <TextBlock Text="所选订阅客户端模式（更新成功后保存）" Margin="0,0,0,6" />
                        <ComboBox x:Name="SelectedSubscriptionClientMode" SelectedIndex="0" IsEnabled="False" Margin="0,0,0,8">
                          <ComboBoxItem Content="默认" />
                          <ComboBoxItem Content="v2rayN 兼容（分享链接格式）" />
                        </ComboBox>
                        <Button x:Name="UpdateSelectedSubscriptionButton" Content="更新所选订阅" Style="{StaticResource GhostButton}" MinHeight="38" Padding="12,7" Margin="0,0,8,0" IsEnabled="False" ToolTip="重新拉取所选订阅并更新它提供的节点" />
                        <Button x:Name="RemoveSubscriptionButton" Content="移除所选订阅" Style="{StaticResource DangerButton}" MinHeight="38" Padding="12,7" IsEnabled="False" />
                      </StackPanel>
                    </Grid>
                  </Border>
                </Grid>

                <Border Grid.Row="2" Style="{StaticResource Card}" Padding="20" Margin="0,18,0,0">
                  <Grid>
                    <Grid.RowDefinitions><RowDefinition Height="Auto" /><RowDefinition Height="Auto" /><RowDefinition Height="Auto" /></Grid.RowDefinitions>
                    <Grid>
                      <Grid.ColumnDefinitions><ColumnDefinition /><ColumnDefinition Width="Auto" /></Grid.ColumnDefinitions>
                      <StackPanel>
                        <TextBlock Text="可用节点" Style="{StaticResource SectionTitle}" />
                        <TextBlock Text="按订阅分组展示；自动模式会优先选择已检测到且延迟较低的节点。" Foreground="{StaticResource MutedInkBrush}" FontSize="12" Margin="0,4,0,0" />
                      </StackPanel>
                      <StackPanel Grid.Column="1" Orientation="Horizontal">
                        <Button x:Name="TestNodesButton" Content="重新测速" Style="{StaticResource GhostButton}" Margin="0,0,8,0" ToolTip="并发测试全部节点，通常需要数秒" />
                        <Button x:Name="SwitchNodeButton" Content="使用所选节点" Style="{StaticResource SecondaryButton}" />
                      </StackPanel>
                    </Grid>
                    <ListBox x:Name="NodesList" Grid.Row="1" Margin="0,8,0,0" MinHeight="140"
                             Background="Transparent" BorderThickness="0" SelectionMode="Single"
                             ItemContainerStyle="{StaticResource NodeListItem}"
                             ScrollViewer.VerticalScrollBarVisibility="Disabled"
                             ScrollViewer.HorizontalScrollBarVisibility="Disabled"
                             ScrollViewer.CanContentScroll="False">
                      <ListBox.GroupStyle>
                        <GroupStyle>
                          <GroupStyle.HeaderTemplate>
                            <DataTemplate>
                              <Border Background="{StaticResource SunkenBrush}" CornerRadius="8" Padding="14,9" Margin="0,10,0,3">
                                <Grid>
                                  <Grid.ColumnDefinitions><ColumnDefinition Width="*" /><ColumnDefinition Width="Auto" /></Grid.ColumnDefinitions>
                                  <TextBlock Text="{Binding Name}" FontWeight="SemiBold" Foreground="{StaticResource SeaBrush}" />
                                  <TextBlock Grid.Column="1" Foreground="{StaticResource MutedInkBrush}" FontSize="12">
                                    <Run Text="{Binding ItemCount, Mode=OneWay}" /><Run Text=" 个节点" />
                                  </TextBlock>
                                </Grid>
                              </Border>
                            </DataTemplate>
                          </GroupStyle.HeaderTemplate>
                        </GroupStyle>
                      </ListBox.GroupStyle>
                      <ListBox.ItemTemplate>
                        <DataTemplate>
                          <Grid Height="62" Margin="13,0,12,0">
                            <Grid.ColumnDefinitions>
                              <ColumnDefinition Width="*" />
                              <ColumnDefinition Width="104" />
                              <ColumnDefinition Width="94" />
                              <ColumnDefinition Width="66" />
                            </Grid.ColumnDefinitions>
                            <StackPanel VerticalAlignment="Center" Margin="0,0,12,0">
                              <TextBlock Text="{Binding Name}" FontWeight="SemiBold" TextTrimming="CharacterEllipsis" TextWrapping="NoWrap" />
                              <TextBlock Text="{Binding Scheme}" Foreground="{StaticResource MutedInkBrush}" FontSize="11" Margin="0,3,0,0" />
                            </StackPanel>
                            <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
                              <Ellipse Width="7" Height="7" Fill="{Binding StatusBrush}" Margin="0,0,7,0" />
                              <TextBlock Text="{Binding Status}" Foreground="{Binding StatusBrush}" FontSize="12" />
                            </StackPanel>
                            <TextBlock Grid.Column="2" Text="{Binding Delay}" Foreground="{Binding DelayBrush}" FontFamily="Consolas, Microsoft YaHei UI" FontSize="12" VerticalAlignment="Center" />
                            <Border Grid.Column="3" Visibility="{Binding CurrentVisibility}" Background="{StaticResource SeaSoftBrush}" CornerRadius="9" Padding="8,3" HorizontalAlignment="Right" VerticalAlignment="Center">
                              <TextBlock Text="当前" Foreground="{StaticResource SeaBrush}" FontSize="11" FontWeight="SemiBold" TextWrapping="NoWrap" />
                            </Border>
                          </Grid>
                        </DataTemplate>
                      </ListBox.ItemTemplate>
                    </ListBox>
                    <TextBlock x:Name="NodeEmptyText" Grid.Row="2" Text="尚无节点。添加订阅后会显示在这里。" Foreground="{StaticResource MutedInkBrush}" HorizontalAlignment="Center" Margin="0,14,0,0" Visibility="Collapsed" />
                  </Grid>
                </Border>
              </Grid>
            </StackPanel>
          </ScrollViewer>
        </Grid>

        <Grid x:Name="PageMaintenance" Margin="38,30,38,34" Visibility="Collapsed">
          <Grid.RowDefinitions><RowDefinition Height="Auto" /><RowDefinition Height="*" /></Grid.RowDefinitions>
          <StackPanel>
            <TextBlock Text="检查与维护" Style="{StaticResource PageTitle}" />
            <TextBlock Text="诊断问题、保护工作区，并执行少量低频安全操作。" Foreground="{StaticResource SecondaryInkBrush}" Margin="0,6,0,0" />
          </StackPanel>
          <ScrollViewer x:Name="MaintenanceScrollViewer" Grid.Row="1" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" HorizontalContentAlignment="Stretch" Focusable="False" FocusVisualStyle="{x:Null}" Margin="0,24,0,0">
            <StackPanel>
              <Border x:Name="DoctorReportPanel" Style="{StaticResource Card}" Padding="22" Margin="0,0,0,18">
                <Grid>
                  <Grid.RowDefinitions><RowDefinition Height="Auto" /><RowDefinition Height="Auto" /><RowDefinition Height="Auto" /></Grid.RowDefinitions>
                  <Grid>
                    <Grid.ColumnDefinitions><ColumnDefinition Width="*" /><ColumnDefinition Width="Auto" /></Grid.ColumnDefinitions>
                    <StackPanel>
                      <TextBlock Text="最近检查结果" Style="{StaticResource Eyebrow}" />
                      <TextBlock x:Name="DoctorReportSummary" Text="尚未运行检查" FontSize="18" FontWeight="SemiBold" Margin="0,7,0,0" />
                    </StackPanel>
                    <TextBlock x:Name="DoctorReportTime" Grid.Column="1" Text="暂无记录" Foreground="{StaticResource MutedInkBrush}" FontSize="12" VerticalAlignment="Top" />
                  </Grid>
                  <TextBlock x:Name="DoctorIssuesText" Grid.Row="1" Text="运行完整检查后，需要处理或留意的项目会显示在这里。" Foreground="{StaticResource SecondaryInkBrush}" LineHeight="22" Margin="0,14,0,0" />
                  <Border Grid.Row="2" Background="{StaticResource SunkenBrush}" CornerRadius="8" Padding="12,9" Margin="0,14,0,0">
                    <TextBlock x:Name="DoctorReportHint" Text="检查结果会自动刷新；查看不会隐藏尚未解决的项目。" Foreground="{StaticResource MutedInkBrush}" FontSize="12" />
                  </Border>
                </Grid>
              </Border>
              <Border Style="{StaticResource Card}" Padding="22,8">
                <StackPanel>
                  <Grid Margin="0,14">
                    <Grid.ColumnDefinitions><ColumnDefinition Width="*" /><ColumnDefinition Width="Auto" /></Grid.ColumnDefinitions>
                    <StackPanel Margin="0,0,22,0"><TextBlock Text="运行完整检查" FontSize="17" FontWeight="SemiBold" /><TextBlock Text="检查项目结构、隔离配置、Docker、容器、TLS、网络和通知服务；可安全处理的问题会自动修复并复检。" Foreground="{StaticResource MutedInkBrush}" Margin="0,5,0,0" /></StackPanel>
                    <Button x:Name="DoctorButton" Grid.Column="1" Content="检查并修复" Style="{StaticResource PrimaryButton}" MinWidth="128" />
                  </Grid>
                  <Separator Background="{StaticResource DividerBrush}" />
                  <Grid Margin="0,14">
                    <Grid.ColumnDefinitions><ColumnDefinition Width="*" /><ColumnDefinition Width="Auto" /></Grid.ColumnDefinitions>
                    <StackPanel Margin="0,0,22,0"><TextBlock Text="安全修复" FontSize="17" FontWeight="SemiBold" /><TextBlock Text="重建生成配置与隔离设置；需要时仅替换容器本体，始终保留工作区和登录卷。" Foreground="{StaticResource MutedInkBrush}" Margin="0,5,0,0" /></StackPanel>
                    <Button x:Name="RepairButton" Grid.Column="1" Content="修复并复检" Style="{StaticResource SecondaryButton}" MinWidth="128" />
                  </Grid>
                  <Separator Background="{StaticResource DividerBrush}" />
                  <Grid Margin="0,14">
                    <Grid.ColumnDefinitions><ColumnDefinition Width="*" /><ColumnDefinition Width="Auto" /></Grid.ColumnDefinitions>
                    <StackPanel Margin="0,0,22,0"><TextBlock Text="创建一致性备份" FontSize="17" FontWeight="SemiBold" /><TextBlock Text="短暂暂停容器，把工作区和工具状态卷保存到项目目录的 .local\backups。" Foreground="{StaticResource MutedInkBrush}" Margin="0,5,0,0" /></StackPanel>
                    <StackPanel Grid.Column="1" Orientation="Horizontal"><Button x:Name="OpenBackupFolderButton" Content="打开备份文件夹" Style="{StaticResource SecondaryButton}" MinWidth="148" /><Button x:Name="BackupButton" Content="创建备份" Style="{StaticResource SecondaryButton}" MinWidth="112" Margin="8,0,0,0" /></StackPanel>
                  </Grid>
                  <Separator Background="{StaticResource DividerBrush}" />
                  <Grid Margin="0,14">
                    <Grid.ColumnDefinitions><ColumnDefinition Width="*" /><ColumnDefinition Width="Auto" /></Grid.ColumnDefinitions>
                    <StackPanel Margin="0,0,22,0"><TextBlock Text="恢复备份" FontSize="17" FontWeight="SemiBold" /><TextBlock Text="先将当前状态备份到 .local\backups，再恢复所选备份并切换到新卷。" Foreground="{StaticResource MutedInkBrush}" Margin="0,5,0,0" /><TextBlock x:Name="RestorePathText" Text="尚未选择备份目录" Foreground="{StaticResource InfoBrush}" FontSize="12" Margin="0,7,0,0" TextTrimming="CharacterEllipsis" /></StackPanel>
                    <StackPanel Grid.Column="1" Orientation="Horizontal"><Button x:Name="ChooseRestoreButton" Content="选择目录" Style="{StaticResource SecondaryButton}" /><Button x:Name="RestoreButton" Content="恢复并切换" Style="{StaticResource PrimaryButton}" Margin="8,0,0,0" IsEnabled="False" /></StackPanel>
                  </Grid>
                  <Separator Background="{StaticResource DividerBrush}" />
                  <Grid Margin="0,14">
                    <Grid.ColumnDefinitions><ColumnDefinition Width="*" /><ColumnDefinition Width="Auto" /></Grid.ColumnDefinitions>
                    <StackPanel Margin="0,0,22,0"><TextBlock Text="备份并创建新卷" FontSize="17" FontWeight="SemiBold" /><TextBlock Text="备份当前状态，创建空白 workspace 和 home；仅保留必要用户配置。" Foreground="{StaticResource MutedInkBrush}" Margin="0,5,0,0" /></StackPanel>
                    <Button x:Name="FreshWorkspaceButton" Grid.Column="1" Content="备份并创建新卷" Style="{StaticResource SecondaryButton}" MinWidth="168" />
                  </Grid>
                  <Separator Background="{StaticResource DividerBrush}" />
                  <Grid Margin="0,14">
                    <Grid.ColumnDefinitions><ColumnDefinition Width="*" /><ColumnDefinition Width="Auto" /></Grid.ColumnDefinitions>
                    <StackPanel Margin="0,0,22,0"><TextBlock Text="轮换通知凭据" FontSize="17" FontWeight="SemiBold" /><TextBlock Text="自动生成新的通知 token，并让容器与监听器在下次通知时读取。" Foreground="{StaticResource MutedInkBrush}" Margin="0,5,0,0" /></StackPanel>
                    <Button x:Name="RotateTokenButton" Grid.Column="1" Content="轮换 token" Style="{StaticResource SecondaryButton}" MinWidth="112" />
                  </Grid>
                </StackPanel>
              </Border>

              <Border x:Name="TaskLogPanel" Style="{StaticResource Card}" Padding="18" Margin="0,18,0,0" Visibility="Collapsed">
                <StackPanel>
                  <Grid>
                    <Grid.ColumnDefinitions><ColumnDefinition /><ColumnDefinition Width="Auto" /></Grid.ColumnDefinitions>
                    <TextBlock Text="最近一次操作详情" Style="{StaticResource SectionTitle}" />
                    <Button x:Name="HideLogButton" Grid.Column="1" Content="收起" Style="{StaticResource GhostButton}" Padding="8,3" MinHeight="30" />
                  </Grid>
                  <TextBox x:Name="TaskLog" IsReadOnly="True" AcceptsReturn="True" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto" FontFamily="Consolas, Microsoft YaHei UI" FontSize="12" MinHeight="120" MaxHeight="230" Margin="0,12,0,0" />
                </StackPanel>
              </Border>
            </StackPanel>
          </ScrollViewer>
        </Grid>

        <Border x:Name="Toast" VerticalAlignment="Bottom" HorizontalAlignment="Right" Margin="0,0,28,24" Background="{StaticResource RaisedBrush}" BorderBrush="{StaticResource BorderBrush}" BorderThickness="1" CornerRadius="10" Padding="16,12" MaxWidth="440" Visibility="Collapsed">
          <Grid>
            <Grid.ColumnDefinitions><ColumnDefinition Width="6" /><ColumnDefinition Width="*" /><ColumnDefinition Width="Auto" /></Grid.ColumnDefinitions>
            <Border x:Name="ToastEdge" Width="4" CornerRadius="2" Background="{StaticResource SuccessBrush}" />
            <StackPanel Grid.Column="1" Margin="12,0,12,0"><TextBlock x:Name="ToastTitle" Text="操作完成" FontWeight="SemiBold" /><TextBlock x:Name="ToastMessage" Text="状态已更新。" Foreground="{StaticResource SecondaryInkBrush}" Margin="0,3,0,0" /></StackPanel>
            <Button x:Name="ToastClose" Grid.Column="2" Content="×" Style="{StaticResource GhostButton}" Padding="6,0" MinHeight="28" FontSize="18" VerticalAlignment="Top" />
          </Grid>
        </Border>
      </Grid>
    </Grid>
  </Grid>
</Window>
'@

$reader = New-Object System.Xml.XmlNodeReader $xaml
$window = [Windows.Markup.XamlReader]::Load($reader)
$panelIconLoaded = $false
$panelIconPath = Join-Path $rootPath "assets\kafdino-icon.ico"
if (Test-Path -LiteralPath $panelIconPath -PathType Leaf) {
    try {
        $panelIconStream = [System.IO.File]::OpenRead($panelIconPath)
        try {
            $panelIconDecoder = [Windows.Media.Imaging.IconBitmapDecoder]::new(
                $panelIconStream,
                [Windows.Media.Imaging.BitmapCreateOptions]::PreservePixelFormat,
                [Windows.Media.Imaging.BitmapCacheOption]::OnLoad
            )
            $panelIconFrame = $panelIconDecoder.Frames |
                Sort-Object PixelWidth -Descending |
                Select-Object -First 1
            if ($panelIconFrame.CanFreeze) { $panelIconFrame.Freeze() }
            $window.Icon = $panelIconFrame
            $panelIconLoaded = $true
        } finally {
            $panelIconStream.Dispose()
        }
    } catch {
        # The panel remains usable with the Windows default icon if an asset is
        # missing or damaged in a manually copied installation.
    }
}

$script:panelNativeIconApplied = $false
$script:panelNativeSmallIcon = $null
$script:panelNativeLargeIcon = $null
$window.Add_SourceInitialized({
    try {
        $nativeWindowHandle = [System.Windows.Interop.WindowInteropHelper]::new($window).Handle
        if ($nativeWindowHandle -eq [IntPtr]::Zero) { return }
        $script:panelNativeSmallIcon = [System.Drawing.Icon]::new($panelIconPath, 16, 16)
        $script:panelNativeLargeIcon = [System.Drawing.Icon]::new($panelIconPath, 32, 32)
        [Kafdino.Panel.ShellIdentity]::ApplyWindowIcons(
            $nativeWindowHandle,
            $script:panelNativeSmallIcon.Handle,
            $script:panelNativeLargeIcon.Handle
        )
        $script:panelNativeIconApplied = $true
    } catch {
        if ($script:panelNativeSmallIcon) { $script:panelNativeSmallIcon.Dispose() }
        if ($script:panelNativeLargeIcon) { $script:panelNativeLargeIcon.Dispose() }
        $script:panelNativeSmallIcon = $null
        $script:panelNativeLargeIcon = $null
    }
})
$window.Add_Closed({
    if ($script:panelNativeSmallIcon) { $script:panelNativeSmallIcon.Dispose() }
    if ($script:panelNativeLargeIcon) { $script:panelNativeLargeIcon.Dispose() }
    $script:panelNativeSmallIcon = $null
    $script:panelNativeLargeIcon = $null
})

function Get-Control {
    param([Parameter(Mandatory = $true)][string]$Name)
    return $window.FindName($Name)
}

$controls = @{}
foreach ($name in @(
    "BusyBar", "BusyText", "SidebarState", "SidebarDetail",
    "NavOverview", "NavSetup", "NavNetwork", "NavMaintenance",
    "PageOverview", "PageSetup", "PageNetwork", "PageMaintenance",
    "RefreshButton", "StateEyebrow", "StateHeadline", "StateCopy", "LaunchProgressPanel", "LaunchProgressTitle",
    "LaunchProgressElapsed", "LaunchProgressBar", "LaunchProgressDetail", "PrimaryAction", "OverviewDoctorButton",
    "InitState", "DockerState", "ContainerState", "PowerModeState", "OverviewNetworkValue", "OverviewNetworkDetail",
    "OverviewDoctorCard", "OverviewDoctorValue", "OverviewDoctorDetail", "OverviewBackupValue", "OverviewBackupDetail",
    "OverviewSetupButton", "OverviewNetworkButton", "OverviewBackupButton",
    "SetupScrollViewer", "ProfileStandard", "ProfileExtended", "PowerPerformance", "PowerBalanced", "PowerEco", "MirrorOfficial", "MirrorChina", "InstallBundledExtensions", "ApplyReadableVsCodeSettings", "OpenVsCodeOnPanelLaunch", "CreateShortcut", "StartListener", "SaveSetupButton",
    "RefreshNetworkButton", "NetworkScrollViewer", "NetworkUnavailable", "NetworkUnavailableTitle", "NetworkUnavailableCopy", "NetworkContent",
    "NetworkStatusDot", "NetworkStatusTitle", "NetworkStatusDetail", "NetworkAutoButton", "NetworkToggleButton",
    "DownloadRouteStatus", "DownloadMode", "DownloadAddressLabel", "DownloadAddress", "SaveDownloadSettings", "TestDownloadSettings",
    "SubscriptionClientMode", "SelectedSubscriptionClientMode",
    "SubscriptionName", "SubscriptionUrl", "AddSubscriptionButton", "UpdateSubscriptionsButton", "SubscriptionsGrid",
    "UpdateSelectedSubscriptionButton", "RemoveSubscriptionButton", "NodesList", "TestNodesButton", "SwitchNodeButton", "NodeEmptyText",
    "MaintenanceScrollViewer", "DoctorReportPanel", "DoctorReportSummary", "DoctorReportTime", "DoctorIssuesText", "DoctorReportHint",
    "DoctorButton", "RepairButton", "OpenBackupFolderButton", "BackupButton", "ChooseRestoreButton", "RestoreButton", "RestorePathText", "FreshWorkspaceButton", "RotateTokenButton",
    "TaskLogPanel", "TaskLog", "HideLogButton", "Toast", "ToastEdge", "ToastTitle", "ToastMessage", "ToastClose"
)) {
    $controls[$name] = Get-Control $name
}

if ($ValidateOnly) {
    if (-not $panelIconLoaded) {
        throw "Kafdino 面板图标未能加载：$panelIconPath"
    }
    if (-not $panelTaskbarIdentityApplied) {
        throw "Kafdino 面板未能设置独立的 Windows 任务栏身份。"
    }
    [void][System.Windows.Interop.WindowInteropHelper]::new($window).EnsureHandle()
    if (-not $script:panelNativeIconApplied) {
        throw "Kafdino 面板未能把图标应用到原生窗口句柄。"
    }
    $window.Close()
    Write-Output "Kafdino 控制面板 XAML、应用身份与窗口图标有效。"
    return
}

$script:currentState = $null
$script:activeProcess = $null
$script:activePoller = $null
$script:activeAction = $null
$script:activeStartedAt = $null
$script:activeCompletion = $null
$script:restorePath = $null
$script:toastTimer = $null
$script:stateTimer = $null
$script:launchPollTimer = $null
$script:launchPollTick = 0
$script:activeTaskSilent = $false
$script:lastLiveTaskOutput = ""
$script:autoMaintenanceStarted = $false
$script:closingAllowed = $false

$brushConverter = New-Object System.Windows.Media.BrushConverter
function Get-Brush([string]$Color) { return $brushConverter.ConvertFromString($Color) }

function Get-DoctorOverviewDetail {
    param(
        [AllowEmptyCollection()][object[]]$Issues,
        [string]$TimeText
    )
    if (@($Issues).Count -ne 1) { return "点击查看 · $TimeText" }

    $issue = @($Issues)[0]
    $name = ([string]$issue.name).Trim()
    $detail = ([string]$issue.detail).Trim()
    if ($name -eq "容器实例" -and $detail -match "尚未创建") {
        $detail = "尚未创建，可从总览自动创建"
    }
    if ($detail.Length -gt 24) {
        $detail = $detail.Substring(0, 24).TrimEnd('；', '，', '。', ' ') + "…"
    }
    if ([string]::IsNullOrWhiteSpace($name)) { return $detail }
    if ([string]::IsNullOrWhiteSpace($detail)) { return $name }
    return "$name · $detail"
}

function ConvertTo-CommandLineArgument {
    param([AllowEmptyString()][string]$Value)
    if ($null -eq $Value -or $Value.Length -eq 0) { return '""' }
    if ($Value -notmatch '[\s"]') { return $Value }
    return '"' + (($Value -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1') + '"'
}

function Show-Toast {
    param(
        [string]$Title,
        [string]$Message,
        [ValidateSet("success", "warning", "error", "info")][string]$Kind = "success"
    )
    $color = switch ($Kind) {
        "success" { "#2F7258" }
        "warning" { "#A96518" }
        "error" { "#A9433D" }
        default { "#2D6885" }
    }
    $controls.ToastEdge.Background = Get-Brush $color
    $controls.ToastTitle.Text = $Title
    $controls.ToastMessage.Text = $Message
    $controls.Toast.Visibility = "Visible"
    if ($script:toastTimer) { $script:toastTimer.Stop() }
    $script:toastTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:toastTimer.Interval = [TimeSpan]::FromSeconds(7)
    $script:toastTimer.Add_Tick({
        $script:toastTimer.Stop()
        $controls.Toast.Visibility = "Collapsed"
    })
    $script:toastTimer.Start()
}

function Set-BusyState {
    param([bool]$Busy, [string]$Message = "正在处理…")
    $controls.BusyBar.Visibility = if ($Busy) { "Visible" } else { "Collapsed" }
    $controls.BusyText.Text = $Message
    $window.Cursor = if ($Busy) { [System.Windows.Input.Cursors]::Wait } else { [System.Windows.Input.Cursors]::Arrow }
    foreach ($name in @(
        "RefreshButton", "PrimaryAction", "OverviewDoctorButton", "OverviewBackupButton", "SaveSetupButton",
        "RefreshNetworkButton", "NetworkAutoButton", "NetworkToggleButton", "AddSubscriptionButton", "SaveDownloadSettings", "TestDownloadSettings",
        "UpdateSubscriptionsButton", "UpdateSelectedSubscriptionButton", "RemoveSubscriptionButton", "TestNodesButton", "SwitchNodeButton", "DoctorButton", "RepairButton",
        "OpenBackupFolderButton", "BackupButton", "ChooseRestoreButton", "RestoreButton", "FreshWorkspaceButton", "RotateTokenButton"
    )) {
        $controls[$name].IsEnabled = -not $Busy
    }
    if (-not $Busy) {
        $controls.RestoreButton.IsEnabled = -not [string]::IsNullOrWhiteSpace($script:restorePath)
        if ($script:currentState -and $script:currentState.network) {
            $controls.NetworkAutoButton.IsEnabled = ([string]$script:currentState.network.mode -ne "auto")
            $controls.TestNodesButton.IsEnabled = ([int]$script:currentState.network.nodeCount -gt 0) -and [bool]$script:currentState.network.enabled
            $controls.SwitchNodeButton.IsEnabled = ($null -ne $controls.NodesList.SelectedItem)
            $hasSelectedSubscription = ($null -ne $controls.SubscriptionsGrid.SelectedItem)
            $controls.UpdateSelectedSubscriptionButton.IsEnabled = $hasSelectedSubscription
            $controls.RemoveSubscriptionButton.IsEnabled = $hasSelectedSubscription
        }
    } else {
        $controls.RestoreButton.IsEnabled = $false
    }
}

function Show-TaskLog {
    param([string]$Output)
    if ([string]::IsNullOrWhiteSpace($Output)) { return }
    $controls.TaskLog.Text = $Output.Trim()
    $controls.TaskLogPanel.Visibility = "Visible"
}

function Get-OperationFailureMessage {
    param(
        [AllowEmptyString()][string]$Output,
        [Parameter(Mandatory = $true)][string]$Fallback
    )

    $lines = @(
        ([string]$Output -split "`r?`n") |
            ForEach-Object { $_.Trim() } |
            Where-Object { $_ }
    )
    $failureLines = @($lines | Where-Object {
        $_ -match "失败|错误|拒绝访问|Permission denied|无法|未能|异常|failure status"
    })
    if ($failureLines.Count -gt 0) {
        $message = [string]$failureLines[-1]
        if ($message.Length -gt 180) {
            return $message.Substring(0, 177).TrimEnd() + "…"
        }
        return $message
    }

    $fallbackLine = @($lines | Where-Object {
        $_ -notmatch "^\[(信息|注意|完成)\]\s*容器已恢复运行。?$"
    } | Select-Object -Last 1)
    if ($fallbackLine.Count -gt 0) { return [string]$fallbackLine[0] }
    return $Fallback
}

function Start-PanelTask {
    param(
        [Parameter(Mandatory = $true)][string]$Action,
        [hashtable]$Parameters = @{},
        [AllowNull()][string]$InputText = $null,
        [string]$BusyMessage = "正在处理…",
        [switch]$Silent,
        [scriptblock]$OnComplete
    )
    if ($script:activeProcess) {
        Show-Toast -Title "请稍候" -Message "当前操作完成后再继续。" -Kind warning
        return
    }

    $arguments = New-Object System.Collections.Generic.List[string]
    foreach ($item in @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $taskPath, "-Action", $Action)) {
        $arguments.Add((ConvertTo-CommandLineArgument ([string]$item)))
    }
    foreach ($key in $Parameters.Keys) {
        $arguments.Add("-$key")
        $value = $Parameters[$key]
        if ($value -is [bool]) {
            if (-not $value) { $arguments.RemoveAt($arguments.Count - 1) }
        } else {
            $arguments.Add((ConvertTo-CommandLineArgument ([string]$value)))
        }
    }

    try {
        if (-not $Silent) { Set-BusyState -Busy $true -Message $BusyMessage }
        $script:activeTaskSilent = [bool]$Silent
        $script:lastLiveTaskOutput = ""
        $script:activeCompletion = $OnComplete
        $script:activeProcess = [Kafdino.Panel.CapturedProcess]::Start(
            "powershell.exe",
            ($arguments -join " "),
            $rootPath,
            $InputText
        )
        $script:activeAction = $Action
        $script:activeStartedAt = [DateTime]::UtcNow
    } catch {
        $script:activeProcess = $null
        $script:activeAction = $null
        $script:activeStartedAt = $null
        $script:activeTaskSilent = $false
        if (-not $Silent) {
            Set-BusyState -Busy $false
            Show-Toast -Title "无法开始操作" -Message $_.Exception.Message -Kind error
        }
        return
    }

    $script:activePoller = New-Object System.Windows.Threading.DispatcherTimer
    $script:activePoller.Interval = [TimeSpan]::FromMilliseconds(140)
    $script:activePoller.Add_Tick({
        if (-not $script:activeProcess) { return }
        if (-not $script:activeProcess.IsComplete) {
            if ($script:activeAction -eq "Snapshot" -and $script:activeStartedAt -and
                ([DateTime]::UtcNow - $script:activeStartedAt).TotalSeconds -ge 30) {
                $wasSilent = [bool]$script:activeTaskSilent
                Stop-ActivePanelTask -TerminateProcessTree
                if (-not $wasSilent) {
                    Show-Toast -Title "状态读取超时" -Message "Docker Desktop 没有及时响应；面板已解除占用，可以继续操作或关闭。" -Kind warning
                }
                return
            }
            if (-not $script:activeTaskSilent) {
                $liveOutput = $script:activeProcess.ReadOutput()
                if ($liveOutput -and $liveOutput -ne $script:lastLiveTaskOutput) {
                    $script:lastLiveTaskOutput = $liveOutput
                    $liveLine = @($liveOutput.Trim() -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -Last 1)
                    if ($liveLine.Count -gt 0) {
                        $displayLine = ([string]$liveLine[0] -replace '^\[(信息|注意|完成)\]\s*', '').Trim()
                        if ($displayLine.Length -gt 0 -and $displayLine.Length -le 180) {
                            $controls.BusyText.Text = $displayLine
                        }
                    }
                }
            }
            return
        }
        $script:activePoller.Stop()
        $exitCode = $script:activeProcess.Finish()
        $output = $script:activeProcess.ReadOutput()
        $script:activeProcess.Dispose()
        $script:activeProcess = $null
        $script:activeAction = $null
        $script:activeStartedAt = $null
        $wasSilent = $script:activeTaskSilent
        $script:activeTaskSilent = $false
        $completion = $script:activeCompletion
        $script:activeCompletion = $null
        if (-not $wasSilent) { Set-BusyState -Busy $false }
        $script:activePoller = $null
        if ($completion) {
            & $completion $exitCode $output
        }
    })
    $script:activePoller.Start()
}

function Stop-ActivePanelTask {
    param([switch]$TerminateProcessTree)

    if ($script:activePoller) {
        $script:activePoller.Stop()
        $script:activePoller = $null
    }
    $activeProcess = $script:activeProcess
    $wasSilent = [bool]$script:activeTaskSilent
    if ($activeProcess) {
        if ($TerminateProcessTree) {
            try {
                $processId = [int]$activeProcess.Process.Id
                if ($processId -gt 0) {
                    & taskkill.exe /PID $processId /T /F *> $null
                }
            } catch {}
            try {
                if (-not $activeProcess.IsComplete) { $activeProcess.Process.Kill() }
            } catch {}
        }
        try { $activeProcess.Dispose() } catch {}
    }
    $script:activeProcess = $null
    $script:activeAction = $null
    $script:activeStartedAt = $null
    $script:activeCompletion = $null
    $script:activeTaskSilent = $false
    $script:lastLiveTaskOutput = ""
    if (-not $wasSilent) { Set-BusyState -Busy $false }
}

function Set-Page {
    param([ValidateSet("Overview", "Setup", "Network", "Maintenance")][string]$Page)
    foreach ($pageName in @("Overview", "Setup", "Network", "Maintenance")) {
        $controls["Page$pageName"].Visibility = if ($pageName -eq $Page) { "Visible" } else { "Collapsed" }
        $controls["Nav$pageName"].IsChecked = ($pageName -eq $Page)
    }
    if ($Page -eq "Maintenance") {
        $controls.MaintenanceScrollViewer.ScrollToTop()
    } elseif ($Page -eq "Setup") {
        $controls.SetupScrollViewer.ScrollToTop()
    }
}

function Format-LocalTime {
    param([string]$Value, [string]$Fallback = "尚无记录")
    if (-not $Value) { return $Fallback }
    try { return ([DateTime]::Parse($Value).ToLocalTime().ToString("MM 月 dd 日 HH:mm")) } catch { return $Fallback }
}

function Format-ElapsedTime {
    param([int]$Seconds)
    $safeSeconds = [Math]::Max(0, $Seconds)
    $span = [TimeSpan]::FromSeconds($safeSeconds)
    if ($span.TotalHours -ge 1) {
        return ("{0:00}:{1:00}:{2:00}" -f [int]$span.TotalHours, $span.Minutes, $span.Seconds)
    }
    return ("{0:00}:{1:00}" -f $span.Minutes, $span.Seconds)
}

function Update-LiveLaunchProgress {
    if (-not $script:currentState -or -not $script:currentState.launch -or
        -not [bool]$script:currentState.launch.inProgress -or
        [string]$script:currentState.launch.phase -ne "building") {
        return
    }
    try {
        $startedAt = [DateTime]::Parse([string]$script:currentState.launch.startedAt).ToUniversalTime()
        $progress = Get-KfdDevContainerProgress -Root $rootPath -StartedAt $startedAt
        if (-not $progress) { return }
        $controls.StateCopy.Text = "正在执行：$($progress.title)"
        $controls.LaunchProgressTitle.Text = [string]$progress.title
        $controls.LaunchProgressDetail.Text = [string]$progress.detail
    } catch {}
}

function Set-LaunchPolling {
    param([bool]$Enabled)

    if ($Enabled) {
        if (-not $script:launchPollTimer) {
            $script:launchPollTimer = New-Object System.Windows.Threading.DispatcherTimer
            $script:launchPollTimer.Interval = [TimeSpan]::FromSeconds(1)
            $script:launchPollTimer.Add_Tick({
                if ($script:currentState -and $script:currentState.launch -and
                    [bool]$script:currentState.launch.inProgress) {
                    try {
                        $launchStartedAt = [DateTime]::Parse([string]$script:currentState.launch.startedAt).ToUniversalTime()
                        $liveElapsedSeconds = [int][Math]::Max(0, ([DateTime]::UtcNow - $launchStartedAt).TotalSeconds)
                        $controls.LaunchProgressElapsed.Text = "已等待 $(Format-ElapsedTime $liveElapsedSeconds)"
                        Update-LiveLaunchProgress
                    } catch {}
                }
                $script:launchPollTick++
                if (($script:launchPollTick % 3) -eq 0 -and
                    -not $script:activeProcess -and $window.IsVisible) {
                    Refresh-PanelState -Quiet -Background
                }
            })
        }
        if (-not $script:launchPollTimer.IsEnabled) {
            $script:launchPollTick = 0
            $script:launchPollTimer.Start()
        }
    } elseif ($script:launchPollTimer) {
        $script:launchPollTimer.Stop()
    }
}

function Update-PanelState {
    param($State)
    $previousLaunchInProgress = ($script:currentState -and $script:currentState.launch -and [bool]$script:currentState.launch.inProgress)
    $script:currentState = $State
    $successBrush = Get-Brush "#2F7258"
    $warningBrush = Get-Brush "#A96518"
    $dangerBrush = Get-Brush "#A9433D"
    $mutedBrush = Get-Brush "#60747B"

    if (-not $State.initialized) {
        $controls.SidebarState.Text = "需要初始化"
        $controls.SidebarDetail.Text = "约 1 分钟完成设置"
        $controls.StateEyebrow.Text = "欢迎使用 Kafdino"
        $controls.StateHeadline.Text = "先完成一次简单设置"
        $controls.StateCopy.Text = "选择工具组合和下载源，面板会准备隔离配置、通知服务与桌面入口。"
        $controls.PrimaryAction.Content = "开始设置"
        $controls.InitState.Text = "未完成"
        $controls.InitState.Foreground = $warningBrush
    } elseif (-not $State.docker.installed) {
        $controls.SidebarState.Text = "缺少 Docker"
        $controls.SidebarDetail.Text = "安装后即可启动"
        $controls.StateEyebrow.Text = "还差一个准备项"
        $controls.StateHeadline.Text = "请先安装 Docker Desktop"
        $controls.StateCopy.Text = "项目配置已经准备好。安装并启动 Docker Desktop 后，回到这里刷新状态。"
        $controls.PrimaryAction.Content = "查看环境设置"
        $controls.InitState.Text = "已完成"
        $controls.InitState.Foreground = $successBrush
    } elseif ($State.launch -and [bool]$State.launch.inProgress) {
        $controls.SidebarState.Text = "工作区正在创建"
        $controls.SidebarDetail.Text = [string]$State.launch.phaseTitle
        $controls.StateEyebrow.Text = "启动任务仍在进行"
        $controls.StateHeadline.Text = [string]$State.launch.phaseTitle
        $controls.StateCopy.Text = if ($State.launch.progressTitle) {
            "正在执行：$($State.launch.progressTitle)"
        } else {
            [string]$State.launch.phaseDetail
        }
        $controls.PrimaryAction.Content = "正在创建，请稍候"
        $controls.InitState.Text = "已完成"
        $controls.InitState.Foreground = $successBrush
    } elseif (-not $State.docker.running) {
        $controls.SidebarState.Text = "Docker 未运行"
        $controls.SidebarDetail.Text = "启动工作区时会尝试开启"
        $controls.StateEyebrow.Text = "工作区当前已停止"
        $controls.StateHeadline.Text = "准备好时，启动你的工作区"
        $controls.StateCopy.Text = "Kafdino 会先启动 Docker Desktop，再打开隔离的 VS Code 容器窗口。"
        $controls.PrimaryAction.Content = "启动工作区"
        $controls.InitState.Text = "已完成"
        $controls.InitState.Foreground = $successBrush
    } elseif (-not $State.container.exists) {
        $controls.SidebarState.Text = "等待首次启动"
        $controls.SidebarDetail.Text = "将自动创建工作区"
        $controls.StateEyebrow.Text = "环境已经准备好"
        $controls.StateHeadline.Text = "首次启动会自动创建工作区"
        $controls.StateCopy.Text = "Kafdino 会构建镜像并创建隔离容器；首次通常需要 5–30 分钟，工作区和登录状态会保存在独立数据卷中。"
        $controls.PrimaryAction.Content = "创建并启动工作区"
        $controls.InitState.Text = "已完成"
        $controls.InitState.Foreground = $successBrush
    } elseif (-not $State.container.running) {
        $controls.SidebarState.Text = "工作区未运行"
        $controls.SidebarDetail.Text = "环境配置已就绪"
        $controls.StateEyebrow.Text = "环境已经准备好"
        $controls.StateHeadline.Text = "启动工作区，继续上次的内容"
        $controls.StateCopy.Text = "工作区和登录状态保存在独立数据卷中，重新启动不会丢失。"
        $controls.PrimaryAction.Content = "启动工作区"
        $controls.InitState.Text = "已完成"
        $controls.InitState.Foreground = $successBrush
    } else {
        $controls.SidebarState.Text = "工作区运行中"
        $controls.SidebarDetail.Text = "环境状态正常"
        $controls.StateEyebrow.Text = "工作区正在运行"
        $controls.StateHeadline.Text = "一切就绪，可以继续工作"
        $controls.StateCopy.Text = "再次打开会进入同一个隔离工作区；网络和维护操作也可以在面板内完成。"
        $controls.PrimaryAction.Content = "打开工作区"
        $controls.InitState.Text = "已完成"
        $controls.InitState.Foreground = $successBrush
    }

    if ($State.auth -and [bool]$State.auth.callbackPortBusy -and $State.initialized -and
        -not ($State.launch -and [bool]$State.launch.inProgress)) {
        $controls.StateCopy.Text += " 当前登录回调端口正被其他应用使用，但不会阻止工作区启动；需要重新登录时可在容器终端运行 codex login --device-auth。"
    }

    if ($State.launch) {
        $controls.LaunchProgressPanel.Visibility = "Visible"
        $controls.LaunchProgressTitle.Text = if ($State.launch.progressTitle) { [string]$State.launch.progressTitle } else { [string]$State.launch.phaseTitle }
        $controls.LaunchProgressElapsed.Text = "已等待 $(Format-ElapsedTime ([int]$State.launch.elapsedSeconds))"
        $controls.LaunchProgressDetail.Text = if ($State.launch.progressDetail) { [string]$State.launch.progressDetail } else { [string]$State.launch.phaseDetail }
        $controls.LaunchProgressBar.IsIndeterminate = [bool]$State.launch.inProgress
        $controls.LaunchProgressBar.Foreground = if ([bool]$State.launch.timedOut -or [bool]$State.launch.failed) { $dangerBrush } else { Get-Brush "#17465F" }
        if ([bool]$State.launch.inProgress) {
            $controls.PrimaryAction.IsEnabled = $false
        } else {
            $controls.PrimaryAction.Content = "重新尝试创建"
            $controls.PrimaryAction.IsEnabled = (-not $script:activeProcess)
        }
        Set-LaunchPolling -Enabled ([bool]$State.launch.inProgress)
    } else {
        $controls.LaunchProgressPanel.Visibility = "Collapsed"
        $controls.PrimaryAction.IsEnabled = (-not $script:activeProcess)
        Set-LaunchPolling -Enabled $false
    }

    if ($previousLaunchInProgress -and -not ($State.launch -and [bool]$State.launch.inProgress) -and $State.container.running) {
        Show-Toast -Title "工作区已准备好" -Message "容器已经启动，VS Code 可以开始使用。" -Kind success
    } elseif ($previousLaunchInProgress -and $State.launch -and [bool]$State.launch.failed) {
        Show-Toast -Title ([string]$State.launch.phaseTitle) -Message ([string]$State.launch.phaseDetail) -Kind error
    }

    $controls.DockerState.Text = if (-not $State.docker.installed) { "未安装" } elseif ($State.docker.running) { "运行中" } else { "未运行" }
    $controls.DockerState.Foreground = if ($State.docker.running) { $successBrush } elseif ($State.docker.installed) { $warningBrush } else { $dangerBrush }
    $controls.ContainerState.Text = if ($State.container.running) { "运行中" } elseif ($State.container.exists) { "已停止" } else { "尚未创建" }
    $controls.ContainerState.Foreground = if ($State.container.running) { $successBrush } elseif ($State.container.exists) { $warningBrush } else { $mutedBrush }

    if ($State.instance) {
        $controls.ProfileStandard.IsChecked = ($State.instance.profile -eq "standard")
        $controls.ProfileExtended.IsChecked = ($State.instance.profile -eq "extended")
        $controls.PowerPerformance.IsChecked = ($State.instance.powerMode -eq "performance")
        $controls.PowerBalanced.IsChecked = ($State.instance.powerMode -eq "balanced")
        $controls.PowerEco.IsChecked = ($State.instance.powerMode -eq "eco")
        $controls.PowerModeState.Text = switch ([string]$State.instance.powerMode) {
            "balanced" { "均衡" }
            "eco" { "极致省电" }
            default { "性能" }
        }
        $controls.MirrorOfficial.IsChecked = ($State.instance.mirror -eq "official")
        $controls.MirrorChina.IsChecked = ($State.instance.mirror -eq "china")
        $controls.InstallBundledExtensions.IsChecked = [bool]$State.instance.installBundledExtensions
        $controls.ApplyReadableVsCodeSettings.IsChecked = [bool]$State.instance.applyReadableVsCodeSettings
        $controls.OpenVsCodeOnPanelLaunch.IsChecked = [bool]$State.instance.openVsCodeOnPanelLaunch
    }

    if ($State.doctor) {
        $doctorTimeText = Format-LocalTime $State.doctor.checkedAt
        $controls.DoctorReportTime.Text = $doctorTimeText
        $issues = @($State.doctor.issues)
        $overviewDoctorDetail = Get-DoctorOverviewDetail -Issues $issues -TimeText $doctorTimeText
        $controls.OverviewDoctorDetail.ToolTip = if ($issues.Count -eq 1) {
            "$([string]$issues[0].name) · $([string]$issues[0].detail)`n检查于 $doctorTimeText"
        } else {
            "查看检查详情 · $doctorTimeText"
        }
        if ($issues.Count -gt 0) {
            $issueLines = @($issues | ForEach-Object {
                $issueLabel = if ($_.status -eq "FAIL") { "需处理" } else { "提醒" }
                $issueDetail = [string]$_.detail
                if ($_.name -eq "容器实例" -and $issueDetail -match "尚未创建") {
                    $issueDetail = "尚未创建；从总览选择《创建并启动工作区》即可自动创建。"
                }
                "$issueLabel · $($_.name)`n$issueDetail"
            })
            $controls.DoctorIssuesText.Text = $issueLines -join "`n`n"
        } else {
            $controls.DoctorIssuesText.Text = "没有发现需要处理或留意的项目。"
        }

        if ([bool]$State.doctor.isStale) {
            $controls.OverviewDoctorValue.Text = "检查结果已过期"
            $controls.OverviewDoctorValue.Foreground = $warningBrush
            $controls.OverviewDoctorDetail.Text = "点击查看 · 上次 $doctorTimeText"
            $controls.DoctorReportSummary.Text = "结果已过期，建议重新检查"
            $controls.DoctorReportSummary.Foreground = $warningBrush
            $controls.DoctorReportHint.Text = "上次检查已超过 7 天。面板会自动检查，并对明确可安全处理的问题执行修复和复检。"
        } elseif ([int]$State.doctor.fail -gt 0) {
            $controls.OverviewDoctorValue.Text = "$($State.doctor.fail) 项需处理"
            $controls.OverviewDoctorValue.Foreground = $dangerBrush
            $controls.OverviewDoctorDetail.Text = $overviewDoctorDetail
            $controls.DoctorReportSummary.Text = "$($State.doctor.fail) 项需处理"
            $controls.DoctorReportSummary.Foreground = $dangerBrush
            $controls.DoctorReportHint.Text = "查看不会隐藏未解决项目。完成修复后重新检查，结果会自动更新。"
        } elseif ([int]$State.doctor.warn -gt 0) {
            $controls.OverviewDoctorValue.Text = "$($State.doctor.warn) 项提醒"
            $controls.OverviewDoctorValue.Foreground = $warningBrush
            $controls.OverviewDoctorDetail.Text = $overviewDoctorDetail
            $controls.DoctorReportSummary.Text = "$($State.doctor.warn) 项提醒"
            $controls.DoctorReportSummary.Foreground = $warningBrush
            $controls.DoctorReportHint.Text = "查看不会清除仍然存在的提醒。重新检查后，最新结果会自动同步到总览。"
        } else {
            $controls.OverviewDoctorValue.Text = "全部通过"
            $controls.OverviewDoctorValue.Foreground = $successBrush
            $controls.OverviewDoctorDetail.Text = "点击查看 · $doctorTimeText"
            $controls.DoctorReportSummary.Text = "全部检查通过"
            $controls.DoctorReportSummary.Foreground = $successBrush
            $controls.DoctorReportHint.Text = "面板会定时读取最新检查报告；再次检查后这里会自动更新。"
        }
    } else {
        $controls.OverviewDoctorValue.Text = "尚未检查"
        $controls.OverviewDoctorValue.Foreground = $mutedBrush
        $controls.OverviewDoctorDetail.Text = "点击前往检查与维护"
        $controls.DoctorReportTime.Text = "暂无记录"
        $controls.DoctorReportSummary.Text = "尚未运行检查"
        $controls.DoctorReportSummary.Foreground = $mutedBrush
        $controls.DoctorIssuesText.Text = "运行完整检查后，需要处理或留意的项目会显示在这里。"
        $controls.DoctorReportHint.Text = "检查完成后，结果会自动同步到总览。"
    }

    if ($State.backup) {
        $controls.OverviewBackupValue.Text = Format-LocalTime $State.backup.updatedAt
        $controls.OverviewBackupDetail.Text = $State.backup.path
    } else {
        $controls.OverviewBackupValue.Text = "尚无备份"
        $controls.OverviewBackupDetail.Text = "工作稳定后建议备份"
    }

    if ($State.network) {
        $network = $State.network
        if (-not $network.subscriptionDownload) {
            $controls.DownloadRouteStatus.Text = '当前容器需要更新：关闭工作区后通过面板重新启动，等待重建。'
        } elseif ($network.subscriptionDownload.needsConfirmation) {
            $controls.DownloadRouteStatus.Text = '下载设置需要确认，请检查代理地址后重新保存。'
        }
        $modeText = if ($network.mode -eq "auto") { "自动选择" } else { "手动选择" }
        $usesDirectConnection = (-not [bool]$network.enabled) -or ([int]$network.nodeCount -eq 0)
        $controls.OverviewNetworkValue.Text = if ($usesDirectConnection) { "直接连接" } else { $modeText }
        $controls.OverviewNetworkValue.Foreground = if ($network.running) { $successBrush } else { $warningBrush }
        $controls.OverviewNetworkDetail.Text = if ([int]$network.nodeCount -eq 0) { "未添加配置也可正常使用" } else { "$($network.nodeCount) 个节点 · $($network.subscriptionCount) 个订阅" }
        $controls.NetworkUnavailable.Visibility = "Collapsed"
        $controls.NetworkContent.Visibility = "Visible"
        $controls.NetworkStatusTitle.Text = if ([int]$network.nodeCount -eq 0) { "当前使用直接连接" } elseif (-not $network.enabled) { "网络配置已暂停，当前直接连接" } elseif ($network.running) { "网络配置运行中" } else { "网络服务尚未运行" }
        $controls.NetworkStatusDetail.Text = if ([int]$network.nodeCount -eq 0) { "无需额外配置即可正常联网" } else { "$modeText · $($network.nodeCount) 个节点 · $($network.subscriptionCount) 个订阅" }
        $controls.NetworkStatusDot.Background = if ($network.running) { $successBrush } else { $warningBrush }
        $controls.NetworkToggleButton.Content = if ($network.enabled) { "暂停节点隧道" } else { "恢复节点隧道" }
        $controls.NetworkAutoButton.IsEnabled = ($network.mode -ne "auto") -and (-not $script:activeProcess)

        $subscriptions = @($network.subscriptions | ForEach-Object {
            [pscustomobject]@{
                Id = $_.id
                Name = $_.name
                ClientProfile = if ($_.clientProfile) { [string]$_.clientProfile } else { "default" }
                NodeCount = $_.nodeCount
                Status = if ($_.hasError) { "更新失败" } else { "正常" }
            }
        })
        $controls.SubscriptionsGrid.ItemsSource = $subscriptions
        $controls.UpdateSelectedSubscriptionButton.IsEnabled = $false
        $controls.RemoveSubscriptionButton.IsEnabled = $false

        $subscriptionGroups = @{}
        $sourceOrder = 0
        foreach ($subscription in @($network.subscriptions)) {
            $subscriptionGroups[[string]$subscription.id] = [pscustomobject]@{
                Id = [string]$subscription.id
                Name = [string]$subscription.name
                Order = $sourceOrder
            }
            $sourceOrder++
        }
        $otherGroup = [pscustomobject]@{ Id = "other"; Name = "其他来源"; Order = $sourceOrder }
        $nodeIndex = 0
        $nodes = @($network.nodes | ForEach-Object {
            $sourceId = [string]$_.sourceId
            $sourceGroup = if ($sourceId -and $subscriptionGroups.ContainsKey($sourceId)) {
                $subscriptionGroups[$sourceId]
            } else {
                $otherGroup
            }
            $alive = if ($null -eq $_.alive) { $null } else { [bool]$_.alive }
            $delayValue = if ($null -ne $_.delayMs) { [long]$_.delayMs } else { $null }
            $delayIsValid = ($alive -eq $true -and $null -ne $delayValue -and $delayValue -ge 0 -and $delayValue -lt 60000)
            $status = if ($null -eq $alive) { "测速中" } elseif ($alive) { "可用" } else { "不可用" }
            $statusBrush = if ($null -eq $alive) { "#2D6885" } elseif ($alive) { "#2F7258" } else { "#A9433D" }
            $delay = if ($delayIsValid) { "$delayValue ms" } elseif ($alive -eq $false) { "超时" } else { "—" }
            $delayBrush = if (-not $delayIsValid) {
                if ($alive -eq $false) { "#A9433D" } else { "#60747B" }
            } elseif ($delayValue -le 500) {
                "#2F7258"
            } elseif ($delayValue -le 1500) {
                "#A96518"
            } else {
                "#A9433D"
            }
            $item = [pscustomobject]@{
                Id = [string]$_.id
                Name = [string]$_.name
                Scheme = ([string]$_.scheme).ToUpperInvariant()
                Status = $status
                StatusBrush = $statusBrush
                Delay = $delay
                DelayBrush = $delayBrush
                CurrentVisibility = if ($_.id -eq $network.effectiveNodeId) { "Visible" } else { "Collapsed" }
                SourceName = [string]$sourceGroup.Name
                SourceOrder = [int]$sourceGroup.Order
                ItemOrder = $nodeIndex
            }
            $nodeIndex++
            $item
        })
        $nodeView = [System.Windows.Data.CollectionViewSource]::GetDefaultView($nodes)
        if ($nodeView -and $nodes.Count -gt 0) {
            $nodeView.GroupDescriptions.Clear()
            $nodeView.SortDescriptions.Clear()
            $nodeView.GroupDescriptions.Add((New-Object System.Windows.Data.PropertyGroupDescription -ArgumentList "SourceName"))
            $nodeView.SortDescriptions.Add([System.ComponentModel.SortDescription]::new("SourceOrder", [System.ComponentModel.ListSortDirection]::Ascending))
            $nodeView.SortDescriptions.Add([System.ComponentModel.SortDescription]::new("ItemOrder", [System.ComponentModel.ListSortDirection]::Ascending))
        }
        $controls.NodesList.ItemsSource = $nodeView
        $controls.SwitchNodeButton.IsEnabled = $false
        $controls.TestNodesButton.IsEnabled = ($nodes.Count -gt 0) -and [bool]$network.enabled -and (-not $script:activeProcess)
        $controls.NodeEmptyText.Visibility = if ($nodes.Count -eq 0) { "Visible" } else { "Collapsed" }
    } else {
        $controls.OverviewNetworkValue.Text = if ($State.initialized -and -not $State.container.running) { "默认直连" } else { "尚不可用" }
        $controls.OverviewNetworkValue.Foreground = if ($State.initialized -and -not $State.container.running) { $successBrush } else { $mutedBrush }
        $controls.OverviewNetworkDetail.Text = if ($State.container.running) { "正在等待网络服务" } elseif ($State.initialized) { "无需额外配置，启动后即可使用" } else { "完成设置后即可使用" }
        $controls.NetworkUnavailable.Visibility = "Visible"
        $controls.NetworkContent.Visibility = "Collapsed"
        if (-not $State.initialized) {
            $controls.NetworkUnavailableTitle.Text = "请先完成环境设置"
            $controls.NetworkUnavailableCopy.Text = "初始化完成并启动工作区后，即可在这里管理订阅和节点。"
        } elseif (-not $State.container.running) {
            $controls.NetworkUnavailableTitle.Text = "工作区容器尚未运行"
            $controls.NetworkUnavailableCopy.Text = "回到总览启动工作区；未添加任何网络配置时也会保持直接连接。"
        } else {
            $controls.NetworkUnavailableTitle.Text = "正在等待网络状态"
            $controls.NetworkUnavailableCopy.Text = "请稍后刷新；若持续不可用，可在检查与维护中运行完整检查。"
        }
        $controls.SubscriptionsGrid.ItemsSource = $null
        $controls.NodesList.ItemsSource = $null
        $controls.UpdateSelectedSubscriptionButton.IsEnabled = $false
        $controls.RemoveSubscriptionButton.IsEnabled = $false
        $controls.TestNodesButton.IsEnabled = $false
        $controls.SwitchNodeButton.IsEnabled = $false
    }
}

function Refresh-PanelState {
    param([switch]$Quiet, [switch]$Background)
    $quietRefresh = [bool]$Quiet
    $completion = {
        param($exitCode, $output)
        if ($exitCode -ne 0) {
            if (-not $quietRefresh) { Show-Toast -Title "状态读取失败" -Message ($output.Trim()) -Kind error }
            return
        }
        try {
            $snapshot = $output.Trim() | ConvertFrom-Json
            Update-PanelState $snapshot
            Invoke-AutoMaintenanceIfDue $snapshot
            if (-not $quietRefresh) { Show-Toast -Title "状态已刷新" -Message "面板显示的是最新环境状态。" -Kind info }
        } catch {
            Show-Toast -Title "状态格式异常" -Message "无法识别状态响应，请运行完整检查。" -Kind error
        }
    }.GetNewClosure()
    Start-PanelTask -Action "Snapshot" -BusyMessage "正在读取工作区状态…" -Silent:$Background -OnComplete $completion
}

function Complete-StandardOperation {
    param(
        $ExitCode,
        $Output,
        [string]$SuccessMessage,
        [string]$OperationName = "操作"
    )
    Show-TaskLog $Output
    if ($ExitCode -eq 0) {
        Show-Toast -Title "$OperationName完成" -Message $SuccessMessage -Kind success
        Refresh-PanelState -Quiet
    } else {
        $message = Get-OperationFailureMessage `
            -Output $Output `
            -Fallback "$OperationName失败，请查看操作详情。"
        Show-Toast -Title "$OperationName失败" -Message $message -Kind error
    }
}

function Write-PanelErrorLog {
    param(
        [Parameter(Mandatory = $true)][System.Exception]$Exception,
        [string]$Context = "面板事件"
    )
    try {
        $logDirectory = Join-Path $rootPath ".local\logs"
        if (-not (Test-Path -LiteralPath $logDirectory)) {
            New-Item -ItemType Directory -Path $logDirectory -Force | Out-Null
        }
        $logPath = Join-Path $logDirectory "panel-last-error.log"
        $content = @(
            "时间：$([DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss'))",
            "位置：$Context",
            "错误：$($Exception.Message)",
            "详情：$($Exception.ToString())"
        ) -join "`r`n"
        [System.IO.File]::WriteAllText($logPath, $content + "`r`n", (New-Object System.Text.UTF8Encoding($true)))
    } catch {}
}

function Invoke-AutoMaintenanceIfDue {
    param($State)

    if ($script:autoMaintenanceStarted -or -not $State.initialized -or
        ($State.launch -and [bool]$State.launch.inProgress)) { return }
    $due = ($null -eq $State.doctor -or [bool]$State.doctor.isStale)
    if (-not $due) { return }

    $script:autoMaintenanceStarted = $true
    Start-PanelTask -Action "AutoMaintain" -BusyMessage "检查结果已超过 7 天，正在自动检查并处理可修复问题…" -OnComplete {
        param($exitCode, $output)
        Show-TaskLog $output
        if ($exitCode -eq 0) {
            Show-Toast -Title "定期检查完成" -Message "可安全处理的问题已自动修复并完成复检。" -Kind success
        } else {
            Show-Toast -Title "定期检查需要关注" -Message "自动处理已完成，仍有项目需要手动查看。" -Kind warning
            Set-Page "Maintenance"
        }
        Refresh-PanelState -Quiet
    }
}

$script:lastUnhandledUiException = $null
$window.Dispatcher.Add_UnhandledException({
    param($sender, $eventArgs)
    $script:lastUnhandledUiException = $eventArgs.Exception
    Write-PanelErrorLog -Exception $eventArgs.Exception -Context "WPF 未处理事件"
    $eventArgs.Handled = $true
    try {
        Show-Toast -Title "页面暂时无法更新" -Message "已保留面板并记录详细原因；请刷新后重试。" -Kind error
    } catch {}
})

$controls.NavOverview.Add_Click({ Set-Page "Overview" })
$controls.NavSetup.Add_Click({ Set-Page "Setup" })
$controls.NavNetwork.Add_Click({
    try {
        Set-Page "Network"
    } catch {
        Write-PanelErrorLog -Exception $_.Exception -Context "打开网络配置"
        Show-Toast -Title "网络页面暂时无法打开" -Message "面板仍可继续使用；详细原因已写入本地日志。" -Kind error
    }
})
$controls.NavMaintenance.Add_Click({ Set-Page "Maintenance" })
$controls.OverviewSetupButton.Add_Click({ Set-Page "Setup" })
$controls.OverviewNetworkButton.Add_Click({ Set-Page "Network" })
$controls.OverviewDoctorCard.Add_Click({
    Set-Page "Maintenance"
    $controls.DoctorReportPanel.BringIntoView()
    if (-not $script:activeProcess) { Refresh-PanelState -Quiet -Background }
})
$controls.RefreshButton.Add_Click({ Refresh-PanelState })
$controls.RefreshNetworkButton.Add_Click({ Refresh-PanelState })
$controls.NetworkScrollViewer.Add_PreviewMouseWheel({
    param($sender, $eventArgs)
    $wheelSteps = [double]$eventArgs.Delta / 120.0
    $targetOffset = $sender.VerticalOffset - ($wheelSteps * 72.0)
    $targetOffset = [Math]::Max(0, [Math]::Min($sender.ScrollableHeight, $targetOffset))
    $sender.ScrollToVerticalOffset($targetOffset)
    $eventArgs.Handled = $true
})

$startWorkspace = {
    param([switch]$Automatic)

    if (-not $Automatic -and (-not $script:currentState -or -not $script:currentState.initialized -or -not $script:currentState.docker.installed)) {
        Set-Page "Setup"
        return
    }
    if ($script:currentState -and $script:currentState.launch -and [bool]$script:currentState.launch.inProgress) {
        Show-Toast -Title "工作区仍在创建" -Message "面板正在持续跟踪，请不要重复启动。" -Kind info
        return
    }
    $automaticLaunch = [bool]$Automatic
    $completion = {
        param($exitCode, $output)
        Show-TaskLog $output
        if ($exitCode -eq 0 -and $output -match "codex login --device-auth") {
            Show-Toast -Title "工作区准备已开始" -Message "面板会持续跟踪进度；1455 被占用不影响创建，需要登录时可使用设备码。" -Kind warning
            Refresh-PanelState -Quiet
        } elseif ($exitCode -eq 0) {
            Show-Toast -Title "工作区准备已开始" -Message "VS Code 已打开，面板会持续跟踪容器状态。" -Kind info
            Refresh-PanelState -Quiet
        } else {
            $message = ($output.Trim() -split "`r?`n" | Select-Object -Last 1)
            if (-not $message) { $message = "启动请求未能完成，请查看详情。" }
            Show-Toast -Title "无法开始创建" -Message $message -Kind error
            if ($automaticLaunch) { Refresh-PanelState -Quiet }
        }
    }.GetNewClosure()
    Start-PanelTask -Action "Start" -BusyMessage "正在打开隔离工作区…" -OnComplete $completion
}
$controls.PrimaryAction.Add_Click({ & $startWorkspace })

$runDoctor = {
    Start-PanelTask -Action "DoctorAndAutoRepair" -BusyMessage "正在检查；可安全处理的问题将自动修复并复检…" -OnComplete {
        param($exitCode, $output)
        Show-TaskLog $output
        Set-Page "Maintenance"
        if ($exitCode -eq 0) {
            Show-Toast -Title "检查完成" -Message "自动修复与复检已完成，没有遗留的阻止项。" -Kind success
        } else {
            Show-Toast -Title "检查发现问题" -Message "请查看操作详情；需要时可执行安全修复。" -Kind warning
        }
        Refresh-PanelState -Quiet
    }
}
$controls.OverviewDoctorButton.Add_Click($runDoctor)
$controls.DoctorButton.Add_Click($runDoctor)

$runBackup = {
    Start-PanelTask -Action "Backup" -BusyMessage "正在创建一致性备份，请不要关闭面板…" -OnComplete {
        param($exitCode, $output)
        Complete-StandardOperation $exitCode $output "备份已完成并通过完整性检查。" "备份"
    }
}
$controls.OverviewBackupButton.Add_Click({ Set-Page "Maintenance"; & $runBackup })
$controls.BackupButton.Add_Click($runBackup)
$controls.OpenBackupFolderButton.Add_Click({
    $backupDirectory = Join-Path $rootPath ".local\backups"
    try {
        if (-not (Test-Path -LiteralPath $backupDirectory -PathType Container)) {
            New-Item -ItemType Directory -Path $backupDirectory -Force | Out-Null
        }
        Start-Process -FilePath "explorer.exe" `
            -ArgumentList (ConvertTo-CommandLineArgument $backupDirectory) `
            -ErrorAction Stop | Out-Null
    } catch {
        Write-PanelErrorLog -Exception $_.Exception -Context "打开备份文件夹"
        Show-Toast -Title "无法打开备份文件夹" -Message $_.Exception.Message -Kind error
    }
})

$controls.SaveSetupButton.Add_Click({
    $parameters = @{
        Profile = if ($controls.ProfileExtended.IsChecked) { "extended" } else { "standard" }
        Mirror = if ($controls.MirrorChina.IsChecked) { "china" } else { "official" }
        PowerMode = if ($controls.PowerEco.IsChecked) { "eco" } elseif ($controls.PowerBalanced.IsChecked) { "balanced" } else { "performance" }
        BundledExtensions = if ($controls.InstallBundledExtensions.IsChecked) { "enabled" } else { "disabled" }
        ReadableVsCodeSettings = if ($controls.ApplyReadableVsCodeSettings.IsChecked) { "enabled" } else { "disabled" }
        OpenVsCodeOnPanelLaunch = if ($controls.OpenVsCodeOnPanelLaunch.IsChecked) { "enabled" } else { "disabled" }
        NoShortcut = -not [bool]$controls.CreateShortcut.IsChecked
        NoListener = -not [bool]$controls.StartListener.IsChecked
    }
    Start-PanelTask -Action "Setup" -Parameters $parameters -BusyMessage "正在保存设置并准备隔离环境…" -OnComplete {
        param($exitCode, $output)
        if ($exitCode -eq 0) { Set-Page "Overview" }
        Complete-StandardOperation $exitCode $output "环境设置已保存，可以启动工作区。" "环境设置"
    }
})

$controls.RepairButton.Add_Click({
    Start-PanelTask -Action "RepairAndRecheck" -BusyMessage "正在重建安全配置，完成后会自动复检…" -OnComplete {
        param($exitCode, $output)
        Complete-StandardOperation $exitCode $output "安全配置已修复并完成复检，工作区数据保持不变。" "安全修复"
    }
})

$controls.RotateTokenButton.Add_Click({
    Start-PanelTask -Action "RotateToken" -BusyMessage "正在轮换通知凭据…" -OnComplete {
        param($exitCode, $output)
        Complete-StandardOperation $exitCode $output "通知凭据已轮换，无需重建容器。" "凭据轮换"
    }
})

$controls.ChooseRestoreButton.Add_Click({
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = "选择包含 manifest.json、workspace.tgz 和 home.tgz 的备份目录"
    $dialog.ShowNewFolderButton = $false
    $backupRoot = Join-Path $rootPath ".local\backups"
    if (Test-Path -LiteralPath $backupRoot) { $dialog.SelectedPath = $backupRoot }
    if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $script:restorePath = $dialog.SelectedPath
        $controls.RestorePathText.Text = $script:restorePath
        $controls.RestoreButton.IsEnabled = $true
    }
    $dialog.Dispose()
})

$controls.RestoreButton.Add_Click({
    if (-not $script:restorePath) { return }
    $restoreTargetName = Split-Path -Leaf ($script:restorePath.TrimEnd('\', '/'))
    if ([string]::IsNullOrWhiteSpace($restoreTargetName)) { $restoreTargetName = $script:restorePath }
    $answer = [System.Windows.MessageBox]::Show(
        "恢复并切换到《$restoreTargetName》？`n`n系统会先将当前工作区保存为恢复前备份到 .local\backups，再导入所选备份并切换到新卷。原数据卷不会删除，可用恢复前备份回退。`n`n如果工作区正在运行，当前 VS Code 连接会被关闭，恢复后的工作区会自动重新打开。`n`n继续执行？",
        "确认恢复并切换",
        [System.Windows.MessageBoxButton]::YesNo,
        [System.Windows.MessageBoxImage]::Question,
        [System.Windows.MessageBoxResult]::No
    )
    if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { return }
    Start-PanelTask -Action "Restore" -Parameters @{ BackupDirectory = $script:restorePath } -BusyMessage "正在保存当前工作区，再恢复并切换；请不要关闭面板…" -OnComplete {
        param($exitCode, $output)
        Show-TaskLog $output
        if ($exitCode -eq 0) {
            if ($output -match "未能自动打开") {
                Show-Toast -Title "已恢复并切换" -Message "恢复前备份已保存到 .local\backups，但工作区未能自动打开；请回到总览重新启动，或运行 maintenance\Start.cmd。" -Kind warning
            } else {
                Show-Toast -Title "恢复并切换完成" -Message "当前状态已保存到 .local\backups，工作区已切换到所选备份。" -Kind success
            }
            Refresh-PanelState -Quiet
        } else {
            $message = Get-OperationFailureMessage `
                -Output $output `
                -Fallback "恢复并切换失败；当前工作区仍使用原数据卷。"
            Show-Toast -Title "恢复并切换失败" -Message $message -Kind error
        }
    }
})

$controls.FreshWorkspaceButton.Add_Click({
    $answer = [System.Windows.MessageBox]::Show(
        "备份并创建新卷？`n`n系统会先把当前 workspace 和 home 状态完整备份到 .local\backups，然后创建空白 workspace 和全新的 home 卷。只迁移 Codex 登录、CodexSwitch 已保存账户、已安装 skills，以及 VS Code 的 settings.json；其他缓存、历史、SSH、Git 和扩展状态不会迁移。`n`n当前 VS Code 连接会被关闭，原数据卷不会删除。`n`n继续执行？",
        "确认备份并创建新卷",
        [System.Windows.MessageBoxButton]::YesNo,
        [System.Windows.MessageBoxImage]::Question,
        [System.Windows.MessageBoxResult]::No
    )
    if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { return }
    Start-PanelTask -Action "FreshWorkspace" -BusyMessage "正在备份当前状态并创建全新工作区；请不要关闭面板…" -OnComplete {
        param($exitCode, $output)
        Show-TaskLog $output
        if ($exitCode -eq 0) {
            if ($output -match "未能自动打开") {
                Show-Toast -Title "新卷已创建" -Message "选定状态已迁移，但工作区未能自动打开；请回到总览重新启动。" -Kind warning
            } else {
                Show-Toast -Title "新卷已创建并切换" -Message "workspace 和 home 已重建；Codex 登录、CodexSwitch 账户、skills 与 settings.json 已保留。" -Kind success
            }
            Refresh-PanelState -Quiet
        } else {
            $message = Get-OperationFailureMessage `
                -Output $output `
                -Fallback "创建新卷失败；当前工作区仍使用原数据卷。"
            Show-Toast -Title "创建新卷失败" -Message $message -Kind error
        }
    }
})

function Start-NetworkOperation {
    param(
        [string]$Action,
        [hashtable]$Parameters = @{},
        [AllowNull()][string]$InputText = $null,
        [string]$Message,
        [string]$SuccessTitle = "网络设置已更新",
        [string]$SuccessMessage = "最新状态将在片刻后显示。"
    )
    $completionTitle = $SuccessTitle
    $completionMessage = $SuccessMessage
    $completion = {
        param($exitCode, $output)
        if ($exitCode -eq 0) {
            Show-Toast -Title $completionTitle -Message $completionMessage -Kind success
            Refresh-PanelState -Quiet
        } else {
            Show-TaskLog $output
            $message = Get-OperationFailureMessage -Output $output -Fallback "网络操作失败，请查看下方详细日志。"
            Show-Toast -Title "网络操作未完成" -Message $message -Kind error
        }
    }.GetNewClosure()
    Start-PanelTask -Action $Action -Parameters $Parameters -InputText $InputText -BusyMessage $Message -OnComplete $completion
}

function Show-DownloadSettings {
    try {
        $settings = Get-SubscriptionDownloadSettings -Root $rootPath
        $controls.DownloadMode.SelectedIndex = switch ($settings.mode) { 'local' { 1 }; 'custom' { 2 }; default { 0 } }
        $controls.DownloadAddress.Text = if ($settings.mode -eq 'local') { ([Uri]$settings.endpoint).Port.ToString() } else { [string]$settings.endpoint }
        $controls.DownloadRouteStatus.Text = if ($settings.needsConfirmation) { '电脑已变更，请确认代理地址并重新保存。' } elseif ($settings.mode -eq 'auto') { '已保存：自动选择下载路径' } else { "已保存：$($settings.endpoint)" }
    } catch { $controls.DownloadRouteStatus.Text = '下载设置无法读取，请重新保存。' }
}
$controls.DownloadMode.Add_SelectionChanged({
    $controls.DownloadAddress.IsEnabled = $controls.DownloadMode.SelectedIndex -ne 0
    $controls.DownloadAddressLabel.Text = if ($controls.DownloadMode.SelectedIndex -eq 2) { 'HTTP 代理地址，例如 http://proxy.example:8080' } else { '本机 HTTP / Mixed 代理端口（请查看代理软件设置）' }
})
$controls.SaveDownloadSettings.Add_Click({
    if ($script:activeProcess) { return }
    try {
        $mode = @('auto','local','custom')[$controls.DownloadMode.SelectedIndex]
        Set-SubscriptionDownloadSettings -Root $rootPath -Mode $mode -Address $controls.DownloadAddress.Text
        Show-DownloadSettings
        Show-Toast -Title '订阅下载设置已保存' -Message '添加订阅、手动更新与启动时自动更新将使用同一设置。' -Kind success
    } catch { Show-Toast -Title '设置未保存' -Message $_.Exception.Message -Kind error }
})
$controls.TestDownloadSettings.Add_Click({
    if ($script:activeProcess) { return }
    Start-PanelTask -Action 'NetworkDownloadTest' -BusyMessage '正在检测已保存的代理与订阅下载…' -OnComplete {
        param($exitCode, $output)
        Show-TaskLog $output
        if ($exitCode -eq 0) { Show-Toast -Title '下载检测完成' -Message $output.Trim() -Kind success }
        else { Show-Toast -Title '下载检测未通过' -Message (Get-OperationFailureMessage -Output $output -Fallback '请查看详细日志。') -Kind error }
    }
})
Show-DownloadSettings
$controls.DownloadAddress.IsEnabled = $controls.DownloadMode.SelectedIndex -ne 0

$controls.AddSubscriptionButton.Add_Click({
    $secretUrl = $controls.SubscriptionUrl.Password
    if ([string]::IsNullOrWhiteSpace($secretUrl)) {
        Show-Toast -Title "还缺少订阅地址" -Message "请粘贴 HTTP 或 HTTPS 订阅地址。" -Kind warning
        $controls.SubscriptionUrl.Focus() | Out-Null
        return
    }
    $name = $controls.SubscriptionName.Text.Trim()
    Start-NetworkOperation -Action "NetworkSubscribe" -Parameters @{ NetworkName = $name; NetworkClientProfile = @("default", "v2rayn")[$controls.SubscriptionClientMode.SelectedIndex] } -InputText $secretUrl -Message "正在安全地读取并更新订阅…"
    $controls.SubscriptionUrl.Clear()
    $secretUrl = $null
})

$controls.UpdateSubscriptionsButton.Add_Click({
    Start-NetworkOperation -Action "NetworkUpdate" -Message "正在更新全部订阅…"
})

$controls.UpdateSelectedSubscriptionButton.Add_Click({
    $selected = $controls.SubscriptionsGrid.SelectedItem
    if (-not $selected) {
        Show-Toast -Title "请先选择订阅" -Message "在订阅表中选择要更新的一行。" -Kind warning
        return
    }
    Start-NetworkOperation -Action "NetworkUpdate" -Parameters @{ NetworkId = $selected.Id; NetworkClientProfile = @("default", "v2rayn")[$controls.SelectedSubscriptionClientMode.SelectedIndex] } `
        -Message "正在更新订阅《$($selected.Name)》提供的节点…" `
        -SuccessTitle "所选订阅已更新" `
        -SuccessMessage "已重新读取订阅《$($selected.Name)》并刷新它提供的节点。"
})

$controls.TestNodesButton.Add_Click({
    Start-NetworkOperation -Action "NetworkTest" -Message "正在并发测试节点延迟…" -SuccessTitle "节点测速已更新" -SuccessMessage "已显示最新结果；少数较慢节点可能仍在后台完成检测。"
})

$controls.NetworkAutoButton.Add_Click({
    Start-NetworkOperation -Action "NetworkAuto" -Message "正在恢复自动健康选择…"
})

$controls.NetworkToggleButton.Add_Click({
    $action = if ($script:currentState.network.enabled) { "NetworkDisable" } else { "NetworkEnable" }
    $message = if ($action -eq "NetworkDisable") { "正在切换为容器直接出网…" } else { "正在恢复节点隧道…" }
    Start-NetworkOperation -Action $action -Message $message
})

$controls.SwitchNodeButton.Add_Click({
    $selected = $controls.NodesList.SelectedItem
    if (-not $selected) {
        Show-Toast -Title "请先选择节点" -Message "在对应订阅分组中选择一个节点，然后再使用。" -Kind warning
        return
    }
    Start-NetworkOperation -Action "NetworkSwitch" -Parameters @{ NetworkId = $selected.Id } -Message "正在切换到所选节点…"
})

$controls.NodesList.Add_SelectionChanged({
    $controls.SwitchNodeButton.IsEnabled = ($null -ne $controls.NodesList.SelectedItem) -and (-not $script:activeProcess)
})

$controls.SubscriptionsGrid.Add_SelectionChanged({
    $hasSelection = ($null -ne $controls.SubscriptionsGrid.SelectedItem) -and (-not $script:activeProcess)
    $controls.SelectedSubscriptionClientMode.IsEnabled = $hasSelection
    $controls.SelectedSubscriptionClientMode.SelectedIndex = if ($hasSelection -and $controls.SubscriptionsGrid.SelectedItem.ClientProfile -eq 'v2rayn') { 1 } else { 0 }
    $controls.UpdateSelectedSubscriptionButton.IsEnabled = $hasSelection
    $controls.RemoveSubscriptionButton.IsEnabled = $hasSelection
})

$controls.RemoveSubscriptionButton.Add_Click({
    $selected = $controls.SubscriptionsGrid.SelectedItem
    if (-not $selected) {
        Show-Toast -Title "请先选择订阅" -Message "在订阅表中选择要移除的一行。" -Kind warning
        return
    }
    $answer = [System.Windows.MessageBox]::Show(
        "将移除订阅《$($selected.Name)》以及它提供的节点。其他订阅不会受影响。`n`n是否继续？",
        "确认移除订阅",
        [System.Windows.MessageBoxButton]::YesNo,
        [System.Windows.MessageBoxImage]::Warning,
        [System.Windows.MessageBoxResult]::No
    )
    if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { return }
    Start-NetworkOperation -Action "NetworkRemoveSubscription" -Parameters @{ NetworkId = $selected.Id } -Message "正在移除所选订阅…"
})

$controls.HideLogButton.Add_Click({ $controls.TaskLogPanel.Visibility = "Collapsed" })
$controls.ToastClose.Add_Click({
    if ($script:toastTimer) { $script:toastTimer.Stop() }
    $controls.Toast.Visibility = "Collapsed"
})

$window.Add_Closing({
    param($sender, $eventArgs)
    if ($script:activeProcess -and -not $script:closingAllowed) {
        if (@("Snapshot", "Start") -contains [string]$script:activeAction) {
            # Snapshot is read-only status polling, and Start only prepares the
            # VS Code handoff. Docker can leave either CLI path blocked, so
            # neither is allowed to make the panel impossible to close.
            $script:closingAllowed = $true
            Stop-ActivePanelTask -TerminateProcessTree
        } else {
            $eventArgs.Cancel = $true
            Show-Toast -Title "操作仍在进行" -Message "为避免中断设置或数据操作，请等待当前操作完成后再关闭面板。" -Kind warning
        }
    }
    if (-not $eventArgs.Cancel -and $script:stateTimer) { $script:stateTimer.Stop() }
    if (-not $eventArgs.Cancel -and $script:launchPollTimer) { $script:launchPollTimer.Stop() }
})

$window.Add_ContentRendered({
    $autoLaunch = $false
    try {
        $instance = Get-KfdInstance -Root $rootPath
        $autoLaunch = ($null -ne $instance -and [bool]$instance.openVsCodeOnPanelLaunch)
    } catch {}
    if ($autoLaunch) {
        # Read only the local preference before starting. The slower Docker,
        # container, network, doctor, and backup snapshot runs after VS Code has
        # been handed off, so it cannot delay the automatic launch request.
        & $startWorkspace -Automatic
    } else {
        Refresh-PanelState -Quiet
    }
    if (-not $script:stateTimer) {
        $script:stateTimer = New-Object System.Windows.Threading.DispatcherTimer
        $script:stateTimer.Interval = [TimeSpan]::FromSeconds(30)
        $script:stateTimer.Add_Tick({
            if (-not $script:activeProcess -and $window.IsVisible) {
                Refresh-PanelState -Quiet -Background
            }
        })
        $script:stateTimer.Start()
    }
})
if ($ValidateNetworkView) {
    $snapshotOutput = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $taskPath -Action Snapshot 2>&1
    if ($LASTEXITCODE -ne 0) { throw ($snapshotOutput -join "`n") }
    $snapshot = ($snapshotOutput -join "`n") | ConvertFrom-Json
    if (-not $snapshot.network) {
        $snapshot.container.running = $true
        $snapshot.network = @'
{"enabled":true,"running":true,"mode":"auto","activeNodeId":"node-a","effectiveNodeId":"node-b","nodeCount":3,"subscriptionCount":2,"subscriptions":[{"id":"source-a","name":"订阅 A","nodeCount":2,"hasError":false},{"id":"source-b","name":"订阅 B","nodeCount":1,"hasError":false}],"nodes":[{"id":"node-a","name":"东京节点","scheme":"vless","sourceId":"source-a","alive":true,"delayMs":411},{"id":"node-b","name":"台湾节点","scheme":"vless","sourceId":"source-a","alive":null,"delayMs":99999999},{"id":"node-c","name":"新加坡节点","scheme":"trojan","sourceId":"source-b","alive":false,"delayMs":99999999}]}
'@ | ConvertFrom-Json
    }
    Set-Page "Network"
    Update-PanelState $snapshot
    $window.Measure((New-Object System.Windows.Size 1180, 780))
    $window.Arrange((New-Object System.Windows.Rect 0, 0, 1180, 780))
    $window.UpdateLayout()
    if ($script:lastUnhandledUiException) {
        throw "网络页布局触发 WPF 异常：$($script:lastUnhandledUiException.Message)"
    }
    Write-Output "Kafdino 网络页真实状态与布局有效：$($controls.NodesList.Items.Count) 个节点。"
    return
}
if ($ValidateHandlersOnly) {
    Write-Output "Kafdino 控制面板事件处理器映射有效。"
    return
}
try {
    $window.ShowDialog() | Out-Null
} catch {
    Write-PanelErrorLog -Exception $_.Exception -Context "窗口主循环"
    throw
}
