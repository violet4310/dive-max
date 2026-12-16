# 与 Opensky 对照

2026-12-16，Apple M1、8 GB、macOS 27.2、Node.js 24.22.1。打开交互报告（`dist/实测对比.html`）可切换模型、图片和判停方式。每项都保留了原始数字。项目没有把 Opensky 的代码链接或打包进 Dive Max。

## 双方都用流式接口

2026-12-16 使用胜算云千问 3.5 Flash。同一台 M1 在同一模型上对比两边的原有流式路径。任务是在三张 960 × 540 海报的大标题上方读取指定英文单词，居中贴标签。每张海报先后顺序交换一次，共六对请求。每轮双方对单词的大小写和位置都判断正确，坐标须精确等于 (500, 500)。每次配对含两次独立的外部调用。

Opensky 0.7.0 的 [Vercel 类](https://github.com/saadkamal/opensky/blob/240d406e90fb819e9612e1f90a62f24d7d65193c/app/vercel.js#L42-L56)开启了流式选项。[对话循环](https://github.com/saadkamal/opensky/blob/240d406e90fb819e9612e1f90a62f24d7d65193c/app/chat-completions.js#L150-L206)将该选项写入请求，由[原有 SSE 解码器](https://github.com/saadkamal/opensky/blob/240d406e90fb819e9612e1f90a62f24d7d65193c/app/chat-stream.js)组装工具调用。[对照程序](../../Scripts/opensky-trial.cjs)通过构造函数的请求参数将地址指向与 Dive Max 共享的本机转发器。它保留该类的提示、工具格式、解码及动作核对。没有改动上游源码，也没有连接 Vercel 服务。Dive Max 使用 HTTPPlanner 的只读标签路径，模型返回短文字，程序负责校验和居中。

[转发器](../../Scripts/visual-trial.py)核对每方的模型、任务、原始图片、单次调用限制、请求的 `stream: true` 与响应的 `text/event-stream`。上游为胜算云，每次新建 HTTPS 连接。温度为 0，输出上限为 420 token，关闭思考模式。每轮正文均分多次读取。`bodyReads` 只统计转发器的读操作次数，与 token 数或 SSE 事件数无直接关系。原始记录和本轮所用程序的 SHA-256 见[校验清单](../measurements/paired/stream-manifest.json)。

| 文字目标和记录 | 先请求的一方 | Dive Max 首包 | Opensky 首包 | Dive Max 完成 | Opensky 完成 |
|---|---|---:|---:|---:|---:|
| [1 · ALPINE](../measurements/paired/stream-1.jsonl) | Opensky | 977 | 1259 | 1060 | 1393 |
| [2 · TIDAL](../measurements/paired/stream-2.jsonl) | Dive Max | 780 | 1566 | 864 | 1776 |
| [3 · DUNES](../measurements/paired/stream-3.jsonl) | Opensky | 917 | 1149 | 991 | 1272 |
| [4 · ALPINE](../measurements/paired/stream-4.jsonl) | Dive Max | 811 | 1308 | 834 | 1410 |
| [5 · TIDAL](../measurements/paired/stream-5.jsonl) | Opensky | 839 | 1423 | 867 | 1574 |
| [6 · DUNES](../measurements/paired/stream-6.jsonl) | Dive Max | 948 | 1140 | 972 | 1297 |
| **中位数，毫秒** | | **878** | **1283.5** | **919.5** | **1401.5** |

首包从本机转发器发出上游请求开始，到首次读取响应正文为止。完成从各客户端提交文字开始，到模拟桌面收到正确标签为止。首包可能只包含部分输出，这两个时长起点不同。模型接收的提示和输出协议仍有差异。无法据此把速度差异归因于单一技术因素。只比较这三张合成图，不外推到完整语音或桌面应用。

六次配对均由 Dive Max 先完成。两边各自计算中位数后相差 482 毫秒，缩短 34.4%。每对先做差再求中位数为 454.5 毫秒。两者是不同的统计量。下方三组海报试验，以及图表和网页试验使用另一种网关入口，不能用来估计同一程序开启流式后的变化。

## 早期同机视觉任务

这组使用 [Opensky 0.7.0](https://github.com/saadkamal/opensky/tree/240d406e90fb819e9612e1f90a62f24d7d65193c) 中原封不动的 [CustomGateway](https://github.com/saadkamal/opensky/blob/240d406e90fb819e9612e1f90a62f24d7d65193c/app/vercel.js)、[对话循环](https://github.com/saadkamal/opensky/blob/240d406e90fb819e9612e1f90a62f24d7d65193c/app/chat-completions.js) 和[动作检查](https://github.com/saadkamal/opensky/blob/240d406e90fb819e9612e1f90a62f24d7d65193c/app/commands.js)。未启动 Electron，也没有连接原版 Skydive。Opensky 使用 CustomGateway 默认的非流式工具调用方式。Dive Max 使用 HTTPPlanner、SSE 和 Pilot。两边分别使用自己的程序提示、返回格式及校验。不能从这个实验推断 Opensky 其他入口的速度。

固定英文题目见 [visual-trial.py](../../Scripts/visual-trial.py)。输入只有图片与文字，要求把大标题上方的特定英文单词显示在屏幕中心。三张图为 Dive Max 的内置海报，分辨率均为 960 × 540。测试前图像已在内存中。计时从提交文字开始，直到各自程序向模拟桌面派发一个合法标签。要求答案大小写精确相符且归一化坐标等于 (500, 500)。不含模型后续总结、桌面刷新、截图和语音识别。每题每方只转发一次模型请求。两边都经过回环转发器，每次单独建立到胜算云的 HTTPS 连接。转发器把温度统一为 0，输出上限为 420 token，千问两边均传 `enable_thinking=false`。

| 三题，单位 ms | Dive Max | Opensky | Dive Max 中位数 | Opensky 中位数 |
|---|---|---|---:|---:|
| 千问 3.5 Flash | 925、821、785 | 1631、1279、1309 | **821** | 1309 |
| Gemini 3.1 Flash Lite | 1693、2019、2036 | 2048、1812、1996 | 2019 | **1996** |
| 优化前 Gemini 3.1 Flash Lite | 1883、1509、2073 | 1842、2048、1843 | 1883 | **1843** |

全部 18 个请求对词和位置的判断都正确。千问组的中位数缩短 37.3%。Gemini 复测慢 23 ms。原始组由 Dive Max 先跑第 1 和 3 题，新组由 Opensky 先跑第 1 和 3 题。每组只有三对，网络、缓存和服务负载有波动，不能证明普遍领先。[逐次记录和原图](../measurements/paired/)中 `poster-*.jsonl` 是优化前的组。每项包含输入哈希、可执行文件哈希、上游版本、先后顺序和首个响应头耗时。报告构建时会核对文件内容。

### 复测

从项目根目录运行。首次准备把 14 个经过 Git blob 哈希校验的源文件和独立的 ws 依赖安装到 `.build/opensky`。该目录不参与应用构建。需要 Node 24、npm、Python 3.9 及以上和构建所需的 Swift 环境。第三方客户端只有回环令牌，不能读取本机服务密钥。测试进程使用精简环境，不继承父进程的 API 环境变量。

```sh
./Scripts/swift.sh build
python3 -IB Scripts/prepare-opensky.py
python3 -IB Scripts/visual-trial.py 1 --model qwen
python3 -IB Scripts/visual-trial.py 1 --model qwen --both-stream --reverse
python3 -IB Scripts/report.py
CU_EVAL_TASK=dive-report .build/debug/DiveMax --arena-check --report
```

不传 `--cloud` 时使用预设的本地回复检查两个程序。以下命令每条会发出 **两次可能计费的真实模型请求**，只应逐条运行。编号 1、2、3 对应雪山、海岸和沙丘，`--reverse` 让 Opensky 先跑。新测量输出到终端，不覆盖历史记录。

```sh
python3 -IB Scripts/visual-trial.py 1 --model qwen --both-stream --reverse --cloud
python3 -IB Scripts/visual-trial.py 1 --model qwen --reverse --cloud
python3 -IB Scripts/visual-trial.py 2 --model gemini --cloud
```

## 图表定位

使用同一套 [Swift 测试入口](../../Sources/DiveMax/ChangingScreen.swift)、[Node 适配器](../../Scripts/opensky-trial.cjs) 和[单次转发器](../../Scripts/visual-trial.py)，双方均选千问 3.5 Flash。独立进程先绘制三张 1000 × 600 [合成柱状图](../../Sources/DiveMax/ChartTrial.swift)，两个受测进程只收到相同的 JPEG 和英文指令。要求用一个贴合的框完整圈出最高柱，排除轴标签和文字。每题每方一次模型请求。未把目标位置、站名或柱高数据交给模型。

判定标准在请求前固定。每一轴归一化为 0 到 1000，左上为原点。Dive Max 的 point 给出左上和右下，Opensky 的 [box](https://github.com/saadkamal/opensky/blob/240d406e90fb819e9612e1f90a62f24d7d65193c/app/commands.js#L225-L324) 给出左上、宽和高。[重合度](../../Scripts/geometry.py)取预测框和柱子外接框的交集面积除以并集面积，至少 0.60 通过。这里比较的是坐标，实际显示为便于阅读还会留出空隙。时间从提交文字至模拟桌面收到一个合法标注，包含未达到重合度门槛的框。没有点击或控制任何用户应用。

| 图片与记录 | 先发请求 | Dive Max 用时 / 重合度 | Opensky 用时 / 重合度 |
|---|---|---:|---:|
| [Harbor](../measurements/charts/qwen-1.jpg) · [记录](../measurements/charts/qwen-1.jsonl) | Dive Max | 1241 ms / 80.2% | 1748 ms / 49.7% |
| [Willow](../measurements/charts/qwen-2.jpg) · [记录](../measurements/charts/qwen-2.jsonl) | Opensky | 992 ms / 77.1% | 1447 ms / 49.3% |
| [Highland](../measurements/charts/qwen-3.jpg) · [记录](../measurements/charts/qwen-3.jsonl) | Dive Max | 946 ms / 94.5% | 2398 ms / 70.5% |
| 中位数 | | **992 ms / 80.2%** | 1748 ms / 49.7% |

三张图都找对了柱子，前两张图中 Opensky 的框漏掉了下方部分。按 60% 门槛分别通过 3/3 和 1/3。把门槛改成 45% 就都通过。两边使用不同的原生提示词和坐标表示，数据不足以证明差距来自流式传输。交互报告（`dist/实测对比.html#locate`）可切换图片、隐藏标注和试算门槛。

```sh
python3 -IB Scripts/visual-trial.py 1 --chart --model qwen
python3 -IB Scripts/visual-trial.py 2 --chart --model qwen --reverse --cloud
```

第一条是无密钥回环验收。第二条会付费请求两次。任一方没有通过时退出码为 1，控制台仍保留双方记录。

## 两步网页任务

交互回放（`dist/实测对比.html#web`）可在三种布局中拖动时间轴。每方都得到同一个英文任务，点击「起跑」，等选项出现，再选择骑自行车出行的方式。开始时没有选项。「骑行」依次位于六个按钮中的第 2、6、4 位。三组都使用千问 3.5 Flash、关闭思考、温度 0、最多 420 个输出令牌。场景由[同屏竞速](../../同屏竞速.html)的第二项提供。测试只显示任务区域，隐藏计时器文字但保留页面计时和评分。

[测试界面](../../Sources/DiveMax/WebTrial.swift)在专用的离屏 WebKit 进程中载入本机文件。两套规划程序在每次观察时获得相同的 JPEG 和可见按钮编号、文字与中心位置，未提供答案。初始截图预载。Dive Max 用正式 Pilot、HTTPPlanner 和控制策略输出编号，测试界面计算控件中心。Opensky 使用未经修改的 CustomGateway，在其 frame 与 observe 回调接收同样数据，返回原生动作。两者最后都在同一个页面规则下用坐标命中按钮，触发 DOM 点击。测试只接受任务区域中的按钮。Opensky 可以在一次工具请求内连续移动虚拟指针、等待和点击。两者的 wait 在测例中都设为 450 ms。每方最多三次模型请求，两次有效点击后页面即独立判分。结束时核对前台未被切走。

计时从客户端第一次取得任务画面起，直到收到页面判分回执，单位为毫秒。点击时刻为界面准备分派 DOM 事件的时间。起跑到目标点击由网页另行计时。这项比较不包括进程启动、语音、人工确认、系统鼠标、屏幕采集和模型总结。它与实际辅助功能网页演示（`dist/Dive Max 语音操作网页.mp4`）分开测量。

| 布局与记录 | 先请求 | Dive Max 首击 / 判分 | Opensky 首击 / 判分 | 网页内部计时 |
|---|---|---:|---:|---:|
| [A](../measurements/web-actions/qwen-1.jsonl) | Opensky | 1234 / 2205 | 1303 / 2807 | 960 与 1389 |
| [B](../measurements/web-actions/qwen-2.jsonl) | Dive Max | 1246 / 2162 | 未派发 | 905 |
| [C](../measurements/web-actions/qwen-3.jsonl) | Opensky | 1288 / 2498 | 未派发 | 1192 |

Dive Max 三轮通过，判分耗时中位数为 2205 ms。Opensky 一轮通过。只有 A 同时通过，差值 602 ms。B、C 在收到首次模型响应后报告网关错误，没有调用活动区域的点击回调。没有为失败轮次虚构时间。相同输入在不同时间会收到不同输出，不能把三组任务外推为所有网页的完成率。

[先导组](../measurements/web-pair/)只允许单个点击，可能影响批量动作。因此在[完整测试](../measurements/web-actions/)前增加了批量处理，先通过回环验证，再原样重跑 A、B、C，先导组不参与计分。旧版[测量适配器](../measurements/web-actions/adapter.cjs)只保留网关错误类别。之后为[当前脚本](../../Scripts/opensky-web.cjs)增加错误分类，在[单独复查 B](../measurements/web-actions/diagnostic-B.jsonl)时明确得到「无效位置」。诊断轮确实生成了不同哈希的截图，只用于定位异常，无法断言正式测量的两次错误是同一原因。

按上面的步骤准备好客户端后，第一条使用本机模拟回复测试两个程序，第二条会真实调用模型，每方至多三次，可能计费。任何一方未通过时退出码为 1。每个程序的当前帧和结果位于输出记录中指定的 `.build/board-*` 子目录。

```sh
python3 -IB Scripts/visual-trial.py 2 --web --model qwen --reverse
python3 -IB Scripts/visual-trial.py 1 --web --model qwen --reverse --cloud
```

## 语音换色

参照 [Opensky 的换色脚本](https://github.com/saadkamal/opensky/blob/240d406e90fb819e9612e1f90a62f24d7d65193c/scripts/check-gemini.js) 与[合成语音方法](https://github.com/saadkamal/opensky/blob/240d406e90fb819e9612e1f90a62f24d7d65193c/scripts/synthetic-speech.js)。[蓝图](blue.jpg)、[红图](red.jpg)和[英文题目](prompt.txt)来自该仓库，按原有 [MIT 许可](LICENSE) 保留署名与许可。两张图片均为 400 × 300 的 JPEG，Git blob 依次为 `3215be96fd8452d63dce535b14d349d1f1fbdb60` 和 `c8ee6b1e5b7474980fc3a03afe0408db0bddb4fe`。这些输入只用于独立测试。

系统 say 合成英语，afconvert 转换为 16 kHz 单声道 16 位 PCM。每个新连接准备好后每 20 ms 发送一次 640 字节，末尾不足一块用静音替代。中间换色，模型看不到文件名或预期颜色。标准模式在音频结束后继续发静音供服务自动判停。手动模式在文件结束时发提交和静音事件。极速模式根据实际 PCM 停顿提前提交，不能读取文件的结束时间。正式标签由 Pilot 核对定稿后交给模拟表面。语音任务另需取得后续回复，且候选如有显示必须与正式标签相同。计时以完整文件的最后一个块发送时为零，建连单列。没有测量真实麦克风和显示器延迟。

| 组别 | 建连 ms | 正式标签 ms | 全程通过 |
|---|---|---|---:|
| 自动判停，蓝转红 | 482、440、647、450 | 1538、1409、2045、2156 | 4/4 |
| 极速判停，蓝转红 | 521、574、627、415 | 1260、1450、1300、1159 | 4/4 |
| 极速判停，红转蓝 | 455 | 1120 | 1/1 |
| 手动结束，蓝转红 | 458、439、498、489 | 1050、拦截、748、1274 | 3/4 |
| 自动判停，红转蓝 | 472 | 1420 | 1/1 |

服务端自动判停的候选预览中位数为 922 ms，正式标签为 1791.5 ms。极速档分别为 790 与 1280 ms，正式时间缩短了 28.6%。[Opensky 发布的同期数字](https://github.com/saadkamal/opensky/blob/240d406e90fb819e9612e1f90a62f24d7d65193c/docs/latency.md)为 Gemini 4 Live 1311 ms 和 Gemini 3.8 Live 1159.5 ms，各 4 次。那两组使用 M3 Max 和其他服务，属于公开参照。极速档的正式时间落在两个公开数字之间。候选预览不能替代正式成绩，更不能据此声称超过其他产品。

[所有原始回执](../measurements/changing-screen/)包含调试失败。`a1` 的解码末尾少了 2318 字节，`a2` 暴露英文断句改写，`reverse1` 发生英文空格全部丢失。`auto1` 与 `release1` 为调试样本。改为读取完整 PCM，并只对临时标签兼容有限的断句差异后，使用固定程序与音频测量 `primary`、`manual` 和 `control`。`manual-2` 的候选遗漏最后一个词，定稿补齐，主机拒绝了旧动作。后续版本对仍然明确的标签请求可重新索取一次新建议，历史成绩不改写。

极速组固定音频文件 SHA-256 为 `fdf03a7abb8e767bfc898b1002d5a89b7a28d4409a6e339e9048ee07c5267880`，开发版二进制为 `81c3bdaca01c8447ac50b366ece5bb8877c26dd3c525301cb30af557c55e5b8a`。四轮在音频发完后 [147](../measurements/changing-screen/fast-1.txt)、[144](../measurements/changing-screen/fast-2.txt)、[143](../measurements/changing-screen/fast-3.txt)、[139](../measurements/changing-screen/fast-4.txt) ms 自动提交，发送 236800 字节，完整覆盖 231694 字节原始 PCM 所在的时间段。第二轮的早期转写多了一个字，重新建议后才正式显示。另有[红转蓝](../measurements/changing-screen/fast-reverse.txt)验证。后续发布构建加强了帧发送与显示前的检查，以上历史测量保持原值。

以下命令每次只建立一个真实会话，可能计费。系统默认语音与服务版本会影响结果。

```sh
./Scripts/changing-screen.sh --blue-to-red
./Scripts/changing-screen.sh --red-to-blue
./Scripts/changing-screen.sh --blue-to-red --fast
./Scripts/changing-screen.sh --blue-to-red --release
```
