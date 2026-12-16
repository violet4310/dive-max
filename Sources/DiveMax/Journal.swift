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
                Divider()
                if desk.lastCommand.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "waveform.and.mic")
                            .font(.system(size: 34, weight: .light)).foregroundStyle(Color.mintLight)
                            .frame(width: 76, height: 76).background(Color.mintLight.opacity(0.07), in: Circle())
                        Text("告诉我想做什么").font(.system(size: 16, weight: .semibold))
                        Text(desk.tab == .studio ? "选一条下方的示例，按回车。\n每一步操作都会显示在这里。" : "先选择应用，再说「显示编号」。\n也可以直接说出控件名称。")
                            .font(.system(size: 13)).foregroundStyle(Color.soft).lineSpacing(5).multilineTextAlignment(
                                .center)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Text(desk.lastCommand).font(.system(size: 14, weight: .medium)).lineSpacing(3).lineLimit(3)
                        .textSelection(.enabled)
                    ScrollViewReader { reader in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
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
                voice.listening
                    ? (voice.waiting ? "停止连续指令并取消任务" : "结束语音")
                    : (desk.mode == .cloud && desk.cloud.shareAudio
                        ? "开始豆包实时语音" : desk.mode == .live && desk.liveOptions.shareAudio ? "开始共享语音和听写" : "开始本机听写")
            ).accessibilityLabel("语音输入")
            TextField(
                voice.listening
                    ? (voice.waiting ? "可接着说 · 15 秒后关麦" : "正在听…")
                    : (desk.tab == .studio ? "说出或输入指令，例如「切换到海岸」" : "输入指令，例如「圈出搜索」"),
                text: $desk.draft
            )
            .textFieldStyle(.plain).font(.system(size: compact ? 14 : 16))
            .focused($typing)
            .onSubmit { submit() }
            .disabled(voice.listening)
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
                desk.prepareLocal(delayed: true)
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
