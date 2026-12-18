# Hermes Secure 安全审计报告

> 历史审计记录。行号、运行环境与检查结果对应早期实现。当前版本已修改导出限制和路径检查，复核时请以现有源码和测试为准。



审计时间：2026-06-28

## 执行摘要

当前实现整体符合需求文档的核心方向：Hermes 容器非特权、非 root、无 Docker socket、无宿主机 PID/IPC/network namespace、根文件系统只读，输入目录只读，输出采用独立 exporter，Dashboard 和 mihomo controller 均只发布到宿主机 `127.0.0.1`。这说明最重要的宿主机隔离边界已经被认真实现。

本次未发现 `--privileged`、Docker socket 挂载、完整用户目录挂载、host network 等最高危配置。但仍有几类需要加固的问题：宿主机 bind 路径缺少 symlink/junction/reparse-point 自检；Hermes UID 的 loopback 访问范围比需求描述更宽；exporter 对输出树缺少条目数、深度和路径长度上限；运行时审计对网络拒绝规则的覆盖还不够完整。

受限于当前 Linux 审计环境没有 Docker/PowerShell，未能实际启动 Windows Docker Desktop 栈，也无法执行 `scripts/audit.ps1` 的有效容器检查。本报告中的运行态结论基于源码、Compose 静态审计和 Python 测试。

## 已验证的强控制

- Hermes 服务使用 `user: "10000:10000"`，`read_only: true`，`cap_drop: [ALL]`，`no-new-privileges:true`，并共享 `netguard` 网络 namespace，而不是 host network。见 `compose.yaml:149-163`。
- Hermes 没有发布端口；Dashboard 端口由 `netguard` 发布到 `127.0.0.1:9119`。见 `compose.yaml:76-78`。
- Hermes 状态使用 Docker named volume；输入区 `./exchange/inbox -> /input` 为只读 bind；密钥文件 `./secrets/hermes.env -> /opt/data/.env` 为只读 bind。见 `compose.yaml:183-196`。
- `run-stack.sh` 拒绝 root 启动、检查根文件系统不可写、检查 `/input` 不可写。见 `runtime/run-stack.sh:4-36`。
- exporter 是独立 profile 工具服务，`network_mode: "none"`，状态卷只读，只有 `/export` 可写。见 `compose.yaml:212-237`。
- exporter 拒绝符号链接、硬链接、特殊文件、不安全 Windows 文件名，并设置单文件和总大小限制。见 `runtime/export_outbox.py:346-406`。
- 镜像初始化流程会把可变 tag 解析为不可变 `@sha256:` digest。见 `scripts/hermes.ps1:196-224`。
- 启动成功后会执行运行时安全审计；审计失败时启动脚本停止 Hermes/mihomo/netguard。见 `scripts/hermes.ps1:431-465`。

## 中风险发现

### M-1. 宿主机 bind 路径缺少 symlink/junction/reparse-point 自检

影响：如果 `exchange/inbox`、`exports`、`secrets/hermes.env` 或 `proxy/mihomo.yaml` 在 Windows 上被替换为符号链接、junction 或其他 reparse point，Docker bind mount 可能实际指向用户目录、敏感文件或非预期位置。这样会破坏需求中的“只挂载专门交换文件夹”和“输出目录不应扩展到其他宿主机目录”的边界。

证据：

- 输入 bind：`compose.yaml:185-190`
- 密钥 bind：`compose.yaml:191-196`
- mihomo 配置 bind：`compose.yaml:123-129`
- exporter 写入 host `./exports`：`compose.yaml:230-235`
- 初始化脚本只创建目录/文件，未检查 reparse point：`scripts/hermes.ps1:169-193`

建议：

- 在 `Initialize-Layout`、`Start-Stack`、`Export-Outbox` 前增加 host 侧路径自检。
- Windows 上拒绝 `FileAttributes.ReparsePoint`，并确认最终路径仍位于 `$ProjectRoot` 下的预期目录。
- 对 `exchange/inbox`、`exports`、`secrets`、`proxy` 目录和 `secrets/hermes.env`、`proxy/mihomo.yaml` 文件都做检查。
- 将同样检查加入 `scripts/audit.ps1`，使启动失败而不是静默使用危险路径。

### M-2. Hermes UID 可以访问共享网络 namespace 内的任意 loopback 服务

影响：`netguard` 当前允许 UID 10000 的所有 loopback 流量，然后拒绝非 loopback 流量。这样 Hermes 不仅能访问 tinyproxy，还能直接访问 mihomo 的 `7890` 端口、mihomo controller 的 `9090` 端口，以及未来任何新增在 loopback 上监听的 sidecar 服务。这比需求中“Hermes 只能连接受控本地代理入口”的描述更宽。

证据：

- UID 10000 的 loopback 全放行：`netguard/entrypoint.sh:24-27`
- tinyproxy 代理端口为 `3128`：`netguard/tinyproxy.conf:16-18`
- mihomo mixed port 为 `7890`，controller 为 `9090`：`proxy/mihomo.yaml.example:1-12`
- Hermes 代理环境变量指向 `127.0.0.1:3128`：`compose.yaml:178-181`

现有缓解：

- 非 loopback 直连会被 UID owner 规则拒绝。
- mihomo controller 有随机 secret，且只发布到宿主机 loopback。

建议：

- 将 UID 10000 的 loopback 放行缩小为明确端口 allowlist，例如 `3128` 和确实需要健康检查的 `9119`。
- 如果 Gateway/Dashboard 还需要其他本地端口通信，应显式列出并在架构文档说明。
- 在运行时审计中增加“UID 10000 不能连接 `127.0.0.1:7890` 和 `127.0.0.1:9090`”的负向探针，除非你决定把这两个端口列为有意暴露给 Hermes。

### M-3. exporter 缺少目录深度、条目数和路径长度上限

影响：Hermes 能完全控制 `/opt/data/outbox`。当前 exporter 有单文件和总字节数限制，但没有限制目录数量、文件数量、嵌套深度或 Windows 路径长度。恶意或失控任务可以制造大量空目录/小文件/深层目录，导致导出过程耗时、宿主机 `exports` 目录膨胀、路径过长错误或清理成本上升。

证据：

- exporter 递归遍历并创建目录：`runtime/export_outbox.py:381-397`
- 只对文件大小和总字节数做限制：`runtime/export_outbox.py:342-343`、`runtime/export_outbox.py:402-406`
- 没有条目数、目录深度或路径长度限制：`runtime/export_outbox.py:376-434`

建议：

- 增加 `EXPORT_MAX_ENTRIES`、`EXPORT_MAX_DEPTH`、`EXPORT_MAX_PATH_CHARS`。
- 目录也计入总条目数。
- 超限时拒绝整个导出并清理已创建目标目录。
- 可在 `outbox-list` 中同步显示总条目数和估算大小，提前提示用户。

## 低风险发现

### L-1. 运行时审计没有覆盖所有私网/保留网段拒绝规则

影响：`netguard/entrypoint.sh` 阻断了多组私网、link-local、benchmark、multicast 和保留地址段，但 `scripts/audit.ps1` 只显式检查 `169.254.0.0/16`，并只通过代理访问 metadata 地址做负向测试。如果未来规则回归导致 `10.0.0.0/8` 或 `192.168.0.0/16` 放开，现有审计可能漏报。

证据：

- 完整拒绝列表：`netguard/entrypoint.sh:40-57`
- 运行时规则检查只覆盖 `169.254.0.0/16`：`scripts/audit.ps1:93-98`
- 代理负向测试只访问 `169.254.169.254`：`scripts/audit.ps1:132-143`

建议：

- 将 `entrypoint.sh` 中的拒绝 CIDR 列表集中成一份可复用数据，或在 `audit.ps1` 中维护相同列表并逐条 `iptables -C`。
- 增加对 `10.0.0.1`、`172.16.0.1`、`192.168.0.1`、`host.docker.internal`、`gateway.docker.internal` 的代理拒绝探针。

### L-2. 本次环境无法执行 Docker/PowerShell 有效运行态审计

影响：源码层面看控制设计完整，但 Windows Docker Desktop 的实际 port binding、mount 解析、PowerShell AST、container inspect 和 iptables 生效情况仍需要在目标宿主机验证。

证据：

- 当前环境没有 `docker` 命令，无法运行 `docker compose config` 或 `scripts/audit.ps1`。
- 当前环境没有 ShellCheck，无法做 shell 静态 lint。

建议：

- 在 Windows 宿主机执行：

```powershell
.\scripts\hermes.ps1 init
.\scripts\hermes.ps1 start -Open
.\scripts\hermes.ps1 audit
```

- 保存首次成功审计输出，作为后续更新对比基线。

## 测试结果

已在当前环境执行并通过：

```text
python3 tests/static_check.py
python3 tests/test_runtime.py
python3 -m py_compile runtime/*.py tests/*.py
```

未能执行：

```text
docker compose --file compose.yaml config --quiet
.\scripts\hermes.ps1 audit
shellcheck runtime/run-stack.sh netguard/entrypoint.sh netguard/healthcheck.sh
```

原因：当前审计环境缺少 Docker、PowerShell 和 ShellCheck。

## 优先修复顺序

1. 增加 Windows host 路径 symlink/junction/reparse-point 自检，并把它接入 `start`、`export`、`audit`。
2. 收紧 UID 10000 loopback allowlist，只允许必要本地端口。
3. 给 exporter 增加条目数、目录深度和路径长度上限。
4. 扩展 `audit.ps1` 的私网/保留地址拒绝规则探针。
