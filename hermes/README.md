# Hermes Secure v2

> 最新使用方案。独立的旧版保存在 [legacy](legacy/README.md)，两者的网络配置、实例数据和启动入口不同。请在各自目录操作，避免同时占用相同端口。


这是一个面向 Windows + Docker Desktop 的 Hermes Agent 包装层，目标是：

- 双击即可启动，不要求放在固定文件夹。
- Hermes 使用 ChatGPT Plus/Codex 订阅额度，不要求 OpenAI API Key。
- 直接使用 Windows 上已有的 v2rayN TUN，不再维护容器内 mihomo。
- 保留容器隔离：Hermes 不能访问 Windows、局域网、其他容器或 Docker 控制接口。
- 尽量不修改 Hermes 源码，使上游升级容易验证和回滚。

## 第一次使用

需要 Windows 10/11、Docker Desktop（Linux containers）和已经可用的 v2rayN TUN。

1. 双击 `Hermes-V2.vbs`（推荐，无黑色控制台窗口）。
2. 点击“安装 / 修复”，等待镜像下载和构建完成。
3. 点击“启动并打开聊天”。
4. 点击“登录 ChatGPT Plus”，按终端显示的设备码在浏览器完成登录。
5. 启动器中的“复制面板密码”可以复制 Dashboard 用户名和随机密码。

程序文件可以移动。Hermes 数据、凭据、导入文件和备份位于：

```text
%LOCALAPPDATA%\HermesSecure\v2\instances\default
```

所以移动或删除本目录不会直接删除 Hermes 数据。

`Hermes-V2.cmd`、`Start-Hermes-V2.cmd` 和 `Stop-Hermes-V2.cmd` 仅作为旧入口兼容层，
会立即转交给对应的无窗口 `.vbs` 启动器。由于 `.cmd` 本身由 Windows 控制台宿主打开，
直接双击时仍可能出现一瞬间的闪烁；桌面快捷方式和推荐入口均直接指向 `.vbs`，不会出现黑框。

Dashboard 默认使用 `127.0.0.1:9119`。如果该端口已被 v1 或其他程序占用，v2 会自动从
`9120–9299` 选择可用端口，并让 GUI、浏览器入口和诊断同步使用新地址。

## v2rayN 设置

采用透明 TUN，不需要开启“额外 Mixed 监听端口”，也不会读取或修改 v2rayN 的配置文件。

你提供的 v2rayN 7.24.3 截图中：

- “自动路由”和“严格路由”已开启，可以保留。
- “旧版 TUN 保护”已开启；界面旁的说明表明当前 TUN 入口由 sing-box 提供。
- “Core 类型设置”里的 Xray 表示节点协议 Core，并不表示 TUN 入口一定是 Xray。
- IPv6 已关闭，与 v2 的 IPv4-only 容器策略一致。

v2 只测试最终联网行为，不依赖适配器名称、配置字段、安装目录或具体 Core，因此切换 sing-box/Xray 或升级 v2rayN 时通常无需修改 Hermes。

详细说明见 [V2RAY-TUN.md](docs/V2RAY-TUN.md)。

## 常用功能

- “Hermes 终端”：打开容器内 UID 10000 的完整 Bash 终端。
- “添加 API Key”：按服务选择并粘贴 Key。
- “导入 .env”：只导入允许的 API Key/Token，不接受任意环境变量。
- “导入文件”：复制到只读输入区，Hermes 内路径为 `/input`。
- “导出成果”：安全导出 `/opt/data/outbox`。
- “备份”：备份状态和工作区，默认排除 API Key 与 OAuth Token。
- “网络 / 安全诊断”：检查实际容器权限、端口、网络隔离、v2rayN 进程和当前出口。

命令行入口仍然保留，便于维护：

```powershell
.\scripts\hermes-v2.ps1 help
.\scripts\hermes-v2.ps1 start -Open
.\scripts\hermes-v2.ps1 diagnose
```

## 设计取舍

v2 删除了：

- mihomo 容器、节点订阅和配置。
- mihomo 9090 控制端口与外部 Dashboard。
- tinyproxy 和 `HTTP_PROXY`/`HTTPS_PROXY` 环境变量。
- Codex app-server 运行时及第二份认证。

v2 保留了：

- 非 root Hermes。
- 只读容器根文件系统。
- Docker/LAN/宿主机隔离。
- 本机回环 Dashboard 和强制密码。
- 显式文件导入导出。
- 版本锁定、备份、诊断和更新前验证。

完整结构见 [ARCHITECTURE.md](docs/ARCHITECTURE.md)，剩余风险见 [SECURITY.md](docs/SECURITY.md)。
