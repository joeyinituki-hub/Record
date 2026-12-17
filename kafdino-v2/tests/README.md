# 测试

在 Windows PowerShell 中运行：

```text
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Test-Static.ps1
```

静态检查覆盖：

- PowerShell 5 兼容编码和语法；
- JSON、版本清单和 npm lockfile；
- 常见凭据泄漏模式；
- Godot 移除；
- extended 的 v1 兼容依赖；
- devcontainer 外层安全参数；
- v1 式每次启动恢复配置基线；
- 运行时配方指纹与过期容器淘汰逻辑；
- 宿主 bind 只读；
- TLS 不被全局关闭；
- Claude/Codex 通知不内嵌 token。

容器运行后：

```text
kafdino-verify
kafdino-tls-doctor
```

Windows 上的 `maintenance\Doctor.cmd` 还会基于 `docker inspect` 检查实际容器，而不是只检查模板。

容器查询恢复检查（模拟 Docker 响应，不操作真实容器）：

```text
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Test-DockerDiscovery.ps1
```

覆盖短暂超时/断连恢复、有限退避、权限错误立即退出、错误详情保留，以及查询失败后禁止删除或更新容器。

控制面板检查：

```text
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Test-Panel.ps1
```

该检查会加载 WPF XAML、验证控件映射和设计语义色，确认订阅地址只经标准输入传递，并以真实子进程验证正常输出与有界超时清理；它不会打开可见窗口或修改项目状态。

通知鉴权检查：

```text
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Test-ListenerAuth.ps1
```

该检查覆盖 token 缺失、不可读、空白、过短以及请求未携带有效 token 等失败关闭场景。

宿主事务和 SSH 隔离安全检查：

```text
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Test-HostSafety.ps1
```

该检查使用系统临时目录中的独立 fixture，验证跨会话维护锁、卷配置失败回滚，以及过期 SSH 隔离 PID 不会被当作可信服务或误杀无关 PowerShell 进程。

构建出镜像后，可用两个临时卷做完整运行时测试；脚本结束时只删除自己创建的测试容器、测试卷和系统临时目录：

```text
docker build --build-arg KAFDINO_PROFILE=standard --tag kafdino-v2:test --file .devcontainer\Dockerfile .
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Test-ContainerRuntime.ps1 -Image kafdino-v2:test -ExpectedProfile standard
```

运行时测试不读取实例的 `.local`、真实通知 token 或宿主通知服务。它会创建临时的空 secrets/state fixture，并确认缺少 token 时通知命令按失败关闭。镜像必须携带 Docker 构建阶段生成的 `/opt/kafdino/image-source.sha256`；测试会从当前工作区独立计算同一份来源清单，因此旧镜像或仅在 `docker run` 时添加标签的镜像不能通过。

脚本同时兼容 Windows PowerShell 5.1 和 PowerShell 7；CI 在 Linux Docker runner 上用 PowerShell 7 执行同一份测试。`extended` 镜像体积和构建时间较大，只在手动 CI 中构建：

```text
docker build --build-arg KAFDINO_PROFILE=extended --tag kafdino-v2:extended-test --file .devcontainer\Dockerfile .
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Test-ContainerRuntime.ps1 -Image kafdino-v2:extended-test -ExpectedProfile extended
```

订阅下载设置与路径检查（无外部网络请求）：

```text
python tests/test_subscription_download.py
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Test-SubscriptionDownload.ps1
```

覆盖自动回退、指定代理不回退、NO_PROXY 不绕过指定代理、换机确认、无效设置、失败保留节点，以及检测不写入状态。
