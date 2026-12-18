# 工程沿革与复原说明

这里保存部署版本以外的工程资料。现行入口见[仓库首页](../README.md)。旧模板与早期脚本仅供阅读，未注册为自动任务。

## Kafdino

- [界面设计规范](kafdino/DESIGN.md) 收录双卷版本的完整设计稿。逐行比对确认单卷版设计文件的全部行已包含在内。文末记录了控制面板、状态展示与故障恢复的设计决策。
- [原验证流程](kafdino/validation.yml.example) 记录 Windows 脚本检查、发布包一致性检查、标准与扩展镜像的构建及测试。文件置于工作流目录外，不会自动运行。旧路径 v0 对应现在的 kafdino-v2。重新启用前需适配目录、准备两个扩展及图标助手，并更新原 release 目录的校验。
- 原有六次提交中，最后一次引入双卷版。本仓库保留后续修订的源码快照，移除了重复发布副本、旧 Git 对象、机器路径、凭据和构建结果。

## 早期 Claude 开发容器

[容器配方](claude/recipe/Dockerfile) 与[配置示例](claude/recipe/devcontainer.example.json) 是单卷版的前身。下列要点整理自早期 Plan、通知桥设计、目录说明和使用手册。维护时可对照[单卷版架构](../kafdino-v1/docs/ARCHITECTURE.md)和[操作手册](../kafdino-v1/docs/GUIDE.md)。

1. 容器以 coder 身份运行。根文件系统只读，开发工具、登录状态和工作区共享家目录卷。配方和本机生成的配置只读挂载。可用 docker cp 单独传输需要的文件，避免把整个宿主目录暴露给容器。
2. [启动器](claude/notify-bridge/launch-sandbox.ps1) 检查 Docker 就绪状态，将工作区路径编码为开发容器 URI 交给 VS Code。归档中用脚本相对位置替代原主机路径，移除了本机代理设置。
3. [安装脚本](claude/notify-bridge/setup.ps1) 负责通知依赖和本地令牌。[监听器](claude/notify-bridge/listener.ps1) 在回环接口接收事件，验证请求、限流、检查卷对应的容器状态，并在空闲超时后结束。令牌、日志和私人请求示例均不随仓库保存。
4. [聚焦脚本](claude/notify-bridge/focus-vscode.ps1) 只激活已有窗口。通知使用固定的目标协议，宿主不能把通知正文当作命令。另保留[历史快捷方式生成器](claude/notify-bridge/install-shortcut.ps1)。使用当前通知桥时，应遵循单卷版安装说明，避免争用旧端口和协议。
5. 诊断顺序为 Docker 引擎、卷映射、配置副本、宿主监听、令牌一致性、通知权限和窗口匹配。删除前分别检查容器可写层、卷中的工作区和宿主配置，三者生命周期不同。

## Hermes

[旧版安全审计记录](hermes/legacy-review.md) 保留路径验证、网络隔离、导出边界以及测试覆盖范围的历史判断。对应实现见[独立代理版](../hermes/legacy/README.md)。较新的[宿主 TUN 方案](../hermes/README.md) 有不同的网络设计。
