# Dive Max

**用自然语言操作 Mac，逐步核对桌面上的实际变化。**

A native macOS assistant with streaming voice and vision, reviewable actions and a reproducible desktop benchmark. [English](Docs/English.md)

[使用指南](GUIDE.md) · [实测数据](Benchmarks/README.md) · [架构](Research/architecture.md) · [隐私和权限](SECURITY.md) · [MIT](LICENSE)

![Dive Max 的原生工作台。左侧为海报画布，右侧为执行记录，底部为指令与语音输入。](Docs/studio.png)

在画布上试一句「切换到海岸，然后把标题改成『去看海』」。在真实应用里试「显示编号」或「点击『展开选项』，然后等待『蓝调』出现，然后点击『蓝调』」。目标移动时，程序会重新读取控件。没有证据证明下一步仍然有效时，流程会停下。

[下载 0.11.0 的两份离线报告和 CSV](https://github.com/violet4310/dive-max/releases/download/v0.11.0/dive-max-0.11.0-benchmarks.zip)　·　[对应版本的源码](https://github.com/violet4310/dive-max/tree/v0.11.0)

## 从源码运行

需要 macOS、Swift 6、macOS 26 或更新的 SDK，以及 Python 3。部署目标是 macOS 14。实测环境为 Apple M1 和 macOS 27.2，其他系统版本、Intel Mac 尚未验证。

```sh
git clone https://github.com/violet4310/dive-max.git
cd dive-max
./Scripts/build.sh
open "dist/Dive Max.app"
```

默认在本机签名，未经过 Apple 公证。构建和试用画布里的明确指令不需要 API 密钥、模型权重、Node 或第三方助手。首次运行建议先使用画布，再切换到「桌面」选择一个测试应用并保持「预览」。

| 目标 | 怎么做 |
|---|---|
| 输入明确的操作 | 仅指令模式直接解析点名、等待、编号和写入。每一步重新定位 |
| 让模型理解意图 | 设置 → 模型，选择云端 API 或自己的兼容接口。可只发送控件文字。支持 SSE 分段接收 |
| 语音和图像 | 先开启相应共享，再按麦克风。豆包 Seed 实时通道接收音频、变化画面和操作回执。用视觉模型返回的框只做标注 |
| 切换或接管 | ⌃⌥D 打开浮窗，⌃⌥V 切换语音，⌃⌥. 停止。确认只对当前操作有效，45 秒失效 |

**桌面默认预览。** 模型提议、图表选择、改口选择、写入和部分可能产生外部影响的操作都需要确认。切到执行后，普通明确点击可以直接发生。预览仍可能调用所选 API。复杂指令可能传输控件名称、状态、最近步骤和文本。录音、画面共享、连续指令需分别开启。请先阅读[权限与数据范围](SECURITY.md)。

## 桌面测试

在同一台 M1 上，分别向已打开的 Skydive 和 Dive Max 提交相同的中文打字指令，由独立的 AppKit 测试应用判分。时间从发出回车到目标应用收到最后一个正确动作，包含界面确认和助手自行重试。

| 2026-12-16 · 7 类 × 3 种布局 | Dive Max 0.11.0 | Skydive 26.1214.1002552 |
|---|---:|---:|
| 首轮通过 | 21/21 | 19/21 |
| 含自动重试的完成数 | 21/21 | 21/21 |
| 完成中位数 | 861 ms | 2,412 ms |
| 读图选择中位数 | 1,293 ms | 1,216 ms |
| 在同题同布局中耗时更短 | 17/21 | 4/21 |

**如何解读这组结果**　这 21 对里，完成中位数缩短 64.3%。读图选择仍慢 77 毫秒。测试先跑原版，随后根据已知题目调整了 Dive Max，再跑完整三组。服务波动、网络和缓存均未隔离。12 次确认由测试工具核对专用窗口后点选。真人反应、语音、连续会话和跨应用任务不在这轮范围。此项目独立开发，与 OpenAI、Skydive 或其他对照项目无隶属关系。

[![三套桌面任务的同机比较，含原版和 Dive Max 的实测分项](Docs/desktop.png)](Benchmarks/README.md)

## 复核和开发

0.11.2 优化了大图解码。窗口短暂暂停后，静态识别只接受新画面，实时共享仍会停止。最终代码在[独立后台读图测试](Research/verification.md)中有 5/6 对快于 0.11.0 的处理路径，完成中位数从 332.5 降到 262 毫秒。这里计时到复核图表，不含语音、模型、确认或点击。

另见[前台补测](Benchmarks/README.md)。候选版三次都选对，只有两次有提交时间。当天没能重新启动原版进行对照，无法判断读图速度是否已经反超。上表保留完整的 0.11.0 数据。

```sh
# 只用 Python 复算桌面数据并生成离线报告与 CSV
python3 -IB Scripts/desktop-report.py
open "dist/原版同机对比.html"

# 在 Mac 上运行离线回归和独立窗口判分器
./Scripts/check.sh
./Scripts/replay-frames.sh
./Scripts/build-bench.sh
open "dist/同机实测.app"
```

- [逐项时序与失败记录](Benchmarks/README.md)包括 0.9.1 的探索测试、0.10.0 未完成的一项和原版的两次换位误点。
- [Opensky 客户端对照](Research/Opensky/README.md)单独测量相同模型和图片下的流式请求。双方各 6/6 正确，中位数为 919.5 和 1,401.5 毫秒。该轮使用模拟桌面，不能与上表混算。
- [其他验收](Research/verification.md)记录合成语音、实时画面、网页点击和模型选择实验。实际调用第三方服务可能计费。
- [贡献说明](CONTRIBUTING.md) · [许可证](LICENSE) · [第三方说明](THIRD_PARTY.md)
