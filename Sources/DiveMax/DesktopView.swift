import SwiftUI

struct TargetMenu: View {
    @ObservedObject var desk: Workbench
    var body: some View {
        Menu {
            ForEach(desk.running, id: \.processIdentifier) { app in
                Button {
                    desk.pick(app)
                } label: {
                    if desk.target == app {
                        Label(app.localizedName ?? "App", systemImage: "checkmark")
                    } else {
                        Text(app.localizedName ?? "App")
                    }
                }
            }
            Divider()
            Button("刷新列表") { desk.refresh() }
        } label: {
            HStack(spacing: 7) {
                if let icon = desk.target?.icon {
                    Image(nsImage: icon).resizable().frame(width: 20, height: 20)
                } else {
                    Image(systemName: "macwindow")
                }
                Text(desk.targetName).lineLimit(1).truncationMode(.tail).frame(maxWidth: 140, alignment: .leading)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.soft)
            }
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    }
}

struct DesktopView: View {
    @ObservedObject var desk: Workbench
    @ObservedObject var pilot: Pilot
    @ObservedObject var voice: Voice
    @State private var chooseReference = false
    @State private var nextReference: ReferenceRequest?
    private var busy: Bool { pilot.active || voice.listening || voice.starting || desk.duplex != nil }
    var body: some View {
        PanelBox {
            VStack(alignment: .leading, spacing: 15) {
                HStack {
                    Text(desk.duplex != nil ? "实时对话" : "选择目标应用").font(.system(size: 17, weight: .semibold))
                    Spacer()
                    if desk.mode == .cloud, desk.target != nil, desk.duplex == nil {
                        Button {
                            desk.refresh()
                            chooseReference = desk.target != nil
                        } label: {
                            Label("引用文字", systemImage: "doc.on.doc")
                        }
                        .buttonStyle(QuietButton()).disabled(busy || !desk.access.accessibility)
                        .help("从另一个应用手动选取文字，供一次任务使用")
                    }
                    Button {
                        desk.refresh()
                    } label: {
                        Label("刷新", systemImage: "arrow.clockwise")
                    }.buttonStyle(QuietButton())
                    Button {
                        desk.showPanel()
                    } label: {
                        Label("进入悬浮窗", systemImage: "pip.enter")
                    }.buttonStyle(QuietButton(accent: true))
                }
                if !desk.access.accessibility {
                    HStack {
                        Image(systemName: "lock.fill")
                        Text("桌面操作需要辅助功能权限").font(.system(size: 13))
                        Spacer()
                        Button("查看权限", action: desk.showSettings).buttonStyle(QuietButton())
                    }.padding(10).foregroundStyle(.orange).background(
                        .orange.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
                }
                if desk.duplex != nil {
                    LiveDesktop(desk: desk, voice: voice)
                } else if desk.running.isEmpty {
                    VStack(spacing: 13) {
                        Image(systemName: "macwindow.on.rectangle").font(.system(size: 38, weight: .light))
                            .foregroundStyle(Color.mintLight)
                        Text("还没有可用的应用").font(.headline)
                        Text("打开要操作的应用后刷新列表，或先在画布上练习。")
                            .font(.callout).foregroundStyle(Color.soft)
                        Button("试用画布") { desk.switchTo(.studio) }.buttonStyle(QuietButton())
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 10)], spacing: 10) {
                            ForEach(desk.running, id: \.processIdentifier) { app in
                                let active = app == desk.target
                                Button {
                                    desk.pick(app)
                                } label: {
                                    VStack(spacing: 6) {
                                        if let icon = app.icon {
                                            Image(nsImage: icon).resizable().interpolation(.high).frame(
                                                width: 44, height: 44)
                                        }
                                        Text(app.localizedName ?? "App").font(.system(size: 12, weight: .medium))
                                            .lineLimit(
                                                1)
                                    }
                                    .padding(.horizontal, 5).frame(maxWidth: .infinity).frame(height: 90)
                                    .background(
                                        active ? Color.mintLight.opacity(0.1) : Color.white.opacity(0.04),
                                        in: RoundedRectangle(cornerRadius: 12)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12).strokeBorder(
                                            active ? Color.mintLight : Color.clear)
                                    )
                                    .contentShape(Rectangle())
                                }.help(app.localizedName ?? "")
                            }
                        }
                    }.frame(maxHeight: .infinity).disabled(busy)
                }
                Divider()
                HStack {
                    TargetMenu(desk: desk).disabled(busy)
                    Spacer()
                    Picker("", selection: $desk.preview) {
                        Text("预览").tag(true)
                        Text("执行").tag(false)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 142).disabled(pilot.active)
                }
                Text(desk.preview ? "预览只标出下一步，不会点击或输入。也可直接说「打开计算器」。" : "执行会将应用带到前台。移动鼠标或按 ⌃⌥. 即可停止。")
                    .font(.system(size: 12)).foregroundStyle(Color.soft)
                HStack {
                    if desk.mode == .cloud {
                        Toggle("共享窗口画面", isOn: $desk.cloud.shareWindow)
                            .help("允许胜算云查看所选窗口，连续语音期间会持续发送变化帧")
                            .disabled(busy)
                    } else {
                        Toggle("窗口识别", isOn: $desk.vision).help("通过 ScreenCaptureKit 和系统文字识别读取当前窗口")
                    }
                    Spacer()
                    Toggle("每步确认", isOn: $desk.askEvery).disabled(pilot.active)
                }.toggleStyle(.switch).controlSize(.small)
            }
        }
        .sheet(
            isPresented: $chooseReference,
            onDismiss: {
                // First close the modal sheet. Never queue a second command if
                // the user switched tasks or picked a different window.
                if let request = nextReference {
                    nextReference = nil
                    desk.send(request.goal, reference: request)
                }
            }
        ) {
            if let target = desk.target {
                ReferenceSheet(desk: desk, target: target) { nextReference = $0 }
            } else {
                Button("目标应用已关闭 · 返回") { chooseReference = false }.padding()
            }
        }
    }
}

struct FloatingView: View {
    @ObservedObject var desk: Workbench
    @ObservedObject var pilot: Pilot
    @ObservedObject var voice: Voice

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                DiveGlyph().fill(Color.mintLight).frame(width: 22, height: 22)
                TargetMenu(desk: desk).disabled(pilot.active || voice.listening || voice.starting)
                if voice.waiting {
                    Image(systemName: "mic.fill").foregroundStyle(Color.mintLight).help("连续指令开启，说话会取消上一项")
                } else if !desk.liveStatus.isEmpty {
                    Circle().fill(Color.orange).frame(width: 8, height: 8).help(desk.liveStatus)
                }
                Spacer()
                Button(desk.preview ? "预览" : "执行") { desk.preview.toggle() }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(desk.preview ? Color.mintLight : .orange)
                    .disabled(pilot.active || voice.listening || voice.starting).help("切换预览和执行")
                Button(action: desk.showMain) { Image(systemName: "pip.exit") }.help("返回工作台")
                Button(action: desk.closePanel) { Image(systemName: "xmark") }.help("停止并收起")
            }.padding(.horizontal, 5)
            if let approval = pilot.approval {
                Text(approval.reason).font(.system(size: 12, weight: .medium)).foregroundStyle(.orange).lineLimit(2)
                Text(approval.action).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                ScrollView {
                    Text(approval.details).font(.system(size: 12)).foregroundStyle(Color.soft)
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }.frame(height: 55)
                HStack {
                    Text("45 秒后自动取消").font(.system(size: 11)).foregroundStyle(Color.soft)
                    Spacer()
                    ReviewButton(allow: false, action: desk.stop).frame(width: 62, height: 34)
                    ReviewButton(allow: true, grouped: approval.grouped) { pilot.accept(approval.id) }.frame(
                        width: 94, height: 34)
                }.id(approval.id)
            } else {
                Composer(desk: desk, pilot: pilot, voice: voice, compact: true)
                HStack(alignment: .top, spacing: 7) {
                    if pilot.active { ProgressView().controlSize(.small) }
                    Text(detail).font(.system(size: 12)).foregroundStyle(Color.soft).lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    if !pilot.active, !desk.lastCommand.isEmpty, pilot.reviewMS > 0 {
                        Text("确认等待 \(pilot.reviewMS) ms").font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(Color.soft).fixedSize()
                    }
                    if !pilot.active && desk.lastCommand.isEmpty && desk.liveStatus.isEmpty {
                        Text(desk.privacy).font(.system(size: 11)).foregroundStyle(Color.mintLight)
                    }
                }.padding(.horizontal, 5)
                let answer =
                    !desk.nativeCaption.isEmpty
                    ? desk.nativeCaption
                    : (!pilot.draftAnswer.isEmpty ? pilot.draftAnswer : pilot.answer)
                if !answer.isEmpty {
                    ScrollView {
                        Text(answer).textSelection(.enabled).font(.system(size: 14)).frame(
                            maxWidth: .infinity, alignment: .leading)
                    }.frame(height: 84)
                }
            }
        }
        .buttonStyle(.plain).padding(14).frame(width: 410)
        .background(Color.night.opacity(0.985), in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Color.white.opacity(0.17)))
        .foregroundStyle(.white).preferredColorScheme(.dark)
        .onExitCommand { desk.stop() }
    }

    var detail: String {
        if let error = voice.problem { return error }
        if !desk.notes.isEmpty { return desk.notes }
        if !desk.liveStatus.isEmpty { return (pilot.active ? pilot.status + " · " : "") + desk.liveStatus }
        if voice.listening && !desk.prediction.isEmpty { return desk.prediction }
        if !desk.lastCommand.isEmpty { return pilot.status }
        return desk.preview ? "预览开启 · 操作前先看目标" : "移动鼠标或按 ⌃⌥. 停止"
    }
}

/// A distinct pair of native controls per review. A click queued for a previous
/// approval must not be rebound to the next request when SwiftUI updates.
private struct ReviewButton: NSViewRepresentable {
    let allow: Bool
    var grouped = false
    let action: () -> Void

    final class Handler: NSObject {
        let action: () -> Void
        init(_ action: @escaping () -> Void) { self.action = action }
        @objc func chooseReview() { action() }
    }
    func makeCoordinator() -> Handler { Handler(action) }
    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(
            title: allow ? (grouped ? "允许这组" : "允许一次") : "取消", target: context.coordinator,
            action: #selector(Handler.chooseReview))
        button.identifier = NSUserInterfaceItemIdentifier(allow ? "review.allow" : "review.cancel")
        button.controlSize = .large
        button.bezelStyle = .rounded
        button.bezelColor = allow ? NSColor(Color.mintLight) : nil
        return button
    }
    func updateNSView(_ nsView: NSButton, context: Context) {}
}

/// The shared picture can stay unchanged for many seconds. Label the
/// actual last send and keep voice activity independent from the video.
private struct LiveDesktop: View {
    @ObservedObject var desk: Workbench
    @ObservedObject var voice: Voice
    @State private var reviewing = false

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 13).fill(Color.night)
                if let sent = desk.sentFrame {
                    Image(nsImage: sent.image).resizable().interpolation(.high)
                        .scaledToFit().padding(8).accessibilityLabel("最近发送的窗口图像")
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: desk.cloud.shareWindow ? "macwindow" : "waveform")
                            .font(.system(size: 35, weight: .light)).foregroundStyle(Color.mintLight)
                        Text(desk.cloud.shareWindow ? "等待窗口画面" : "窗口画面未共享")
                            .font(.system(size: 16, weight: .semibold))
                        Text(desk.cloud.shareWindow ? "画面变化时更新，每秒最多约两帧。" : "仅传声音。发起任务时另附可见控件文字。")
                            .foregroundStyle(Color.soft).font(.callout)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 9) {
                let muted = desk.duplex?.composing == true || !desk.draft.isEmpty
                Image(systemName: muted ? "mic.slash.fill" : "mic.fill")
                HStack(spacing: 3) {
                    ForEach(0..<10, id: \.self) { i in
                        Capsule().fill(!muted && voice.meter * 10 > Float(i) ? Color.mintLight : Color.line)
                            .frame(width: 4, height: 12)
                    }
                }.accessibilityHidden(true)
                Text(muted ? "键入时暂停传音" : (voice.starting ? "正在连接" : "语音已开启"))
                Spacer()
                if let sent = desk.sentFrame {
                    if desk.cloud.indexFrames, let session = desk.duplex {
                        Button {
                            reviewing.toggle()
                        } label: {
                            Label("回看", systemImage: "clock.arrow.circlepath")
                        }
                        .buttonStyle(.plain).foregroundStyle(Color.mintLight)
                        .help("在最近 30 秒发出的图像里选一张作为参考")
                        .popover(isPresented: $reviewing, arrowEdge: .bottom) {
                            FrameReview(desk: desk, pilot: desk.pilot, session: session)
                        }
                    }
                    Label("最近发出 · 第 \(sent.number) 帧", systemImage: "arrow.up.right.video")
                        .monospacedDigit()
                        .help("当前连接最近一次成功发出的图像。无法由此判断服务端是否已理解。")
                }
            }
            .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.soft)
        }
    }
}

/// The preview follows new frames until a person chooses one. It never
/// silently replaces an expired selection with the next available index.
private struct FrameReview: View {
    @ObservedObject var desk: Workbench
    @ObservedObject var pilot: Pilot
    let session: DuplexSession
    @State private var pin: Int?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let numbers = session.availableFrames
            let first = session.markedFrame
            let number = pin ?? numbers.last
            let sample = number.flatMap { session.picture($0) }
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("回看已共享画面", systemImage: "clock.arrow.circlepath").font(.headline)
                    Spacer()
                    if let number, let sample {
                        Text("第 \(number) 帧 · \(Double(sample.ageMS)/1000,specifier:"%.1f") 秒前")
                            .font(.callout).monospacedDigit()
                    }
                }
                ZStack {
                    RoundedRectangle(cornerRadius: 9).fill(Color.night)
                    if let sample, let image = NSImage(data: sample.jpeg) {
                        Image(nsImage: image).resizable().scaledToFit().padding(5)
                            .accessibilityLabel("所选历史画面")
                    } else {
                        Text(pin == nil ? "近 30 秒没有新画面" : "这张图已到期，请重新选择").foregroundStyle(Color.soft)
                    }
                }.frame(height: 222)
                HStack {
                    Text("较早").font(.caption)
                    Slider(
                        value: Binding(
                            get: {
                                Double(number.flatMap { numbers.firstIndex(of: $0) } ?? 0)
                            },
                            set: { value in
                                let i = Int(value.rounded())
                                if numbers.indices.contains(i) { pin = numbers[i] }
                            }), in: 0...Double(max(numbers.count - 1, 1)), step: 1
                    )
                    .accessibilityLabel("选择历史画面")
                    .disabled(numbers.count < 2)
                    Button("最新") { pin = nil }.disabled(pin == nil)
                }
                HStack {
                    Button(first == nil ? "选为起点" : "清除起点") {
                        guard desk.duplex === session, !pilot.active else { return }
                        session.markFrame(first == nil ? number : nil)
                    }
                    .disabled(pilot.active || (first == nil && sample == nil))
                    .help("标记这张已发送的画面供稍后比较，不延长保留时间")
                    if let first {
                        let valid = numbers.contains(first)
                        Text(valid ? "起点 · 第 \(first) 帧" : "起点已到期")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("当前窗口仍在共享。").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(first == nil ? "引用这张图" : "比较两张图") {
                        guard let number, desk.duplex === session, session.picture(number) != nil,
                            !pilot.active, desk.draft.isEmpty
                        else { return }
                        // Draft only. Keep frame numbers, never retain JPEGs
                        // in UI state or silently replace an expired pin.
                        if let first {
                            guard first != number, first == session.markedFrame, session.picture(first) != nil else {
                                return
                            }
                            desk.editDraft("比较共享的第 \(first) 帧和第 \(number) 帧，有哪些不同？")
                        } else {
                            desk.editDraft("回看共享的第 \(number) 帧，")
                        }
                        dismiss()
                    }.disabled(
                        sample == nil || pilot.active || !desk.draft.isEmpty
                            || first.map { $0 == number || !numbers.contains($0) } == true)
                }
            }.padding(16).frame(width: 422)
        }
    }
}
