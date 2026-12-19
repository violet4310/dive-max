# 三个智能体循环的同题对照

## 第一批同题结果

[AA 的 18 次回执](../Research/measurements/agent-012/comparison-aa.json)使用 2026 年 12 月 19 日冻结的同一组任务。每格给出外部裁判的结论和用时，单位为秒。计时包含判断、执行与退出，暂停和失败也计时。

| 任务 | Dive Max | Freefall | Opensky |
| --- | ---: | ---: | ---: |
| 查表找最后一位运动员 | 未操作 2.20 | 通过 27.45 | 通过 17.85 |
| 颜色标记与重排后归档 | 通过 17.50 | 通过 13.86 | 失败 12.94 |
| 按进球数范围选人 | 未匹配参考值 13.72 | 失败 44.22 | 通过 25.99 |
| 报价失效后改选并确认 | 通过 25.07 | 失败 41.45 | 失败 42.50 |
| 游泳末名选手的国籍 | 未操作 1.80 | 失败 45.11 | 失败 11.63 |
| 按出现次数选出解说员 | 未操作 2.99 | 失败 44.03 | 失败 47.53 |
| **严格达标** | **2/6** | **2/6** | **2/6** |
| 有操作时的首步中位数 | 2.32 秒，3 次 | 3.69 秒，6 次 | 2.13 秒，6 次 |

没有一道题三方都通过。Dive Max 有三项在 3 秒内提前退出，只回答了问题或未核实，因而全样本退出中位数没有可比性。颜色归档中两方都用四步，Freefall 的一次实测快 3.63 秒。报价变化时，另两方不断往返于费用与调度页面，Dive Max 在失效后完成了改选和唯一一次确认。Freefall 的第 3 至 6 项均用完 32 次请求预算。Opensky 的第 4 和 6 项均用完 18 次点击预算。不能据此推断移除预算后也会失败。

第 3 项要求任选一名进球数严格处在 17 和 24 之间的运动员。对照原始数据，第 6 行和第 7 行是并列的 21 球。Dive Max 选第 6 行，Opensky 选了参考答案的第 7 行，两者都满足题意。事先约定的单参考答案只给后者分数。这里保留原分和歧义说明。第 5 项的最后一名是第八名，Opensky 选到第七名。第 1、5、6 项暴露了 Dive Max 将整个复合指令认成只读问答的问题。

## 失分后的开发回放

AA 的第 1、5、6 项都有独立的问句，后面另有明确的操作指令。修复路由后，在相同三题的回放中分别用 5、4、4 步完成，耗时 15.12、13.21、12.73 秒。第 5 项新一轮回放在选中后的界面上并行请求了提交核对和规划。核对比规划先返回，仍等候规划给出同一个操作，最后核对提交结果。此次用时 11.05 秒。单题回放包含服务时延波动，没有纳入盲测。

## 第二批同题结果

[AB 的 18 次回执](../Research/measurements/agent-012/comparison-ab.json)使用新冻结的 Dive Max，其余两方和网关配置不变。抽样排除了第一批用过的完整表格。两项合成任务使用新的数据、次序和限值。三方在每项内使用相同输入。不能把两批间的变化归因于某一次修改。

| 任务 | Dive Max | Freefall | Opensky |
| --- | ---: | ---: | ---: |
| 报价失效后改选并确认 | 通过 15.87 | 失败 43.18 | 失败 41.11 |
| 按颜色更新归档 | 通过 7.35 | 通过 25.88 | 失败 12.16 |
| 最小直径陨石坑的纬度 | 通过 13.92 | 失败 42.12 | 失败 40.46 |
| 常规赛最高观众人数 | 未操作 2.88 | 失败 44.97 | 通过 14.34 |
| 节目集数 | 通过 13.41 | 失败 45.33 | 失败 41.83 |
| 首轮跳得最远的选手 | 通过 10.98 | 失败 44.40 | 接口出错 21.82 |
| **严格达标** | **5/6** | **1/6** | **1/6** |
| 有操作时的首步中位数 | 2.83 秒，5 次 | 4.07 秒，6 次 | 2.25 秒，6 次 |

第 6 项 Opensky 在 6 次操作之后出现一次网关转发错误，无法据此判断后续能否完成。保留原始回执。如果成组移除这道题，三方分别为 4/5、1/5、1/5。第 4 项中的英语缩写被 Dive Max 的路由当作引号，提前进入只读问答，未提交。Freefall 在第 1、3、4、5、6 项均反复切换页面，耗尽请求。Opensky 的第 1、3、5 项均耗尽点击次数。三方共同达标的题目仍为 0。Opensky 首步较快，Dive Max 在这组测试中完成了更多任务。样本小，每个任务只运行一次。插件、原生捕获和语音能力未参与比较。

第 4 项的失误来自单词内部的撇号。修复英文缩写识别后，同题开发回放选中并保存了 75,287，用时 14.23 秒，共五步。保留原有评分。

## 两轮网页任务

[MiniWoB++ 的环境说明](https://miniwob.farama.org/environments/list/)与[固定版本源码](https://github.com/Farama-Foundation/miniwob-plusplus/tree/63ef788082fc5f51bd8f134ff8135831f6621457)提供网页和奖励函数。AC、AD 各用一个冻结版本和六个不同题型。事先确定题型，冻结程序后生成随机实例和运行顺序。每个批次的六种顺序各出现一次。三方都从相同状态开始，收到用户要求、当前截图和可见控件。不会收到页面源码、种子或答案。下表为各自首次尝试的结果。

| 批次 | Dive Max | Freefall | Opensky | 三方都通过 |
| --- | ---: | ---: | ---: | ---: |
| [AC 点选](../Research/measurements/agent-012/web-ac.json) | 3/6 | 4/6 | 3/6 | 2 项 |
| [AD 点选与滚动](../Research/measurements/agent-012/web-ad.json) | 5/6 | 4/6 | 6/6 | 4 项 |

AC 中列表末尾的目标超出可点击范围，离屏 WebKit 没有为日期框派发焦点事件。这两题都保留为未达标。逐行标注题里，Dive Max 把另一行的同名按钮当成重复操作。增加同名控件位置和可见性检查后，同一实例开发回放通过，原始计分不变。AD 的浏览器对三个循环统一开放纵向滚动，每次移动唯一可滚动区域高度的 78%。原生聚焦未产生事件时补发焦点事件，禁用离屏动画。AD 重新抽取了数据。两个批次的变化还受到题目难度和服务延时影响。

| AD 任务 | Dive Max | Freefall | Opensky |
| --- | ---: | ---: | ---: |
| 按颜色选择 | 2.987 | 4.498 | 2.847 |
| 勾选并提交 | 3.524 | 5.229 | 6.396 |
| 按账号逐条选择并提交 | 未完成 48.381 | 未完成 37.331 | 17.835 |
| 在选项卡里查找 | 2.613 | 4.831 | 2.878 |
| 逐行标注奇偶并提交 | 11.361 | 5.614 | 6.565 |
| 日历选日期并提交 | 9.471 | 未提交 9.893 | 9.961 |
| 首次操作中位数，全部 6 项 | 2.277 | 4.002 | 2.808 |
| 完成中位数，共同通过 4 项 | 3.256 | 5.030 | 4.637 |

单位为秒，从测试程序交付目标开始，到网页返回奖励或循环退出为止。只在单局终止并得到原始满分时计为通过。提前退出和超时都未达标。每次最多 18 次输入，约 110 秒。共同成功的四项中，Dive Max 有两项最快，也有一项最慢。按账号选择的任务中，Dive Max 首次点击正确，但之后在相邻画面之间反复滚动。Opensky 同一项用了六步。

[网页测试程序](../Benchmarks/web_compare.py)检查相同操作路径上各次画面与控件的摘要。两轮共 36 份记录都在同机重放过，逐帧摘要、任务目标摘要和奖励一致。本轮为自己组织的冻结后抽样，题型公开，无外部监考。离线返回同样结果只能复核已记录的输入和评分。模型下一次会做什么、实际网络时间和完整产品性能均无法由此推出。

AD 失分后的四次开发回放均使用有问题的同一实例。无图像历史时耗尽预算。直接附两张旧图后，点击前的状态和当前状态混淆，出现一次额外操作。只展示最近的视口时，也因反复向上查找而停下。最后加入最近三次滚动前的并排画面，操作顺序与该轮唯一通过的记录一致，6 步拿到网页满分，最后一次输入在 18.698 秒。未改原成绩。

## 新增网页组

[AJ 的 18 份回执](../Research/measurements/agent-012/web-aj.json)来自六个未参加 AC、AD 的环境。各环境先用固定例子确认有目标和可操作区域。冻结后重新生成实例。原始奖励、任务和逐帧摘要同机重放一致。这些环境来自同一公开题库，有相似题型，也可能已存在于模型训练资料中。

| AJ 任务 | Dive Max | Freefall | Opensky |
| --- | ---: | ---: | ---: |
| 长清单多选 | 5.487 | 10.670 | 10.067 |
| 滚动文本并提交 | 未提交 5.227 | 7.008 | 未提交 34.592 |
| 信息流定位 | 9.324 | 11.140 | 7.462 |
| 井字棋 | 负分 8.500 | 负分 12.417 | 负分 8.331 |
| 折叠内容中定位链接 | 10.590 | 24.157 | 12.224 |
| 识别图形 | 2.785 | 4.590 | 2.679 |
| **页面满分** | **4/6** | **5/6** | **4/6** |
| 首次操作中位数，全部 6 项 | 2.401 | 4.141 | 2.481 |
| 完成中位数，共同通过 4 项 | 7.406 | 10.905 | 8.765 |

计时单位为秒。共同通过的四项里，Dive Max 和 Opensky 各有两次最快。滚动题中，Freefall 在滚动一次后提交，另外两方只滚动，没有提交。井字棋三方走了相同的三步，原始奖励均为 −0.75。模型和输入空间均相同，难以分离模型决策与外层循环各自的影响。

AJ 滚动题的开发回放中，先核对同向滚动已有一次改变、再次滚动画面和控件保持不变，再由独立请求检查当前画面位置和后续按钮。输入依次为两次向上滚动和一次点击，最后一次输入到达于 8.332 秒，网页给出满分。这条回放没有替代 AJ 的失败记录。

## 对照范围

AA、AB 用同一台 Mac、同一版 SwiftUI 窗口渲染器、同样的用户指令、同一个胜算云模型和独立裁判对照。测试单位是规划、执行反馈和复核组成的循环。每个程序都从空会话开始。桌面、声音和账户均未接入。不能从这组结果推断原版 Skydive 的表现，也不能给三款完整产品排名。

| 参与者 | 实际运行的上游逻辑 | 为实验替换的部分 |
| --- | --- | --- |
| Freefall 0.3.0 | [Brain.run](https://github.com/walidboulanouar/freefall/blob/67d375713405aab12cea4bc5eadab121d822af71/src/freefall/brain/loop.py#L1724-L1967)、FrameRing、ElementStore、SafetyGate、StructuredDecider | 帧、辅助功能元素和输入回执由[测试客户端](../Benchmarks/peer_freefall.py)提供。只允许点击。仅在请求确认单击时自动批准 |
| Opensky 0.9.2 | [ChatCompletions.ask](https://github.com/saadkamal/opensky/blob/4c1b65e199a25457c8016cfb10d27100ceb5aba6/app/chat-completions.js) 的流式工具循环 | [测试客户端](../Benchmarks/peer_opensky.cjs)返回 JPEG、可见控件表和中心坐标，接受移动、单击与等待。未运行 Electron、语音或其他后端 |
| Dive Max 0.12 开发版 | [Pilot](../Sources/DiveMax/Pilot.swift)、[AgentRun](../Sources/DiveMax/AgentRun.swift) 和云端审核 | [独立窗口接口](../Sources/DiveMax/PanelTrial.swift)逐次核对当前控件并自动确认。指定云端模型，关闭自动分流 |

[源码清单](../Benchmarks/peers.json)固定上游提交和每份文件的 SHA-256。两个上游循环在临时目录和 macOS 沙箱中运行。它们只收到一次性回环服务地址和凭证。父进程只转发指定云端模型和由测试渲染器生成的图像。Swift 客户端用原有云端路径。三方的提示、元素表达方式、压缩上下文的方式、工具语法和验证成本均保留差异。

## 任务与计分

- 四项来自 [WikiTableQuestions 1.0.2](https://github.com/ppasupat/WikiTableQuestions/tree/7d455a5a707b96341ef72aff9428749d443d8aa9) 的不同表格。原问题和表格保留，改成跨页选择题。干扰项是同一列中的其他真实值。选择一次、选择正确且保存一次才给分。可翻页，未要求必须读完全部页面。即使猜中也会得分。这不等于标准数据集成绩。
- 一项在多个页面核对报价、费用、时限与可用性。最便宜的合格选项会在选中时失效。只有先选中它、再改选为下一项且确认一次才给分。
- 一项通过图像读颜色，再在重排后的列表上勾选与取消，保留其余状态，最后保存一次。颜色不随控件文字发送。多改一个开关再改回也会失分。

[候选题清单](../Benchmarks/peer-questions.json)按题型和显示条件筛选，不含此前跨页填报使用过的表。候选表格和公开材料可能进入过模型训练。先冻结程序和评分脚本摘要，再抽题并打乱六种运行顺序。每方在每个位置出现两次。任务之间不共享上下文，无换题和挑最好的一次。裁判只看可重放的动作和实际状态，不解读模型说的“完成”。用户和裁判的输入在进程间分离。

服务端请求使用 `ali/qwen4-max`、温度 0，关闭思考模式，启用流式输出。单次常规生成预算 1050 个 token，Swift 客户端的回答与重试保留自身的限额。每项最多 18 次实际修改，约 110 秒。每方每项最多 32 次任务模型调用。Dive Max 在发起任务请求前计数，其他两方在本机转发时计数。额外的本地转发、连接复用、限时、审核与重试策略会影响结果。延迟从初始窗口准备好、开始处理用户要求算起，记录首次有效操作和循环退出。首次操作只统计有动作的样本，退出时间含提前放弃。比较完成速度时另列三方都达标的子集。

## 复核

[三方驱动](../Benchmarks/compare.py)按顺序核对题单、运行时间、初始可见状态、两个外部客户端在相同路径上的逐帧摘要和逐步得分。离线复核使用已存的答案位置。要从原始问题重建标准答案，需要额外准备公开数据。

```sh
python3 -IB Benchmarks/audit-workflows.py
python3 -IB Benchmarks/tablework.py --prepare
python3 -IB Benchmarks/compare.py Research/measurements/agent-012/comparison-aa.json --audit-source
python3 -IB Benchmarks/compare.py Research/measurements/agent-012/comparison-ab.json --audit-source
```

重新试验需要支持 `sandbox-exec` 的 macOS、Swift、Python 3.12、Node 与 npm，以及胜算云凭证。准备命令只下载已固定的上游代码、通信与图像依赖和表格数据。模型服务按实际请求收费。上游代码仅存放在本地 `.build` 目录。使用新名称冻结，每次 `--next` 最多推进同一任务的三位参与者。检查结果再继续，全部跑完后生成报告。

```sh
./Scripts/swift.sh build -j 2
python3.12 -IB Benchmarks/peer_setup.py --prepare
python3.12 -IB Benchmarks/test_compare.py --adapters
python3 -IB Benchmarks/tablework.py --prepare
python3 -IB Benchmarks/compare.py trial --freeze
python3 -IB Benchmarks/compare.py trial --next
python3 -IB Benchmarks/compare.py trial --report
python3 -IB Benchmarks/compare.py trial2 --freeze --exclude Research/measurements/agent-012/comparison-aa.json
```

网页测试沿用上述编译和客户端准备步骤。读取原始网页要先下载固定版本。首次重放校验合成输入后，可用 `--replay` 在同机重建页面并按回执重放。系统字体或 WebKit 版本不同可能改变图像摘要。

```sh
python3 -IB Scripts/prepare-miniwob.py
python3 -IB Benchmarks/web_compare.py local --smoke
python3 -IB Benchmarks/web_compare.py Research/measurements/agent-012/web-ac.json --replay
python3 -IB Benchmarks/web_compare.py Research/measurements/agent-012/web-ad.json --replay
python3 -IB Benchmarks/web_compare.py Research/measurements/agent-012/web-aj.json --replay
python3 -IB Scripts/agent-report.py
```

要重新抽样，执行 `python3 -IB Benchmarks/web_compare.py sample --freeze`。要改用 AJ 六个环境，在冻结命令末尾加 `--transfer`。执行 `python3 -IB Benchmarks/web_compare.py sample --next` 会调用真实 API，每次只运行一名参与者。核对状态后继续，完成 18 次再运行 `python3 -IB Benchmarks/web_compare.py sample --report`。
