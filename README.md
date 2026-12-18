# Record

这里保存三套 Windows 与 Docker Desktop 沙盒的源代码。每个目录都能单独阅读和维护。请先看对应的部署文档，再决定是否重建环境。

| 项目 | 存储和网络设计 | 入口 |
| --- | --- | --- |
| [Kafdino 单卷版](kafdino-v1/README.md) | 同一个 Docker 卷保存开发工具、登录状态和工作区。宿主端通过 PowerShell 接收通知。 | 复制两个示例配置，设置通知桥，再用 VS Code 打开项目子目录 |
| [Kafdino 双卷版](kafdino-v2/README.md) | 用户目录和工作区分卷，提供配置生成、诊断、备份、恢复和依赖锁定。 | 先运行 `maintenance/Prepare-Archive.ps1`，再启动 `Panel.vbs` |
| [Hermes](hermes/README.md) | 主目录是宿主 TUN 方案。另有 [旧版](hermes/legacy/README.md) 使用独立的代理容器。 | 主版本用 `Hermes-V2.vbs`，旧版在 legacy 中单独初始化 |

## 恢复边界

这是源码快照。保留了容器配方、宿主脚本、默认模板、测试和维护文档。原 Git 历史、个人配置、订阅、登录状态、备份、运行日志、工作区和容器数据都不在仓库中。重新构建只会得到新的环境。恢复旧资料还需要单独保存的数据。

- 单卷版的 `sandbox-settings.example.json` 和 `codex-config.example.toml` 是可公开的最小模板，只发送固定通知文本。个人 API 地址、凭据和信任记录需要在本机配置。
- 双卷版依赖两个单独保管的 VSIX。保留 `codex-switch-0.1.2.vsix` 和 `still-current-theme-0.2.1.vsix`。恢复脚本先验证固定的 SHA-256，再从 C# 源码编译图标助手。未带入发布目录、生成的实例文件或预编译程序。
- Hermes 两个版本分别维护自己的 Compose 配方。旧版公开模板去掉了个人网站直连清单，仍保留本地网络拒绝规则和默认出口策略。
- 历史脚本可能注册 Windows 通知协议、创建 Docker 卷、安装扩展或更改代理设置。双卷版有自动批准配置。启动前检查默认权限、挂载和网络配置。在已用过这些环境的电脑上，先检查同名卷和端口冲突。

## 验证

从仓库根目录运行。建议 Python 3.11 或更新版本，旧版静态检查还需要 PyYAML。运行时测试会在临时目录内创建文件，硬链接测试需要支持硬链接的文件系统和相应权限。

```powershell
python -B tools/check_archive.py
python -B hermes/tests/static_check.py
python -B hermes/tests/test_runtime.py
python -B hermes/legacy/tests/static_check.py
python -B hermes/legacy/tests/test_runtime.py
python -B kafdino-v2/tests/test_subscription_download.py
```

双卷版完成本地依赖准备后，在已安装 Node.js 和 PowerShell 的 Windows 环境中运行 `kafdino-v2/tests/Test-Static.ps1`。容器运行测试见[双卷版测试说明](kafdino-v2/tests/README.md)。这些测试和源码检查覆盖范围不同，请在独立实例上做部署验证。

## 工程沿革

[设计稿、早期通知桥、验证流程和旧版安全审计](history/README.md)记录了三个项目的演进及复原注意事项。
