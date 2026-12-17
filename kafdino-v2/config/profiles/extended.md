# 扩展工具档

包含标准工具档的全部内容，另加：

- QEMU x86
- NASM
- GCC 32 位/多架构编译支持
- XeLaTeX、latexmk、常用 LaTeX 宏包
- Noto CJK 字体与中文排版支持
- LibreOffice（Writer、Calc、Impress 等；使用 `soffice --headless`）

它与标准档采用完全相同的容器隔离和凭据策略，但镜像明显更大。LibreOffice 在无桌面容器中以无界面命令使用；Godot 已从所有工具档移除。
