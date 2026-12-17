# 架构

## 目标

v2 是上游 Hermes 的薄包装层，而不是 Hermes 分支。业务能力、模型调用、记忆、技能和 Gateway 继续由上游实现；本项目只负责 Windows 体验、容器边界、生命周期和数据管理。

```mermaid
flowchart LR
    UI["Windows 启动器"] --> DOCKER["Docker Desktop"]
    UI --> BROWSER["默认浏览器"]
    UI --> TERMINAL["Windows 控制台"]
    UI --> DATA["LocalAppData 实例数据"]

    HERMES["Hermes<br/>UID 10000"] --> GUARD["egress-guard<br/>共享网络命名空间"]
    GUARD --> BACKEND["com.docker.backend.exe"]
    BACKEND --> TUN["v2rayN TUN"]
    TUN --> INTERNET["互联网"]

    DOCKER --> HERMES
    DOCKER --> GUARD
```

## 常驻组件

### `hermes`

- 基于固定 Hermes 稳定版本构建。
- UID/GID 10000。
- 只读根文件系统、无 Linux capability、无 Docker Socket。
- `/opt/data` 和 `/opt/data/workspace` 是持久卷。
- `/input` 和 `.env` 是只读宿主挂载。
- Gateway 和 Dashboard 都由一个很小的非 root supervisor 管理。

### `egress-guard`

- 只在启动阶段使用 `NET_ADMIN` 写入其网络命名空间的 iptables。
- 完成后 PID 1 降权为 UID 10001，并清空 capability 集。
- Hermes 与它只共享网络命名空间，不共享文件或 PID。
- 允许公网 TCP、UDP 和 ICMP，阻止私网、Docker、宿主机、link-local、metadata 和保留地址。

这种策略保留正常开发工具的网络体验，同时防止模型通过 SSRF 或终端访问本地可信网络。

## 按需组件

- `state-init`：无网络，初始化两个命名卷的所有权后退出。
- `exporter`：无网络，只读状态卷，安全复制 outbox。
- `backup`：无网络，只读状态卷，生成排除凭据的归档。

它们不属于日常常驻攻击面。

## 数据布局

```text
%LOCALAPPDATA%\HermesSecure\v2\
  instances\default\
    compose.env
    installation.path
    dashboard-credential.json
    secrets\hermes.env
    inbox\
    exports\
    backups\
    logs\
```

Docker 命名卷使用固定实例名：

```text
hermes-v2-default-home
hermes-v2-default-workspace
```

Compose 项目名和卷名不取决于程序目录，因此移动 `v2` 不会创建一套新的空状态。

## 升级边界

- `versions.env` 是人工审核的兼容性基线。
- 实例的 `compose.env` 保存解析后的不可变镜像 digest。
- 普通“安全更新”只刷新当前固定发行版的 digest 并重新验证。
- 跨 Hermes 版本升级需要先更新 `versions.env`、运行测试，再交付新版包装层。

这避免上游 `latest` 在用户点击启动时静默改变行为。
