# 来源与许可

Dive Max 是独立实现。代码使用 macOS 系统框架，仓库没有附带 Apple SDK、Skydive 客户端、模型权重或第三方账号。应用名和服务名用于描述测试对象、兼容性和配置。

- [Opensky](https://github.com/saadkamal/opensky/tree/240d406e90fb819e9612e1f90a62f24d7d65193c) 的测试资料、提示样例和对照适配涉及该项目。原始署名和 [MIT 许可](Research/Opensky/LICENSE) 保留。`Scripts/prepare-opensky.py` 在显式运行时下载锁定的上游文件到构建目录。桌面应用不会链接这些文件。
- [Freefall 0.3.0](https://github.com/walidboulanouar/freefall/tree/67d375713405aab12cea4bc5eadab121d822af71) 和 [Opensky 0.9.2](https://github.com/saadkamal/opensky/tree/4c1b65e199a25457c8016cfb10d27100ceb5aba6) 用于公开架构研究与[同题对照](Docs/Comparison.md)。`Benchmarks/peer_setup.py --prepare` 将固定版本的循环源码、通信和图像依赖下载至构建目录。项目未附带其客户端，桌面产品也不运行这些脚本。
- 调试工具按需获取 [TodoMVC 的 JavaScript ES6 示例](https://github.com/tastejs/todomvc/tree/ff43b02e59dfa604386bb382034b2cd07c2bcd8a/examples/javascript-es6/dist) 与 [MiniWoB++ 的 HTML 环境](https://github.com/Farama-Foundation/MiniWoB-plusplus/tree/63ef788082fc5f51bd8f134ff8135831f6621457/miniwob/html)。资源保存在构建目录，校验内容后在隔离的 WebKit 页面中使用。应用和源码包不附带这些运行文件，使用时请遵守各项目的许可。
- 可选的表格评测使用 Panupong Pasupat 与 Percy Liang 的 [WikiTableQuestions 1.0.2](https://github.com/ppasupat/WikiTableQuestions/tree/7d455a5a707b96341ef72aff9428749d443d8aa9)，来源为维基百科表格和人工问题，见[项目许可 CC BY-SA 4.0](https://github.com/ppasupat/WikiTableQuestions/blob/7d455a5a707b96341ef72aff9428749d443d8aa9/LICENSE)。评测脚本把列用竖线分隔、表格分页、每两题组合为新填表任务，或用同列真实值改编为选择题和清单。新[版本对照题单](Benchmarks/revision-pool.json)仅列出来源路径、摘要、题号、列号及尺寸。原表、问题和答案不随包分发。可选下载到本地的数据及相应改编适用原许可。
- [语音清单数据摘录](Benchmarks/records.json)及相应回执使用 R. Quinlan (1993) 的 [Auto MPG](https://doi.org/10.24432/C5859H) 和 H. Fanaee-T (2013) 的 [Bike Sharing](https://doi.org/10.24432/C5W894)。来源为 UCI Machine Learning Repository，两者均按 [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) 提供。只提取汽车原始行号、马力和重量，忽略缺马力的六条记录。单车日记录保留日期、工作日标记和两类用户租借数。原字段转换为中文标签与合计值，另编语音任务，数据集原作者没有参与评测。
- 工作台图片、测试图形来自内置场景及合成任务。系统语音样本由用户选择运行合成脚本时在本机生成。项目许可不授予第三方商标权或第三方 API 的使用权。
