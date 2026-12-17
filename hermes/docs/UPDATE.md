# 更新与回滚

## 当前基线

`versions.env` 固定：

- Hermes Agent v0.19.0 / `v2026.7.20`。
- Debian Bookworm Slim 网络守卫基础镜像。
- BusyBox 1.37.0 初始化镜像。

安装时把这些稳定 tag 解析为完整 `@sha256:` digest，并保存到实例的 `compose.env`。日常启动只使用 digest。

## “安全更新”按钮

该操作：

1. 创建 `pre-update-*` 备份。
2. 重新拉取当前固定 tag。
3. 更新不可变 digest。
4. 重建本地派生镜像。
5. 启动并执行实际安全/联网诊断。

它不会自动跨到一个未经本项目验证的 Hermes 大版本。

## 升级 Hermes 版本

维护者应：

1. 阅读上游 release notes。
2. 修改 `versions.env` 的稳定 tag 与版本说明。
3. 检查 CLI、Dashboard auth、配置 schema 和镜像 UID。
4. 运行静态、单元和容器测试。
5. 测试 Plus 登录、会话、文件导入导出、备份恢复。
6. 测试 v2rayN TUN 开启及关闭时的已声明行为。
7. 更新 `CHANGELOG.md` 后交付。

如果启动或审计失败，旧数据卷和更新前备份仍在。把 `versions.env` 恢复到前一版本并重新执行安装即可回滚镜像；必要时再恢复状态备份。
