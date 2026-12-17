# ADR-0002：默认使用 Hermes 内置 openai-codex

状态：已接受

## 决策

通过 `hermes auth add openai-codex` 使用 ChatGPT Plus/Codex 订阅额度，不默认安装 Codex CLI 或启用 Codex app-server。

## 原因

- 用户只需要模型额度，不需要替换 Hermes 执行引擎。
- 一份认证状态和一次设备码登录更友好。
- 保留 Hermes 原生工具、记忆、技能和委派语义。
- app-server 当前是可选 beta，并要求额外版本与认证管理。

## 后果

- 依赖 Hermes 维护的 Codex 接入。
- 若上游接口改变，可在不迁移工作区和 Windows 控制面的情况下切换 app-server。
