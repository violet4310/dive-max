#if DEBUG
import AVFoundation
import AppKit

@MainActor enum LiveCheck {
    // Synthetic input only. Timestamp the last non-silent 20 ms block,
    // excluding the quiet tail deliberately left in the synthesized file.
    static func voicedEnd(_ file: AVAudioFile) throws -> Int {
        let format = file.processingFormat
        guard file.length > 0, file.length <= 2_000_000,
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length))
        else {
            throw DiveError("验收音频长度无效")
        }
        try file.read(into: buffer)
        file.framePosition = 0
        guard let samples = buffer.floatChannelData?[0],
            let i = (0..<Int(buffer.frameLength)).last(where: { abs(samples[$0]) >= 0.01 })
        else {
            throw DiveError("验收音频为空")
        }
        return Int(ceil(Double(i + 1) * 50 / format.sampleRate)) * 20
    }

    @available(macOS 26.0, *)
    static func remote(voice: Bool) async throws {
        let desk = Workbench()
        desk.mode = .cloud
        desk.pace = .fast
        desk.studio.edit(2)
        defer { desk.stop() }
        let locate = CommandLine.arguments.contains("--spot")
        if voice {
            desk.cloud.shareAudio = true
            let file = try AVAudioFile(
                forReading: URL(fileURLWithPath: locate ? ".build/seed-spot.aiff" : ".build/seed-task.aiff"))
            let last = try voicedEnd(file)
            let turn = try desk.makeLive()
            var started = 0
            do {
                try await desk.voice.replay(file, remote: turn) {
                    turn.start()
                    started = turn.ageMS
                }
            } catch {
                print(
                    "Seed replay error", desk.notes, "connect", turn.connectionMS ?? -1, "heard",
                    turn.firstWordsMS ?? -1, "proposal", turn.firstCallMS ?? -1, "end", turn.endInputMS ?? -1)
                throw error
            }
            try await Bench.waitFor(desk.pilot)
            let end = started + last
            let anchor = turn.signalMS ?? 0
            func sinceEnd(_ time: Int?) -> String { time.map { String($0 - end) } ?? "none" }
            func measured(_ time: Int?) -> String { time.map { String(anchor - end + $0) } ?? "none" }
            print("proposed on", turn.proposedFor ?? "final", "refreshed", turn.refreshed)
            print(
                "Seed Realtime", "setup", turn.connectionMS ?? -1, "first transcript", turn.firstWordsMS ?? -1,
                "last voiced block", end, "end input", turn.endInputMS ?? -1, "audio bytes", turn.audioBytes, "frames",
                turn.frameCount, "ignored",
                turn.ignored)
            print(
                "speech end to proposal", sinceEnd(turn.firstCallMS), "final transcript", sinceEnd(turn.finalWordsMS),
                "dispatch", measured(desk.pilot.firstActionMS),
                "verified", measured(desk.pilot.receipts.first { $0.level == .verified }?.ms),
                "complete", measured(desk.pilot.elapsed), "ms")
            print(
                "transcribed", desk.lastCommand, "status", desk.pilot.status, desk.notes, "answer",
                desk.pilot.answer.brief(80))
            for r in desk.pilot.receipts { print(r.ms, r.level.rawValue, r.text.brief()) }
            if locate {
                print(
                    "visual model", desk.cloud.model, "lookup start", sinceEnd(turn.locatorMS), "overlapped",
                    turn.reusedLocator)
                guard turn.frameCount > 0, turn.locatorMS != nil, turn.finalWordsMS != nil else {
                    throw DiveError("缺少音视频回执")
                }
                return try await validateSpot(desk, source: "voice")
            }
            guard turn.frameCount >= 2, turn.audioBytes > 30000, turn.firstCallMS != nil, turn.finalWordsMS != nil,
                desk.studio.poster.place == .dune, desk.pilot.steps == 1, desk.live == nil,
                desk.pilot.receipts.first?.level == .verified,
                desk.pilot.receipts.last?.level != .failed
            else { throw DiveError("实时音视频任务未通过") }
            try await sleepMS(350)
            print("PASS · cloud ASR → live tool → observed scene → reply")
        } else {
            let pixels = CommandLine.arguments.contains("--pixels")
            let ask = pixels || CommandLine.arguments.contains("--question")
            let expected = pixels ? "TIDAL" : desk.studio.poster.title
            if pixels {
                let scene = try await desk.studio.observe(vision: .none, image: false)
                let context = try HTTPPlanner.json(HTTPPlanner.observation(goal: "", scene: scene, history: []))
                guard !context.uppercased().contains(expected) else { throw DiveError("答案泄露到文本输入") }
            }
            if let name = ProcessInfo.processInfo.environment["DIVE_CLOUD_MODEL"],
                CloudSettings.available.contains(name)
            {
                desk.cloud.model = name
            }
            let question =
                pixels
                ? "请看图片，中文大标题上方，短横线和斜杠之间的英文单词是什么？只回复原单词"
                : "海报左上角的大字写的是什么？请照原文回答"
            desk.send(locate ? "请圈出海报天空中的发光圆盘" : ask ? question : "我希望背景里有金黄色的沙漠，还要让画面不再显示月亮")
            try await Bench.waitFor(desk.pilot)
            print(
                "SSE", desk.cloud.model, "first proposal", desk.pilot.firstReadyMS ?? -1, "first action",
                desk.pilot.firstActionMS ?? -1,
                "total", desk.pilot.elapsed, "steps", desk.pilot.steps, desk.pilot.status, desk.notes)
            for r in desk.pilot.receipts { print(r.ms, r.level.rawValue, r.text.brief()) }
            if locate { return try await validateSpot(desk, source: "sse") }
            guard desk.pilot.receipts.last?.level != .failed,
                ask
                    ? (desk.pilot.answer.uppercased().contains(expected) && desk.pilot.steps == 0)
                    : (desk.studio.poster.place == .dune && !desk.studio.poster.moon && desk.pilot.steps == 2
                        && desk.pilot.receipts.filter({ $0.level == .verified }).count == 2)
            else { throw DiveError("云端流式任务未通过") }
            print("PASS · cloud SSE and verified scene")
        }
    }

    // The oracle belongs to this built-in poster only. Neither coordinates
    // nor a control list are supplied in the image-only SSE request.
    private static func validateSpot(_ desk: Workbench, source: String) async throws {
        guard let spot = desk.studio.spot, desk.pilot.steps == 0, desk.studio.poster == Poster(place: .sea) else {
            throw DiveError("没有取得只读画面标注")
        }
        let box = spot.frame(in: CGSize(width: 960, height: 540))
        let actual = CGRect(x: 960 * 0.757 - 67.5, y: 540 * 0.335 - 67.5, width: 135, height: 135)
        let overlap = box.intersection(actual)
        let area = overlap.width * overlap.height
        let iou = area / (box.width * box.height + 135 * 135 - area)
        print(
            "predicted box", box, "IoU", String(format: "%.3f", iou), "center error px",
            String(format: "%.2f", hypot(box.midX - actual.midX, box.midY - actual.midY)))
        try await Preview.snapshot(
            WorkbenchView(desk: desk, pilot: desk.pilot, voice: desk.voice), name: "spot-" + source,
            size: NSSize(width: 1020, height: 724))
        guard iou >= 0.60, actual.contains(CGPoint(x: box.midX, y: box.midY)) else { throw DiveError("画圈偏离预期物体") }
        print("PASS · visual object localized, original picture unchanged, zero inputs")
    }

    @available(macOS 26.0, *)
    static func speechLatency() async throws {
        let desk = Workbench()
        desk.mode = .local
        desk.pace = .fast
        do {
            for index in 1...5 {
                desk.allowTentative = index % 2 == 1
                let priorCount = await desk.worker.reuseCount
                desk.studio.edit(8)
                let file = try AVAudioFile(forReading: URL(fileURLWithPath: ".build/live.aiff"))
                let last = try voicedEnd(file)
                let time = Stopwatch()
                var start = 0, end = 0
                desk.voice.onFinal = { [weak desk] text in
                    end = time.ms
                    desk?.send(text)
                }
                desk.prepareLocal()
                try await desk.voice.replay(file) { start = time.ms }
                try await Bench.waitFor(desk.pilot)
                let transcription = end - start - last
                guard let ready = desk.pilot.firstReadyMS, let action = desk.pilot.firstActionMS,
                    desk.pilot.steps == 1, desk.studio.poster.place == .sea, desk.pilot.engine == "本机模型"
                else {
                    throw DiveError("语音计时任务未完成 " + desk.pilot.status)
                }
                let reused = await desk.worker.reuseCount > priorCount
                print(
                    "trial", index, await desk.worker.lastRoute, "anticipate", desk.allowTentative, "reused", reused,
                    "setup", start, "voicedEnd", last, "transcription", transcription,
                    "planner", ready, "speechToProposal", transcription + ready, "speechToDispatch",
                    transcription + action,
                    "speechToVerified", transcription + desk.pilot.elapsed, "ms", desk.lastCommand)
                fflush(stdout)
            }
        } catch {
            await desk.worker.stop()
            throw error
        }
        await desk.worker.stop()
        print("PASS · file → on-device ASR → local MLX → verified poster")
    }

    @available(macOS 26.0, *)
    static func checkSeed(port: UInt16, path: String) async throws {
        let corrected = path == "correction"
        let desk = Workbench()
        defer { desk.stop() }
        desk.mode = .live
        desk.pace = .fast
        desk.liveOptions = LiveOptions(
            vendor: .seed, model: LiveVendor.seed.model, gateway: "ws://127.0.0.1:\(port)/\(path)", shareImage: true,
            shareAudio: true)
        let turn = try desk.makeLive()
        var provisional = false
        let show = turn.onProvisional
        turn.onProvisional = { [weak desk] node in
            show?(node)
            guard let desk else { return }
            provisional =
                node.id == 3 && desk.studio.poster == Poster() && desk.studio.marks == [3] && !desk.pilot.active
        }
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: ".build/seed-task.aiff"))
        try await desk.voice.replay(file, remote: turn) { turn.start() }
        try await Bench.waitFor(desk.pilot)
        print(
            "Seed", path, "provisional", provisional, "ignored", turn.ignored, "frames", turn.frameCount,
            "steps", desk.pilot.steps, desk.pilot.status)
        guard provisional, desk.live == nil, desk.prediction.isEmpty, turn.ignored >= 3,
            desk.pilot.speech?.detected == true
        else {
            throw DiveError("实时语音未通过候选与定稿检查")
        }
        guard turn.refreshed == (path == "refresh") else { throw DiveError("实时语音换票状态不符") }
        if corrected {
            guard desk.studio.poster == Poster(), desk.pilot.steps == 0, desk.pilot.status.contains("丢弃旧建议") else {
                throw DiveError("语音修订后的过期动作未被拦截")
            }
        } else {
            guard desk.studio.poster.place == .dune, desk.pilot.steps == 1, desk.pilot.answer == "已观察",
                desk.pilot.receipts.first?.level == .verified, turn.frameCount == 2
            else {
                throw DiveError("实时语音画布回执未通过")
            }
        }
        try await sleepMS(120)
    }
    @available(macOS 26.0, *)
    static func clickVoice(port: UInt16?) async throws {
        let desk = Workbench()
        defer { desk.stop() }
        desk.pace = .fast
        if let port {
            desk.mode = .live
            desk.liveOptions = LiveOptions(
                vendor: .seed, model: LiveVendor.seed.model, gateway: "ws://127.0.0.1:\(port)/clicks",
                shareImage: true, shareAudio: true)
        } else {
            desk.mode = .cloud
            desk.cloud.shareAudio = true
        }
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: ".build/seed-clicks.aiff"))
        let end = try voicedEnd(file)
        let turn = try desk.makeLive()
        var started = 0
        try await desk.voice.replay(file, remote: turn) {
            turn.start()
            started = turn.ageMS
        }
        try await Bench.waitFor(desk.pilot)
        let zero = end + started, offset = (turn.signalMS ?? 0) - zero
        let times = desk.pilot.receipts.filter { $0.level == .verified }.map { $0.ms + offset }
        let exact = desk.pilot.speech?.clicks != nil
        let baseline = CommandLine.arguments.contains("--force-planning")
        print(
            "Seed", port == nil ? "cloud" : "loopback", "route", exact ? "names" : "tools",
            "connected", turn.connectionMS ?? -1, "frames", turn.frameCount, "audio", turn.audioBytes, "voiced", zero)
        print(
            "heard", desk.lastCommand, "proposed on", turn.proposedFor ?? "none", "transcript",
            turn.finalWordsMS.map { $0 - zero } ?? -1,
            "proposal", turn.firstCallMS.map { $0 - zero } ?? -1)
        print(
            "after speech ms · dispatch", desk.pilot.firstActionMS.map { $0 + offset } ?? -1, "verified", times,
            "complete", desk.pilot.elapsed + offset)
        print(
            "state", desk.studio.poster.place.rawValue, "moon", desk.studio.poster.moon, "steps", desk.pilot.steps,
            "status", desk.pilot.status, desk.notes)
        for r in desk.pilot.receipts { print(r.ms + offset, r.level.rawValue, r.text.brief()) }
        guard exact != baseline, let finalTime = turn.finalWordsMS, finalTime >= zero,
            let dispatch = desk.pilot.firstActionMS, dispatch + offset >= finalTime - zero - 1,
            desk.live == nil, desk.pilot.steps == 2, times.count == 2,
            desk.studio.poster.place == .sea, !desk.studio.poster.moon, desk.studio.poster.stars,
            !desk.studio.poster.grid, desk.pilot.receipts.last?.level != .failed,
            !exact || (turn.frameCount == 1 && desk.pilot.engine == "云端听写")
        else { throw DiveError("语音两次点击未核实或路径不符") }
        try await sleepMS(180)
        print("PASS · live final transcript → two verified controls")
    }

    // Both turns use generated audio. The first loopback request withholds
    // its tool call until after the second voice has interrupted it.
    @available(macOS 26.0, *)
    static func followUp(port: UInt16?) async throws {
        let desk = Workbench()
        defer { desk.stop() }
        desk.mode = .cloud
        desk.testVoicePort = port
        desk.cloud.shareAudio = true
        desk.handsFree = true
        desk.voice.simulateFollowUp = true
        let first = try desk.makeLive()
        let source = try AVAudioFile(forReading: URL(fileURLWithPath: ".build/seed-task.aiff"))
        try await desk.voice.replay(source, remote: first) { first.start() }
        if port == nil {
            try await Bench.waitFor(desk.pilot)
            guard desk.studio.poster.place == .dune, desk.pilot.receipts.first?.level == .verified,
                desk.live == nil
            else { throw DiveError("第一句结果有误 " + desk.pilot.status) }
        }
        guard desk.voice.waiting, desk.voice.listening,
            (port == nil || (desk.pilot.active && desk.live === first && desk.pilot.steps == 0))
        else {
            throw DiveError("未进入连续指令待机")
        }
        let stale = desk.voice.inputCallback()
        print(
            "Follow-up first", desk.lastCommand, "active", desk.pilot.active, "waiting", desk.voice.waiting, "steps",
            desk.pilot.steps, "dispatch", desk.pilot.firstActionMS ?? -1, "verified",
            desk.pilot.receipts.first?.ms ?? -1, "elapsed", desk.pilot.elapsed)
        let clip = try AVAudioFile(forReading: URL(fileURLWithPath: ".build/live.aiff"))
        let format = clip.processingFormat
        let frames = AVAudioFrameCount(format.sampleRate / 50)
        guard let block = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { throw DiveError("回放准备失败") }
        block.frameLength = frames
        for channel in 0..<Int(format.channelCount) {
            block.floatChannelData?[channel].update(repeating: 0, count: Int(frames))
        }
        for _ in 0..<15 { desk.voice.feedTest(block) }
        try await sleepMS(75)
        guard desk.voice.waiting, (desk.live == nil || desk.live === first) else { throw DiveError("静音误触发") }
        var second: LiveTurn?
        var wakeMS: Int?
        let playback = Stopwatch()
        while clip.framePosition < clip.length && second?.finalWordsMS == nil {
            try clip.read(into: block)
            guard block.frameLength > 0 else { break }
            let end = Int(Double(clip.framePosition) * 1000 / format.sampleRate)
            try await sleepMS(max(0, end - playback.ms))
            if second?.finalWordsMS != nil { break }
            desk.voice.feedTest(block)
            await Task.yield()
            if second == nil, let active = desk.live, active !== first {
                second = active
                wakeMS = playback.ms
                guard !desk.pilot.active else { throw DiveError("旧任务未被打断") }
            }
        }
        guard let second else { throw DiveError("没有收到第二句 " + desk.notes) }
        if second.finalWordsMS == nil { desk.voice.finishTurn() }
        let wait = Stopwatch()
        while second.finalWordsMS == nil && wait.ms < 6000 && desk.voice.listening { try await sleepMS(5) }
        try await Bench.waitFor(desk.pilot)
        stale("停止", true, false)
        print(
            "Follow-up second", desk.lastCommand, "onset to switch", wakeMS ?? -1, "ms", "new PCM", second.audioBytes,
            "ignored", second.ignored,
            "dispatch", desk.pilot.firstActionMS ?? -1, "verified", desk.pilot.receipts.first?.ms ?? -1, "elapsed",
            desk.pilot.elapsed, "status", desk.pilot.status)
        guard desk.voice.waiting, desk.live == nil, desk.pilot.steps == 1,
            desk.studio.poster.place == .sea, desk.pilot.receipts.first?.level == .verified,
            desk.pilot.receipts.last?.level != .failed, (port == nil || second.ignored >= 1)
        else {
            throw DiveError("第二轮未通过核对 " + desk.notes)
        }
        desk.stop()
        guard !desk.voice.listening && !desk.voice.waiting else { throw DiveError("停止失败") }
        try await sleepMS(180)
        print("PASS · consecutive cloud turns, same scope, pending speech cleared on stop")
    }
    @available(macOS 26.0, *)
    static func run(port: UInt16) async throws {
        try await clickVoice(port: port)
        try await followUp(port: port)
        for path in ["seed", "correction", "refresh"] { try await checkSeed(port: port, path: path) }
        for vendor in LiveVendor.custom {
            let desk = Workbench()
            defer { desk.stop() }
            desk.pace = .fast
            desk.mode = .live
            let path = vendor == .openAI ? "openai" : "gemini"
            desk.liveOptions = LiveOptions(
                vendor: vendor, model: vendor.model,
                gateway: "ws://127.0.0.1:\(port)/\(path)", shareImage: true, shareAudio: true)
            let live = try desk.makeLive()
            live.start()
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: ".build/live.aiff"))
            var change: Task<Void, Never>?
            try await desk.voice.replay(file, forwarding: live.microphone()) {
                change = Task {
                    try? await sleepMS(420)
                    if !Task.isCancelled { desk.studio.edit(3) }
                }
            }
            change?.cancel()
            try await Bench.waitFor(desk.pilot)
            print(
                vendor.rawValue, desk.lastCommand, "connect", live.connectionMS ?? -1,
                "ms, PCM", live.audioBytes, "bytes, changed frames", live.frameCount, "ignored", live.ignored,
                "first proposal", desk.pilot.firstReadyMS ?? -1, "ms", desk.pilot.status, desk.notes)
            fflush(stdout)
            guard desk.studio.poster.place == .sea, desk.pilot.steps == 1, desk.pilot.answer == "已观察",
                live.ignored >= 2, live.frameCount >= 3, live.audioBytes > 15000, desk.liveStatus.isEmpty,
                desk.live == nil
            else { throw DiveError("实时会话验收失败 " + path) }
        }
        // Stop after dispatch, before a deliberately late tool result.
        let desk = Workbench()
        desk.mode = .live
        desk.liveOptions = LiveOptions(gateway: "ws://127.0.0.1:\(port)/stop")
        desk.send("我想看看海边的风景")
        guard let turn = desk.live else { throw DiveError("缺少取消测试会话") }
        let wait = Stopwatch()
        while turn.firstTicketMS == nil && wait.ms < 5000 { try await sleepMS(5) }
        try await sleepMS(60)
        guard turn.firstTicketMS != nil, desk.pilot.active else { throw DiveError("实时请求没有进入等待状态") }
        let latency = Stopwatch()
        desk.stop()
        let elapsed = latency.ms
        try await sleepMS(460)
        guard desk.live == nil, desk.liveStatus.isEmpty, !desk.pilot.active, desk.pilot.approval == nil,
            desk.studio.poster == Poster(), desk.pilot.steps == 0
        else { throw DiveError("已取消的实时动作仍有影响") }
        print("stop", elapsed, "ms, late replies applied", desk.pilot.steps)
        print("PASS · bidirectional audio and frames, new scene, stale ticket, execution feedback and disconnect")
    }
}
#endif
