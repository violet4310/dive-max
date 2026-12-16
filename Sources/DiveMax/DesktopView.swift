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
    var body: some View {
        PanelBox {
            VStack(alignment: .leading, spacing: 15) {
                HStack {
                    Text("选择目标应用").font(.system(size: 17, weight: .semibold))
                    Spacer()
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
                                    Text(app.localizedName ?? "App").font(.system(size: 12, weight: .medium)).lineLimit(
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
                }.frame(maxHeight: .infinity)
                Divider()
                HStack {
                    TargetMenu(desk: desk)
                    Spacer()
                    Picker("", selection: $desk.preview) {
                        Text("预览").tag(true)
                        Text("执行").tag(false)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 142)
                }
                Text(desk.preview ? "预览只标出下一步，不会点击或输入。也可直接说「打开计算器」。" : "执行会将应用带到前台。移动鼠标或按 ⌃⌥. 即可停止。")
                    .font(.system(size: 12)).foregroundStyle(Color.soft)
                HStack {
                    Toggle("窗口识别", isOn: $desk.vision).help("通过 ScreenCaptureKit 和本机 OCR 读取当前窗口")
                    Spacer()
                    Toggle("每步确认", isOn: $desk.askEvery)
                }.toggleStyle(.switch).controlSize(.small)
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
                    ReviewButton(allow: true) { pilot.accept(approval.id) }.frame(width: 94, height: 34)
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
                if !pilot.answer.isEmpty {
                    ScrollView {
                        Text(pilot.answer).textSelection(.enabled).font(.system(size: 14)).frame(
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
    let action: () -> Void

    final class Handler: NSObject {
        let action: () -> Void
        init(_ action: @escaping () -> Void) { self.action = action }
        @objc func chooseReview() { action() }
    }
    func makeCoordinator() -> Handler { Handler(action) }
    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(
            title: allow ? "允许一次" : "取消", target: context.coordinator, action: #selector(Handler.chooseReview))
        button.identifier = NSUserInterfaceItemIdentifier(allow ? "review.allow" : "review.cancel")
        button.controlSize = .large
        button.bezelStyle = .rounded
        button.bezelColor = allow ? NSColor(Color.mintLight) : nil
        return button
    }
    func updateNSView(_ nsView: NSButton, context: Context) {}
}
