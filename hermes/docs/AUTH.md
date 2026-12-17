# ChatGPT Plus 与 API 认证

## 默认方案

v2 使用 Hermes 内置的 `openai-codex` provider：

```text
hermes auth add openai-codex
```

它通过设备码登录 ChatGPT/Codex，并让 Hermes 的模型请求使用 ChatGPT 订阅额度。启动器的“登录 ChatGPT Plus”会打开认证网页和交互终端。

## 为什么不默认使用 Codex app-server

用户的目标只是“让 Hermes 使用 ChatGPT Plus 提供的模型额度”，没有要求把 Hermes 的执行引擎、终端和工具系统替换成 Codex。

Codex app-server 会增加：

- 官方 Codex CLI 的安装与版本耦合。
- `~/.codex` 和 Hermes auth 两份认证状态。
- Codex 沙盒、审批和工具语义。
- Hermes 原生 agent loop 与部分后台任务的差异。
- 一个目前仍标为可选 beta 的运行路径。

内置 provider 则保留 Hermes 原生记忆、技能、委派和工具行为，只增加一份 Hermes OAuth 状态，用户体验更直接。

## 长期兼容策略

Hermes 的直接 Codex 接入由 Hermes 上游维护，而不是 OpenAI 面向第三方承诺的稳定 API。若未来它失效：

1. 不迁移工作区、会话或 Windows 启动器。
2. 在镜像中加入固定版 Codex CLI。
3. 将 `model.openai_runtime` 切换为 `codex_app_server`。
4. 重新登录官方 Codex CLI。

因此当前选择减少复杂度，但没有把以后切换官方运行时的成本写死在架构里。

## API Key

其他服务的 API Key 可以在启动器中逐项添加，或从 `.env` 导入。导入器仅接受预设 Key 名称；Dashboard 不直接改写宿主凭据文件。

OpenAI API Key 与 ChatGPT Plus 是两种不同的计费路径。只使用 Plus 时，不要填写 `OPENAI_API_KEY`。

## 凭据位置

- ChatGPT Plus OAuth：Hermes 状态卷。
- API Key：实例目录下的 `secrets\hermes.env`。
- Dashboard 密码：实例目录下受 ACL 保护的凭据文件。

备份默认排除 OAuth 和 API Key，恢复后需要重新登录。
