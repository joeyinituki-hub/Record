# ARCHITECTURE · 架构与威胁模型

> 配套 [README.md](../README.md);日常操作见 [GUIDE.md](GUIDE.md)。
> 本文回答的是"为什么这么设计、组件之间怎么协作、攻击者能做到什么不能做到什么"。

---

## 一、设计目标

1. **容器是真正的安全边界**
   Claude Code / Codex 是 AI agent,可被 prompt injection 操纵或自己跑偏。**容器外不可达**优先于"容器内权限精细"——前者是物理隔离,后者只是约定。
2. **容器内体验顺滑**
   开发工具齐全(git/curl/gcc/qemu/python3)、状态持久化、登录一次后续不用重登、Claude 默认不弹批准(`bypassPermissions`)。
3. **宿主侧极简,可整体迁移**
   13 个文件全在 `KafdinoSandbox\` 一个文件夹里,搬到任何位置都能跑(`$PSScriptRoot` + `${localWorkspaceFolder}`)。
4. **通知不打扰**
   答完一轮、要批准、等回复——容器内 hook 发 HTTP 到宿主 listener,宿主弹 toast,点击切回 VS Code。LAN 不可见(loopback only)+ token 鉴权 + 限流。

---

## 二、整体架构

```
                                 宿主 Windows
 ┌─────────────────────────────────────────────────────────────────┐
 │                                                                 │
 │   桌面快捷方式 ──┐                                              │
 │                  ↓                                              │
 │   launch-sandbox.ps1                                            │
 │     ├─ 拉起 Docker Desktop                                      │
 │     ├─ 等 docker engine ready                                   │
 │     └─ Start-Process code --folder-uri vscode-remote://...      │
 │                  ↓                                              │
 │   VS Code (Code.exe)                                            │
 │     ├─ Dev Containers 扩展                                      │
 │     ├─ 跑 initializeCommand → Start-Process listener.ps1        │
 │     └─ 跑 docker create/start + 挂载                            │
 │                  ↓                                              │
 │   ┌──────────────────────────────────────────────────────┐      │
 │   │  Docker Desktop (WSL2 backend)                       │      │
 │   │   ┌──────────────────────────────────────────────┐   │      │
 │   │   │  容器:Kafdino Sandbox                       │   │      │
 │   │   │   /home/coder ← 卷 kafdino-sandbox-home (RW) │   │      │
 │   │   │     ├─ workspace/                            │   │      │
 │   │   │     ├─ .claude/    ← settings.json 工作副本  │   │      │
 │   │   │     └─ .codex/     ← config.toml   工作副本  │   │      │
 │   │   │   /sandbox-master/settings.json (RO bind)    │   │      │
 │   │   │   /codex-master/config.toml     (RO bind)    │   │      │
 │   │   │   /sandbox-recipe/.devcontainer (RO bind)    │   │      │
 │   │   │   / (rootfs)       ← --read-only             │   │      │
 │   │   │                                              │   │      │
 │   │   │   Claude/Codex hook → curl ──┐               │   │      │
 │   │   └─────────────────────────────│───────────────┘   │      │
 │   │                                 │                   │      │
 │   │   host.docker.internal:42729 ← ─┘                   │      │
 │   └─────────────────────────│─────────────────────────────┘     │
 │                             ↓                                   │
 │   notify-bridge\listener.ps1 (HttpListener 127.0.0.1:42729)     │
 │     ├─ 校 X-Notify-Token                                        │
 │     ├─ 限流 10/min                                              │
 │     └─ BurntToast 弹 toast,Launch=claudesandbox://focus         │
 │                  ↓ 用户点击                                      │
 │   注册表 HKCU\Software\Classes\claudesandbox                    │
 │     └─ 跑 powershell -File focus-vscode.ps1                     │
 │                  ↓                                              │
 │   focus-vscode.ps1                                              │
 │     ├─ 找 MainWindowTitle 含 "Kafdino Sandbox" 的 Code 进程     │
 │     └─ Win32 API SetForegroundWindow + AttachThreadInput        │
 │                                                                 │
 └─────────────────────────────────────────────────────────────────┘
```

数据流:
- **代码 / 状态**:容器进程 ↔ 卷 `kafdino-sandbox-home`(单卷家目录,Docker 管理)
- **配置 master**:宿主文件 → RO bind → 容器 `/{sandbox,codex}-master/` → `postStartCommand` 复制 → `~/.{claude,codex}/`(可写副本)
- **通知**:容器 hook → HTTP POST → 宿主 listener → BurntToast → toast 点击 → URL 协议 → focus-vscode.ps1 → SetForegroundWindow

---

## 三、组件清单

### 3.1 容器配方

**[`.devcontainer/Dockerfile`](../.devcontainer/Dockerfile)** —— 16 行,做四件事:
1. 基础镜像 `node:20-bookworm-slim`(Node 20 + Debian 12)
2. apt 源换清华;装 ca-certificates / git / curl / build-essential / gdb / vim / **gcc-multilib + nasm + qemu-system-x86**(为 OS Lab 课的 32-bit 汇编 + QEMU 调试)/ python3 / file / tree / jq
3. npm 源换 npmmirror;`npm install -g @anthropic-ai/claude-code`(Codex 是 VS Code 扩展自带,不需要 npm 装)
4. 创建用户 `coder`、目录 `/home/coder/{workspace,.claude,.codex}` 和挂载点 `/sandbox-master /codex-master`(`touch` 占位文件,这样 `--read-only` rootfs 下 bind mount 落到既有路径)

**[`.devcontainer/devcontainer.json`](../.devcontainer/devcontainer.json)** —— 约 38 行,定义运行时:
- `name`"Kafdino Sandbox"(VS Code 显示名 + focus-vscode.ps1 用它来匹配窗口)
- `workspaceFolder``/home/coder/workspace`
- `workspaceMount`:把宿主 `.devcontainer\` 以 RO bind 挂到 `/sandbox-recipe`(让容器可以看到自己的镜像配方,只读)
- `initializeCommand`:容器**启动前**在宿主跑 `Start-Process listener.ps1`(后台、隐藏窗口)
- `mounts`:三条 ——
  - 卷 `kafdino-sandbox-home``/home/coder`(RW)
  - 宿主 `sandbox-settings.json``/sandbox-master/settings.json`(RO)
  - 宿主 `codex-config.toml``/codex-master/config.toml`(RO)
- `postStartCommand`:容器**启动后**`mkdir -p ~/.claude ~/.codex && cp /sandbox-master/* ~/.claude/ && cp /codex-master/* ~/.codex/`
- `runArgs`:见 §五.1
- `containerEnv`:仅注入 `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1`;网络默认直连或由宿主 TUN/透明代理接管,不固定代理端口

### 3.2 配置 master

**[`sandbox-settings.json`](../sandbox-settings.example.json)** —— Claude Code master:
- `env`:Claude API key + 中转 base URL(走上海 FC 函数计算)
- `permissions.defaultMode = "bypassPermissions"`
- `permissions.allow / deny`:白名单 + 灾难黑名单(`rm -rf*` / `git push --force` / `curl|sh` 等)
- `hooks`:四个事件触发 toast
  - `Stop`(答完一轮)→ "Claude 答完了"
  - `Notification` matcher=`idle_prompt` → "Claude 等你回复"
  - `PermissionRequest`(deny 列表里命中)→ "Claude 等你批准"
  - `PreToolUse` matcher=`AskUserQuestion|ExitPlanMode` → "Claude 让你选"
- `model``opus[1m]`(Opus 4.7 1M 上下文)

**[`codex-config.toml`](../codex-config.example.toml)** —— Codex CLI master:
- `model = "gpt-5.5"`, `model_reasoning_effort = "high"`, `plan_mode_reasoning_effort = "xhigh"`
- `[features] codex_hooks = true`
- `[[hooks.Stop]]` → "Codex 答完了"
- `[[hooks.PermissionRequest]]` matcher=`.*` → "Codex 等你批准"

两份文件都内嵌相同的 token(`X-Notify-Token`),共 6 处(Claude 4 + Codex 2),由 `notify-bridge\token.txt` 提供。

### 3.3 通知桥(notify-bridge/)

**[`listener.ps1`](../notify-bridge/listener.ps1)** —— 166 行,宿主侧 HTTP 监听:
- `HttpListener``http://127.0.0.1:42729/notify/`(loopback,LAN 不可见)
- 启动幂等:已有 listener 占用端口则静默退出
- 鉴权:校 `X-Notify-Token``token.txt` 一致(长度 ≥ 32)
- 限流:每分钟最多 10 条,超过返 429
- toast 内容:body(POST data,截 200 字符);Launch URL 硬编码 `claudesandbox://focus`(容器**无权改**这里)
- 生命周期:每 60s 跑一次 `docker ps --filter volume=kafdino-sandbox-home`
  - **从未见过沙盒** → 不自杀(`$everSeenSandbox` 兜底,首次 build 几分钟内别误杀)
  - **见过然后没了** → 主动退出
  - 8 小时无活动硬上限
- 日志:`listener.log`,自动旋转(>1MB 砍前半)

**[`focus-vscode.ps1`](../notify-bridge/focus-vscode.ps1)** —— 100 行,toast 点击 → 切回 VS Code:
- 注册表 `HKCU\Software\Classes\claudesandbox\shell\open\command` 跑这个脚本
- `Add-Type` 引入 user32.dll(`SetForegroundWindow` / `AttachThreadInput` / `ShowWindowAsync`
- 找 `Code` 进程,`MainWindowTitle` 匹配 `"Kafdino Sandbox"`(Fallback:`"Claude Code Sandbox"` 旧名 / `"Dev Container"` 通配)
- 用 `AttachThreadInput` 技巧绕开 Windows 前台锁
- 日志:`focus.log`

**[`launch-sandbox.ps1`](../notify-bridge/launch-sandbox.ps1)** —— 105 行,桌面快捷方式启动器:
- 查 `.devcontainer\devcontainer.json` 存在
- 起 Docker Desktop(若没起),轮询 `docker info` 直到 ready
- 构造 dev-container URI(hex-encode 工作区路径)
- `Start-Process code --folder-uri vscode-remote://dev-container+<hex>/home/coder/workspace`
- 日志:`launcher.log`

**[`install-shortcut.ps1`](../notify-bridge/install-shortcut.ps1)** —— 32 行,创建桌面快捷方式:
- COM `WScript.Shell` 写 `.lnk`,目标是 `powershell -File launch-sandbox.ps1`
- 图标用 VS Code 的(自动 fallback shell32)

**[`setup.ps1`](../notify-bridge/setup.ps1)** —— 107 行,首次安装:
- 校验 PSGallery 来源 + Save-Module 校 BurntToast 签名 + 装到 CurrentUser
- `RandomNumberGenerator` 生成 32 字节 token,Base64 编码,写 `token.txt`(ASCII,无 BOM,只给当前用户 RW)
- 试探绑 `127.0.0.1:42729` —— 失败说明缺 URL ACL,提示管理员命令
- 注册 `claudesandbox://` URL 协议(指向当前位置的 focus-vscode.ps1)
- 拉起 listener 一次
- 打印黄色 token,提示填进 6 处 master

---

## 四、关键概念

### 4.1 单卷家目录

`/home/coder` 整个挂在一个 Docker 命名卷里。Claude/Codex 状态、登录 token、bash 历史、workspace、git config —— 全在这个卷。

**为什么不分多个卷**(比如 workspace 一个、`.claude` 一个):
- 简化心智模型:重启容器只有一个状态点,Rebuild 只有一个不动点
- 性能:Docker Desktop 上 bind mount 比命名卷慢一个数量级(WSL2 跨文件系统),整卷不掺 bind 是最快的
- 没必要分:卷是 Docker 自管的,不暴露给其他容器/宿主进程

**代价**:整卷 Reset 等于全清。`docker volume rm kafdino-sandbox-home` 之后所有状态归零(workspace 也丢)。所以 workspace 里的代码要勤 git push,或者 `docker cp` 到宿主备份。

### 4.2 master + 工作副本

设计:
- 宿主 `sandbox-settings.json` / `codex-config.toml`是**真理来源**
- 通过 RO bind 挂到容器 `/sandbox-master/` / `/codex-master/`(只读,Claude 永远改不到 master)
- `postStartCommand` 每次启动 cp 一份到 `~/.claude/settings.json` / `~/.codex/config.toml`(在卷内,可写)
- 容器内可改工作副本(立即生效)→ 重启被 master 覆盖回来 → 想永久化要 `docker cp` 回写 master

**为什么这么折腾**(直接 RW bind master 不就好了?):
- **安全收益**:Claude 在容器里跑飞,改不到 master。下次重启就被 reset,等于"快照式回滚"
- **可审计性**:master 是版本控制里的(假设 git),工作副本是临时态。改动要永久化必须显式 `docker cp` 回写,无法静默
- **可移植**:master 是文件,搬机器搬就行。卷里的工作副本天然不跨机

代价是多了一次 cp,以及"我在容器里改了 settings 怎么没保留"的认知坑(在 GUIDE §五 有讲)。

### 4.3 bypassPermissions —— 容器是真边界

`sandbox-settings.json``"defaultMode": "bypassPermissions"`,Claude 跑工具不弹批准。

**为什么敢**(传统 sandbox 都是 default-deny):
- 容器 `--cap-drop=ALL`:连 chown 都没有,无法 setuid 提权
- `--read-only` rootfs:Claude 写不了 `/usr` `/etc` 任何系统目录,逃逸面急剧收窄
- `--security-opt=no-new-privileges`:即便有 setuid 二进制也提不了权
- 卷外不可达:`/home/coder` 是卷,容器外的宿主文件系统从来没有挂进来。哪怕 Claude 读完了所有他能读的,他也读不到宿主一个字节
- 网络:默认直连或由宿主 TUN/透明代理接管;listener 在宿主 loopback,容器只能通过 token 鉴权 POST 一段 200 字符的 toast 文本——攻击面极小
- 资源:5G 内存 / 1.5 核 / 512 进程,跑飞了也炸不了机器

**残余可信赖度**:即便 Claude 是恶意,他能造成的最大伤害是:
- 把卷里的代码删掉(用户最近没 push)
- 卷里的 OAuth token 被 Claude 自己读到 → 但 Claude 已经在用这套凭据跑,读自己等于没读
- 用 5G 内存跑算力(挖矿)→ 用户会发现风扇响,30 秒内能停

权衡下来,bypassPermissions 换来的是**Claude 顺畅工作**(不被弹批准打断)。`deny` 列表挡 `rm -rf*` 等灾难性误操作(防误不防恶)。

### 4.4 通知桥的安全设计

容器内的 hook 能往宿主发 HTTP,这是攻击面。三道防线:

1. **网络层:loopback only**
   `listener.Prefixes.Add("http://127.0.0.1:42729/notify/")` —— 不是 `+:42729``0.0.0.0:42729`,LAN 上的人扫不到。
   容器通过 `host.docker.internal` 能到 loopback,这是 Docker Desktop 的 NAT 行为(Linux 上要 `--add-host` 才有,Windows/Mac 自带)。

2. **应用层:Token 鉴权**
   每个 hook 命令携带 `X-Notify-Token: <32B base64>`,listener 比对 `token.txt`。token 由 RandomNumberGenerator 生成,ACL 收紧到当前用户 RW。
   token 落在卷里(被 cp 进 settings 工作副本),Claude 能读到 → **Claude 知道 token 不算泄漏**,因为 listener 的能力上限就是"弹一条 toast",Claude 自己用合法 token 弹一万条 toast 也只是骚扰用户,不构成横向移动。

3. **应用层:限流 + 内容截断**
   每分钟 10 条上限,超过返 429。POST body 截到 200 字符,toast 文本不能注入 HTML/动作(BurntToast 的 `New-BTText` 只渲染文本)。
   **Launch URL 是硬编码**`claudesandbox://focus`)—— 容器 POST 的内容不影响 toast 点击行为,所以即便 Claude 用 toast 骗用户,点击也只能去 focus VS Code,不能跳任意 URL。

### 4.5 路径无关

整个 `KafdinoSandbox\` 文件夹搬到任何位置都能跑:
- 所有 `.ps1``$PSScriptRoot``Split-Path -Parent $PSScriptRoot`
- `devcontainer.json``${localWorkspaceFolder}`(VS Code 在编排时替换为实际路径)
- token.txt 在脚本旁边,setup.ps1 现场生成

**唯一例外**:Windows 注册表 `HKCU\Software\Classes\claudesandbox\shell\open\command` 里**硬编码绝对路径**指向 `focus-vscode.ps1`。文件夹搬位置后,要重跑 `setup.ps1` 让协议指到新位置(它的注册逻辑幂等)。

**另一个隐藏陷阱**:文件夹名**不能含空格**。理由:`devcontainer.json``initializeCommand` 用 `Start-Process powershell -ArgumentList @('-File','${localWorkspaceFolder}/...')`,PS 5.1 拆 ArgumentList 时不给含空格的 path 加引号。所以文件夹叫 `KafdinoSandbox` 不叫 `Kafdino Sandbox`(VS Code 显示名仍是后者,通过 `name` 字段)。

---

## 五、容器加固清单(`runArgs`

| 标志 | 作用 | 收益 |
|---|---|---|
| `--read-only` | rootfs 只读 | Claude 写不了 `/usr` `/etc` `/lib`,逃逸面缩到 `/home/coder` + `/tmp` |
| `--cap-drop=ALL` | 丢所有 Linux capabilities | 没 CAP_NET_RAW(不能起原始 socket)、没 CAP_SYS_ADMIN(不能 mount)、没 CAP_DAC_OVERRIDE(不能绕过 DAC) |
| `--security-opt=no-new-privileges` | 禁 setuid/setgid 提权 | 即便镜像里漏了个 setuid 二进制,也提不了权 |
| `--memory=5g` | 内存上限 | 跑飞炸不了宿主 |
| `--cpus=1.5` | CPU 1.5 核 | 同上 |
| `--pids-limit=512` | 进程数上限 | fork 炸弹保护 |
| `--tmpfs=/tmp:rw,noexec,nosuid,size=512m` | /tmp 是 noexec tmpfs | Claude 想下载二进制到 /tmp 跑,exec 失败;512MB 上限避免填满内存 |

`--user` 没显式给(用 Dockerfile 的 `USER coder`),容器内是非 root 的 `coder`,无法 `apt install`(没权限改 rootfs 也没权限改 apt db)。

---

## 六、威胁矩阵

| # | 威胁 | 防御 | 残余风险 |
|---|---|---|---|
| 1 | Prompt injection 让 Claude 跑 `rm -rf /` | rootfs RO + cap-drop + non-root | 卷内东西全丢(workspace + 登录 token) |
| 2 | Prompt injection 让 Claude `curl ... \| sh` 装恶意软件 | `deny` 列表挡 `curl*\|*sh*` 模式;tmpfs noexec 防 /tmp 跑 | 仍可写到 `/home/coder` 然后 `bash xxx.sh`,但被卷隔离;实际危害可控 |
| 3 | Claude 提权 → 攻击 Docker daemon → 逃出容器 | cap-drop=ALL + no-new-privileges + non-root | 极低,需要 0day |
| 4 | Claude 读宿主文件 | 只挂载了 1 个卷 + 3 个 RO bind(都是项目自身文件)+ 没挂 docker.sock | 0 |
| 5 | Claude 利用容器作跳板攻 LAN | 容器没 CAP_NET_RAW;宿主 listener loopback only | 容器能正常 HTTP/HTTPS 出网,仍可能进行应用层探测 |
| 6 | Claude 用 listener 攻其他宿主程序 | listener 唯一能力是弹 toast,内容截 200 字符,Launch URL 硬编码 | 0(toast 是被动展示) |
| 7 | LAN 上其他人扫到 listener 弹 toast | listener 绑 127.0.0.1 不绑 0.0.0.0 | 0(LAN 物理不可达) |
| 8 | 同机其他用户偷 token 弹 toast 钓鱼 | token.txt ACL 收紧到当前用户;listener 校 token | 同机另一管理员能读 token,但管理员本来就能直接弹 toast 不需要 token |
| 9 | 攻击者改 master settings 注入 hook | master 是宿主文件,容器只读;改宿主文件需要先攻破宿主 | 0(在容器视角内) |
| 10 | Claude 改容器内工作副本 settings 加恶意 hook | hook 是 curl 命令,只能发到 listener,listener 已加固;且重启就被 master 覆盖 | 极低,且短暂 |
| 11 | Codex OAuth token 落卷被读 | token 在卷内 `~/.codex/`,Claude 能读 | 中:如果 prompt injection 让 Claude 把 token 外传到攻击者控制的服务器,OAuth 会话被劫持。**这是当前最大的残余风险** |
| 12 | Claude 跑出 5G 内存吃光算力 | `--memory=5g` 硬限,炸不了宿主 | 用户体验受影响,但 30 秒能 stop |

**最大残余风险是 #11**:容器有出网能力(必须有,否则 Claude 没法用)+ Claude 能读卷内 OAuth token + 默认没有出口白名单 → prompt injection 可以静默把 token 外传。
**缓解思路**(没实现):限制出口域名白名单(只放 anthropic.com / openai.com / github.com / 国内镜像);或者代理层日志告警异常出口。当前不做的理由是工作流便利优先,且这是 AI agent 类工具的固有风险(任何能上网的 AI 都有这个问题)。

---

## 七、应急停用 + token 轮换

### 应急 stop

怀疑 Claude 跑飞 / Codex 行为异常:

```powershell
docker stop $(docker ps -aq --filter "volume=kafdino-sandbox-home")
```

容器停了,网络断了。listener 在 60s 内健康检查发现并自杀。
Toast 不再弹,但**已经发出去的请求**(代理走 HTTPS 出去的那些)无法追回 —— 出网行为是不可逆的。

### Token 轮换

定期(或怀疑 token 泄漏):

1. 关掉所有 listener 进程
2. 删 `notify-bridge\token.txt`
3. 重跑 `setup.ps1`(生成新 token,打印出来)
4. 把新 token 替换 `sandbox-settings.json` 4 处 + `codex-config.toml` 2 处的旧 token
5. Rebuild Container(让 postStartCommand 把新 master cp 进工作副本)

---

## 八、未来改进方向(留给后续 AI / 自己)

1. **更严的网络隔离**:加一个 egress 代理层,白名单出口域名(防 token exfiltration)
2. **master 改动可追溯**:把 `KafdinoSandbox\` 整个 git 化,master 文件的每次改动都在 git log 里(token 走 .gitignore + 占位符)
3. **多用户共享**:目前是单机单用户。如果团队共享,token.txt 的 ACL 模型要重设计(token 不能让 Claude 读得到)
4. **Codex token 保护**:把 `~/.codex/auth.json` 加权限控制 / 做加密存储
5. **listener 监控 dashboard**:聚合 listener.log + focus.log 做 web 面板
6. **跨平台**:Linux/Mac 宿主上 listener 用 Python/Node 重写,焦点切换用 wmctrl/AppleScript

---

## 九、变更历史指针

历史演进(为什么是现在这个样子)不在本文内,要查改动建议看:
- 文件 `git log`(若已纳入版本控制)
