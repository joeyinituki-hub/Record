# 安全模型

## 保护目标

v2 主要防止模型、恶意网页内容或 Hermes 工具误操作影响：

- Windows 宿主文件。
- Docker Desktop 控制接口。
- 局域网设备、路由器、NAS 和其他容器。
- 云元数据和 link-local 服务。
- 未经认证的远程 Dashboard 访问。

## 已实施边界

- Hermes 永远以 UID/GID 10000 运行。
- 容器根文件系统只读，全部 capability 被移除。
- 不挂载 Docker Socket、Windows 用户目录或磁盘根目录。
- Dashboard 只发布到 `127.0.0.1` 并强制 Basic Auth。
- 输入目录只读；输出必须通过独立、无网络 exporter。
- egress-guard 在容器网络命名空间阻止所有 IPv4 私网和保留范围。
- IPv6 关闭，避免绕过仅覆盖 IPv4 的规则。
- API 导入只接受显式允许的 Key 名称，避免用 `.env` 注入 `PYTHONPATH` 等运行参数。

## 明确接受的风险

### Hermes 可以读取交给它的凭据

`secrets\hermes.env` 对容器只读，但 Hermes 仍能读取其中的 Key。Windows ACL、只读挂载和日志遮盖只能减少意外泄露，不能阻止有联网权限的恶意代理上传凭据。

这是当前用户明确接受的取舍。将来若需要更强边界，可以增加按请求签名的凭据代理，但不应在没有需求时增加常驻服务。

### 透明 TUN 不是强制代理

Hermes 流量由 Docker Desktop 的 Windows 后端发起，正常情况下会进入 v2rayN TUN。若 v2rayN 停止且 Windows 恢复普通路由，Hermes可能直连公网。

用户已确认不要求 TUN 断线时绝对禁止直连，因此 v2 采用行为诊断和告警，不维护 Mixed 端口或 Windows 防火墙 kill switch。

### 公网仍然是允许的

egress-guard 阻止私网，但允许公网 TCP、UDP 和 ICMP。Hermes 可以下载不可信内容、联系任意公网服务或泄露它能读取的数据。不要把主账号的高权限、长期凭据交给代理。

### 容器运行时仍是可信基础

Docker Desktop、WSL2/Hyper-V、Windows 内核以及固定的上游镜像都在可信计算基中。容器隔离降低风险，但不能证明不存在未知逃逸漏洞。

## 凭据与备份

- API Key 存在 `%LOCALAPPDATA%` 的实例目录，ACL 限制为当前 Windows 用户与 SYSTEM。
- ChatGPT OAuth 状态保存在 Hermes 状态卷。
- 普通备份排除 `.env`、Hermes auth 和 Codex auth。
- 恢复后需要重新登录 ChatGPT Plus；API Key 仍来自独立的宿主凭据文件。
