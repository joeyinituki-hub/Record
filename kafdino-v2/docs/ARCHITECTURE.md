# v2 架构与威胁模型

## 1. 目标

Kafdino Sandbox v2 的边界是 Docker 容器，而不是 Claude/Codex 自身的审批框。

代理在边界内拥有高便利性：

- Claude：`bypassPermissions`
- Codex：`danger-full-access` 与 `approval_policy = "never"`
- 可读写容器专用工作区和工具状态
- 可读取容器专用登录凭据
- 可自由出网

边界外要保护的是 Windows 文件、宿主登录凭据、Docker 管理权和其他容器。

## 2. 数据流

```mermaid
flowchart LR
    U["Windows 用户"] -->|"Panel.vbs / maintenance\\Start.cmd"| V["专用 VS Code 实例"]
    V -->|"Dev Containers"| D["Docker 容器"]
    D --> W[("workspace 卷")]
    D --> H[("home/工具状态卷")]
    D --> XR["Xray Core<br/>127.0.0.1 only"]
    XR -->|"节点或安全直连"| I["Internet"]
    D -->|"token + 固定路径"| N["127.0.0.1 通知服务"]
    N -->|"点击后按实例 ID 聚焦"| V

    C["v2/config"] -. "只读" .-> D
    T[".local/secrets + state"] -. "只读" .-> D
    HS["宿主 Git/SSH/Docker/Claude/Codex 凭据"] -- "不转发/不挂载" --- B["边界"]
```

## 3. 每个实例的身份

首次 Setup 生成 `.local/instance.json`，包含：

- 随机 UUID；
- 8 位短 ID；
- 唯一窗口标题；
- 43000–43999 中的本机通知端口；
- 独立的 workspace/home 卷名；
- standard/extended 工具档；
- official/china 下载源选择；
- 是否安装附带扩展、是否应用易读 VS Code 显示配置，以及是否在面板打开时优先启动 VS Code（默认关闭）。

版本化文件没有绝对路径。绝对路径只在宿主运行时由 `$PSScriptRoot` 推导；通知服务健康响应不返回项目路径，容器无法通过它读取 `C:\Users\...` 信息。

`.local` 被 Git 忽略。复制源码而不复制 `.local` 会得到一个全新实例。

## 4. 文件与挂载

容器可写：

- `/workspace` → 实例专用 Docker volume
- `/home/coder` → 实例专用 Docker volume
- `/tmp`、`/var/tmp` → 有大小限制且 `noexec,nosuid,nodev` 的 tmpfs
- VS Code 自己管理的服务端 volume

宿主只读 bind：

- `v2/config` → 不含真实凭据的模板和版本清单
- `.local/secrets` → 通知 token
- `.local/state` → TLS 模式

不挂载：

- v2 的父项目和 Windows 用户目录
- 宿主 `.gitconfig`、SSH/GPG agent、Docker credential store
- Docker named pipe/socket
- 宿主 Claude/Codex 配置

## 5. 为什么是两个卷

workspace 与 home 分离，使检查、备份和恢复更直观：

- workspace：项目代码和代理产物；
- home：Claude/Codex/Git 登录、配置、缓存、shell 状态。

镜像和容器可随时重建，两个卷不随容器删除。`maintenance\Repair.cmd` 从不删除卷。

Claude/Codex 的策略文件采用 v1 的 master/工作副本模型：`v2/config` 只读挂载，每次启动都用临时文件加原子替换恢复 `settings.json` 和 `config.toml`。认证文件、Git 登录及其他 home 状态不受影响。这样代理可以在一次运行中修改自身配置，但不能把配置漂移永久带到下一次启动。

“备份并创建新卷”创建新的 workspace 和 home，而不是继续挂载原 home。它只从旧 home 迁移 `/home/coder/.codex/auth.json`、`/home/coder/.codex/skills/`、CodexSwitch 的账户索引与远程 VS Code `settings.json`；项目专属本地 VS Code `User/settings.json` 则在生成新配置时保留用户项，只覆盖隔离策略项。远程扩展的 CodexSwitch SecretStorage 在本项目中位于项目专属本地 VS Code 用户数据的 `User/globalStorage/state.vscdb`，迁移器会读取挂载的本地数据库并只校验 `local.codex-switch` 条目，不复制整个数据库或整个 `.vscode-server` 目录；如果旧 home 中存在远程 SecretStorage，则只把对应条目写入新 home。新卷通过实例中的一次性保留标记确保 CodexSwitch 会安装，即便旧的附带扩展开关曾经关闭；用户之后明确关闭设置时会清除该标记。若账户索引存在但条目不可迁移，切换会在关闭旧容器前失败。

`.dockerignore` allowlist、Dockerfile、容器脚本、附带 VSIX、两份策略模板、版本清单和 npm lockfile 共同生成 SHA-256 运行时配方指纹。附带扩展开关及新卷的 CodexSwitch 保留标记也进入指纹。指纹写入容器 label；Start/Repair 发现指纹或关键安全参数过期时，仅 `docker rm --force` 容器本体，不使用 `-v`，随后由 Start 重新构建并复用原卷。

所有会写实例配置或改变容器的宿主入口共用 `.local/state/maintenance.lock` 的跨会话独占文件锁，进程退出时由 Windows 自动释放，避免 Start/Repair 与备份、恢复或新工作区并发覆盖状态。恢复和新工作区卷使用时间戳加随机 GUID 命名；创建后还会核对实例、随机后缀和卷用途标签，标签不精确匹配时拒绝挂载或自动清理。

## 6. `danger-full-access` 与 `workspace-write`

`sandbox_mode` 是 Codex 的容器内第二层限制；`approval_policy` 决定是否弹出批准。

- `danger-full-access + never`：Codex 不再加第二层文件/网络限制，也不弹批准；仍受最外层 Docker 边界约束。
- `workspace-write + never`：Codex 只允许部分路径写入，网络和 home 配置操作也可能失败；因为 `never` 不允许升级批准，失败后无法继续。

本项目把 Docker 当真实边界，并明确优先容器内代理便利性，所以采用前者。

## 7. 宿主凭据隔离

Start 使用 `.local/vscode-v1-compatible-user-data` 和 `.local/vscode-host-extensions` 启动 VS Code。旧的 `.local/vscode-user-data` 不再复用，因为其中可能已记录宿主侧扩展状态；曾错误保存 `1456 → 1455` 映射的 `.local/vscode-secure-user-data` 也不再复用。

本地扩展目录安装 `config/versions.env` 固定版本的 `ms-vscode-remote.remote-containers`，以及开关开启时的 `<publisher>.still-current-theme`；隔离配置关闭扩展自动更新，Doctor 会核对 Dev Containers 精确版本。主题声明为 `ui`，只负责本地界面；`devcontainer.json` 明确把 `openai.chatgpt`、Python 和 C/C++ 扩展安装到容器侧，并通过 `remote.extensionKind` 强制 `openai.chatgpt` 与 `local.codex-switch` 使用 `workspace` 扩展宿主。CodexSwitch VSIX 在镜像构建时复制到 `/opt/kafdino/vscode-extensions`，连接后由远程 VS Code CLI 安装。这沿用 v1 “Linux 远程扩展读取容器 home”的有效机制，同时在远程启动失败时不允许 Codex 或 CodexSwitch 回退到宿主扩展宿主。

专属用户设置包括：

- `dev.containers.copyGitConfig = false`
- `gitCredentialHelperConfigLocation = none`
- `dockerCredentialHelper = false`
- `githubCLILoginWithToken = false`
- `forwardWSLServices = false`
- `remote.autoForwardPorts = true`
- `remote.autoForwardPortsSource = process`
- `remote.localPortHost = localhost`，自动发现的端口只绑定宿主回环地址
- `remote.restoreForwardedPorts = false`，避免旧的 `User Forwarded` 状态把容器 `1455` 恢复到宿主 `1456`

若易读显示开关开启，同一专属用户设置还会加入编辑器、Markdown、聊天和终端的字体回退、字号与行距；关闭时生成器会完全省略这些显示项。

同时：

- Start 为本地 VS Code 进程设置 `.local/host-codex-home` 作为 `CODEX_HOME`；该目录不复制宿主配置或登录状态；
- 容器环境不继承这个变量，远程 Codex 使用 `/home/coder/.codex` 和 v2 home 卷；
- VS Code 子进程使用 `.local/docker-config` 中的空白 Docker 凭据配置；
- `SSH_AUTH_SOCK` 指向本实例专用的零身份命名管道；它实现只读 SSH agent 身份查询并始终返回空列表，阻止扩展回退到 Windows 原生 OpenSSH agent，同时避免 Dev Containers 报告断连；
- 容器不挂 Docker socket；
- 容器内部自检会报告 Docker socket；对于 VS Code 创建的 SSH 转发端点，会发送只读 identities 探测，只有实际暴露一个或更多可用身份时才失败，零身份端点不算凭据转发。

用户在容器内分别登录。由于这是主动接受的取舍，代理可以读取这些容器专用凭据并通过网络使用它们。

Codex OAuth 回调沿用 v1 的 VS Code 进程端口自动发现机制：只有容器内 Codex 开始监听
1455 后才建立本机回环转发。Start 会识别已被占用的宿主 1455，但端口冲突只影响新的浏览器
回调登录，不应阻止容器的首次创建或日常启动；因此 Start 给出非阻塞提示并继续打开工作区，
同时保留固定端口声明，不把回调静默映射到错误端口。跨设备或端口不可用时使用
`codex login --device-auth`，其凭据仍写入同一容器 home 卷；不使用 Docker 端口发布。

容器 CLI 配置和 IDE 扩展是两条独立链路。只检查 `/home/coder/.codex/config.toml` 不能证明侧边栏扩展位于容器；Doctor 还会检查本地扩展目录、扩展激活日志、容器扩展路径和配置中的 Windows 路径。

## 8. 容器网络与 TLS

Xray Core 是镜像内的普通用户进程，不需要 TUN、`NET_ADMIN` 或宿主系统代理。HTTP/SOCKS inbound 只监听容器 `127.0.0.1`；所有通用容器进程通过 `HTTP_PROXY`、`HTTPS_PROXY` 和 `ALL_PROXY` 指向这些端口。Xray 的节点出站直接使用 Docker 默认网络，因此不会递归连接自身代理。

控制器把订阅、节点和模式保存在 home 卷。无节点时生成 direct outbound；自动模式用 Observatory + `leastPing`，手动模式固定 outbound。Xray 配置在替换前先用 `xray run -test` 校验，状态和日志权限为 `0600`。对外 JSON 状态不返回订阅 URL、节点地址、用户 ID、密码或完整分享链接。

TLS 只信任 Debian CA bundle，不挂载 Windows 根证书，不设置 `NODE_EXTRA_CA_CERTS`，也不提供 `NODE_TLS_REJECT_UNAUTHORIZED=0` 路径。这样 Windows 软件加入的 HTTPS 检查根不会自动进入容器。代价是：若网络必须依赖该检查证书才能出网，容器会明确连接失败，需要处理网络环境，而不是降低验证。

这条边界不能对拥有宿主或 Docker 管理权限的软件隐藏容器存在、流量元数据、DNS 或目标 IP，也不能约束容器内已有高权限代理自行改动自己的 TLS 行为。

## 9. 通知桥

v1 的多处 token 与 HttpListener URL ACL 被替换，同时保留其经过验证的 Windows Toast 显示方式：

- 一个 `.local/secrets/notify-token`；
- 容器 `kafdino-notify` 每次实时读取；
- 固定版本 BurntToast 生成 Windows Toast，不使用可能被 Windows 11 抑制的托盘气泡；
- 原始 loopback TCP listener，不需要管理员 URL ACL；
- 最大 8 KiB 请求头、512 B 正文、2.5 秒超时；
- 固定长度 token 比较、每分钟 10 条限流；
- 固定实例路径 `/notify/<short-id>`；
- 每个实例注册固定的 `kafdino-<short-id>://focus`，点击后只调用版本化的 Focus 脚本，不接受容器提供的路径/命令；
- Focus 只匹配唯一窗口标记或专用 user-data 进程树，不回退到“任意 VS Code”。

Codex 的顶层 `notify` 回调负责完成通知；`request_user_input` 不经过该回调，因此容器另行监听 Codex 会话 JSONL 中仍未产生 `function_call_output` 的选择请求。监听器使用容器本地 PID/生命周期锁保持单实例，并在 `postStartCommand`、每次 VS Code `postAttachCommand` 以及 Doctor 检查时幂等补启动；共享 home 卷中的请求 ID 与短时发送锁负责跨重连去重。

完成回调会携带 thread ID。发送器只允许 `state_5.sqlite` 中已知且 `thread_source` 不是 `subagent`、没有 `agent_role/agent_path` 的主任务通过；短生命周期子代理、尚未落库的未知线程和数据库读取异常均静默抑制，避免主任务刚开始工作便因子代理结束而误报“答完了”。

token 轮换采用目录 bind，监听器和容器发送器都会在下一次请求读取新值。

## 10. 供应链与可复现性

- Node 采用明确的 24/bookworm-slim 基础标签；
- Claude Code、Codex 和 Playwright 版本写入 `versions.env`；
- npm 的完整依赖树和 integrity 写入 `package-lock.json`；
- 安装使用 `npm ci --ignore-scripts`；
- Chromium 版本与 Playwright 锁定；
- Xray Core 版本与官方 Linux amd64 发布包 SHA-256 均写入 `versions.env`；
- Godot 及其无校验直链下载全部删除；
- extended 补齐 v1 除 Godot 外的 QEMU、32 位工具链、完整 TeX/字体、LibreOffice、SVG、X11、GL/EGL 和音频运行库；
- apt 包不锁死 Debian 修订号，以免安全仓库清理旧版本后无法构建。

基础标签仍可能获得安全更新，因此不是字节级完全复现。Doctor 和容器自检记录实际版本；升级集中发生在 `versions.env`、`package.json` 和 lockfile。

## 11. 不能保证的事项

- 不能阻止代理泄露容器卷中的数据/凭据，因为自由出网是有意设计。
- 不能保护宿主主动监听并允许 Docker 网络访问的服务。
- 不能防止 Docker Desktop、Windows 内核或 VS Code/扩展自身漏洞。
- 不能把 Claude deny 列表当作安全边界。
- 不能在宿主已被恶意软件控制时保护 token 或窗口。
- 不自动重写 v1 Git 历史；旧凭据已轮换后，v2 只保证不新增真实凭据。
