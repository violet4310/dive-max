#if DEBUG
import Foundation

/// Counterfactual timing on the same audio packets and interim hypotheses.
/// This path has no desktop, speaker, microphone, planner or input tools.
/// Keep only lengths, decision bits and clocks after a trial.
@MainActor enum SpeechProfile {
    private struct Delta {
        let ms: Int
        let quiet: Int
        let text: String
    }

    static func run() async throws {
        guard CommandLine.arguments.contains("--cloud"), let token = readLine(),
            let id = UUID(uuidString: token)
        else { throw AgentRecord.invalid }
        var settings = CloudSettings()
        settings.shareAudio = true
        let clips = try (0...1).map { try DuplexCheck.packets("profile-\(id.uuidString)-\($0)") }
        for (index, clip) in clips.enumerated() {
            let records = try await measure(clip, using: settings)
            print("PROFILE", index, try HTTPPlanner.json(records))
        }
    }

    private static func measure(_ clip: [Data], using settings: CloudSettings) async throws -> [String: Any] {
        let session = try DuplexSession(
            options: settings.voiceOptions(studio: false), scope: "synthetic-audio",
            picture: nil, checkTranscript: CommandLine.arguments.contains("--dual-asr"), validate: {})
        let clock = Stopwatch()
        var deltas = [Delta](), sample = [(time: Int, quiet: Int, alternate: String?)]()
        var final: (Int, String)?, warning = false
        session.onPartial = { [weak session] text in
            guard let session, let last = session.sinceVoice else { return }
            deltas.append(Delta(ms: clock.ms, quiet: last.ms, text: text))
        }
        session.onFinal = { text, _ in final = (clock.ms, text) }
        session.onUncertain = { _ in warning = true }
        session.start()
        defer { session.close() }
        while !session.connected && session.open && clock.ms < 12_000 { try await sleepMS(20) }
        guard session.connected else { throw DiveError("测试连接未就绪") }
        let silence = Data(count: 640)
        func play(_ data: Data) async throws {
            guard session.open else { throw DiveError("测试连接已结束") }
            session.push(data)
            if let v = session.sinceVoice { sample.append((clock.ms, v.ms, session.draftSpelling)) }
            try await sleepMS(20)
        }
        for _ in 0..<24 { try await play(silence) }
        for part in clip { try await play(part) }
        let end = clock.ms
        while final == nil && !warning && clock.ms - end < 6000 { try await play(silence) }
        session.close()
        await session.waitUntilClosed()
        guard let (at, goal) = final, !warning else { return ["final": false, "deltas": deltas.count] }
        // Apply the current text debounce and audio quiet period to all
        // candidate schedules. A new partial cancels the preceding timer.
        func marks(_ value: String) -> [String] {
            // No words, only the punctuation classes of a synthetic clip.
            value.enumerated().compactMap { i, c in
                guard c.isPunctuation else { return nil }
                return String(i) + ("，。？！、,;.?!".contains(c) ? String(c) : "_")
            }
        }
        var opportunities = [[String: Any]]()
        for (i, d) in deltas.enumerated() where d.ms < at && d.quiet < 2000 {
            guard SpeechPreparation.eligible(d.text) else { continue }
            let next = i + 1 < deltas.count ? min(deltas[i + 1].ms, at) : at
            let window = sample.filter { $0.time >= d.ms && $0.time < next && $0.quiet <= 2200 }
            var proposals = [String: Int](), alternate = [String: Int]()
            for settle in [360, 500, 650, 800, SpeechPreparation.settleMS(d.text.count), 950] {
                if let first = window.first(where: { $0.time - d.ms >= 100 && $0.quiet >= settle }) {
                    proposals[String(settle)] = at - first.time
                    if let other = first.alternate {
                        let suggestion = SpeechPreparation.anticipatedGoal(other)
                        alternate[String(settle)] =
                            DuplexSession.agrees(d.text, with: other) == true ? (goal == suggestion ? 1 : 0) : -1
                    }
                }
            }
            if proposals.isEmpty && next < at - 1200 { continue }
            let draft = SpeechPreparation.anticipatedGoal(d.text)
            opportunities.append([
                "second": alternate, "lead": proposals, "age": at - d.ms, "quiet": d.quiet, "length": d.text.count,
                "predicted": goal == draft, "exact": goal == d.text,
                "letters": goal.filter { !$0.isPunctuation } == draft.filter { !$0.isPunctuation },
                "prefix": zip(draft, goal).prefix { $0 == $1 }.count, "stops": marks(draft),
            ])
        }
        return [
            "final": true, "secondaryFrames": sample.filter { $0.alternate != nil }.count, "deltas": deltas.count,
            "length": goal.count, "lag": at - end,
            "early": at < end, "samples": opportunities, "stops": marks(goal),
        ]
    }
}
#endif
