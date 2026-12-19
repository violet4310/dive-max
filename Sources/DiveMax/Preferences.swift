import SwiftUI
import AVFoundation

struct Preferences: View {
    // The settings host and rendered documentation must allow the same
    // space for both privacy disclosures, even with every option visible.
    static let windowSize = CGSize(width: 560, height: 592)
    @ObservedObject var desk: Workbench
    @State private var page: Int
    private let close: () -> Void
    init(desk: Workbench, initialPage: Int = 0, close: @escaping () -> Void = {}) {
        self.desk = desk
        self.close = close
        _page = State(initialValue: initialPage)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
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
                Text("胜算云 · 实时语音").font(.headline)
                Text("仅在云端 API 模式下启用，点麦克风后才发送声音。关闭麦克风或按 ⌃⌥. 可停止。").font(.callout).foregroundStyle(Color.soft)
                Toggle("允许向胜算云发送麦克风音频", isOn: $desk.cloud.shareAudio).disabled(desk.mode != .cloud)
                Toggle("连续对话 · 说话可打断", isOn: $desk.handsFree)
                    .disabled(desk.mode != .cloud || !desk.cloud.shareAudio)
                Divider()
                Toggle("实时播报 · 使用回声消除", isOn: $desk.speak)
                    .disabled(!desk.handsFree || !desk.cloud.shareAudio)
                Toggle("边听边规划 · 允许提前发送暂定转写和当前画面", isOn: $desk.cloud.prepareWhileSpeaking)
                    .disabled(!desk.handsFree || !desk.cloud.shareAudio)
                Toggle("提前核对开关 · 最多再调用一次任务 API", isOn: $desk.cloud.prepareChecks)
                    .disabled(!desk.handsFree || !desk.cloud.shareAudio || !desk.cloud.prepareWhileSpeaking)
                Toggle("整句复核 · 另发当句语音给胜算云 ASR，另计费", isOn: $desk.cloud.checkTranscript)
                    .disabled(!desk.handsFree || !desk.cloud.shareAudio)
                Text("只发送已启用的画面。每句最多提前规划一次，可另选提前核对。取消也可能计费。定稿并核对画面后才允许执行。空闲 75 秒或通话满 10 分钟自动断开。")
                    .font(.callout).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
                permission("麦克风", "首次点击麦克风时申请，无需系统听写", desk.access.mic, "Microphone")
            } else {
                Picker("复杂指令", selection: $desk.mode) {
                    ForEach(Workbench.Mode.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
                }.pickerStyle(.segmented)
                if desk.mode == .cloud {
                    cloudPreferences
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
                        SecureField("服务 API 密钥", text: $desk.model.token)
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
        .frame(width: Self.windowSize.width, height: Self.windowSize.height, alignment: .topLeading).foregroundStyle(
            .white
        )
        .background(Color.night).preferredColorScheme(.dark).onAppear { desk.refresh() }.onExitCommand(perform: close)
    }
    private var cloudPreferences: some View {
        VStack(alignment: .leading, spacing: 11) {
            Label("胜算云  ·  router.shengsuanyun.com", systemImage: "cloud")
                .foregroundStyle(Color.mintLight).font(.headline)
            Picker("文字与视觉", selection: $desk.cloud.model) {
                ForEach([CloudSettings.automatic, CloudSettings.deliberate] + CloudSettings.available, id: \.self) {
                    item in Text(item).tag(item)
                }
            }
            .help("深入复核只在表单或更正开关的文字判断冲突时启用，可能增加延迟和费用。")
            SecureField(CloudSettings.present ? "已检测到同一服务的配置 · 可填新密钥覆盖" : "胜算云 API 密钥", text: $desk.cloud.token)
            HStack {
                Toggle("记住同一窗口最近 5 轮任务", isOn: $desk.cloud.remember)
                Spacer()
                Button("清除记忆") {
                    desk.stop()
                    desk.memory.clear()
                }.buttonStyle(QuietButton())
            }
            Text("自动模式用 Qwen4 Max 规划，Flash 快答，可由 Gemini 复核。\n任务记忆保留 10 分钟。连续共享默认缓存最近 30 秒内的 3 帧。")
                .foregroundStyle(Color.soft).font(.callout).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            Divider()
            Toggle("实时语音 · 豆包 Seed Realtime", isOn: $desk.cloud.shareAudio)
            Toggle("共享所选桌面窗口图像", isOn: $desk.cloud.shareWindow)
            Toggle("按时间回看 · 30 秒内最多 60 帧", isOn: $desk.cloud.indexFrames)
                .disabled(!desk.cloud.remember)
                .help("只在内存中保留发过的画面。试试「回看五秒前的画面，当时选了什么？」或「比较共享的第 2 帧和第 8 帧」。两张图仅供对比。")
            Toggle("实验 · 允许逐次确认后点击图形轮廓", isOn: $desk.cloud.allowVisualAreas)
                .disabled(!desk.cloud.shareWindow)
                .help("系统未识别的图形也可能触发操作。仅在无敏感内容的窗口使用，每次核对高亮位置。")
            Text("复杂任务会发送原话和可见控件。共享开启后会发送窗口图像。\n点麦克风开始传送声音，连续对话时同步发送已共享的变化帧。")
                .foregroundStyle(Color.soft).font(.callout).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            Text("预览也可能调用 API。规划和核对可多次计费，请避开私密内容。")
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
            Toggle("共享画布或选中窗口", isOn: $desk.liveOptions.shareImage)
            Text("此适配器可通过实时连接发送文字和变化画面。麦克风输入统一在云端 API 中开启。仅向你指定的服务发送原话、控件和所选画面。")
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
