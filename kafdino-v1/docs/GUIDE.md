# GUIDE · 操作手册

> 配套 [README.md](../README.md);架构、威胁模型、设计权衡见 [ARCHITECTURE.md](ARCHITECTURE.md)。
> 本文回答的是"日常怎么用、出问题怎么查"。

---

## 一、环境依赖与首次安装

> 把 KafdinoSandbox 应用到一台新电脑,需要的东西。

### 1.1 平台

**目前只支持 Windows 10/11 宿主**。listener / focus / setup 都用 .NET HttpListener + Win32 SetForegroundWindow + BurntToast,均 Windows 专属;Linux/macOS 宿主未实现(见 [ARCHITECTURE.md §八](ARCHITECTURE.md))。

### 1.2 必装软件

| 软件 | 用途 | 获取 / 安装 |
|---|---|---|
| **Windows 10/11** | 宿主 OS | 21H2 或更新 |
| **WSL2** | Docker 后端 | 管理员 PS:`wsl --install`,然后重启 |
| **Docker Desktop** | 容器运行时 | https://docker.com/desktop,启用 WSL2 后端 |
| **VS Code** | 编辑器 + 容器入口 | https://code.visualstudio.com |
| **Dev Containers 扩展** | VS Code → 容器 桥接 | VS Code 扩展市场,ID `ms-vscode-remote.remote-containers`(Microsoft 官方) |
| **PowerShell 5.1** | 跑 .ps1 脚本 | Windows 自带 |

PowerShell 模块由 `setup.ps1` 自动装,不用手动:
- **BurntToast** —— 从 PSGallery 拉,setup 会校 Authenticode 签名,首次需联网

### 1.3 网络前提

容器里的 Claude/Codex 都要出网。当前 `devcontainer.json` **不固定代理端口**,容器直接出网;若宿主 v2rayN 使用 TUN/透明代理,流量会由宿主统一接管。这样不会因为 v2rayN 更新或端口变化导致容器断网。

只有直连测试失败时才配置显式 HTTP 代理,详见 §八。不要直接填写只监听 `127.0.0.1` 的本地端口:容器从 `host.docker.internal` 访问宿主,看不到宿主 loopback。

### 1.4 凭据准备

| 凭据 | 来源 | 落点 |
|---|---|---|
| 可选的 Anthropic API key 或中转 token | https://console.anthropic.com 或第三方中转 | `sandbox-settings.json` `env.ANTHROPIC_AUTH_TOKEN` |
| Anthropic base URL(可选) | 中转商给的 endpoint;不用中转就删此行 | `sandbox-settings.json` `env.ANTHROPIC_BASE_URL` |
| Codex 账号 | OpenAI 账号 | 容器内运行时 OAuth,不用预填 |
| X-Notify-Token | `setup.ps1` 现场生成 | `sandbox-settings.json` 4 处 + `codex-config.toml` 2 处 |

> ⚠️ 不要把真凭据 commit 进 git。两份 master 里的 token 字段应保持占位符(`REPLACE_WITH_TOKEN` / `<your-key>`),真值由 setup 完手填,详见 §1.6。

### 1.5 安装步骤

新机器从零到能用,顺序:

```powershell
# 0. 把 KafdinoSandbox\ 整个文件夹拷到目标位置(任意位置,但路径不能含空格)
#    例:C:\Users\<you>\dev\KafdinoSandbox\

# 1. 装好 §1.2 的软件,启动 Docker Desktop 一次让它就绪

# 2. 跑 setup(普通用户即可)
cd <仓库根>\notify-bridge
.\setup.ps1
#   - 校 + 装 BurntToast
#   - 生成 token.txt
#   - 注册 claudesandbox:// URL 协议
#   - 拉起 listener
#   - 打印黄色 token —— 复制下来

# 2a. 如果 setup 报 "URL ACL missing",管理员 PS 跑一次,然后回普通用户重跑 setup:
netsh http add urlacl url=http://127.0.0.1:42729/notify/ user="$env:USERNAME"

# 3. 编辑 sandbox-settings.json:
#    - 4 处 X-Notify-Token 填 setup 给的 token
#    - ANTHROPIC_AUTH_TOKEN 填 Anthropic key
#    编辑 codex-config.toml:
#    - 2 处 X-Notify-Token 填同一个 token

# 4. (可选)桌面快捷方式
.\install-shortcut.ps1

# 5. VS Code 打开 KafdinoSandbox 文件夹 → F1 → "Dev Containers: Reopen in Container"
#    第一次拉镜像 + build(几分钟),后续秒开

# 6. 容器进去后:
#    - 终端跑 claude → 应该不弹登录(API key 已配)
#    - 打开 Codex 扩展 → OAuth 登录(浏览器在宿主弹)
```

### 1.6 Git 仓库配置(凭据保护)

把 KafdinoSandbox 推到 GitHub/Gitee 之前,**先确保真凭据不会进版本控制**。

**最低限度 `.gitignore`(放仓库根)**:

```gitignore
# 运行时凭据 / 日志,绝不入版本控制
notify-bridge/token.txt
notify-bridge/*.log
```

**Master 文件(`sandbox-settings.json` / `codex-config.toml`)** 两种处理模式选一:

- **占位符模式**:master 提交占位版(`REPLACE_WITH_TOKEN` / `<your-key>`),clone 后用户手填,**永远不要 `git add` 填好的版本**。靠自律,容易翻车。
- **`.example` 模式(推荐)**:仓库里只放 `sandbox-settings.example.json` / `codex-config.example.toml`,真 master 进 `.gitignore`。clone 后:
  ```powershell
  Copy-Item sandbox-settings.example.json sandbox-settings.json
  Copy-Item codex-config.example.toml    codex-config.toml
  # 然后填 token
  ```
  好处:工具替你挡误提交,真值绝不进 git。

**纵深防御**(可选):加 `gitleaks` 做 pre-commit 凭据扫:

```powershell
winget install gitleaks
```

仓库 `.git/hooks/pre-commit`(无扩展名,UTF-8 LF 行尾):

```bash
#!/bin/sh
gitleaks protect --staged --redact || exit 1
```

---

## 二、首次启动

按 README 三步走完后,第一次进容器时会发生:

1. VS Code → `F1: Dev Containers: Reopen in Container`
2. Docker 拉 `node:20-bookworm-slim` + 跑 Dockerfile(装 git/gcc/qemu/python3/`@anthropic-ai/claude-code`,几分钟)
3. 创建命名卷 `kafdino-sandbox-home`,挂到 `/home/coder`(后续重启都复用同一个卷)
4. `initializeCommand` 在宿主侧拉起 `notify-bridge/listener.ps1`(若已在跑则幂等退出)
5. `postStartCommand` 把 `/sandbox-master/settings.json``/codex-master/config.toml` 拷到 `~/.claude/``~/.codex/`
6. 容器内终端可用 `claude`(已装)和 `codex`(VS Code 扩展自带,登录走 OAuth)

进去后先做的事:
- 终端跑 `claude` → 第一次会要求登录(Anthropic API key 已在 `sandbox-settings.json``env` 里给好,直接通过)
- VS Code 打开 Codex 扩展 → 走 OAuth 登录(浏览器在宿主弹出)
- 两者状态都落在卷里,下次重启不用再登

---

## 三、容器内文件系统

```
/home/coder/             ← 整个挂在 Docker 卷 kafdino-sandbox-home(可写、持久化)
├── workspace/           ← VS Code 默认打开的工作区 → 这里写代码
├── .claude/             ← Claude Code 状态(登录、记忆、bash 历史等)
│   └── settings.json    ← 工作副本(每次启动从 /sandbox-master/settings.json 复制)
├── .codex/              ← Codex 状态
│   └── config.toml      ← 工作副本(每次启动从 /codex-master/config.toml 复制)
└── .bash_history 等

/sandbox-recipe/         ← 宿主 .devcontainer\ 的 RO bind(只读;让容器自己看到镜像配方)
/sandbox-master/         ← 宿主 sandbox-settings.json 的 RO bind 挂载点(只读)
/codex-master/           ← 宿主 codex-config.toml 的 RO bind 挂载点(只读)
/tmp/                    ← tmpfs 512MB,noexec/nosuid;rootfs 是 --read-only,临时文件只能写这里和 /home/coder
其余 /                   ← 只读 rootfs(--read-only),Claude/Codex 写不了系统目录
```

**Claude/Codex 在容器里的可写范围**:`/home/coder/**` + `/tmp/**`,其余只读。
**关键含义**:即便 prompt injection 让 Claude 跑 `rm -rf /`,系统目录受 rootfs 保护,卷内东西最多丢失。

---

## 四、文件传入 / 传出

### 推荐:VS Code 拖拽

VS Code 文件管理器里直接拖文件进 `workspace/` 即可。背后是 SSH-over-Docker,会落到卷内。

### 大文件 / 整目录:`docker cp`

宿主 PowerShell:

```powershell
# 找到当前容器 ID
docker ps --filter "volume=kafdino-sandbox-home" --format "{{.ID}}"
# 假设输出 abc1234

# 宿主 → 容器
docker cp .\some-file.zip abc1234:/home/coder/workspace/

# 容器 → 宿主
docker cp abc1234:/home/coder/workspace/build/ .\
```

### Git

容器装了 `git`、`curl`,网络正常时可直接克隆 GitHub:

```bash
cd ~/workspace
git clone https://github.com/user/repo.git
```

若宿主 TUN 已开启,无需给 Git 单独配置代理。显式代理方案见 §八。

---

## 五、永久化容器内修改(很重要)

容器是 **master + 工作副本** 模型:

- `sandbox-settings.json` / `codex-config.toml` 在宿主侧是 **master**(只读 bind 进容器)
- 容器内 `~/.claude/settings.json` / `~/.codex/config.toml` 是**工作副本**(每次 `postStartCommand` 从 master 复制覆盖)

**含义**:你在容器里改 `~/.claude/settings.json` 立刻生效,但下次重启容器会被 master 覆盖回去。

### 想永久化 → 把工作副本回写 master

```powershell
# 宿主 PowerShell
$cid = docker ps --filter "volume=kafdino-sandbox-home" --format "{{.ID}}"
docker cp ${cid}:/home/coder/.claude/settings.json `
          C:\dev\kafdino-v1\sandbox-settings.json

# Codex 同理
docker cp ${cid}:/home/coder/.codex/config.toml `
          C:\dev\kafdino-v1\codex-config.toml
```

回写完下次重启,master 就是新的版本。

> ⚠️ 不要直接编辑容器外的 master,因为它是只读 bind —— 容器在跑的时候改 master 不会影响当前会话(已 cp 过了),但会在下次启动生效。

---

## 六、Claude / Codex 的状态都在哪

| 数据 | 容器路径 | 持久化 |
|---|---|---|
| Claude 登录 token、记忆、命令历史 | `~/.claude/`(除 `settings.json`) | 是(在卷里) |
| Claude 配置 | `~/.claude/settings.json` | **否**(每次启动被 master 覆盖) |
| Codex OAuth token、对话历史 | `~/.codex/`(除 `config.toml`) | 是 |
| Codex 配置 | `~/.codex/config.toml` | **否**(每次启动被 master 覆盖) |
| 你写的代码 | `~/workspace/` | 是 |
| bash history | `~/.bash_history` | 是 |

**重装容器 / Rebuild Container**:卷不动,以上"是"的部分都保留,Claude/Codex 不用重新登录。
**删卷**:`docker volume rm kafdino-sandbox-home` —— 一切清零,等于全新开局。

---

## 七、bypassPermissions 模式

`sandbox-settings.json``"defaultMode": "bypassPermissions"`,意思是 Claude 默认**所有工具不弹批准**就执行。

为什么这么大胆:**容器是真正的安全边界**(rootfs RO + cap-drop=ALL + no-new-privileges + 卷外不可达 + loopback-only listener),Claude 在卷内乱来最多丢卷内东西,影响不到宿主。

`deny` 列表挡住几个灾难性操作(`rm -rf*` / `git push --force` / `curl|sh` 等),提供最后一道防线。

详细威胁分析见 [ARCHITECTURE.md §五.2](ARCHITECTURE.md)。

如果你想恢复"每条命令都问"的行为,改 `sandbox-settings.json`

```json
"permissions": {
  "defaultMode": "default",
  ...
}
```

然后 Rebuild Container。

---

## 八、网络与代理

### 当前配置

`devcontainer.json` 默认不注入 `HTTP_PROXY` / `HTTPS_PROXY`;容器直接出网,宿主若启用 v2rayN TUN/透明代理则由宿主统一处理。

### 验证

容器终端:

```bash
env | grep -i proxy            # 默认应无输出
curl -I https://github.com
curl -I https://chatgpt.com
```

### 仅在直连失败时配置显式代理

先在 v2rayN 开启“允许来自局域网的连接”或“为局域网开启新的端口”,确认实际 HTTP/混合端口后再加入:

```json
"HTTP_PROXY":  "http://host.docker.internal:<实际端口>",
"HTTPS_PROXY": "http://host.docker.internal:<实际端口>"
```

这会让代理端口对局域网可达,应配合 Windows 防火墙限制来源。相比之下,TUN/透明代理不需要在项目中固定端口,更适合日常使用。修改后必须 Rebuild Container。

---

## 九、资源上限

`devcontainer.json``runArgs`

```
--memory=5g          内存上限 5GB
--cpus=1.5           CPU 1.5 核
--pids-limit=512     进程数上限 512
--read-only          根文件系统只读(保护系统目录)
--cap-drop=ALL       丢掉所有 Linux capabilities
--security-opt=no-new-privileges    禁止 setuid/setgid 提权
--tmpfs=/tmp:rw,noexec,nosuid,size=512m  /tmp 是 noexec 的 tmpfs
```

调整方法:改这几个值,Rebuild Container 生效。

> ⚠️ `--memory` 不要设太低,Claude/Codex + Node + 编译器经常吃 2~3 GB。
> ⚠️ `--read-only` 拿掉会破坏威胁模型 —— 不要随手删。

---

## 十、通知桥(toast 通知)的故障速查

正常流程:容器内 hook → curl 到 `host.docker.internal:42729` → 宿主 listener → BurntToast 弹 toast → 点击 → `claudesandbox://` → focus-vscode.ps1 → 切回 VS Code。

### 故障 A:容器内跑 hook 但没收到 toast

容器内手动测:

```bash
curl -v -m 2 -X POST \
  -H 'X-Notify-Token: <你的 token>' \
  --data-binary 'test' \
  http://host.docker.internal:42729/notify/
```

**期望**`HTTP/1.1 200`
**返回 401**:token 不对 → 核对 `notify-bridge\token.txt``sandbox-settings.json` 4 处 + `codex-config.toml` 2 处的 token 完全一致
**Connection refused**:listener 没在跑 → 见故障 B
**Timeout**:防火墙挡了 → 检查 Windows Defender Firewall 没拦 PS

### 故障 B:listener 没起来

宿主 PowerShell:

```powershell
# 看端口
netstat -ano | findstr :42729

# 看日志
Get-Content C:\dev\kafdino-v1\notify-bridge\listener.log -Tail 30
```

日志里常见问题:
- `URL ACL missing` → 管理员 PS 跑一次:
  ```powershell
  netsh http add urlacl url=http://127.0.0.1:42729/notify/ user="$env:USERNAME"
  ```
- `port 42729 busy` → 已有 listener 在跑(幂等退出),不是 bug
- `token too short` → `token.txt` 内容损坏,重跑 setup.ps1

手动拉起:

```powershell
Start-Process powershell -WindowStyle Hidden -ArgumentList `
  '-NoProfile','-ExecutionPolicy','Bypass', `
  '-File','C:\dev\kafdino-v1\notify-bridge\listener.ps1'
```

### 故障 C:toast 弹了但点击没切回 VS Code

宿主 PowerShell:

```powershell
# 测协议
Start-Process "claudesandbox://focus"

# 看日志
Get-Content C:\dev\kafdino-v1\notify-bridge\focus.log -Tail 30
```

常见原因:
- **协议没注册** → 重跑 `setup.ps1`(注册逻辑在脚本末尾,幂等)
- **日志显示"no target found"** → VS Code 窗口标题不含 "Kafdino Sandbox" / "Dev Container",`focus-vscode.ps1` 找不到目标。检查窗口标题是不是被改名,或脚本里的 match 规则要更新

### 故障 D:listener 起来后 60s 自动退出

`listener.ps1` 的 `$everSeenSandbox` 兜底:**从未见过沙盒容器** → 不自杀;**见过然后没了** → 退出。

如果首次 setup 后 listener 立刻退出,说明 `Test-SandboxRunning` 返回了一个非空的 docker output 但容器又突然消失。看 `listener.log` 最后一行,通常会写 `sandbox container stopped, self-terminate`。这种情况:
- 容器真的崩了 → 看 Docker Desktop 容器日志
- `docker ps` 命令本身出错 → 函数会保守返回 `$true`,不该误杀。如果还是误杀,检查 docker 命令在宿主能不能跑

---

## 十一、FAQ

**Q1:VS Code 关了沙盒还在跑?**
A:`docker ps` 看一下。VS Code 关只是断 SSH,容器自己不会停。手动停:`docker stop <id>` 或 Docker Desktop 里点停止。
listener 里的 `Test-SandboxRunning` 检测到容器没了会自动退,不用手动管。

**Q2:Rebuild Container 会丢数据吗?**
A:不会。卷 `kafdino-sandbox-home` 不动,`/home/coder` 内容全保留。Rebuild 只重做镜像层(Dockerfile 改了才需要)。

**Q3:`claude --version` 报错,但 git/curl 都能跑?**
A:检查 `npm config get registry` 是不是 `npmmirror`。Dockerfile 把 npm 注册表换到了清华镜像,如果代理或镜像有问题,`@anthropic-ai/claude-code` 装不上。手动:`npm install -g @anthropic-ai/claude-code`

**Q4:Codex 登录失败,报"Token exchange failed"或 TLS 错?**
A:Dockerfile 已安装 `ca-certificates`。先验证默认直连:
- 容器内 `curl -v https://auth.openai.com/` 看 TLS 是否握手成功
- 如果直连失败,再按 §八配置可从 Docker 访问的显式代理;不要填写只监听宿主 `127.0.0.1` 的端口

**Q5:想搬到另一台机 / 另一个目录?**
A:整个 `KafdinoSandbox\` 文件夹拷过去就行 —— 所有脚本用 `$PSScriptRoot`,devcontainer.json 用 `${localWorkspaceFolder}`,路径无关。
**但**:卷不会跟着搬(在原 Docker Desktop 里),新机器是全新开局,Claude/Codex 要重新登录。
**还有**:桌面快捷方式要重新跑 `install-shortcut.ps1`,`claudesandbox://` 协议指向的是注册表里硬编码的旧路径,要重跑 `setup.ps1` 让协议指到新位置。

**Q6:多个 Kafdino Sandbox 实例并存?**
A:改 `devcontainer.json``"name"` 字段(VS Code 容器名)+ mounts 里的卷名。listener 端口 42729 全局只有一份,两个 listener 同时跑后启动的会幂等退出 —— 不影响单 listener 服务多容器,但前提是它们用同一份 token。建议直接用同一份 token 共享 listener。

**Q7:想清空一切重来?**
```powershell
docker stop $(docker ps -aq --filter "volume=kafdino-sandbox-home")
docker rm   $(docker ps -aq --filter "volume=kafdino-sandbox-home")
docker volume rm kafdino-sandbox-home
docker rmi <镜像名,从 docker images 找>
```
然后 VS Code 重新 Reopen in Container 即可。

---

## 十二、清理档:卸载 / 暂停 / 应急

**临时停用通知**:杀 listener:
```powershell
Get-Process powershell | Where-Object { $_.MainWindowTitle -eq '' } | ForEach-Object {
  # 谨慎:这会杀掉所有无窗口 PS 进程,不是只杀 listener
}
# 更精确:看 listener.log 里 PID,然后 Stop-Process -Id <pid>
```

**完全卸载**
1. 删桌面快捷方式 `Kafdino Sandbox.lnk`
2. 注册表 `HKCU:\Software\Classes\claudesandbox` 整个删
3. URL ACL 删除:管理员 PS 跑 `netsh http delete urlacl url=http://127.0.0.1:42729/notify/`
4. `Uninstall-Module BurntToast`(可选,这是通用模块)
5. 删卷:见 Q7
6. 删镜像:`docker rmi <镜像名>`
7. 删 `KafdinoSandbox\` 文件夹

**应急停用容器**(怀疑 Claude 跑飞了):
```powershell
docker stop $(docker ps -aq --filter "volume=kafdino-sandbox-home")
```
listener 会在下次健康检查(60s 内)发现容器没了,自动退出。
