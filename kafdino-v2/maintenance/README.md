# 维护与命令行入口

日常使用请从项目根目录的 `Panel.vbs` 开始。它提供初始化、启动、网络配置、检查、修复、备份、恢复和通知凭据轮换。

本目录中的 `.cmd` 仅用于以下场景：

- 面板无法启动时的故障恢复；
- 需要文字菜单或脚本化调用时；
- 需要传递命令行参数时，例如 `Setup.cmd -Profile extended`。

这些入口不会复制登录状态或工作区数据。它们只是调用项目根目录 `host` 下的 PowerShell 实现。

| 文件 | 用途 |
|---|---|
| `Setup.cmd` | 命令行初始化与参数化设置 |
| `Start.cmd` | 直接启动工作区 |
| `Network.cmd` | 文字版网络菜单 |
| `Doctor.cmd` | 直接运行检查 |
| `Repair.cmd` | 直接运行安全修复 |
| `Backup.cmd` | 创建一致性备份 |
| `Restore.cmd` | 恢复并切换备份 |
| `Rotate-Token.cmd` | 轮换通知 token |
