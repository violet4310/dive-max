# 来源与许可

Dive Max 是独立实现。代码使用 macOS 系统框架，仓库没有附带 Apple SDK、Skydive 客户端、模型权重或第三方账号。应用名和服务名用于描述测试对象、兼容性和配置。

- [Opensky](https://github.com/saadkamal/opensky/tree/240d406e90fb819e9612e1f90a62f24d7d65193c) 的测试资料、提示样例和对照适配涉及该项目。原始署名和 [MIT 许可](Research/Opensky/LICENSE) 保留。`Scripts/prepare-opensky.py` 在显式运行时下载锁定的上游文件到构建目录。桌面应用不会链接这些文件。
- [Freefall](https://github.com/walidboulanouar/freefall/tree/v0.2.0) 用于公开架构对读。未分发其代码与客户端。
- 本机模型可选安装。`Scripts/Local` 列出依赖和锁定的 [Qwen3 量化模型](https://huggingface.co/mlx-community/Qwen3-1.7B-4bit)、[BGE 中文编码器](https://huggingface.co/BAAI/bge-small-zh-v1.5) 及校验值。模型和工具各自受上游条款约束。
- 工作台图片、测试图形和评测结果来自内置场景及合成任务。系统语音样本由用户选择运行合成脚本时在本机生成。项目许可不授予第三方商标权或第三方 API 的使用权。
