import SwiftUI

struct QuietButton: ButtonStyle {
    var accent = false
    var danger = false
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration: Configuration) -> some View {
        let fill = danger ? Color(hex: 0xFF887D) : (accent ? .mintLight : Color.white.opacity(0.075))
        return configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(accent || danger ? Color.ink : Color.white.opacity(0.9))
            .padding(.horizontal, 13).frame(height: 34)
            .background(fill, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
            .opacity(enabled ? (configuration.isPressed ? 0.65 : 1) : 0.45)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}

struct Brand: View {
    var body: some View {
        HStack(spacing: 8) {
            DiveGlyph().fill(LinearGradient(colors: [.white, .mintLight], startPoint: .top, endPoint: .bottom))
                .frame(width: 30, height: 30)
            Text("Dive").font(.system(size: 22, weight: .bold, design: .rounded))
            Text("MAX").font(.system(size: 11, weight: .heavy, design: .rounded)).tracking(1)
                .foregroundStyle(Color.mintLight).padding(.horizontal, 6).padding(.vertical, 3)
                .background(Color.mintLight.opacity(0.11), in: RoundedRectangle(cornerRadius: 5))
        }
    }
}

struct PanelBox<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        content().padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color.card, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.line))
    }
}

struct WorkbenchView: View {
    @ObservedObject var desk: Workbench
    @ObservedObject var pilot: Pilot
    @ObservedObject var voice: Voice

    var body: some View {
        VStack(spacing: 18) {
            HStack(spacing: 14) {
                Brand()
                Spacer()
                HStack(spacing: 3) {
                    ForEach(Workbench.Tab.allCases, id: \.self) { item in
                        Button {
                            desk.switchTo(item)
                        } label: {
                            Label(item.rawValue, systemImage: item == .studio ? "photo.on.rectangle" : "macwindow")
                                .font(.system(size: 13, weight: .semibold)).frame(width: 94, height: 32)
                                .foregroundStyle(desk.tab == item ? .white : Color.soft)
                                .background(
                                    desk.tab == item ? Color.white.opacity(0.13) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 9)
                                )
                                .contentShape(Rectangle())
                        }
                    }
                }.padding(3).background(.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 12))
                Spacer()
                if desk.mode == .cloud {
                    Toggle(isOn: $desk.cloud.shareAudio) {
                        Label(desk.handsFree ? "连续对话" : "云端实时语音", systemImage: "waveform")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .toggleStyle(.switch).controlSize(.small).tint(Color.mintLight)
                    .disabled(voice.listening || voice.starting || pilot.active)
                    .help("打开后，点麦克风才向胜算云豆包发送语音和可见控件，可能计费。画布自动共享，桌面图像需另行开启。")
                }
                Button {
                    desk.showPanel()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "pip.enter")
                        Text("悬浮窗")
                        if desk.shortcutsReady {
                            Text("⌃⌥D").font(.system(size: 11, design: .rounded)).foregroundStyle(Color.soft)
                        }
                    }
                }.buttonStyle(QuietButton()).help("切到桌面控制浮窗")
                Button(action: desk.showSettings) { Image(systemName: "gearshape").font(.system(size: 17)) }
                    .buttonStyle(QuietButton()).help("设置与权限")
            }
            HStack(spacing: 16) {
                if desk.tab == .studio {
                    StudioView(desk: desk, studio: desk.studio, pilot: pilot)
                } else {
                    DesktopView(desk: desk, pilot: pilot, voice: voice)
                }
                LogView(desk: desk, pilot: pilot).frame(width: 286)
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("试试").font(.system(size: 12)).foregroundStyle(Color.soft)
                    ForEach(
                        desk.tab == .studio
                            ? (desk.mode == .cloud ? Studio.cloudExamples : Studio.examples)
                            : (desk.mode == .cloud
                                ? ["总结当前窗口的内容", "圈出搜索框", "显示编号", "向下滚动"]
                                : ["显示编号", "圈出搜索", "向下滚动", "打开计算器"]), id: \.self
                    ) {
                        sample in
                        Button {
                            desk.editDraft(sample)
                        } label: {
                            HStack(spacing: 5) {
                                Text(sample.replacingOccurrences(of: "，然后", with: " · ")).lineLimit(1)
                                Image(systemName: "arrow.down.left").font(.system(size: 9))
                            }
                            .font(.system(size: 12)).padding(.horizontal, 10).padding(.vertical, 6)
                            .foregroundStyle(Color.soft).background(.white.opacity(0.057), in: Capsule())
                        }.help(sample)
                    }
                }
                Composer(desk: desk, pilot: pilot, voice: voice, compact: false)
                HStack {
                    Label(
                        voice.waiting && desk.liveStatus.isEmpty ? "麦克风开启 · 等待新语音" : desk.privacy,
                        systemImage: desk.mode == .cloud || desk.mode == .live || desk.mode == .service
                            ? "antenna.radiowaves.left.and.right" : "lock.shield"
                    ).foregroundStyle(desk.liveStatus.isEmpty ? Color.mintLight : Color.orange).lineLimit(1)
                    if let problem = voice.problem {
                        Text(problem).foregroundStyle(.orange).lineLimit(1)
                    } else if !desk.notes.isEmpty {
                        Text(desk.notes).foregroundStyle(Color.soft).lineLimit(1)
                    } else {
                        Text(
                            desk.mode == .cloud
                                ? "胜算云 · API 可能计费" : (desk.tab == .studio ? "内置画布，无需桌面权限" : "鼠标移动或键盘输入可接管")
                        ).foregroundStyle(Color.soft)
                    }
                    Spacer()
                    if !desk.prediction.isEmpty { Text(desk.prediction).lineLimit(1).foregroundStyle(Color.mintLight) }
                    Text("↩  执行     esc  停止").foregroundStyle(Color.soft)
                }.font(.system(size: 12))
            }
        }
        .buttonStyle(.plain).padding(.horizontal, 24).padding(.vertical, 20)
        .frame(minWidth: 955, minHeight: 690)
        .background(Color.night).preferredColorScheme(.dark)
        .foregroundStyle(.white)
        .onExitCommand { desk.stop() }
    }
}

private struct StudioView: View {
    @ObservedObject var desk: Workbench
    @ObservedObject var studio: Studio
    @ObservedObject var pilot: Pilot

    var body: some View {
        PanelBox {
            VStack(spacing: 14) {
                HStack {
                    Text("海报工作室").font(.system(size: 17, weight: .semibold))
                    Spacer()
                    Button {
                        studio.undo()
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .help("撤销").disabled(studio.undoStack.isEmpty || pilot.active)
                    Button {
                        studio.edit(8)
                    } label: {
                        Text("还原")
                    }
                    .buttonStyle(QuietButton()).marked(8, studio).disabled(pilot.active)
                    Button {
                        desk.export()
                    } label: {
                        Label("导出 PNG", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(QuietButton()).disabled(pilot.active)
                }
                PosterArtwork(poster: studio.poster)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.line))
                    .overlay {
                        if let spot = studio.spot { SpotLayer(spot: spot) }
                        if !studio.caption.isEmpty {
                            CenterLabel(text: studio.caption, draft: studio.draftCaption).allowsHitTesting(false)
                        }
                    }
                    .accessibilityLabel("海报 · " + studio.poster.place.rawValue + " · " + studio.poster.title)
                HStack(spacing: 8) {
                    ForEach(studio.nodes.prefix(6)) { item in
                        let on = item.state == "selected" || item.state == "on"
                        let icon = ["mountain.2.fill", "water.waves", "sun.horizon", "sparkles", "moon.fill", "grid"][
                            item.id - 1]
                        Button {
                            studio.edit(item.id)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: icon)
                                Text(item.label)
                            }
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(on ? Color.mintLight : Color.soft)
                            .frame(maxWidth: .infinity).frame(height: 33)
                            .background(
                                on ? Color.mintLight.opacity(0.12) : .white.opacity(0.05),
                                in: RoundedRectangle(cornerRadius: 9)
                            )
                            .contentShape(Rectangle())
                        }.marked(item.id, studio).help(item.help)
                        if item.id == 3 {
                            Rectangle().fill(Color.line).frame(width: 1, height: 18).padding(.horizontal, 3)
                        }
                    }
                }.disabled(pilot.active)
                HStack {
                    Text("标题").font(.system(size: 13)).foregroundStyle(Color.soft)
                    TextField(
                        "输入海报标题",
                        text: Binding(
                            get: { studio.poster.title },
                            set: { value in
                                studio.remember()
                                studio.poster.title = String(value.prefix(32))
                            })
                    )
                    .textFieldStyle(.plain).font(.system(size: 14, weight: .medium))
                    .disabled(pilot.active)
                    Text("\(studio.poster.title.count) / 32").font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color.soft)
                }
                .padding(.horizontal, 12).frame(height: 38).background(
                    .black.opacity(0.19), in: RoundedRectangle(cornerRadius: 9)
                )
                .marked(7, studio)
            }
        }
    }
}

extension View {
    @ViewBuilder func marked(_ id: Int, _ studio: Studio) -> some View {
        self.overlay {
            if studio.marks.contains(id) {
                RoundedRectangle(cornerRadius: 9).stroke(Color.mintLight, lineWidth: 2)
                    .shadow(color: .mintLight.opacity(0.6), radius: 6)
                    .overlay(alignment: .topTrailing) {
                        if studio.numbers {
                            Text("\(id)").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.ink)
                                .frame(width: 19, height: 19).background(Color.mintLight, in: Circle()).offset(
                                    x: 5, y: -9)
                        }
                    }.allowsHitTesting(false)
            }
        }
    }
}
