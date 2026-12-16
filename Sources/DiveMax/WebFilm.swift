#if DEBUG
import AppKit

/// Only reachable from the isolated web test. Copy frames from its existing
/// single-window stream. Film rendering happens later, outside the timed test.
@MainActor final class WebFilm {
    struct Sample: Codable {
        let ms: Int
        let frame: Int
        let words: String
        let sent: Int
        let level: Float
    }
    struct Report: Codable {
        let speechEnd: Int
        let proposal: Int
        let finalText: Int
        let firstClick: Int
        let lastChange: Int
        let complete: Int
        let summary: String
        let samples: [Sample]
    }
    private var job: Task<Void, Never>?
    private var samples = [Sample]()
    private let folder: URL
    init() throws {
        folder = URL(fileURLWithPath: ".build/web-film-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    func record(_ turn: LiveTurn, voice: Voice) {
        job = Task { [weak self] in
            var number = 0
            var words = ""
            while !Task.isCancelled, turn.ageMS < 22_000 {
                guard let self else { return }
                let time = turn.ageMS
                if !voice.partial.isEmpty { words = voice.partial }
                let level = voice.meter, sent = turn.frameCount
                if let frame = turn.testFrame, frame.number != number {
                    let path = self.folder.appendingPathComponent("window-\(frame.number).jpg")
                    let saved = await Task.detached(priority: .utility) {
                        guard let data = frame.jpeg() else { return false }
                        do {
                            try data.write(to: path, options: .atomic)
                            return true
                        } catch { return false }
                    }.value
                    if saved { number = frame.number }
                }
                self.samples.append(Sample(ms: time, frame: number, words: words, sent: sent, level: level))
                do { try await sleepMS(40) } catch { return }
            }
        }
    }
    func cancel() { job?.cancel() }
    func finish(_ turn: LiveTurn, pilot: Pilot, end: Int) throws {
        cancel()
        guard let offer = turn.firstCallMS, let final = turn.finalWordsMS, let base = turn.signalMS,
            let first = pilot.firstActionMS, let change = pilot.receipts.last(where: { $0.level == .observed })?.ms,
            Set(samples.map(\.frame).filter { $0 > 0 }).count >= 3, !pilot.answer.isEmpty
        else {
            throw DiveError("实测画面或回执不足，未生成演示")
        }
        let result = Report(
            speechEnd: end, proposal: offer, finalText: final, firstClick: base + first,
            lastChange: base + change, complete: base + pilot.elapsed, summary: pilot.answer, samples: samples)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(result).write(to: folder.appendingPathComponent("report.json"), options: .atomic)
        print("FILM", folder.lastPathComponent)
    }
}
#endif
