# 容器网络控制接口

`kafdino-network` 是当前文字菜单与未来图形面板共用的唯一网络控制层。UI 不应直接编辑 `state.json` 或 Xray JSON；只调用该命令并读取稳定响应。

## 兼容约定

- 当前响应 `schemaVersion` 为 `1`。
- `--json` 始终输出一行 JSON；成功与失败都使用同一 envelope。
- schema 主版本内只新增可选字段，不删除或改变既有字段含义。
- 成功退出码为 `0`；可恢复错误为 `1`；参数错误为 `2`。
- 订阅 URL 和分享链接必须通过 stdin 传入，禁止放在命令行、日志或 UI telemetry。
- 响应永不包含订阅 URL、节点地址、用户 ID、密码、密钥或完整分享链接。

成功响应：

```json
{"schemaVersion":1,"ok":true,"data":{},"error":null,"timestamp":"2026-08-05T12:00:00+00:00"}
```

失败响应：

```json
{"schemaVersion":1,"ok":false,"data":null,"error":{"code":"subscription_fetch","message":"无法更新订阅"},"timestamp":"2026-08-05T12:00:00+00:00"}
```

UI 应按 `error.code` 决定交互，`message` 仅用于显示，不用于逻辑判断。

## 命令

| 命令 | 输入 | 用途 |
|---|---|---|
| `--json status` | 无 | 返回运行状态、模式、公开节点/订阅摘要及本地端口 |
| `--json start` | 无 | 校验配置并启动；已运行时幂等 |
| `--json restart` | 无 | 校验并重启 |
| `--json subscribe --name <显示名>` | stdin: URL | 添加或覆盖同一订阅并重启 |
| `--json update [subscription-id]` | 无 | 更新一个或全部订阅并重启 |
| `--json import` | stdin: 每行一个分享链接 | 导入节点并重启 |
| `--json switch <node-id>` | 无 | 切到手动模式并固定节点 |
| `--json auto` | 无 | 切到自动健康选择 |
| `--json remove-subscription <id>` | 无 | 删除订阅及其节点 |
| `--json disable` | 无 | 关闭节点隧道，但保留本地端口并直接出网 |
| `--json enable` | 无 | 恢复节点隧道 |
| `--json self-test` | 无 | 不联网地验证四种协议解析与路由生成 |

容器启动脚本还会调用内部幂等命令 `refresh-if-due`：仅当任一订阅超过 24 小时未更新时刷新。更新优先使用当前 Xray 路由；所有节点失效时允许回退到容器直连，以免订阅无法自我修复。

Windows 面板提供自动、本机代理端口、自定义 HTTP 代理三种订阅下载方式。配置保存在 `.local/state/subscription-download.json`，容器通过已有只读 state 挂载读取。`fetch_subscription` 统一负责添加订阅、手动更新和 `refresh-if-due`：自动方式先尝试内部 HTTP 节点代理，再尝试直连；指定代理仅使用指定路径，失败不回退。支持无认证的 HTTP 代理（含 Clash / v2rayN 的 HTTP 或 Mixed 端口），保持 TLS 证书验证。

配置与宿主机器指纹绑定；初始化时刷新 `.local/state/subscription-machine.json`。迁移到其他电脑后，指定代理必须在面板重新确认并保存，期间阻止订阅下载但保留已有节点。这些机器专属文件不随 release 分发，恢复 home 卷也不会覆盖宿主下载设置。不要绕过宿主初始化直接启动迁移来的容器。

`--json test-download` 检测已保存的设置：指定代理先检测端口，再只读下载第一个已保存订阅并检查可识别的节点链接；不修改节点或重启隧道。没有订阅时明确提示尚未验证 HTTPS 下载。订阅内容、URL、令牌及底层异常中的地址不回显。错误区分端口不可达、TLS、超时、HTTP 状态与无法解析的订阅内容。

旧版 `.local/subscription-proxy.txt` 不再使用。原有用户应在新面板选择本机代理并填写原端口。网络程序升级需要重建容器；旧容器下会明确提示更新，不会假装新设置已生效。

例如，面板后端添加订阅时应使用 stdin：

```text
printf <secret-url> | docker exec -i -u coder <container-id> kafdino-network --json subscribe --name 家庭订阅
```

实现时不要把示例中的 secret URL 拼进 shell 字符串；使用进程 API 的 stdin 字节流。

## 状态模型

`status.data` 的稳定字段包括：

- `enabled`, `running`, `mode`
- `activeNodeId`, `effectiveNodeId`
- `nodeCount`, `subscriptionCount`
- `proxy.http`, `proxy.socks`
- `subscriptions[]`: `id`, `name`, `updatedAt`, `nodeCount`, `hasError`
- `nodes[]`: `id`, `name`, `scheme`, `sourceId`, `alive`, `delayMs`, `lastSeenAt`

`alive: null` 表示仍在检测，不能显示为故障。`effectiveNodeId` 是当前自动选择结果；手动模式下等于固定节点。UI 应用文字/图标同时表达状态，不能只依赖颜色。

## UI 适配

面板采用 `DESIGN.md` 中已记录的 `mist-shore` + `functional` 组合。首屏以“网络是否工作、当前模式、下一步操作”为唯一层级中心；节点表是安静的功能表面，persimmon 只用于主操作或需要立即处理的状态。订阅 URL 输入必须使用密码式控件、默认不回显，并在提交后立即清空内存状态。

## 每条订阅的客户端兼容模式

订阅记录的 `clientProfile` 字段支持 `default`（请求标识 `Kafdino-Network/1`）与 `v2rayn`（请求标识 `v2rayN`）。缺少字段的旧订阅保持默认行为。不会根据 403 自动修改模式或改走其他下载路径。

添加订阅可使用 `subscribe --client-profile v2rayn --name <名称>`，地址仍只经 stdin 输入。更新已有订阅可使用 `update <subscription-id> --client-profile v2rayn`；模式仅在成功下载、解析和验证配置后保存，不允许一次覆盖全部订阅的模式。再次添加同地址时，未指定模式会保留已有设置。

面板在添加订阅区提供客户端模式选择器；已有订阅选中后可更改模式并点击“更新所选订阅”。全部更新、启动时自动更新和下载检测均使用各订阅已保存的模式。此字段存放在 home 卷的订阅状态中，随既有备份/恢复迁移，不含机器地址、端口或凭据；与机器专属的下载代理设置独立。

模式只影响 HTTP 请求标识，不安装或依赖 v2rayN，不关闭 TLS 验证。未增加 Clash YAML 支持。服务端返回的节点仍需属于项目支持的协议并通过现有配置验证。升级后需重建容器，旧容器会提示更新。
