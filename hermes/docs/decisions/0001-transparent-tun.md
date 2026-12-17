# ADR-0001：使用宿主透明 TUN

状态：已接受

## 决策

删除容器内 mihomo、tinyproxy、订阅管理和 9090 控制端口。Hermes 公网流量经 Docker Desktop 进入 Windows 网络栈，再由已有 v2rayN TUN 捕获。

容器内保留 egress-guard，只负责私网与宿主隔离。

## 原因

- 用户不要求 TUN 断线时绝对禁止直连。
- 用户希望接近普通无代理感知应用的网络体验。
- 不依赖 v2rayN Mixed 端口、Core、配置格式或安装路径。
- 减少两个常驻进程和一套节点配置。

## 后果

- raw TCP/UDP 工具兼容性更好。
- v2rayN 断线后可能回落直连公网。
- 诊断只能报告当前行为，不能提供密码学意义的强制代理证明。
