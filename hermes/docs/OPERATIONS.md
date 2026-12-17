# 运维手册

## 日常使用

双击 `Hermes-V2.vbs` 使用无控制台窗口的图形启动器。若只想立即启动，可以双击
`Start-Hermes-V2.vbs`；无窗口停止入口为 `Stop-Hermes-V2.vbs`。

同名 `.cmd` 文件仅用于兼容旧习惯，会立即转交给 `.vbs`。`.cmd` 由 Windows 控制台宿主启动，
因此无法从技术上保证完全不闪现；推荐使用 `.vbs` 或 GUI 创建的桌面快捷方式。

常用命令：

```powershell
.\scripts\hermes-v2.ps1 status
.\scripts\hermes-v2.ps1 logs
.\scripts\hermes-v2.ps1 diagnose
.\scripts\hermes-v2.ps1 stop
```

默认使用 9119；若被占用，启动时会自动从 9120–9299 选择可用端口，并写回实例配置。
如需固定为指定端口，可在停止状态手动修改：

```powershell
.\scripts\hermes-v2.ps1 dashboard-port 9129
```

## 移动程序目录

1. 停止 Hermes。
2. 将整个 `v2` 目录移动到任意位置。
3. 从新位置运行 `Hermes-V2.vbs`。
4. 若使用桌面快捷方式，重新点击“创建桌面快捷方式”。

状态卷和 `%LOCALAPPDATA%` 数据不会随程序目录移动，也不会因路径中含空格而改变 Compose 项目名。

## 终端

“Hermes 终端”执行：

```text
docker compose exec --user 10000:10000 hermes bash
```

它是容器内完整终端，可以管理工作区、Git、Python 和 npm 项目，但看不到 Windows 磁盘或 Docker Socket。

## 输入与输出

导入文件复制到实例的 `inbox`，容器中只读路径为 `/input`。

需要导出的文件应写入：

```text
/opt/data/outbox
```

“导出成果”会短暂停止 Hermes，并由无网络 exporter 拒绝符号链接、硬链接、设备文件和 Windows 不兼容文件名。

## 备份

“备份”短暂停止 Hermes，归档：

- Hermes 状态。
- 工作区。

默认排除：

- API Key 文件。
- Hermes OAuth。
- Codex OAuth。

备份位于实例 `backups` 目录。恢复会先生成一份 `pre-restore-*` 备份，然后替换状态并重新启动。

## 故障处理

### Dashboard 打不开

1. 点击“查看日志”。
2. 运行“网络 / 安全诊断”。
3. 检查 Docker Desktop 是否正在运行。
4. 查看 GUI 顶部显示的实际端口；若 9119 被占用，v2 会自动改用 9120–9299。

### Plus 登录成功但模型不可用

运行：

```powershell
.\scripts\hermes-v2.ps1 auth-status
```

若状态异常，重新点击“登录 ChatGPT Plus”。不要用 `OPENAI_API_KEY` 代替，除非明确希望走 API 计费。

### v2rayN 升级后无法联网

参见 [V2RAY-TUN.md](V2RAY-TUN.md)。v2 不依赖配置格式，通常只需确认 TUN 正在运行且没有排除 Docker Desktop。
