# v2rayN TUN 集成

## 最终选择

v2 使用透明 TUN，不使用 v2rayN Mixed/SOCKS/HTTP 监听端口。

原因：

1. 用户不要求代理断线后绝对禁止直连。
2. 不需要代理地址、端口、认证和 Docker 到宿主回环的转发。
3. 原始 TCP、UDP 和非代理感知工具都可以正常工作。
4. 不读取 `guiConfigs`、Core 配置或适配器名称，跨 v2rayN 版本更稳定。
5. 容器内不再包含节点、订阅或代理软件。

## 当前截图的含义

v2rayN 7.24.3 的 TUN 设置中，“旧版 TUN 保护”处于开启状态。界面文字明确表示：

```text
启用则使用 sing-box TUN，否则使用 xray TUN
```

因此当前 TUN 入口是 sing-box。Core 类型页把 VMess、VLESS 等设为 Xray，表示这些节点协议由 Xray 处理；在旧版保护模式下，流量可以先由 sing-box TUN 捕获，再链到 Xray。

v2 不依赖这层内部实现。以后关闭旧版保护、切换为 Xray TUN，Hermes 侧无需改变。

## 推荐设置

- 自动路由：开启。
- 严格路由：开启。
- IPv6：保持关闭，除非以后同时为容器增加完整 IPv6 防火墙。
- 额外监听端口：不需要。
- 路由排除：不要排除 Docker Desktop 或 `com.docker.backend.exe`。
- 节点和分流：完全由 v2rayN 管理。

MTU 9000 若当前网络稳定可以保留。出现网页偶发卡住、TLS 超时、图片上传失败时，优先尝试 1500 或 1400；Hermes 本身不应写死 MTU。

## 跨版本策略

启动器不会：

- 查找 v2rayN 安装目录。
- 修改 v2rayN JSON/数据库。
- 依赖 TUN 适配器固定名称。
- 判断具体节点 Core。
- 要求固定代理端口。

诊断只观察：

- `v2rayN.exe` 是否正在运行。
- 容器是否能访问公网。
- 容器与 Windows 当前公网出口是否一致。

出口一致只能证明两者当前走同一路径，不能证明代理永远不会回落直连。这与已选择的非 fail-closed 模式一致。

## 升级 v2rayN 后

运行启动器中的“网络 / 安全诊断”。如果公网测试失败：

1. 确认 v2rayN 的 TUN 已开启。
2. 确认没有把 Docker Desktop/`com.docker.backend.exe` 加到路由排除。
3. 重启 v2rayN，再重启 Docker Desktop。
4. 尝试降低 MTU。
5. 查看 v2rayN 日志，再运行诊断比较 Windows 与容器出口。

无需为 Hermes 开启系统代理或 Mixed 端口。
