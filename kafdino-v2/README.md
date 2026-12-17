# Kafdino Sandbox v2

## 从源码恢复

这是双卷版。首次启动前，先解压单独保存的两个 VSIX 扩展包，或使用原发布包的 attaches 目录。Windows x64 上在本目录运行以下命令，替换示例路径。脚本会校验两个 SHA-256、复制扩展，并用 .NET Framework 编译窗口图标助手。缺少扩展时原镜像构建和静态检查无法完成。

~~~powershell
.\maintenance\Prepare-Archive.ps1 -PackageDirectory 'D:\backup\attaches'
.\tests\Test-Static.ps1
~~~

原配置模板对容器内代理启用了较宽权限。启动前请审阅 config 及 .devcontainer 下的模板、挂载和网络策略，仅在隔离的测试环境内使用。不要用本归档覆盖现有实例。


这是一个面向 Windows 的 Claude Code + Codex 容器沙盒。它把代理能修改的内容放进两个独立 Docker 卷，同时尽量不把 Windows 宿主机的文件、登录凭据和管理能力交给容器。

v2 的优先级是：

1. 新手能通过双击完成安装、启动、诊断和修复。
2. 项目文件夹可放在任意 NTFS 位置，脚本不写死路径。
3. 保留现有的外层容器安全边界。
4. 明确接受“容器内代理可读取容器专用凭据并自由出网”这一便利性取舍。
5. 所有生成物可检查、可重建；修复不删除工作数据。

## 三步开始

准备：

- Windows 10/11 x64（amd64；当前镜像暂不支持 Windows on ARM）
- Docker Desktop（Linux containers）
- Visual Studio Code

然后：

1. 双击 `Panel.vbs` 打开控制面板，在“环境设置”中选择工具组合、运行档位、下载源和 VS Code 增强选项，然后选择“保存并初始化”。运行档位默认“性能”，附带扩展与易读字体配置默认开启；“打开面板时自动打开 VS Code”默认关闭，开启后会优先发起工作区启动，不等待面板首次完整状态检查。VBS 会隐藏 PowerShell 宿主窗口，因此桌面上只显示控制面板。初始化会生成本实例的 ID、Docker 卷名、通知 token，以及隔离的 VS Code 用户数据和本地扩展目录。
2. 回到“总览”，选择“启动工作区”。第一次会构建镜像并下载 Chromium；依网络情况通常需要 5–30 分钟，之后会使用缓存。
3. 在容器终端分别运行：

```text
claude
codex login --device-auth
gh auth login
```

这些是容器专用登录。代理可以使用和读取它们，但 Windows 上原有的 Git、SSH、Docker、Claude、Codex 登录不会被自动转入容器。

VS Code 侧边栏可以直接选择 `Sign in with ChatGPT`。与 v1 一样，Codex 开始监听后，
VS Code 才自动发现容器内的 `127.0.0.1:1455`，并临时转发到 Windows 同名本机端口。
Start 会检查 1455，但端口已被其他 VS Code/程序占用时不再阻止工作区创建或打开，也不会
静默改到错误端口。需要重新登录时，可关闭占用端口的程序后使用侧边栏登录，或在任意设备的
容器终端运行 `codex login --device-auth`；CLI 与容器侧 IDE 扩展复用同一份容器登录状态。
该转发不通过 Docker 发布到局域网。

VS Code 侧边栏中的 Codex 也必须运行在容器的 Linux 远程扩展宿主。v2 本地扩展目录安装 Dev Containers，以及启用附带扩展时所需的静潮 UI 主题；`openai.chatgpt` 由 `devcontainer.json` 安装到容器侧，CodexSwitch 则从镜像内置 VSIX 安装到同一个远程扩展宿主。若容器连接失败，本地没有 Codex 或 CodexSwitch 可回退，因此不会读取 `%USERPROFILE%\.codex`。

日常使用只需双击桌面或开始菜单 `Kafdino` 文件夹中的 `Kafdino Sandbox v2` 快捷方式，或项目里的 `Panel.vbs`。面板会显示初始化、Docker、容器、网络、检查与备份状态，并把下一步操作放在总览首屏。快捷方式使用项目内的 `assets\kafdino-icon-18px.ico` 图标；移动整个文件夹后，在“环境设置”中再次保存即可更新路径。隔离的 VS Code 窗口会使用 `assets\kafdino-vscode-icon.ico` 作为运行时图标；小型助手仅响应窗口事件、不轮询，并在相关窗口关闭后自动退出，不会修改普通 VS Code。命令行和故障恢复入口统一放在 `maintenance` 文件夹中，不作为日常入口。

首次创建交给 VS Code Dev Containers 后，面板不会把“VS Code 已打开”误认为“构建已完成”。总览会持续显示等待 Docker、构建环境、启动容器三个阶段；构建时每秒读取项目专属的 Dev Containers 日志，显示当前 Docker 构建步骤与下载/安装细节，已等待时间也每秒更新。实际容器状态每 3 秒核对一次，并在完成前禁用重复启动。启动状态保存在 `.local/state/workspace-launch.json`，因此关闭再打开面板仍可继续跟踪；超过 60 分钟会停止等待并允许重新尝试。Start 还会等待 VS Code 的全局更新锁释放后再打开窗口；若 VS Code 延迟报告更新、用户目录错误，或负责构建的隔离 VS Code 在容器完成前退出，面板会结束伪进度、显示原因并立即恢复重试入口；已经下载的 Docker 构建缓存会继续复用。

启动时若 Docker 容器查询短暂超时或断连，会自动重试，最多查询 3 次，单次等待依次为 5/10/15 秒，重试间隔为 1/2 秒；正常响应时立即继续。权限、参数等明确错误会直接显示原因。持续失败不会当作“没有容器”继续执行，启动错误详情保存在 `.local/logs/start-last-error.log`，包含 Docker 错误或超时信息及脚本位置，便于后续排查。

第一次进入容器后，可在面板中打开“网络配置”，粘贴你的 Xray 订阅地址。以后同一页面可以更新订阅、按订阅分组查看节点、立即重新测速、手动切换节点，或恢复自动选择。测速会重启容器内的 Xray 观测器并并发等待新结果；未在 30 秒内返回的节点仍会在后台继续检测。订阅地址使用密码框输入并通过标准输入传给容器，不会出现在命令行或面板日志中。不添加任何配置时会保持直接连接，工作区仍可正常联网。

Claude/Codex 的策略配置来自只读模板，并在每次容器启动时恢复；登录凭据保存在其他文件中，不会因此登出。要长期修改策略，请编辑 `config` 中对应模板，而不是只修改容器内工作副本。

## 常用入口

| 文件 | 用途 | 是否会删除数据 |
|---|---|---|
| `Panel.vbs` | 唯一推荐入口；无控制台地集中完成启动、设置、网络和维护操作 | 否 |
| `maintenance\Start.cmd` | 命令行启动 Docker、通知服务和对应的 VS Code 容器窗口 | 否 |
| `maintenance\Network.cmd` | 文字菜单管理容器内 Xray 订阅、节点和自动选择 | 否 |
| `maintenance\Doctor.cmd` | 直接检查外层隔离、工具、TLS、通知和实际运行参数 | 否 |
| `maintenance\Repair.cmd` | 直接重建配置；必要时移除过期容器本体，始终保留数据卷 | 否 |
| `maintenance\Backup.cmd` | 一致性备份工作区和工具状态卷 | 否 |
| `maintenance\Restore.cmd` | 先创建恢复前备份，再把所选备份导入全新卷并自动切换 | 否 |
| `maintenance\Fresh-Workspace.cmd` | 备份当前状态，创建空白 workspace/home，并只迁移白名单状态 | 否 |
| `maintenance\Rotate-Token.cmd` | 自动轮换通知 token 并自测 | 否 |

### 自动检查与安全修复

控制面板中的检查结果有效期为 7 天。面板打开时若没有检查记录，或上次检查已超过 7 天，会自动运行 Doctor。若检查发现的是项目能够安全重建的配置、隔离设置、通知状态或过期容器配方，面板会自动运行 Repair，并在修复后再次运行 Doctor；工作区卷和登录状态卷始终保留。

Docker 未安装或未运行、容器网络、TLS 联网、VS Code 缺失等外部问题不在自动修复白名单中，只会清楚显示并等待用户处理。手动选择“检查并修复”或“修复并复检”也会在操作结束后自动生成最新报告，总览会立即更新。

## 工具档

默认的 `standard` 包含 Claude、Codex、Git/GitHub CLI、Node、Python、C/C++、诊断工具、Playwright 和 Chromium。

需要完整兼容 v1（Godot 除外）的 QEMU、NASM、32 位 GCC、XeLaTeX、完整字体、SVG 和图形/音频运行库，以及 LibreOffice 时运行：

```text
maintenance\Setup.cmd -Profile extended
```

LibreOffice 在容器中通过 `soffice --headless` 使用，适合文档、表格和演示文稿的无界面转换与处理；该沙盒不提供桌面显示服务。

关闭旧容器窗口后再次双击 `Panel.vbs`，或运行 `maintenance\Start.cmd`。Start 会通过运行时配方指纹判断是否需要自动重建，无需手工执行 `Dev Containers: Rebuild Container`。

Godot 已从所有工具档移除。

## 运行档位与电池续航

运行档位与 `standard` / `extended` 工具档彼此独立，不会移除工具，也不会关闭通知或 Xray：

| 档位 | 容器上限 | 适用场景 | 主要损失 |
|---|---:|---|---|
| 性能（默认） | 1.5 CPU / 5 GB | 插电、编译、索引、Playwright、LibreOffice | 最高峰值功耗 |
| 均衡 | 1.0 CPU / 5 GB | 日常 Agent、编辑与轻量命令 | CPU 密集任务理论上最多约慢 1.5 倍；远程模型回复通常变化很小 |
| 极致省电 | 0.5 CPU / 4 GB | 只读、轻量编辑、长时间离电 | 编译/索引理论上最多约慢 3 倍，重型工具可能出现内存压力 |

可在面板“环境设置”中保存档位，也可在一次启动前切换：

```text
maintenance\Start.cmd -PowerMode performance
maintenance\Start.cmd -PowerMode balanced
maintenance\Start.cmd -PowerMode eco
```

命令行选择会保存为后续默认值。已有容器会直接更新 CPU/内存限制；新容器会使用生成配置中的相同限制。切换档位不会删除工作区或登录状态。

电池异常的主要修复不依赖降档：Codex 选择题通知监听器已改为单个 Python 进程，使用 inotify 读取 JSONL 的新增字节，不再每秒反复扫描多个会话文件并为每行启动 `jq`。因此三个档位都保留即时通知；省电档只是进一步限制高负载时的峰值。

## VS Code 增强选项

“环境设置”中的附带扩展和易读显示选项默认开启，并可随时关闭；自动打开选项默认关闭：

- “安装附带的两个 VS Code 扩展”从 `attaches` 使用固定的本地 VSIX，不访问扩展商店。静潮主题属于 UI 扩展，因此安装在项目专属的本机扩展目录；CodexSwitch 会随镜像提供，并在连接容器时安装到远程扩展宿主。
- “使用更易读的字体与字号”向项目专属 VS Code 用户配置加入编辑器、Markdown 预览、聊天与终端的字体回退、字号和行距。关闭后重新保存会移除这些项目提供的显示设置。
- “打开面板时自动打开 VS Code”会在面板显示后优先发起工作区启动，再读取 Docker、容器、网络、检查和备份状态，避免首次完整状态检查占用启动入口。

关闭附带扩展后，下一次保存会移除本机静潮主题，下一次连接容器会移除容器侧 CodexSwitch；工作区和登录状态不会删除。

## 网络下载源

默认使用官方 Debian/npm 源。若在中国大陆构建时反复下载失败，可运行：

```text
maintenance\Setup.cmd -Mirror china
```

这会把 npm 改为 npmmirror，并把 Debian apt 改为清华 TUNA。切换后需要重建容器。

## 容器内 Xray 网络

Xray Core 直接安装在镜像中，不在 Windows 安装 v2rayN，不设置 Windows 系统代理，也不使用 TUN。容器内程序统一连接只监听容器回环地址的 `127.0.0.1:10809`（HTTP）和 `127.0.0.1:10808`（SOCKS）。

首次配置：

1. 在控制面板总览选择“启动工作区”，等待容器打开。
2. 打开“网络配置”。
3. 在“添加订阅”中粘贴订阅地址；输入不会显示，也不会出现在命令行参数中。
4. 保持“自动选择”。Xray 会持续观测多个节点并使用延迟最低的可用节点。

订阅地址、解析后的节点和选择状态只保存在容器 home 卷。面板中的“网络配置”可随时更新订阅、删除旧订阅或手动切换；需要文字菜单时可运行 `maintenance\Network.cmd`。容器每次启动会自动拉起 Xray，并在上次更新超过 24 小时时尝试刷新订阅。没有节点或主动关闭节点代理时，本地代理端口仍保持运行并直接出网，不会造成难以理解的断网。

订阅更新优先经过当前 Xray 节点；若所有节点都已失效，控制器会回退到容器直连来修复节点列表。这个回退只发生在容器内，不修改宿主代理，但订阅服务器域名可能因此对宿主网络可见。

这能让宿主上看不到 v2rayN 进程、托盘图标和系统代理修改，但不是隐身或反取证方案。拥有 Windows/Docker 管理权限的软件仍可能观察 Docker 进程、容器流量、DNS、目标 IP 和时间特征。

不要用第三方 VS Code“内置浏览器”插件承载 ChatGPT 登录：它的页面流量可能来自 Windows 的 Electron/WebView，而非容器。项目保留官方 `openai.chatgpt` 远程扩展；登录后的 Codex 请求在容器扩展宿主运行。CLI 推荐 `codex login --device-auth`。登录授权网页本身仍可能由 Windows 默认浏览器打开，不能据此声称整段登录流量都经过容器。

## TLS 与 CA

容器只使用镜像中的 Debian CA，不导入 Windows、360 或腾讯软件加入的根证书，也没有关闭证书校验的兼容模式。通常的公网 HTTPS 不受影响；如果所在网络确实强制 HTTPS 检查，连接会明确失败，面板检查或 `maintenance\Doctor.cmd` 会把它报告为 TLS/网络问题，而不会静默信任宿主证书。

节点分享链接若包含 Xray 支持的证书 SHA-256 pin 参数，控制器会保留该 pin；普通节点仍使用标准 CA 和主机名验证。

## 通知

通知服务：

- 只监听 `127.0.0.1`；
- 使用每个实例独有的随机 token 和端口；
- token 只存一份，Claude/Codex hook 每次发送时读取它；
- Codex 选择题由单进程增量监听器即时转发；空闲时不重复扫描历史会话文件；
- 点击通知只会寻找本实例的唯一窗口标题或专用 VS Code 用户目录；
- 首次初始化会按 `config/versions.env` 的固定版本为当前用户安装 BurntToast，并注册本实例专用的 HKCU URL 协议；不需要管理员权限或 URL ACL；
- 轮换 token 后不必手动修改任何配置，也不必重建容器。

可在面板的“检查与维护”中发送点击测试；面板无法启动时可运行 `maintenance\Doctor.cmd`。

## 移动或复制项目

- 移动整个 `v2` 文件夹后，打开 `Panel.vbs`，在“环境设置”中再次保存以修复桌面和开始菜单快捷方式，再从总览启动。
- `.local` 随文件夹移动，因此同一台电脑上的实例 ID、卷名和通知目标保持不变。
- 若想在同一台电脑复制出第二套独立沙盒，不要复制 `.local`；删除副本中的 `.local` 后打开 `Panel.vbs`，或运行 `maintenance\Setup.cmd`，它会生成新实例。
- Docker 卷不存放在项目文件夹中。把文件夹复制到另一台电脑不会自动复制工作区；请先在旧电脑创建备份，或运行 `maintenance\Backup.cmd`。

## 明确的安全边界

一定保证的默认项：

- 容器不挂载 Windows 工作目录、用户目录、Docker socket 或宿主凭据目录；
- 唯一宿主 bind 均为只读：版本化配置、通知 token 和状态；
- 容器根文件系统只读，丢弃全部 Linux capabilities，并启用 `no-new-privileges`；
- 有内存、CPU、进程数和临时目录限制；
- 宿主 Git 配置/GCM、Docker credential helper、WSL SSH/GPG 服务默认不转发；
- VS Code 使用项目专属用户数据和扩展目录；本地只保留 Dev Containers 与可选静潮 UI 主题，Codex/Python/C++/CodexSwitch 扩展安装在容器侧；
- Start 为宿主侧 VS Code 进程设置空白的 v2 专属 `CODEX_HOME`，同时容器侧继续使用 `/home/coder/.codex`；
- TLS 始终校验证书，且不继承 Windows 根证书库；
- 通知不能由容器指定任意程序或任意窗口目标。

主动接受的取舍：

- Claude 使用 `bypassPermissions`；
- Codex 使用 `danger-full-access + never`；
- 代理可读写整个容器工作区和工具状态卷；
- 代理可读取容器内 Git/Claude/Codex 凭据；
- 容器可自由访问外网，也可能访问宿主机主动暴露的网络服务；
- deny 列表只是防误操作护栏，不是对恶意代理的安全边界。

因此：不要把宿主秘密复制进容器，也不要把你不能接受外泄的资料放进工作区。

更详细内容见 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) 和 [docs/GUIDE.md](docs/GUIDE.md)。
