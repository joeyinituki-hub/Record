# ADR-0003：使用薄 Windows 控制面

状态：已接受

## 决策

使用 Windows Forms 启动器加上可审计的 PowerShell 生命周期脚本，不分叉 Hermes Desktop，也不把状态放进程序目录。

## 原因

- Windows 自带运行环境，无需安装 Node、Electron 或 .NET SDK。
- 双击可用，同时保留清晰的命令行排障入口。
- 所有 Hermes 业务功能仍来自固定的上游镜像。
- 程序目录可移动，状态通过稳定实例名保持。

## 后果

- 聊天 UI 使用浏览器而非内嵌 WebView。
- 启动器不是独立编译的 EXE；主入口使用 `wscript.exe` 承载的 `.vbs`，从而不创建控制台窗口。
- `.cmd` 只保留为向后兼容跳转层，桌面快捷方式直接指向 `.vbs`。
- 终端和 ChatGPT Plus 设备登录有真实交互需求，因此仍会按需打开控制台；其他 GUI 操作在后台无窗口执行，并将结果返回 GUI。
