#if DEBUG
import AVFoundation
import SwiftUI

/// Film the same SwiftUI view and Pilot used at launch. The window is offscreen.
/// Each frame is timestamped so model loading and action pacing stay visible.
@available(macOS 26.0, *)
@MainActor
final class Walkthrough: ObservableObject {
    @Published private var chapter = 0
    private let desk = Workbench()
    private let cloud = CommandLine.arguments.contains("--cloud")
    private var titles: [String] {
        if cloud {
            return [
                "豆包 Seed Realtime   ·   合成普通话 + 实时画布",
                "Gemini Flash Lite   ·   只读图，辨认海报小字",
                "Gemini Flash Lite   ·   流式执行两步，逐步核对",
            ]
        }
        return ["系统合成语音   ·   本机听写", "本机语义匹配   ·   只标注，不点击", "画布控件   ·   显示编号", "本机语义匹配   ·   换场景，再改标题"]
    }
    private var offset = 0
    private var clock = Stopwatch()
    private var content: some View {
        VStack(spacing: 0) {
            HStack {
                Text(String(format: "%02d   /   %02d", chapter + 1, titles.count)).font(
                    .system(size: 13, weight: .semibold, design: .monospaced)
                ).foregroundStyle(Color.mintLight)
                Text(titles[chapter]).font(.system(size: 15, weight: .medium)).padding(.leading, 12)
                Spacer()
                Text(cloud ? "DIVE MAX    /    真实 API 实测" : "DIVE MAX    /    画布演示").font(
                    .system(size: 12, weight: .medium)
                ).foregroundStyle(Color.soft)
            }.foregroundStyle(.white).padding(.horizontal, 26).frame(height: 52).background(Color.card)
            WorkbenchView(desk: desk, pilot: desk.pilot, voice: desk.voice)
        }.background(Color.night).preferredColorScheme(.dark)
    }

    private struct Playback: View {
        @ObservedObject var demo: Walkthrough
        var body: some View { demo.content }
    }

    func capture(in folder: URL) async throws {
        if cloud {
            desk.mode = .cloud
            desk.cloud.shareAudio = true
            desk.pace = .fast
            desk.studio.edit(2)
            desk.studio.poster.title = "向光而行"
        } else {
            guard LocalFiles.installed != nil else { throw DiveError("离线演示需要安装本机模型") }
            desk.mode = .local
            desk.pace = .guided
        }
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 760)
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(Color.night)
        let host = NSHostingView(rootView: Playback(demo: self))
        host.sizingOptions = []
        host.frame = bounds
        window.contentView = host
        window.setContentSize(bounds.size)
        window.displayIfNeeded()
        try await sleepMS(250)
        defer {
            window.orderOut(nil)
            desk.stop()
        }
        var timeline = "ffconcat version 1.0\n"
        var previous = 0, count = 0
        clock = Stopwatch()
        let actor = Task { try await self.perform() }
        defer { actor.cancel() }
        while !finished {
            let time = clock.ms
            guard time < 80_000 else { throw DiveError("演示超时") }
            try autoreleasepool {
                host.layoutSubtreeIfNeeded()
                host.display()
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw DiveError("预览不可用") }
                host.cacheDisplay(in: host.bounds, to: rep)
                guard let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.94]) else {
                    throw DiveError("预览帧编码失败")
                }
                let name = "v\(count).jpg"
                try data.write(to: folder.appending(path: name))
                if count > 0 { timeline += "duration \(Double(time-previous)/1000)\n" }
                timeline += "file '\(name)'\n"
                previous = time
                count += 1
            }
            try await sleepMS(max(8, 100 - (clock.ms - time)))
        }
        try await actor.value
        try timeline.write(to: folder.appending(path: "timeline.txt"), atomically: true, encoding: .utf8)
        try String(offset).write(to: folder.appending(path: "audio-ms"), atomically: true, encoding: .utf8)
        print("PASS · frames", count, "duration", clock.ms, "ms, audio", offset, "ms")
    }

    private func perform() async throws {
        defer { finished = true }
        try await sleepMS(1050)
        if cloud { return try await performCloud() }
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: ".build/command.aiff"))
        try await desk.voice.replay(file) { self.offset = self.clock.ms }
        try await Bench.waitFor(desk.pilot)
        guard desk.studio.poster.place == .sea, desk.pilot.steps == 1 else { throw DiveError("听写失败") }
        print(desk.lastCommand, desk.pilot.status)
        fflush(stdout)
        try await sleepMS(1300)
        let goals = ["哪里可以调整月亮，指给我就好", "显示编号", "我想把风景换成金黄色的沙漠，然后把标题改为「风的方向」"]
        for goal in goals {
            chapter += 1
            desk.draft = goal
            try await sleepMS(1050)
            desk.send(goal)
            try await Bench.waitFor(desk.pilot)
            let ok =
                chapter == 1
                ? desk.studio.marks == [5] && desk.pilot.steps == 0
                : chapter == 2
                    ? desk.studio.numbers && desk.studio.marks.count == 8
                    : desk.studio.poster.place == .dune && desk.studio.poster.title == "风的方向" && desk.pilot.steps == 4
            print(goal, desk.pilot.status, desk.pilot.elapsed)
            fflush(stdout)
            guard ok else { throw DiveError("场景验收失败") }
            try await sleepMS(chapter == 3 ? 2300 : 1500)
        }
        await desk.worker.stop()
    }
    private func performCloud() async throws {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: ".build/seed-task.aiff"))
        let turn = try desk.makeLive()
        try await desk.voice.replay(file, remote: turn) {
            self.offset = self.clock.ms
            turn.start()
        }
        try await Bench.waitFor(desk.pilot)
        print(
            "Seed", desk.lastCommand, "images", turn.frameCount, "bytes", turn.audioBytes, desk.pilot.status,
            desk.pilot.answer.brief(65))
        guard desk.studio.poster.place == .dune, desk.pilot.steps == 1, desk.pilot.receipts.first?.level == .verified,
            desk.pilot.receipts.last?.level != .failed, turn.frameCount >= 2, desk.pilot.speech?.detected == true
        else {
            throw DiveError("实时语音演示未完成")
        }
        print(
            "estimated ms since last loud packet", desk.pilot.firstReadyMS ?? -1, desk.pilot.firstActionMS ?? -1,
            desk.pilot.elapsed)
        fflush(stdout)
        try await sleepMS(1750)
        for goal in ["请看图，中文标题上方的短横线和斜杠之间写了什么英文？只回复单词", "我希望背景变成海浪拍岸的景色，还要让画面不再显示月亮"] {
            chapter += 1
            desk.draft = goal
            try await sleepMS(1200)
            desk.send(goal)
            try await Bench.waitFor(desk.pilot)
            print(
                "Gemini", goal, desk.pilot.status, desk.pilot.answer.brief(70), desk.pilot.firstActionMS ?? -1,
                desk.pilot.elapsed)
            for row in desk.pilot.receipts { print(row.ms, row.level.rawValue, row.text.brief()) }
            fflush(stdout)
            let expected =
                chapter == 1
                ? desk.pilot.steps == 0 && desk.pilot.answer.uppercased().contains("DUNES")
                : desk.pilot.steps == 2 && desk.studio.poster.place == .sea && !desk.studio.poster.moon
                    && desk.pilot.receipts.filter({ $0.level == .verified }).count == 2
            guard expected, desk.pilot.receipts.last?.level != .failed else { throw DiveError("云端场景未验证") }
            try await sleepMS(chapter == 1 ? 1800 : 2400)
        }
    }
    private var finished = false
}
#endif
