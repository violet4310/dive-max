import SwiftUI

struct LogView: View {
    @ObservedObject var desk: Workbench
    @ObservedObject var pilot: Pilot
    var body: some View {
        PanelBox {
            VStack(alignment: .leading, spacing: 15) {
                HStack {
                    Text("执行记录").font(.system(size: 17, weight: .semibold))
                    Spacer()
                    Circle().fill(pilot.active ? Color.orange : Color.mintLight).frame(width: 7, height: 7)
                    Text(pilot.active ? "运行中" : "就绪").font(.system(size: 12)).foregroundStyle(Color.soft)
                }
                HStack {
                    Text("动作节奏").font(.system(size: 13)).foregroundStyle(Color.soft)
                    Spacer()
                    Picker("", selection: $desk.pace) {
                        ForEach(Pace.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 158).disabled(pilot.active)
                }
                if desk.mode == .cloud && desk.cloud.remember && !pilot.active {
                    RecentSwitchButton(desk: desk, memory: desk.memory)
                }
                Divider()
                if !desk.nativeCaption.isEmpty {
                    Label(desk.nativeCaption, systemImage: "waveform").font(.callout).lineLimit(5).textSelection(
                        .enabled)
                }
                if desk.lastCommand.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "waveform.and.mic")
                            .font(.system(size: 34, weight: .light)).foregroundStyle(Color.mintLight)
                            .frame(width: 76, height: 76).background(Color.mintLight.opacity(0.07), in: Circle())
                        Text("告诉我想做什么").font(.system(size: 16, weight: .semibold))
                        Text(desk.tab == .studio ? "选一条下方的示例，按回车。\n每一步操作都会显示在这里。" : "先选一个应用，输入你的目标。\n这里会显示计划和执行结果。")
                            .font(.system(size: 13)).foregroundStyle(Color.soft).lineSpacing(5).multilineTextAlignment(
                                .center)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Text(desk.lastCommand).font(.system(size: 14, weight: .medium)).lineSpacing(3).lineLimit(3)
                        .textSelection(.enabled)
                    ScrollViewReader { reader in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                if let next = pilot.remaining.first {
                                    Label(next, systemImage: "list.bullet")
                                        .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.mintLight)
                                    ForEach(Array(pilot.remaining.dropFirst().prefix(4).enumerated()), id: \.offset) {
                                        _, item in
                                        Text(item).font(.caption).foregroundStyle(Color.soft)
                                    }
                                }
                                if !pilot.draftAnswer.isEmpty {
                                    Text(pilot.draftAnswer).font(.callout).textSelection(.enabled)
                                }
                                ForEach(pilot.receipts) { receipt in
                                    HStack(alignment: .top, spacing: 8) {
                                        Image(systemName: receipt.icon).foregroundStyle(receipt.color)
                                        Text(receipt.text).frame(maxWidth: .infinity, alignment: .leading)
                                            .textSelection(.enabled)
                                        Text("\(receipt.ms)").font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(Color.soft)
                                    }.font(.system(size: 12)).id(receipt.id)
                                }
                            }
                        }
                        .onChange(of: pilot.receipts.count) { _, _ in
                            if let last = pilot.receipts.last { reader.scrollTo(last.id, anchor: .bottom) }
                        }
                    }
                    .frame(maxHeight: .infinity)
                    HStack(alignment: .top, spacing: 7) {
                        if pilot.active { ProgressView().controlSize(.small) }
                        Text(pilot.status).font(.system(size: 13, weight: .medium))
                            .foregroundStyle(pilot.receipts.last?.level == .failed ? Color.orange : Color.mintLight)
                            .lineLimit(4)
                    }
                }
                Divider()
                if let speech = pilot.speech, !desk.lastCommand.isEmpty {
                    Text(
                        speech.clicks != nil
                            ? "云端听写 · 控件名称精确匹配" : speech.detected ? "实时语音 · 从最后有声帧估算" : "实时语音 · 从开始收音计时"
                    )
                    .font(.system(size: 11)).foregroundStyle(Color.soft)
                    .help("从最后有声帧估算。首条为完整建议到达或名称核实的时间，首步为实际派发时间。总计包含转写、确认和结果核对。")
                }
                if let first = pilot.firstTokenMS {
                    Text("首段输出 \(first) ms")
                        .font(.system(size: 11).monospacedDigit()).foregroundStyle(Color.soft)
                        .help("本轮任务模型首次输出内容。第一步需要完整计划、范围核对和必要的确认。")
                } else if pilot.overlapMS > 0 {
                    Text("提前规划 \(pilot.overlapMS) ms")
                        .font(.system(size: 11).monospacedDigit()).foregroundStyle(Color.soft)
                        .help("模型比正式任务提前开始的时间，实际节省时间受网络和复核影响。")
                }
                if pilot.verificationMS > 0 || pilot.replans > 0 {
                    Text("重规划 \(pilot.replans) 次 · 目标核对 \(pilot.verificationMS) ms")
                        .font(.system(size: 11).monospacedDigit()).foregroundStyle(Color.soft)
                }
                if pilot.reviewMS > 0, !desk.lastCommand.isEmpty {
                    Text("其中等待确认 \(pilot.reviewMS) ms")
                        .font(.system(size: 11).monospacedDigit()).foregroundStyle(Color.soft)
                        .help("从显示确认请求到决定的累计时间。该时间已包含在本轮总计中。")
                }
                HStack(spacing: 8) {
                    metric("首条 ms", pilot.firstReadyMS.map(String.init) ?? "—")
                    metric("首步 ms", pilot.firstActionMS.map(String.init) ?? "—")
                    metric("总计 ms", pilot.elapsed == 0 ? "—" : String(pilot.elapsed))
                }
            }
        }
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.system(size: 11)).foregroundStyle(Color.soft)
            Text(value).font(.system(size: 18, weight: .semibold, design: .rounded)).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension Receipt {
    var color: Color {
        switch level {
        case .verified: .mintLight
        case .observed, .info: Color(hex: 0x78BAFF)
        case .failed, .stopped: Color(hex: 0xFF897E)
        case .pending: .orange
        }
    }
    var icon: String {
        switch level {
        case .verified: "checkmark.circle.fill"
        case .observed: "eye"
        case .pending: "questionmark.circle"
        case .failed: "exclamationmark.triangle"
        case .stopped: "stop.circle"
        case .info: "info.circle"
        }
    }
}

/// Keep the short expiry local to this control. Opening the details grants
/// no authority, and the button disappears when the receipt is cleared.
private struct RecentSwitchButton: View {
    @ObservedObject var desk: Workbench
    @ObservedObject var memory: TaskMemory
    @State private var expanded = false

    var body: some View {
        if let receipt = memory.recentSwitches {
            Button {
                expanded = true
            } label: {
                Label("查看刚才更改的 \(receipt.changed.count) 个开关", systemImage: "arrow.uturn.backward.circle")
                    .font(.callout)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.mintLight)
            .popover(isPresented: $expanded) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("上次已核实的更改").font(.headline)
                    ForEach(receipt.details, id: \.self) { Text($0).lineLimit(2) }
                    Text("仅限原窗口，记录最多保留 30 秒。").font(.caption).foregroundStyle(.secondary)
                    Button(desk.preview && desk.tab == .desktop ? "预览还原" : desk.tab == .desktop ? "逐项确认还原" : "在练习区还原") {
                        expanded = false
                        guard memory.recentSwitches == receipt, !desk.pilot.active, desk.draft.isEmpty,
                            !desk.voice.listening, !desk.voice.starting
                        else { return }
                        desk.send("还原上一组开关")
                    }.disabled(!desk.draft.isEmpty || desk.voice.listening || desk.voice.starting)
                }.padding(16).frame(width: 290, alignment: .leading)
            }
        }
    }
}

struct Composer: View {
    @ObservedObject var desk: Workbench
    @ObservedObject var pilot: Pilot
    @ObservedObject var voice: Voice
    let compact: Bool
    @FocusState private var typing: Bool

    var body: some View {
        HStack(spacing: 12) {
            Button {
                desk.mic()
            } label: {
                ZStack {
                    Circle().fill(voice.listening ? Color.mintLight : Color.white.opacity(0.1))
                    if voice.starting || voice.finishing {
                        ProgressView().controlSize(.small)
                    } else if voice.listening {
                        HStack(spacing: 2.4) {
                            ForEach(0..<5) { i in
                                Capsule().fill(Color.ink).frame(
                                    width: 2.3, height: 4 + CGFloat(voice.meter) * CGFloat([8, 14, 22, 16, 9][i]))
                            }
                        }
                    } else {
                        Image(systemName: "mic.fill").font(.system(size: 17))
                    }
                }.frame(width: compact ? 34 : 40, height: compact ? 34 : 40)
            }.help(
                desk.duplex != nil
                    ? (voice.partial.isEmpty ? "正在听 · 可键入纠正" : voice.partial)
                    : voice.listening
                        ? (voice.waiting ? "停止连续指令并取消任务" : "结束语音")
                        : (desk.mode == .cloud && desk.cloud.shareAudio ? "开始豆包实时语音" : "在云端 API 设置中启用语音")
            ).accessibilityLabel("语音输入")
            TextField(
                desk.duplex != nil
                    ? (voice.partial.isEmpty ? "正在听 · 可键入纠正" : voice.partial)
                    : voice.listening
                        ? (voice.waiting ? "可接着说 · 15 秒后关麦" : "正在听…")
                        : (desk.tab == .studio ? "说出或输入指令，例如「切换到海岸」" : "输入目标，例如「圈出搜索框」"),
                text: Binding(get: { desk.draft }, set: desk.editDraft)
            )
            .textFieldStyle(.plain).font(.system(size: compact ? 14 : 16))
            .focused($typing)
            .onSubmit { submit() }
            .disabled(voice.listening && desk.duplex == nil)
            .help("输入第一个字就会停止旧任务。连续对话中，编辑时暂停发送声音，回车提交或清空后恢复。")
            if let session = desk.duplex, !voice.partial.isEmpty, desk.draft.isEmpty, !pilot.active {
                Button {
                    session.requestSpeechEnd()
                } label: {
                    Label("说完了", systemImage: "waveform.badge.checkmark")
                }
                .buttonStyle(QuietButton())
                .help("请实时服务结束本句识别，保持开麦。等转写定稿后再处理。")
                .accessibilityLabel("说完了，请结束本句识别")
            }
            if pilot.active || voice.listening || voice.starting {
                Button {
                    desk.stop()
                } label: {
                    Label("停止", systemImage: "stop.fill")
                }
                .buttonStyle(QuietButton(danger: true))
            } else {
                Button(action: submit) {
                    Image(systemName: "arrow.up").font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.ink).frame(width: compact ? 34 : 40, height: compact ? 34 : 40)
                        .background(Color.mintLight, in: Circle())
                }.help("执行指令").accessibilityLabel("执行指令").disabled(desk.draft.trimmed.isEmpty)
            }
        }
        .buttonStyle(.plain)
        .padding(compact ? 8 : 11)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 17))
        .overlay(
            RoundedRectangle(cornerRadius: 17).strokeBorder(
                typing || voice.listening ? Color.mintLight.opacity(0.72) : Color.line, lineWidth: 1.2)
        )
        .onAppear { typing = true }
        .onChange(of: desk.draft) { prior, value in
            if prior.isEmpty && !value.isEmpty && !voice.listening {
                typing = true
            }
        }
    }
    private func submit() {
        let text = desk.draft
        guard !text.trimmed.isEmpty else { return }
        typing = false
        desk.send(text)
        if desk.tab == .studio { typing = true }
    }
}
