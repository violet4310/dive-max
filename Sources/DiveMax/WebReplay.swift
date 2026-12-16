#if DEBUG
import SwiftUI

/// Overlay the recorded WebKit frames with timestamps, without changing
/// playback speed. Audio starts after a short, labeled preroll.
private struct WebReplay: View {
    let report: WebFilm.Report
    let time: Int
    let sample: WebFilm.Sample
    let frame: CGImage?
    var done: Bool { time >= report.complete }
    var stage: String {
        if time < 0 { return "准备回放" }
        if time < report.speechEnd { return "正在聆听" }
        if time < report.finalText { return "正在辨认" }
        if time < report.complete { return "执行与核对" }
        return "本项通过"
    }
    func stamp(_ event: Int) -> String {
        String(format: "%+.3f s", Double(event - report.speechEnd) / 1000)
    }
    func row(_ title: String, _ when: Int) -> some View {
        let appeared = time >= when
        return HStack(spacing: 12) {
            Image(systemName: appeared ? "checkmark.circle.fill" : "circle").font(.system(size: 18))
                .foregroundStyle(appeared ? Color.mintLight : Color.soft.opacity(0.5))
            Text(title).font(.system(size: 18, weight: .medium))
            Spacer()
            Text(appeared ? stamp(when) : "—").font(.system(size: 18, weight: .medium, design: .monospaced))
                .foregroundStyle(appeared ? Color.mintLight : Color.soft)
        }.foregroundStyle(appeared ? .white : Color.soft)
    }
    var info: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack {
                Capsule().fill(Color.mintLight).frame(width: 9, height: 9)
                Text(stage).font(.system(size: 19, weight: .semibold))
                Spacer()
                Text("已发 \(time<0 ? 0:sample.sent) 帧").foregroundStyle(Color.soft).font(.system(size: 16))
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("从最后有声帧开始计时").font(.system(size: 16)).foregroundStyle(Color.soft)
                Text(time < report.speechEnd ? "—" : stamp(min(time, report.complete)))
                    .font(.system(size: 49, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(
                        Color.mintLight)
            }.padding(.vertical, 8)
            Divider()
            row("收到候选", report.proposal)
            row("语音定稿", report.finalText)
            row("派发首击", report.firstClick)
            row("二次界面变化", report.lastChange)
            row("收到回答", report.complete)
            Divider()
            Text("模型回答").font(.system(size: 16, weight: .medium)).foregroundStyle(Color.soft)
            Text(done ? report.summary : "等待任务结果…")
                .font(.system(size: 20, weight: .medium)).lineSpacing(6).foregroundStyle(done ? .white : Color.soft)
                .lineLimit(4).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack {
                Image(systemName: "rectangle.on.rectangle")
                Text("仅采集独立的测试窗口")
            }.font(.system(size: 16)).foregroundStyle(Color.soft)
        }.padding(28).frame(width: 380, height: 708, alignment: .topLeading)
            .background(Color.card, in: RoundedRectangle(cornerRadius: 22))
            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Color.line))
    }
    var body: some View {
        VStack(spacing: 22) {
            HStack(spacing: 18) {
                Brand().scaleEffect(1.24, anchor: .leading).frame(width: 170, alignment: .leading)
                Rectangle().fill(Color.line).frame(width: 1, height: 24)
                Text("语音操作网页").font(.system(size: 26, weight: .semibold))
                Text("单测第 2 项 · 其余跳过").font(.system(size: 17)).foregroundStyle(Color.soft)
                Spacer()
                Label("豆包 Seed Realtime", systemImage: "waveform").font(.system(size: 19, weight: .medium))
                    .foregroundStyle(Color.mintLight)
                Text("实测回放  ×1").font(.system(size: 16, weight: .medium)).padding(.horizontal, 16).padding(.vertical, 9)
                    .background(Color.white.opacity(0.08), in: Capsule())
            }.frame(height: 58)
            HStack(spacing: 24) {
                ZStack {
                    if let frame {
                        Image(decorative: frame, scale: 1).resizable().aspectRatio(contentMode: .fit)
                    } else {
                        Text("等待窗口画面").foregroundStyle(Color.soft)
                    }
                }.frame(width: 1040, height: 708).background(Color.card).clipShape(RoundedRectangle(cornerRadius: 17))
                info
            }
            HStack(spacing: 23) {
                Image(systemName: "waveform").font(.system(size: 33, weight: .medium)).foregroundStyle(Color.mintLight)
                    .frame(width: 76, height: 76).background(Color.mintLight.opacity(0.1), in: Circle())
                VStack(alignment: .leading, spacing: 10) {
                    Text("合成普通话  ·  增量转写").font(.system(size: 16)).foregroundStyle(Color.soft)
                    Text(time < 0 ? "开始后播放测试语音" : sample.words.isEmpty ? "正在接收语音…" : sample.words)
                        .font(.system(size: 26, weight: .semibold)).lineLimit(1)
                }
                Spacer()
                let levels = report.samples.suffix(whileAt: time, limit: 58)
                HStack(alignment: .center, spacing: 4) {
                    ForEach(0..<58, id: \.self) { i in
                        let level = i < 58 - levels.count ? 0 : levels[i - 58 + levels.count]
                        Capsule().fill(level > 0.02 ? Color.mintLight : Color.soft.opacity(0.3))
                            .frame(width: 4, height: 5 + CGFloat(level) * 58)
                    }
                }.frame(height: 68)
            }.padding(.horizontal, 28).frame(height: 122).background(Color.card, in: RoundedRectangle(cornerRadius: 22))
            HStack {
                Text("测试程序仅自动确认“起跑”和“骑行”两个目标。真实桌面仍需人工确认。")
                Spacer()
                Text("网页从点击起跑开始计时，右侧包含等待转写的时间。")
            }.font(.system(size: 16)).foregroundStyle(Color.soft)
        }.foregroundStyle(.white).frame(width: 1444).frame(width: 1536, height: 1024)
            .background(Color.night).preferredColorScheme(.dark)
    }
}
private extension Array where Element == WebFilm.Sample {
    func suffix(whileAt time: Int, limit: Int) -> [Float] {
        prefix(while: { $0.ms <= time }).suffix(limit).map(\.level)
    }
}

extension WebFilm {
    static func render(name: String) throws {
        guard name.hasPrefix("web-film-"), UUID(uuidString: String(name.dropFirst(9))) != nil else {
            throw DiveError("演示目录无效")
        }
        let dir = URL(fileURLWithPath: ".build").appendingPathComponent(name)
        let report = try JSONDecoder().decode(
            Report.self, from: Data(contentsOf: dir.appendingPathComponent("report.json")))
        guard let first = report.samples.first, let still = report.samples.first(where: { $0.frame > 0 }),
            report.complete > 0, report.complete < 25_000
        else { throw DiveError("没有可播放的实测") }
        var prior = 0, index = 0
        var frame: CGImage?
        for ms in stride(from: -1200, to: report.complete + 3000, by: 40) {
            try autoreleasepool {
                let sample = report.samples.last(where: { $0.ms <= ms }) ?? first
                let number = sample.frame > 0 ? sample.frame : still.frame
                if number != prior {
                    let bytes = try Data(contentsOf: dir.appendingPathComponent("window-\(number).jpg"))
                    guard let cg = NSBitmapImageRep(data: bytes)?.cgImage else { throw DiveError("测试帧无法解码") }
                    frame = cg
                    prior = number
                }
                let page = WebReplay(report: report, time: ms, sample: sample, frame: frame)
                let renderer = ImageRenderer(content: page.environment(\.colorScheme, .dark))
                renderer.scale = 1
                guard let image = renderer.cgImage,
                    let data = NSBitmapImageRep(cgImage: image).representation(
                        using: .jpeg, properties: [.compressionFactor: 0.95])
                else { throw DiveError("回放渲染失败") }
                try data.write(to: dir.appendingPathComponent("replay-\(index).jpg"))
            }
            index += 1
        }
        print("Rendered", index, "frames at 25 fps")
    }
}
#endif
