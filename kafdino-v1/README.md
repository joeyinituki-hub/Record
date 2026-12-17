# Kafdino Sandbox

> 单卷历史版本。构建前，在本目录运行下面两条命令创建本机配置。已存在的配置请保留。示例只发送固定事件文字，令牌由本地 setup 生成。历史文档中关于默认审批、模型和个人配置的描述不适用于示例。原 Dockerfile 只安装 Claude Code。如需 Codex，请在容器内单独安装并登录。

~~~powershell
Copy-Item -LiteralPath sandbox-settings.example.json -Destination sandbox-settings.json -Confirm
Copy-Item -LiteralPath codex-config.example.toml -Destination codex-config.toml -Confirm
~~~


一个跑在 Docker 容器里的 Claude Code + Codex 沙盒,**宿主侧极简整理 + 容器侧单卷架构**,自带 Windows toast 通知桥。

> 设计原则:**容器是安全边界**,Claude/Codex 在里面可以自主工作,卷外不可触达。
> 详细架构见 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md);日常操作见 [docs/GUIDE.md](docs/GUIDE.md)。

---

## 项目结构

```
KafdinoSandbox/                    ← 文件夹名;VS Code 容器内显示名仍是 "Kafdino Sandbox"
├── README.md                      ← 你正在读的文件
├── docs/
│   ├── GUIDE.md                   ← 操作手册:文件传输、settings 管理、FAQ、故障速查
│   └── ARCHITECTURE.md            ← 架构 + 威胁模型 + 关键实现细节
├── .devcontainer/
│   ├── Dockerfile                 ← 容器镜像配方
│   └── devcontainer.json          ← 挂载、资源限制、env、postStartCommand
├── sandbox-settings.json          ← Claude Code 主配置(master)
├── codex-config.toml              ← Codex CLI 主配置(master)
└── notify-bridge/
    ├── listener.ps1               ← 宿主 HTTP 监听 + toast 触发
    ├── focus-vscode.ps1           ← toast 点击后聚焦 VS Code 窗口
    ├── launch-sandbox.ps1         ← 桌面快捷方式的启动逻辑
    ├── install-shortcut.ps1       ← 一次性建桌面快捷方式
    └── setup.ps1                  ← 首次安装:BurntToast + token + URL 协议注册
```

token.txt 与各种 *.log 由脚本运行时生成,不在版本控制里。

---

## 首次安装(三步)

### 1. 跑 setup

PowerShell 进 `notify-bridge/`,跑一次:

```powershell
cd C:\path\to\KafdinoSandbox\notify-bridge
.\setup.ps1
```

setup 会:
- 装 BurntToast(校签)
- 生成 token.txt
- 收紧 ACL
- **注册 `claudesandbox://` URL 协议**(指向当前位置的 focus-vscode.ps1)
- 首启 listener
- 打印一个黄色的 token 字符串 —— **复制下来**

### 2. 把 token 填进两个 master 文件

- `sandbox-settings.json` 里 4 处 `REPLACE_WITH_TOKEN` 都换成这个 token
- `codex-config.toml` 里 2 处 `REPLACE_WITH_TOKEN` 也换成同一个 token

### 3. VS Code 进容器

- (可选)双击 `notify-bridge/install-shortcut.ps1` → 桌面建快捷方式 "Kafdino Sandbox"
- VS Code 打开 `KafdinoSandbox` 文件夹 → `F1: Dev Containers: Reopen in Container`
- 第一次会 build 镜像 + 创建新卷(几分钟)
- 进去后用 `claude` 和 `codex` 命令分别登录

详细流程、首次问题排查见 [docs/GUIDE.md §一](docs/GUIDE.md)。

---

## 关键概念

| 概念 | 一句话解释 | 详见 |
|---|---|---|
| **单卷家目录** | `/home/coder` 整个挂在 Docker 卷 `kafdino-sandbox-home` 里;Claude/Codex 状态、登录、bash 历史、workspace 全在这一个卷 | ARCHITECTURE §二 |
| **Master + 工作副本** | settings 和 config 文件 host 侧 master(只读 bind),容器侧工作副本(每次启动从 master 复制,可改但重启重置) | GUIDE §五 |
| **审批** | 归档示例保留交互审批，按需核对工具权限 | ARCHITECTURE §五.2 |
| **通知桥** | 容器内 hook 发 HTTP 到 `host.docker.internal:42729`,宿主 listener 收到后弹 toast,点击跳回 VS Code | ARCHITECTURE §五.3 |
| **路径无关** | 整个 KafdinoSandbox 文件夹搬到任何位置都能跑——所有脚本用 `$PSScriptRoot`,devcontainer.json 用 `${localWorkspaceFolder}` | (本文件夹特性) |

---

## 进一步阅读

- 日常使用、文件传输、`docker cp` 怎么用、何时 Rebuild Container → [docs/GUIDE.md](docs/GUIDE.md)
- 整体架构、威胁模型、各组件设计权衡、应急停用 → [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)
