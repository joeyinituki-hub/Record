# 测试与验收

## 本地静态测试

```powershell
.\scripts\verify.ps1
```

检查：

- PowerShell 和 Python 语法。
- Compose 中不存在 mihomo、9090、host network 或 Docker Socket。
- Hermes 的用户、只读根文件系统和 capability 设置。
- Dashboard 只绑定 127.0.0.1。
- TUN 模式不存在代理环境变量。
- egress-guard 含私网阻断和公网协议规则。
- 备份和导出过滤逻辑。
- 必需维护文档和架构决策记录。

## 容器验收

安装并启动后运行：

```powershell
.\scripts\hermes-v2.ps1 diagnose
```

验收条件：

- Hermes 实际 UID 为 10000。
- 没有 root Hermes 进程、Docker Socket或特权模式。
- 根文件系统和 `/input` 不可写。
- LAN/宿主地址的防火墙规则存在。
- Dashboard 仅发布到 `127.0.0.1:<实例端口>` 且认证有效；默认 9119，冲突时自动使用 9120–9299。
- 在 9119 已被 v1 占用的情况下，验证 v2 自动选择 9120、GUI 重新读取端口且启停正常。
- 容器可以访问公网。
- v2rayN 运行时，Windows 与容器公网出口一致。

## Windows 路径测试

发布前把 `v2` 复制到同时包含空格和中文的目录，完成启动、终端、导入、备份和停止。随后再次移动目录，确认仍使用原来的命名卷和实例数据。

## 版本升级测试

每次 Hermes 或 v2rayN 大版本变化至少验证：

- `hermes auth add openai-codex`。
- `hermes auth status openai-codex`。
- Gateway 与 Dashboard 启动。
- 一个真实的 Plus 模型请求。
- v2rayN TUN 下的 HTTP、DNS、Git HTTPS 和 UDP。
- TUN 关闭后的直接联网告警符合文档，不误称为 fail-closed。
