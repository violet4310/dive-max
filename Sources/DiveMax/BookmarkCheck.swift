#if DEBUG
import Foundation

extension DuplexCheck {
    // All content comes from the practice canvas and installed speech
    // fixtures. No user windows, real microphones or playback devices.
    static func runBookmark() async throws {
        guard CommandLine.arguments.contains("--cloud") else { throw DiveError("请显式启用云端回放") }
        let reverse = CommandLine.arguments.contains("--reverse")
        let speech = try [packets("bookmark-view"), packets(reverse ? "compare-mark-reverse" : "compare-mark")]
        let titles = Array(
            ["清晨", "山路", "旅行", "午后", "画册", "晨雾", "灯塔", "春天", "长河", "月光", "傍晚", "远方"].shuffled().prefix(5))
        let posters = titles.map { Poster(place: Poster.Place.allCases.randomElement()!, title: $0) }
        let desk = Workbench()
        desk.mode = .cloud
        desk.cloud.shareAudio = true
        desk.cloud.remember = true
        desk.cloud.indexFrames = true
        desk.speak = false
        desk.studio.poster = posters[0]
        let session = try desk.makeDuplex()
        defer { desk.stop() }
        let clock = Stopwatch()
        let silence = Data(count: 640)
        var sent = [Int](), starts = [Int](), ends = [Int](), finals = [Int](), samples = [Int: Int]()
        var used = [Int](), moves = 0, mark: Int?
        let receive = session.onFinal, interrupt = session.onInterrupt, frame = session.onFrame
        session.onFrame = { data, n in
            sent.append(clock.ms)
            frame(data, n)
        }
        session.onInterrupt = {
            starts.append(clock.ms)
            interrupt()
        }
        desk.pilot.onApplied = { _, _ in moves += 1 }
        session.onFinal = { [weak session] text, n in
            finals.append(clock.ms)
            print("heard", finals.count, clock.ms, text.brief(98))
            fflush(stdout)
            if finals.count == 2, let images = session?.history(for: text) {
                used = [images.timed?.sent, images.second?.sent].compactMap { $0 }
            }
            receive(text, n)
            if finals.count == 1 { mark = session?.markedFrame }
        }
        session.onPCM = { packet in samples[finals.count, default: 0] += packet.count }
        func push(_ packet: Data) async throws {
            guard session.open else { throw DiveError(desk.notes) }
            session.push(packet)
            try await sleepMS(20)
        }
        session.start()
        while session.open && !session.connected && clock.ms < 9500 { try await sleepMS(25) }
        guard session.connected else { throw DiveError("实时通道连接失败") }
        for index in speech.indices {
            let first = 2 * index
            desk.studio.poster = posters[first]
            let waiting = Stopwatch()
            while session.frameCount <= first && waiting.ms < 2300 { try await push(silence) }
            guard session.frameCount == first + 1 else { throw DiveError("初始画面未送达") }
            for _ in 0..<26 { try await push(silence) }
            for (step, packet) in speech[index].enumerated() {
                // Deliberately change the title before either ASR final.
                if step == 31 { desk.studio.poster = posters[first + 1] }
                try await push(packet)
            }
            ends.append(clock.ms)
            let deadline = clock.ms + 16000
            while clock.ms < deadline {
                if index == 1 && finals.count == 2 && desk.pilot.active {
                    if desk.studio.poster != posters[4] { desk.studio.poster = posters[4] }
                }
                if !desk.pilot.active && samples[index + 1, default: 0] >= 6400 { break }
                try await push(silence)
            }
            if index == 0 {
                print("marker", mark ?? -1, "frames", sent, "starts", starts, "received", samples[1, default: 0])
                fflush(stdout)
                guard mark == 1, session.feedbackCount == 1, samples[1, default: 0] >= 6400,
                    !desk.pilot.active, session.frameCount == 2
                else { throw DiveError("第一轮语音没有正确标记开口时的画面") }
            }
        }
        let expected = reverse ? [3, 1] : [1, 3]
        let reply = desk.pilot.answer
        let observed = titles.enumerated().compactMap { n, name in
            reply.range(of: name).map { (n + 1, $0.lowerBound) }
        }.sorted { $0.1 < $1.1 }.map(\.0)
        print(
            "pair", reverse ? "reverse" : "forward", "frames", sent, "starts", starts, "ends", ends, "finals", finals,
            "observed", observed, "referenced", used, "moves", moves, "feedback", session.feedbackCount,
            "answers", samples[1, default: 0], samples[2, default: 0], "elapsed", desk.pilot.elapsed)
        if CommandLine.arguments.contains("--audit-fixture") { print("fixture", titles, "reply", reply.brief(128)) }
        guard sent.count == 5, starts.count == 2, finals.count == 2, session.turnCount == 2,
            sent[0] < starts[0], starts[0] < sent[1], sent[1] < finals[0], finals[0] < sent[2],
            sent[2] < starts[1], starts[1] < sent[3], sent[3] < finals[1], finals[1] < sent[4],
            used == expected, observed == expected, moves == 0, desk.pilot.steps == 0, !desk.pilot.active,
            session.feedbackCount == 2, samples[2, default: 0] >= 6400, session.open,
            desk.studio.poster == posters[4], desk.studio.undoStack.isEmpty
        else {
            throw DiveError("实时标记、双画面顺序、语音或只读判定未通过")
        }
        desk.stop()
        await session.waitUntilClosed()
        guard session.markedFrame == nil && session.availableFrames.isEmpty else { throw DiveError("旧标记未删除") }
        print("PASS · two real spoken turns, references at both speech starts, moving canvas, no inputs")
    }
}
#endif
