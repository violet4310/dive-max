import SwiftUI
import AVFoundation
import Speech

struct Preferences: View {
    @ObservedObject var desk: Workbench
    @State private var page: Int
    private let close: () -> Void
    init(desk: Workbench, initialPage: Int = 0, close: @escaping () -> Void = {}) {
        self.desk = desk
        self.close = close
        _page = State(initialValue: initialPage)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Picker("", selection: $page) {
                Text("权限与控制").tag(0)
                Text("语音").tag(1)
                Text("模型").tag(2)
            }.pickerStyle(.segmented).labelsHidden()
            if page == 0 {
                Text("桌面权限").font(.headline)
                permission("辅助功能", "识别原生控件、点击与输入", desk.access.accessibility, "Accessibility")
                permission("屏幕与系统录音", "仅窗口识别或视觉模型需要，不采集系统声音", desk.access.screen, "ScreenCapture")
                Button("刷新权限") { desk.refresh() }.buttonStyle(QuietButton())
                Divider()
                Text("全局快捷键").font(.headline)
                shortcut("呼出或收起桌面悬浮窗", "⌃  ⌥  D")
                shortcut("切换语音输入", "⌃  ⌥  V")
                shortcut("停止任务并关闭麦克风", "⌃  ⌥  .")
                if !desk.shortcutsReady { Text("部分快捷键被占用，请使用菜单栏按钮。").foregroundStyle(.orange) }
                Text("桌面任务运行期间，移动鼠标或按键也会停止。授权后如果系统要求重启，请重新打开同一份应用。").font(.callout).foregroundStyle(Color.soft)
            } else if page == 1 {
                Text(desk.mode == .cloud && desk.cloud.shareAudio ? "豆包实时听写" : "本机听写").font(.headline)
                Picker("识别语言", selection: $desk.language) {
                    Text("中文（普通话）").tag("zh-CN")
                    Text("English (US)").tag("en-US")
                }
                .disabled(desk.mode == .cloud && desk.cloud.shareAudio)
                Toggle(desk.mode == .cloud ? "连续指令 · 说话可打断" : "连续对话", isOn: $desk.handsFree)
                    .disabled(desk.mode == .live || (desk.mode == .cloud && !desk.cloud.shareAudio))
                Text(
                    desk.mode == .cloud && desk.cloud.shareAudio
                        ? (desk.handsFree
                            ? "点麦克风后可连续说。每句新语音会中止旧任务，并重新连接豆包，可能计费。待机时只在内存保留最近 0.32 秒，环境声也可能触发。静候 15 秒后关麦。"
                            : "语音与控件发给豆包。极速档可提前提交圈图和标签。定稿后精确匹配最多三个点击目标，桌面仍逐步确认。")
                        : desk.mode == .live
                            ? "实时模式按任务连接。点麦克风开始，停顿或再点一次提交，说「停止」退出。本机听写仍用于核对指令。"
                            : "点麦克风开始，停顿约一秒结束输入，收到最终听写结果后提交。连续对话会在每条指令后重新聆听，点停止或说「停止」结束。"
                )
                .font(.callout).foregroundStyle(Color.soft)
                Toggle("播报结果", isOn: $desk.speak).disabled(desk.handsFree)
                Divider()
                permission("麦克风", "首次点击麦克风时申请", desk.access.mic, "Microphone")
                if desk.mode == .cloud && desk.cloud.shareAudio {
                    Label("云端实时语音不需要系统听写权限", systemImage: "checkmark.shield").font(.callout).foregroundStyle(
                        Color.mintLight)
                    Text("等待下一句时，当前任务可能仍在共享选中窗口。按 ⌃⌥. 或点停止可关闭麦克风并中止连接。").font(.callout).foregroundStyle(Color.soft)
                } else {
                    permission(
                        "兼容听写权限", "仅旧识别接口需要。已安装的 SpeechAnalyzer 语言包可直接使用。", desk.access.speech, "SpeechRecognition")
                    Text("如果系统不支持离线听写，请先在系统设置的键盘页面开启对应语言的听写，或使用文字指令。").font(.callout).foregroundStyle(Color.soft)
                }
            } else {
                Picker("复杂指令", selection: $desk.mode) {
                    ForEach(Workbench.Mode.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
                }.pickerStyle(.segmented)
                if desk.mode == .cloud {
                    cloudPreferences
                } else if desk.mode == .local {
                    Label(LocalFiles.installed == nil ? "未检测到本机模型" : "本机 · BGE + Qwen3", systemImage: "cpu")
                        .font(.headline).foregroundStyle(Color.mintLight)
                    Text("常用指令直接执行。BGE 先匹配中文语义，难以区分时再加载 Qwen3 1.7B。从可见控件中选目标，语音定稿前只计算候选。首次加载可能较慢，空闲 90 秒后释放。桌面操作仍需确认。")
                        .foregroundStyle(Color.soft).lineSpacing(4)
                    Text("试试在画布说「我想换成金黄色的沙漠」或「哪儿可以调整月亮」。")
                    if LocalFiles.installed == nil {
                        Text("请从项目目录的 dist 打开应用，并按说明安装本机模型。").foregroundStyle(.orange)
                    }
                } else if desk.mode == .live {
                    livePreferences
                } else if desk.mode == .off {
                    Text("只执行能在本机完整解析的指令。模型关闭，不向接口发送请求。").foregroundStyle(Color.soft)
                } else {
                    Text("使用兼容 Chat Completions 的服务。启用后，无法在本机解析的请求会把原话、可见控件文字和最近步骤发送到下方地址。请只连接信任的服务。").foregroundStyle(
                        Color.soft
                    ).font(.callout)
                    VStack(alignment: .leading, spacing: 12) {
                        Text("完整接口地址")
                        TextField("https://…/v1/chat/completions", text: $desk.model.endpoint)
                        Text("模型名")
                        TextField("服务提供的模型 ID", text: $desk.model.model)
                        Text("API 密钥 · 仅保留在本次进程内")
                        SecureField("本地免密接口可留空", text: $desk.model.token)
                        HStack {
                            Toggle("流式建议", isOn: $desk.model.stream)
                            Spacer()
                            Toggle("发送窗口图像", isOn: $desk.model.shareImage)
                        }
                        Text("图像可能包含文件内容和个人信息。模型可逐行建议，桌面操作仍逐步确认。").font(.callout).foregroundStyle(Color.soft)
                    }
                }
            }
            Spacer(minLength: 0)
            HStack {
                Text("设置仅在本次运行中有效").font(.caption).foregroundStyle(Color.soft)
                Spacer()
                Button("完成", action: close).buttonStyle(QuietButton(accent: true)).keyboardShortcut("w")
            }
        }
        .toggleStyle(.switch).tint(Color.mintLight).textFieldStyle(.roundedBorder).padding(24)
        .frame(width: 530, height: 540, alignment: .topLeading).foregroundStyle(.white)
        .background(Color.night).preferredColorScheme(.dark).onAppear { desk.refresh() }.onExitCommand(perform: close)
    }
    private var cloudPreferences: some View {
        VStack(alignment: .leading, spacing: 13) {
            Label("胜算云  ·  router.shengsuanyun.com", systemImage: "cloud")
                .foregroundStyle(Color.mintLight).font(.headline)
            Picker("文字与视觉", selection: $desk.cloud.model) {
                ForEach(CloudSettings.available, id: \.self) { item in Text(item).tag(item) }
            }
            SecureField(CloudSettings.present ? "已检测到同一服务的配置 · 可填新密钥覆盖" : "胜算云 API 密钥", text: $desk.cloud.token)
            Text("明确的文字指令直接执行。复杂请求会发给上方模型，使用流式回复。画布任务会附带海报。桌面默认只发送控件文字和最近步骤。")
                .foregroundStyle(Color.soft).font(.callout).lineSpacing(3)
            Divider()
            Toggle("实时语音 · 豆包 Seed Realtime", isOn: $desk.cloud.shareAudio)
            Toggle("共享所选桌面窗口图像", isOn: $desk.cloud.shareWindow)
            Text("点麦克风才发送音频和控件。共享画面随变化更新。语音圈图还会将文字和图片交给上方视觉模型定位。连续指令在「语音」页开启。")
                .foregroundStyle(Color.soft).font(.callout).lineSpacing(3)
            Text("服务可能计费。预览也会调用 API，使用前请避开私密内容。")
                .font(.callout).foregroundStyle(.orange)
        }
    }
    private var livePreferences: some View {
        VStack(alignment: .leading, spacing: 11) {
            Picker(
                "实时服务",
                selection: Binding(
                    get: { desk.liveOptions.vendor },
                    set: { vendor in
                        if vendor != desk.liveOptions.vendor {
                            desk.liveOptions = LiveOptions(vendor: vendor, model: vendor.model)
                        }
                    })
            ) {
                ForEach(LiveVendor.custom, id: \.self) { vendor in Text(vendor.rawValue).tag(vendor) }
            }.pickerStyle(.segmented)
            Text("模型名").font(.caption).foregroundStyle(Color.soft)
            TextField("模型 ID", text: $desk.liveOptions.model)
            Text("兼容网关 · 留空使用服务商官方地址").font(.caption).foregroundStyle(Color.soft)
            TextField(desk.liveOptions.vendor.endpoint, text: $desk.liveOptions.gateway)
            SecureField(
                desk.liveOptions.hasEnvironmentKey ? "使用官方地址与环境变量中的密钥 · 可覆盖" : "API 密钥 · 关闭应用即清空",
                text: $desk.liveOptions.token)
            Divider()
            HStack {
                Toggle("共享语音", isOn: $desk.liveOptions.shareAudio)
                Spacer()
                Toggle("共享画布或选中窗口", isOn: $desk.liveOptions.shareImage)
            }
            Label(
                desk.liveOptions.vendor == .gemini ? "16 kHz 单声道 · 秒级画面更新" : "24 kHz 单声道 · 动态图像输入",
                systemImage: "waveform"
            )
            .foregroundStyle(Color.mintLight).font(.callout)
            Text("复杂指令会发送原话、控件文字和最近步骤。打开共享后，点击麦克风即开始传输所选内容，可能包含个人信息。文字任务也会发送已启用的画面。服务商可能计费。停止或任务结束即断开。")
                .font(.system(size: 12)).foregroundStyle(Color.soft).lineSpacing(3).fixedSize(
                    horizontal: false, vertical: true)
        }
    }
    private func shortcut(_ title: String, _ keys: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(keys).foregroundStyle(Color.mintLight).font(.system(size: 13, weight: .medium, design: .monospaced))
        }
    }
    private func permission(_ name: String, _ explanation: String, _ granted: Bool, _ pane: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle.dashed").foregroundStyle(
                granted ? Color.mintLight : Color.soft)
            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                Text(explanation).font(.caption).foregroundStyle(Color.soft)
            }
            Spacer()
            Button(granted ? "已授权" : "前往设置") {
                if pane == "Accessibility" {
                    _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                } else if pane == "ScreenCapture" {
                    _ = CGRequestScreenCaptureAccess()
                }
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + pane) {
                    NSWorkspace.shared.open(url)
                }
            }.buttonStyle(QuietButton()).disabled(granted)
        }
    }
}
