# 早期桌面架构与证据范围

本页保留 0.11 及以前的历史设计。0.12 的实现与对照见[持续视听和智能体循环](../Docs/Realtime.md)。已移除旧版离线推理和系统听写路径。本页中的单连接约束不适用于新版连续对话。

核对日期为 2026-12-16。这里分开记录公开说明、可在本机复查的文件证据和本实验自己的实现。原版的程序结构只做了只读盘点。另通过原版正常界面，在独立 AppKit 测试窗口提交打字指令并记录结果。没有截取服务通信，没有复制原版实现、素材、账号凭据或模型。

## 证据能说明什么

[OpenAI 的产品说明](https://openai.com/index/meet-skydive/)把连续视听输入、执行中接收反馈、现场标注与用户接管列为关键能力。其速度比较涉及不同指标。响应速度和 OSWorld 整体任务用时不能混算，也不能拿下面的本机画布测试折算成领先倍数。

本机 ChatGPT 版本为 `26.1212.41730`，随包的独立 Skydive 版本为 `26.1214.1002552`。用 `Scripts/observe.sh` 可重新读取指定版本的包元数据、主程序 SHA-256、部分链接库与筛选后的 Swift 类型名。原始摘要见 [observed.txt](observed.txt)。脚本没有写入客户端目录的操作。版本更新后输出可能变化。

| 观察 | 证据所支持的结论 | 实验中的独立选择 |
|---|---|---|
| ScreenCaptureKit、VideoToolbox、LiveKitWebRTC、DesktopVideo、ExternalScreenEncoder | 客户端链接了媒体框架，含有桌面视频和外部编码相关类型 | 只在用户开启识别或向指定模型传图时，为一个选定窗口建立 SCStream。图像约束在 1600 像素长边，采样上限 12 fps。消费端只取最新完成帧 |
| DefaultMicrophone、MicrophoneMeter、DirectAudioDevice | 音频设备和输入反馈在客户端有独立表示 | 实时语音使用单声道 PCM，按增量转写更新，定稿前的工具建议只标注。音频上传需要单独开启 |
| UserInputInterruption、SessionSteering、SharedControlCursors | 可见中断、转向和共享指针相关类型，具体状态机未知 | 新指令取消旧任务，代次校验丢弃过期结果。全局快捷键与任务期输入监测并存。标注单独绘制，不需要挪动用户指针 |
| DisplayFrameFence、AppEventQueues、LocalCommandExecutor、ClickPacing | 界面帧、事件调度、执行和节奏有专门类型。仅凭名称不能还原调用顺序 | 先观察再选择目标，真正写入前重验应用、窗口、控件和焦点。极速档不为标注动画等待。无法证实进度时停止 |
| DesktopDrawingOverlay、InkPlayback、InkTracking、DrawingFrameDecoder | 存在叠加绘制和跟踪相关类型 | 透明面板显示控件编号、居中标签和图像定位圈。暂未实现自由手绘和远程笔迹播放 |

这些名称不能证明服务端具体采用什么协议、帧率、压缩参数、提示词、并发策略或模型路由。表中右栏是可在本项目源代码中核对的设计。

## 与 Freefall 对读

参照公开标签 [v0.2.0](https://github.com/walidboulanouar/freefall/tree/v0.2.0)，没有把第三方实现或依赖树复制进应用。

- [Swift 协议](https://github.com/walidboulanouar/freefall/blob/v0.2.0/app/Sources/FreefallCore/Protocol.swift)把客户端事件、媒体帧、任务、AX 查询与确认拆开。[服务入口](https://github.com/walidboulanouar/freefall/blob/v0.2.0/src/freefall/server/__init__.py)管理连接。Dive Max 的桌面控制和本地策略同在 Swift 进程内，可选 MLX 子进程只收控件文字，使用两条匿名管道，没有监听端口。
- [主循环](https://github.com/walidboulanouar/freefall/blob/v0.2.0/src/freefall/brain/loop.py#L992-L1160)展示了分派、界面变化观察、重新规划和审核的并发组织。[完成检查](https://github.com/walidboulanouar/freefall/blob/v0.2.0/src/freefall/brain/loop.py#L1325-L1365)单独处理。Dive Max 直接执行明确指令，或通过 SSE 逐行取得候选动作。实时语音通过 WebSocket 传输音频、画面和回执。每次派发前重查界面。
- [Freefall 项目说明](https://github.com/walidboulanouar/freefall/blob/v0.2.0/README.md)的功能宣称只用来确定对读范围。这里没有安装或运行其应用，没有验证开源作者首次复刻所用的时间。

## 流式为何有用

流式传输存在于不同阶段。Skydive 的公开介绍描述连续视频和音频。Opensky 的 Vercel 客户端支持流式模型输出，CustomGateway 默认走非流式工具调用。[双方都用 SSE 的对照](Opensky/README.md#双方都用流式接口)固定了图片、任务、模型和转发服务，仍能看到首段正文和最终完成时间的差异。不能用输出是否流式来判断系统是否边听边观察，也不能单独用它解释速度。

[OpenAI 对 Skydive 的说明](https://openai.com/index/meet-skydive/)强调连续接收视听信息，执行中也能响应用户。[OpenSky 的延迟说明](https://github.com/saadkamal/opensky/blob/main/docs/latency.md)区分实时通道和先取片段再交给模型的通道。开源实现的传输、观察和动作调度各异。比较速度时，应区分连接、首个完整建议、转写定稿、实际派发、界面证据和回答结束。

- **实时声音和图像**。按[豆包实时音视频协议](https://docs.volcengine.com/docs/doubao-voice/seedrealtime?lang=zh)组织会话。胜算云的 Seed 端点收到 16 kHz 单声道 PCM、按变化采样的 JPEG、最新控件和动作回执。每个音频包最长 20 ms。手动结束时发送 `input_audio_buffer.commit`，随后用 `input_audio_mute.commit` 停止音频上传，等待定稿及人工确认。定稿前只显示候选，语义变动会丢弃旧建议。仅在明确的只读标签请求或已提交后补完短句时，允许用完整指令和新编号重问一次。
- **逐行接收动作**。通过[胜算云对话接口](https://docs.router.shengsuanyun.com/chat/completions)取得 SSE 片段，拼接 UTF-8 文本和完整 JSON 行。最多排队三项，仅复用仍在同一窗口且控件未变的点击或聚焦。预测超过 3.5 秒失效，只有界面变化证据时也清空预测。输入、按键和未知坐标不走这条预测路径。
- **自选实时服务**。[OpenAI Realtime](https://developers.openai.com/api/docs/guides/realtime-conversations) 与 [Gemini Live](https://aistudio.google.com/docs/live-api/capabilities#send-video) 使用独立协议适配器。它们共享本机听写定稿和工具验证，音频、画面开关独立。这两个适配器只完成回环协议验收。一次通过中转连接 Gemini Live 的尝试超时，不能据此判定该服务不可用。
- **有界共享**。每个任务建立一次实时连接。选定窗口或画布按变化发送。Seed 和 OpenAI 采样间隔至少 550 ms，Gemini 至少 1050 ms。每轮最多 30 张图。转写、动作、确认和观察都绑定本次任务。连续指令另行开启，麦克风等待时仅在内存保留约 320 毫秒音频，达到发声门槛后会先打断上轮。确认新一轮的窗口仍一致，再上传声音和图像。连续空闲约 15 秒关闭。没有跨轮模型记忆、自由指绘或任意坐标点击。

## 快速判停和帧时序

极速档仅在增量文字明确要求「显示标签」或「圈出画面物体」时尝试提前提交。对 16 kHz 单声道 Int16 PCM，累计达到 320 毫秒有效语音后再检测 360 毫秒低能量。按音频字节计时，网络卡顿、空包和文字没有变化都不能单独触发。达到门槛后停止上传，等云端转写定稿。此间如果再次检测到至少 40 毫秒明显发声就取消本轮，用户可以重说。最终意图变成写操作时拒绝提交，工具返回其他动作也会被拦下。普通桌面指令仍由服务端判停或用户手动提交。阈值基于合成音频验证，真实噪声和麦克风增益会影响结果。

同一 WebSocket 的媒体和提示按顺序发送。发送队列中的图像不会用于核对标签，必须等网络栈完成该包的发送。只读标注在派发前重验当时的目标画面。发送成功只能说明客户端完成发送，无法确认远端模型在推理时具体看到了哪一帧。

## 从最终听写到多个明确点击

极速档只在豆包已经返回整句定稿、有音量证据、未因只读标注提前停止上传时尝试此路径。`SpokenClicks` 解析整句，只允许一到三个不同的按钮或开关。名称要完整、唯一，对象在本轮起始窗口已经可见。拒绝编号、模糊匹配、敏感词、输入框、识别文字和截断的控件树。任一步不匹配时不取可执行前缀，继续由实时模型按原流程处理。需要理解上下文或等待新按钮出现的任务仍可走实时模型。

匹配后关闭实时连接并丢弃同时到来的模型建议。每个步骤都在同一个窗口里重新检查剩余目标的编号、位置、状态和名称。真实桌面保留逐步确认，确认后再次观察。目标变动、同名冲突或窗口改变时停止。此路径仅缩短确定步骤的等待，不提前结束可写指令的听写，也不允许模型从画面坐标生成点击。

确认请求各自持有一次性编号和 45 秒截止时间。确认、超时和接管只能恢复当前等待一次。采用连续时钟核对截止时间，锁定本次确认时长。成功派发后才公布该次派发的起点。切换前台应用、桌面空间或显示器配置时撤掉临时标注。背景窗口的操作预览只显示文字。标注仍为静态，不能在同一窗口里跟踪移动内容。

## 图像定位与动作的边界

`圈出搜索` 按控件名称定位，`请圈出图中的太阳` 使用画面。只有明确的画面定位指令能进入 `point`。单独的文字定位调用仅发送目标与图像，要求四个千分比整数或问号，不发送控件位置和历史。语音模式里，豆包处理原话和已共享画面，胜算云下所选的视觉模型负责绘制位置。提交语音后允许一次只读预计算。定稿的原话、来源图像必须与候选相符，否则取消旧请求，必要时按定稿重算。这个优化可能多产生一次计费。预计算不能写入应用。自定义实时地址不走这条跨模型路径。

`Pilot` 在显示前再次取得同一作用域的图像，逐字节比较。内置画布以完整海报状态缓存一张 JPEG，避免初次字体渲染差异。桌面重新采样并检查前台应用、窗口、几何位置和最新帧。只有检查通过才在透明面板上画圈或圆角框。它没有鼠标响应，没有转换为控件、光标移动或点击的入口。图像在持续变化时会失败。支持标注非控件对象，并不代表已经实现自由绘图或视频跟踪。

## 实现路径

```text
文字 / 听写 / 实时语音 → Pilot → 观察 Surface → 明确指令或云端建议
                            ↑                          ↓
                   新观察与结果核对 ← 本机执行 ← Policy 与单次确认
```

| 变更位置 | 关键约束 |
|---|---|
| [LiveTurn.swift](../Sources/DiveMax/LiveTurn.swift)、[LiveWire.swift](../Sources/DiveMax/LiveWire.swift)、[LiveAudio.swift](../Sources/DiveMax/LiveAudio.swift) | 语音、动态画面和工具回执共用一条连接。只接受绑定当前观察编号的单个完整调用。断开时取消等待，迟到的调用不派发 |
| [Cloud.swift](../Sources/DiveMax/Cloud.swift)、[EventStream.swift](../Sources/DiveMax/EventStream.swift) | 胜算云凭据绑定既定服务。临时网络会话禁用 Cookie、缓存和重定向。完整建议通过有界队列与操作核对并行 |
| [Language.swift](../Sources/DiveMax/Language.swift)、[Pilot.swift](../Sources/DiveMax/Pilot.swift) | 引号内保留文字，分句按序执行，每次重新定位。同名控件拒绝猜测。最多 16 步，单次确认 45 秒后作废 |
| [AXReader.swift](../Sources/DiveMax/AXReader.swift)、[WindowFeed.swift](../Sources/DiveMax/WindowFeed.swift) | 同一次扫描复用已读取的控件类型，标注去重先比位置再比文字。实际点击前独立重读。只有同名开关明确从开变关或从关变开才记作核实，混合或未知状态暂停后续步骤。原生名称精确匹配的操作跳过画面采集。Vision 补足自绘文字，跨屏保留负坐标。OCR 的高精度与快速识别各有并发上限，低置信度只标注 |
| [DuplexSession.swift](../Sources/DiveMax/DuplexSession.swift)、[Voice.swift](../Sources/DiveMax/Voice.swift) | 新版在云端处理连续视听和语音转写。新一轮开口时清空旧的待播音频 |
| [AgentRun.swift](../Sources/DiveMax/AgentRun.swift)、[Planning.swift](../Sources/DiveMax/Planning.swift) | 模型给出下一步、目标状态或核对意见。执行前要完成解析和当前窗口核验 |
| [Planner.swift](../Sources/DiveMax/Planner.swift)、[Policy.swift](../Sources/DiveMax/Policy.swift) | 配置可用时优先使用云端。非回环地址要求 HTTPS，不接受重定向。屏幕文字视作数据。模型不能直接调用脚本、按坐标操作或自行确认 |
| [Desktop.swift](../Sources/DiveMax/Desktop.swift)、[Input.swift](../Sources/DiveMax/Input.swift) | 真实操作与画布共用调度。桌面默认预览，监测用户接管。文本通过选区写入，保留剪贴板。通过 AX 读回整段验证 |
| [Spot.swift](../Sources/DiveMax/Spot.swift)、[Marks.swift](../Sources/DiveMax/Marks.swift) | 校验只读外框、候选绑定、跨屏坐标换算、临时图层 |
| [Studio.swift](../Sources/DiveMax/Studio.swift)、[Artwork.swift](../Sources/DiveMax/Artwork.swift) | 不接触用户文档的可操作场景，允许重复验证编辑、撤销和导出 |

## 0.11 的窗口和单选路径

对于已判断为单选的打字请求，候选只允许是当前可见的原生按钮或开关。`ChoiceEvidence` 只接受完整的改口句型，并核对最后一个名称是否唯一。基于文字的类别匹配可以省略图像。`BarSelection` 在单排按钮正上方寻找边界平行、基线对齐、对比清晰的柱形，先把窗口屏幕坐标映射到实际像素，再比较高度。高度接近时暂停。无法可靠识别这种排列时，可走授权的视觉服务。像素结果只能提出原生控件编号，不能直接变成鼠标坐标。候选展示前和确认后都复核窗口和控件列表，图像参与时还核对像素摘要和 JPEG。确认等待与实际动作计时分别展示。

通过辅助功能分组读取位置、宽高、启用、标题和说明属性。普通批量查询不取文本框正文。只有匹配对象为空时才短暂重查窗口列表，歧义、身份改变或取消均停止。当前任务内可复用像素摘要相同的 JPEG，结束后清理。固定云端 HTTPS 地址共享禁用 Cookie、缓存与凭据存储的临时 URLSession，每次请求单独传授权头，每轮拥有独立动作队列和取消状态。切换成自定义服务时不共享该会话。

从 0.11.1 起，使用 [CapturedFrame.swift](../Sources/DiveMax/CapturedFrame.swift) 把 BGRA 像素复制到独立内存。图像共享这份只读副本，变化检测只计算有效像素并计入尺寸和颜色空间名称，不把每行填充当成画面变化。提前归还系统缓冲区，避免后续重用覆盖待确认的证据。只有 `idle` 帧可沿用上次画面。收到完整帧后若采集转为空白、暂停、重启、终止或无法解码，当前任务不能恢复使用该画面。实时通道在发送队列出队时再次核对采集是否有效。已发送的数据无法撤回。

0.11.2 允许静态读图和文字识别在首次 `suspended` 后等待一次新帧。166 毫秒的时限从收到暂停信号开始，解码或识字阻塞不会延长它。恢复后更新画面标记，重新读取当前控件并重新识字。只有在展示建议之前，旧图和新图的 JPEG、窗口、控件和布局均一致，且新图独立测得同一按钮，柱图建议才可继续。确认期间暂停、第二次暂停或空白帧都会使本次操作失效。实时图像共享没有恢复通道。

图像最长边超过 1200 且不超过 1600 像素、所有按钮投影均不小于 80 × 32 像素时，请求 JPEG 解码器按半尺寸输出。柱底经缩放和 JPEG 压缩后可能出现过渡色。比较左右背景和内部像素时用向内三个像素处的颜色作为参照。少量对比度稍弱的行不能作为起点，占比不能超过柱高的八分之一。遇到色块分界上方仍有连续柱体的排布，放弃本地柱高推断。无法可靠辨认时仍可能请求已授权的视觉服务。

## 速度比较的证据

应使用同一台机器、同一组可复原的桌面任务、相同目标状态与明确的模型配置。将冷启动、用户确认、授权和应用本身等待时间分列。每次记录首动作、总用时、独立验证成功率、误操作与接管后仍执行的动作数。测试时先检查权限和系统弹窗，按 1–3 个任务分组验收，清理测试窗口。已有[与 Opensky 的同机图像测试](Opensky/README.md)，覆盖单次标签、图表定位和两步隔离网页任务。[Skydive 原版同机对照](../Benchmarks/README.md)覆盖七类打字操作。尚无针对 Freefall 或 Opensky 完整桌面应用的同组数据。
