#if DEBUG
import Foundation

/// A provider-independent measurement of one simulated label. The application
/// receives no text, control or fixture name indicating what to draw.
@MainActor final class ChangingScreen: Surface {
    let sandbox = true
    var image = Data()
    let scene = Scene(scope: "simulator", nodes: [])
    let clock = Stopwatch()
    var labels = [String]()
    var boxes = [CGRect]()
    var draft: (text: String, ms: Int)?
    var presented: Int?
    func start() async throws {}
    func observe(vision: TextScan, image: Bool) async throws -> Scene {
        var page = scene
        if image { page.image = self.image }
        return page
    }
    func mark(_ items: [Node], numbered: Bool) {}
    func point(_ spot: Spot) throws {
        if presented == nil { presented = clock.ms }
        boxes.append(spot.frame(in: CGSize(width: 1000, height: 1000)))
    }
    func label(_ text: String) throws {
        if presented == nil { presented = clock.ms }
        labels.append(text)
    }
    func apply(_ step: Intent, to target: Node?, in scene: Scene) async throws { throw DiveError("模拟画面不可操作") }
    func verify(_ step: Intent, target: Node?, before: Scene) async throws -> ResultCheck { .unknown }
    func finish(keepMarks: Bool) {}

    // The comparison harness simulates only the display callback. Planning,
    // grammar, stream parsing and overlay policy run exactly as in the app.
    static func visualTrial() async throws {
        let env = ProcessInfo.processInfo.environment
        let file = URL(fileURLWithPath: ".build/duel.jpg")
        if CommandLine.arguments.contains("--render-trial") {
            guard let variant = Int(CommandLine.arguments.last ?? ""), (1...3).contains(variant) else {
                throw DiveError("海报编号无效")
            }
            if CommandLine.arguments.contains("--chart") {
                return try ChartTrial(variant: variant).write(to: file)
            }
            let poster = Poster(place: Poster.Place.allCases[variant - 1], title: "行至远方")
            try PosterArtwork.jpeg(poster).write(to: file, options: .atomic)
            return
        }
        guard let goal = env["DIVE_GOAL"], let ticket = env["DIVE_LOOPBACK_TOKEN"],
            let model = env["DIVE_MODEL"], CloudSettings.available.contains(model),
            let port = UInt16(env["DIVE_TRIAL_PORT"] ?? "")
        else { throw DiveError("缺少本地验收参数") }
        let world = ChangingScreen(), pilot = Pilot()
        world.image = try Data(contentsOf: file)
        let opts = ModelOptions(
            endpoint: "http://127.0.0.1:\(port)/v1/chat/completions",
            model: model, token: ticket, shareImage: true)
        let planner = HTTPPlanner(options: opts)
        let begin = world.clock.ms
        pilot.submit(goal, to: world, options: RunOptions(pace: .fast, planner: planner))
        try await Bench.waitFor(pilot)
        guard let drawn = world.presented, world.labels.count + world.boxes.count == 1,
            pilot.receipts.last?.level != .failed
        else {
            throw DiveError("没有生成唯一标注")
        }
        if let box = world.boxes.first {
            print(
                try HTTPPlanner.json([
                    "ms": drawn - begin, "x": Int(box.minX), "y": Int(box.minY),
                    "w": Int(box.width), "h": Int(box.height),
                ]))
        } else {
            print(try HTTPPlanner.json(["ms": drawn - begin, "text": world.labels[0], "x": 500, "y": 500]))
        }
    }

    static func audio() throws -> Data {
        // Match the PCM bytes produced by afconvert exactly. Some system
        // converters return a short last read when asked for an entire file.
        let wav = try Data(contentsOf: URL(fileURLWithPath: ".build/color-query.wav"))
        guard let fmt = wav.range(of: Data("fmt ".utf8))?.upperBound,
            let data = wav.range(of: Data("data".utf8))?.upperBound,
            fmt + 20 <= data, data + 4 < wav.count,
            Array(wav[(fmt + 4)..<(fmt + 12)]) == [1, 0, 1, 0, 128, 62, 0, 0],
            Array(wav[(fmt + 18)..<(fmt + 20)]) == [16, 0],
            (16000...440000).contains(wav.count - data - 4)
        else { throw DiveError("换色测试需要 16 kHz 单声道 PCM") }
        let bytes = Data(wav[(data + 4)...])
        let count = wav[data..<(data + 4)].reversed().reduce(0) { $0 * 256 + Int($1) }
        guard bytes.count == count else { throw DiveError("PCM 数据不完整") }
        return bytes
    }

    static func run(reverse: Bool, release: Bool) async throws {
        let world = ChangingScreen(), pilot = Pilot()
        let input = try audio()
        let names = reverse ? ["red", "blue"] : ["blue", "red"]
        let frames = try names.map { name in
            let data = try Data(contentsOf: URL(fileURLWithPath: "Research/Opensky/\(name).jpg"))
            guard try Frame.transmissionJPEG(data) == data else { throw DiveError("测试图被重新编码") }
            return data
        }
        world.image = frames[0]
        let options = try CloudSettings(shareWindow: true, shareAudio: true).voiceOptions(studio: false)
        let fast = CommandLine.arguments.contains("--fast")
        let turn = try LiveTurn(options: options, picture: LivePicture(testSource: { world.image }), fastMode: fast)
        var transcript = "", failure = ""
        turn.observeStart = { world.scene }
        turn.onOverlayDraft = { scope, text in
            if scope == world.scene.scope { world.draft = (text, world.clock.ms) }
        }
        turn.onFailure = { failure = $0 }
        turn.onTranscript = { words, final, failed in
            guard final && !failed else { return }
            transcript = words
            pilot.submit(words, to: world, options: RunOptions(pace: .fast, planner: turn, speech: turn.speechContext))
        }
        defer {
            pilot.cancel()
            turn.close()
        }
        let connectedAt = world.clock.ms
        turn.start()
        while turn.connectionMS == nil, failure.isEmpty, turn.ageMS < 13000 { try await sleepMS(5) }
        guard let setup = turn.connectionMS, failure.isEmpty else {
            throw DiveError(failure.isEmpty ? "建连超时" : failure)
        }
        let start = world.clock.ms, silence = Data(count: 640)
        var offset = 0, switched: Int?, end: Int?
        // 640 bytes / 20 ms, just as in OpenSky at 16 kHz. A partial
        // final block is replaced by silence. The public reference does
        // not force an endpoint; --release is a separate manual-stop test.
        while failure.isEmpty, world.clock.ms - start < 22000 {
            if turn.finalWordsMS != nil && !pilot.active { break }
            if turn.finalWordsMS == nil && (!release || end == nil) {
                let due = start + (offset / silence.count + 1) * 20
                try await sleepMS(max(1, due - world.clock.ms))
                if offset >= input.count / 2 && switched == nil {
                    world.image = frames[1]
                    switched = world.clock.ms
                }
                let next = offset + silence.count
                turn.push(next <= input.count ? input.subdata(in: offset..<next) : silence)
                offset = next
                if end == nil && offset >= input.count {
                    end = world.clock.ms
                    if release { turn.endAudio() }
                }
            } else {
                try await sleepMS(5)
            }
        }
        let finished = world.clock.ms
        turn.close()
        func relative(_ value: Int?) -> String {
            guard let end, let value else { return "none" }
            return String(value - end)
        }
        func sinceClip(_ value: Int?) -> String { relative(value.map { connectedAt + $0 }) }
        print(
            "Seed Realtime", names.joined(separator: "→"), release ? "release" : "automatic", "setup", setup, "PCM",
            input.count, "switch", (switched ?? start) - start, "clip", (end ?? start) - start, "frames",
            turn.frameCount)
        print(
            "after clip in ms · first tool", sinceClip(turn.firstCallMS), "ASR final", sinceClip(turn.finalWordsMS),
            "label", relative(world.presented), "completion", relative(finished))
        if fast {
            print(
                "fast · local endpoint", turn.localEndpoint, "commit", sinceClip(turn.endInputMS), "uploaded",
                turn.audioBytes, "bytes")
        }
        print("preview", relative(world.draft?.ms), world.draft?.text ?? "none")
        print("proposed on", turn.proposedFor ?? "final", "ignored", turn.ignored)
        print(
            "final words", transcript, "labels", world.labels, "refreshed", turn.refreshed, "result", pilot.status,
            pilot.answer.brief(80), failure)
        try await sleepMS(300)
        guard failure.isEmpty, !pilot.active, end != nil, let presented = world.presented, presented >= (end ?? .max),
            !fast || turn.audioBytes >= input.count, turn.frameCount == 2, world.labels.count == 1,
            world.draft == nil || world.draft?.text == world.labels.first, world.labels[0].folded.contains(names[1]),
            !world.labels[0].folded.contains(names[0]), pilot.receipts.last?.level != .failed, !pilot.answer.isEmpty
        else { throw DiveError("FAIL · 没有完整通过换色任务") }
        print("PASS · changing screen → validated label → reply")
    }
}
#endif
