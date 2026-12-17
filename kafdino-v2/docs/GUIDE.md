# 使用、检查与修复指南

## 首次安装

1. 把 `v2` 放在任意 NTFS 文件夹。路径可以有空格和中文。
2. 启动 Docker Desktop。
3. 双击 `Panel.vbs`，在“环境设置”中选择工具、下载源和 VS Code 增强选项，再保存并初始化。附带扩展和易读显示配置默认开启；“打开面板时自动打开 VS Code”默认关闭，开启后会优先启动工作区，不等待面板首次完整状态检查。该入口会隐藏 PowerShell 宿主窗口，只显示控制面板。
4. 回到总览，选择“启动工作区”。
5. 等待 VS Code 第一次构建完成。首次需要下载基础镜像和 Chromium，依网络情况通常需要 5–30 分钟；可在 VS Code 的容器日志中看到实时进度。
6. 打开容器终端，分别执行 `claude`、`codex login --device-auth`、`gh auth login`。
7. 如有需要，在控制面板打开“网络配置”，添加 Xray 订阅，并保留自动选择模式；节点会按订阅分组，可用“重新测速”立即刷新全部节点延迟。不添加时保持直接连接。

Setup 不会读取或复制 v1 的真实配置，也不会把宿主凭据迁入 v2。

### Codex 登录

请在容器终端运行：

```text
codex login --device-auth
```

VS Code 侧边栏登录请直接选择 `Sign in with ChatGPT`。v2 采用 v1 的机制：Codex 开始
监听容器 1455 后，VS Code 按进程自动发现并临时转发到 Windows 本机的 1455。Start 会在
打开 VS Code 前检查端口；如果其他窗口或程序占用 1455，会给出提示但继续创建或打开工作区，
也不会静默改用错误端口。需要登录时可关闭占用程序后使用侧边栏，或在容器终端运行
`codex login --device-auth`。设备码流程不依赖本机回调端口，适合远程或跨设备场景；该转发仅
随当前 VS Code 容器连接存在，不通过 Docker 发布到局域网。

若浏览器曾打开 `localhost:1456/auth/callback`（或 `localhost:1455/auth/callback`）并显示
`ERR_CONNECTION_REFUSED`，关闭失败网页和所有旧 v2 窗口，重新双击 `Panel.vbs` 或 `maintenance\Start.cmd`，再从
新窗口的 Codex 侧边栏开始一次全新登录。修复版关闭了旧的转发恢复逻辑，不会再把容器
`1455` 恢复到宿主 `1456`；若旧窗口仍在 Ports 面板显示 `1456`，先移除该转发再重新连接。
不要复用失败页面里的 callback URL，也不要把 Windows 宿主的 `auth.json` 复制进容器。
容器终端 CLI 可独立使用上面的设备码命令登录。

## 日常使用

双击桌面名称含本实例 `KFD-XXXXXXXX` ID 的 Kafdino Sandbox v2 快捷方式，或项目里的 `Panel.vbs`。总览会显示当前环境状态和最合适的下一步；命令行和故障回退入口统一放在 `maintenance` 文件夹中，适合脚本化或面板无法启动时使用。

Start 会：

1. 补齐缺失的生成文件；
2. 使用独立 Docker 配置连接本机引擎；
3. 必要时启动 Docker Desktop；
4. 比较运行时配方指纹和关键安全参数，自动移除过期容器本体但保留 workspace/home 卷；
5. 启动/复用本实例通知服务；
6. 用独立 VS Code user-data 和本地扩展目录打开 `/workspace`；
7. 本地运行 Dev Containers 与可选静潮 UI 主题；Codex/Python/C++ 扩展由 VS Code 安装在容器侧，可选 CodexSwitch 从镜像内置 VSIX 安装在容器侧。

VS Code 接管首次构建后，控制面板会按“等待 Docker → 构建环境 → 启动容器”持续显示阶段；构建阶段会每秒读取项目专属的 Dev Containers 日志，把当前 Docker 步骤和下载/安装细节直接显示在面板上。等待时间每秒更新，实际容器状态每 3 秒核对，并在容器真正运行前禁用重复启动。关闭再打开面板不会丢失这项状态；超过 60 分钟仍未运行时，面板会提示查看 Dev Containers 日志并允许重新尝试。若 VS Code 正在更新，Start 会等待更新锁释放后自动继续；若窗口仍未成功打开，面板会读取专用日志、停止伪进度并恢复重试按钮。

### VS Code 增强

“安装附带的两个 VS Code 扩展”开启时，Setup 会把静潮主题安装到本项目专属的本机扩展目录；Docker 构建会把 CodexSwitch VSIX 放入镜像，VS Code 每次连接时检查并在需要时安装到远程扩展宿主。关闭后，两侧会分别在保存设置和下次连接时清理对应扩展。

“使用更易读的字体与字号”会把编辑器、Markdown、聊天和终端显示设置写入本项目专属的 VS Code `User/settings.json`。它只影响 Kafdino 启动的隔离 VS Code 实例；关闭并重新保存后会恢复为 VS Code 默认显示配置。

“打开面板时自动打开 VS Code”默认关闭。开启并保存后，每次打开面板都会先发起现有的安全启动流程，再采集 Docker、容器、网络、检查和备份状态；这样首次状态检查不会占用启动入口。

若旧 v2 窗口曾显示宿主 Codex 账号，必须先关闭该窗口，再运行 `maintenance\Repair.cmd`，最后重新双击 `Panel.vbs` 或 `maintenance\Start.cmd`。旧窗口不会被原地修复。

### 网络配置

在控制面板打开“网络配置”；也可以双击 `maintenance\Network.cmd` 使用兼容的文字菜单：

- 更新订阅：可重新拉取全部订阅，也可在面板中选择一个订阅，只更新它提供的节点；
- 手动选择：临时固定一个节点；
- 自动选择：根据 Xray 观测结果使用延迟最低的可用节点；
- 添加订阅：从隐藏输入读取 URL，不把 URL 写进进程参数；
- 导入分享链接：支持 VLESS、VMess、Trojan 和 Shadowsocks；
- 删除订阅：按显示名称选择并删除该订阅带来的节点；
- 重启网络服务：重新校验配置并启动 Xray。

订阅和节点保存在 `/home/coder/.kafdino/network`，会随 home 卷持久化。不要把该目录上传或分享。删除、重建容器不会丢失；恢复旧 home 备份时会一起恢复。

容器内高级命令为 `kafdino-network --help`。未来 UI 与当前菜单使用同一个 JSON 接口，见 [NETWORK-API.md](NETWORK-API.md)。

## 容器内配置

每次启动都从宿主只读模板原子恢复：

- `~/.claude/settings.json`
- `~/.codex/config.toml`

这与 v1 的 master/工作副本模型一致。容器内修改只在当前运行期间有效，重启后会恢复安全基线。

Claude、Codex 和 Git 的登录状态位于其他文件，恢复配置不会登出。若要长期调整模型或策略，请编辑宿主 `config/claude-settings.template.json` 或 `config/codex-config.template.toml`，然后重启容器；模板不得加入真实凭据。

## Git

本项目不会转发 Windows Git Credential Manager 或 SSH agent。

GitHub 推荐：

```text
gh auth login
gh auth setup-git
```

其他 Git 服务可在容器内使用 HTTPS token 或自行启动一个容器内 ssh-agent。凭据会保存在 home 卷中，代理可读取。

## 构建失败

先运行 `maintenance\Doctor.cmd`，或打开 `Panel.vbs` 进入“检查与维护”。

常见情况：

- Docker 未启动：打开 Docker Desktop，等待状态稳定。
- 官方 npm/APT 下载失败：运行 `maintenance\Setup.cmd -Mirror china`，关闭旧窗口后再次双击 `Panel.vbs` 或 `maintenance\Start.cmd`。china 档按“清华 → 阿里云 → Debian 官方”的顺序自动切换；APT 已下载的大包会由 Docker BuildKit 缓存，重试构建不会全部从零下载。extended 档中的 509 MB TeX 字体包会自动分段下载和续传，以避开 Docker Desktop + v2rayN/TUN 对超大单连接的不稳定；合并后仍由 APT 按 Debian 元数据校验，未加入 `trusted=yes` 或关闭 TLS 校验。
- Xray/代理错误：先用 `maintenance\Network.cmd` 更新订阅或切换节点，再运行 `maintenance\Doctor.cmd` 或打开 Panel.vbs 的检查与维护。容器不会导入 Windows CA，也不会关闭 TLS 校验。
- 磁盘不足：Docker Desktop → Resources 中清理无用镜像；不要删除名称包含当前短 ID 的两个卷。

## Doctor 如何判定安全

控制面板把 Doctor 报告保留 7 天。没有报告或报告超过 7 天时，打开面板会自动检查。自动修复只处理明确的项目内问题，例如生成配置、凭据隔离设置、通知状态和过期运行时配方；修复后会自动再次运行 Doctor，并把复检结果同步回总览。Docker、网络、TLS 联网和缺失的外部软件不会被盲目修改。

有运行中容器时，Doctor 会用 `docker inspect` 检查实际状态，而不只相信配置文件：

- 根文件系统只读；
- capabilities 全部丢弃；
- no-new-privileges；
- 内存/进程数限制；
- 没有全局关闭 TLS；
- 没有 Docker socket；
- 没有可写宿主 bind；
- workspace/home 可写但 `/` 不可写；
- 工具链存在；
- TLS 真实连接；
- 通知 token、监听器与点击目标。
- Codex 待选择通知监听器是否存活；缺失时会尝试补启动。

黄色 WARN 通常表示容器尚未启动、尚未添加网络节点或可选测试未完成；红色 FAIL 需要处理。

## Repair 会做什么

`maintenance\Repair.cmd` 会：

- 把旧 TLS 兼容状态迁移回安全模式，并保持 Debian CA 信任边界；
- 重建 devcontainer 生成配置；
- 重建隔离的 VS Code/Docker 设置，并确认本地扩展目录没有 `openai.chatgpt` 或 CodexSwitch；
- 声明在容器侧安装 Codex/Python/C++ 扩展，并按开关安装附带主题与 CodexSwitch；
- 补齐缺失 token（已有 token 不轮换）；
- 比较运行时配方指纹及关键安全参数；
- 自动停止并移除过期容器本体，但不携带 `-v`，因此命名卷完整保留；
- 启动通知服务。

它不会：

- 删除或清空 Docker 卷；
- 登出任何账号；
- 删除镜像或备份。

容器启动脚本会按既定设计覆盖 Claude/Codex 的策略配置；这是 v1 式安全基线恢复，不会覆盖登录凭据。

Doctor 会把以下情况直接判为失败：

- v2 本地扩展目录出现 `openai.chatgpt`；
- 安全用户目录的本地扩展日志显示 Codex 被激活或读取 Windows `.codex`；
- 容器挂载了宿主 `.codex`；
- 容器 `config.toml` 中出现 Windows、Docker Desktop 宿主映射路径；
- 容器 `CODEX_HOME` 未精确设置为 `/home/coder/.codex`；
- 容器运行时配方指纹与当前 Dockerfile、脚本、lockfile 或安全模板不一致。

## token 轮换

在面板的“检查与维护”中轮换；面板无法启动时双击 `maintenance\Rotate-Token.cmd`。

新 token 会以受限 ACL 写入唯一源文件。监听器和运行中的容器都在每次发送时读取，因此无需复制粘贴、无需修改六处 hook、无需重启。

## 备份

在面板的“检查与维护”中创建；面板无法启动时双击 `maintenance\Backup.cmd`。

若容器正在运行，脚本会短暂 pause，分别创建：

- `workspace.tgz`
- `home.tgz`
- `manifest.json`

随后逐个验证压缩包并恢复容器。备份位于 `.local/backups/<时间>-<随机后缀>/`。启动、初始化、修复、备份、恢复和新工作区共享项目独占锁；若已有一项正在运行，另一个入口会停止并提示稍后重试。

`home.tgz` 含容器专用登录凭据，目录 ACL 仅允许当前 Windows 用户和 SYSTEM。不要上传或分享。

## 恢复

在面板的“检查与维护”中选择目录并恢复；需要文字入口时双击 `maintenance\Restore.cmd`，再输入某个备份目录。

恢复不会覆盖当前卷，而是：

1. 检查 manifest、两个压缩包及归档路径；
2. 先把当前工作区创建为 `before-restore-<时间>`，保存到 `.local/backups/`；
3. 创建两个带时间戳和随机后缀的全新 Docker 卷，并核对随机用途标签；
4. 把 workspace/home 分别导入；
5. 关闭旧容器，切换生成配置指向新卷；
6. 自动重新打开恢复后的工作区，旧卷和恢复前备份都保留供回退。

如果自动启动失败，打开 `Panel.vbs` 或运行 `maintenance\Start.cmd` 即可继续使用恢复后的工作区。若恢复中途在切换前失败，当前卷和当前配置不会被覆盖；恢复前备份和新建的恢复卷会保留，便于检查。要回退时，在面板的恢复入口选择 `.local/backups/` 中对应的 `before-restore-<时间>` 目录；系统不会自动删除旧卷或恢复前备份。

## 备份并创建新卷

面板“检查与维护”中的“备份并创建新卷”适合把当前项目恢复成一个空白 workspace，同时保留指定的使用状态。需要文字入口时可运行 `maintenance\Fresh-Workspace.cmd`。

该操作会先把当前 workspace 和 home 卷完整保存为 `.local/backups/before-fresh-workspace-<时间>/`，然后创建新的 workspace 卷和新的 home 卷。新 workspace 不会带入原项目文件；旧 workspace/home 卷和完整备份都不会自动删除。

新 home 只迁移以下白名单：

- `/home/coder/.codex/auth.json`：当前 Codex 登录状态；
- `/home/coder/.codex/skills/`：已安装 skills；
- CodexSwitch 的 `accounts-index.json` 以及对应的 VS Code SecretStorage 条目；
- `/home/coder/.vscode-server/data/User/settings.json`：远程 VS Code 用户设置；
- 项目专属本地 VS Code `User/settings.json`：保留用户设置，并只覆盖 Kafdino 必须管理的隔离项。

在本项目的远程扩展模式下，SecretStorage 通常由本地 VS Code 保存在项目专属的 `.local/vscode-v1-compatible-user-data/User/globalStorage/state.vscdb` 中，而不是 home 卷。创建新卷时只校验其中属于 CodexSwitch 的条目并继续使用这份项目专属用户数据，不复制整个数据库。

CodexSwitch VSIX 会在新容器连接时由镜像内置的安装器自动安装；即使之前关闭了附带扩展开关，这次创建的新卷也会保留 CodexSwitch，直到用户在环境设置中明确关闭它。其他 home 内容，例如 Claude/Git 登录、网络订阅、shell 历史、缓存、SSH、其他扩展和扩展凭据不会迁移。若 CodexSwitch 账户索引存在但 SecretStorage 无法迁移，操作会在切换前失败，以免静默丢失已保存账户。

## 项目移动

1. 关闭对应 VS Code 窗口。
2. 移动整个 `v2` 文件夹。
3. 在新位置打开 `Panel.vbs`，或运行 `maintenance\Setup.cmd`。
4. 用新快捷方式、`Panel.vbs` 或 `maintenance\Start.cmd` 启动。

实例 ID 和 Docker 卷名保存在 `.local`，因此同一台电脑上数据仍是原来的。

## 安全地测试通知

运行 `maintenance\Doctor.cmd`，或在面板的“检查与维护”中执行检查。它会发一条测试通知。

点击后必须切换到标题含当前 `[KFD-XXXXXXXX]` 的 VS Code 窗口。若未切换：

1. 确认容器窗口已完全打开；
2. 查看 `.local/logs/focus.log`；
3. 运行 `maintenance\Repair.cmd` 后重试。

Focus 脚本不会退回去选择任意 Code 窗口，所以“没有聚焦”比“聚焦错窗口”更安全。
