#if DEBUG
import AVFoundation
import AppKit

/// A paced replay through the production microphone codec and session.
/// No system playback, microphone, accessibility input or personal window.
@MainActor enum DuplexCheck {
    static func asr() async throws {
        var settings = CloudSettings()
        settings.shareAudio = true
        let data = try packets("duplex-asr")
        let reader = TranscriptReader(request: try TranscriptWire.request(settings.voiceOptions(studio: false)))
        let watch = Stopwatch()
        for (index, chunk) in data.enumerated() {
            reader.push(chunk)
            try await sleepMS(max(1, (index + 1) * 20 - watch.ms))
        }
        let end = Stopwatch()
        let final = try await reader.finish(timeoutMS: 4000)
        print("ASR", data.count * 20, final.durationMS ?? 0, end.ms, "ms", final.text.count, "chars")
        if CommandLine.arguments.contains("--audit-fixture") { print(final.text) }
    }

    static func packets(_ name: String) throws -> [Data] {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: ".build/" + name + ".aiff"))
        let format = file.processingFormat
        guard file.length > 0, file.length < 1_200_000,
            let block = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate / 50))
        else { throw DiveError("回放数据不可用") }
        final class Buffer: @unchecked Sendable { var data = Data() }
        let result = Buffer()
        let converter = LivePCM(rate: 16_000) { packet in result.data.append(packet) }
        while file.framePosition < file.length {
            try file.read(into: block)
            guard block.frameLength > 0 else { break }
            guard converter.feed(block) else { throw DiveError("回放音频转换不完整") }
        }
        let rest = result.data.count % 640
        if rest != 0 { result.data.append(Data(count: 640 - rest)) }
        return stride(from: 0, to: result.data.count, by: 640).map {
            result.data.subdata(in: $0..<($0 + 640))
        }
    }

    /// Interrupt a real task after its first receipt, ask about progress,
    /// then explicitly resume without repeating the target or the goal.
    static func runResume() async throws {
        guard CommandLine.arguments.contains("--cloud") else { throw DiveError("此验收需要显式启用云端") }
        let desk = Workbench()
        desk.mode = .cloud
        desk.cloud.shareAudio = true
        desk.speak = false
        desk.pace = .fast
        let alternate = CommandLine.arguments.contains("--alternate")
        let first = try packets(alternate ? "duplex-resume-dune" : "duplex-resume-beach")
        let second = try packets("duplex-progress"), third = try packets("duplex-resume")
        let initial = Poster(place: alternate ? .dune : .sea)
        var expected = initial
        if alternate { expected.moon = false } else { expected.grid = true }
        let expectedActions = [initial.place.rawValue, alternate ? "月亮" : "网格"]
        let session = try desk.makeDuplex()
        let timer = Stopwatch(), silence = Data(count: 640)
        var actions = [String](), finals = [String](), bytes = [Int: Int](), finalTimes = [Int]()
        var cancellation: Int?
        let receive = session.onFinal, interrupt = session.onInterrupt
        desk.pilot.onApplied = { action, node in
            actions.append(action.op == .click ? node?.label ?? "?" : action.op.rawValue)
        }
        session.onInterrupt = {
            if desk.pilot.active && cancellation == nil { cancellation = timer.ms }
            interrupt()
        }
        session.onFinal = { goal, n in
            print("speech", finals.count + 1, timer.ms, goal)
            fflush(stdout)
            finals.append(goal)
            finalTimes.append(timer.ms)
            receive(goal, n)
        }
        session.onPCM = { data in bytes[finals.count, default: 0] += data.count }
        func send(_ data: Data) async throws {
            guard session.open else { throw DiveError(desk.notes) }
            session.push(data)
            try await sleepMS(20)
        }
        defer { desk.stop() }
        session.start()
        while !session.connected && session.open && timer.ms < 9000 { try await sleepMS(20) }
        guard session.connected else { throw DiveError("无法建立会话") }
        for _ in 0..<25 { try await send(silence) }
        for packet in first { try await send(packet) }
        let firstEnd = timer.ms
        while timer.ms < firstEnd + 19000 {
            if !finals.isEmpty && (!desk.pilot.active || desk.pilot.receipts.contains(where: { $0.level == .verified }))
            {
                break
            }
            try await send(silence)
        }
        let middle = timer.ms
        print(
            "begin", initial.place.rawValue, "first", middle - firstEnd, "actions", actions, "active",
            desk.pilot.active, "stage", desk.pilot.status)
        guard finals.count == 1, desk.pilot.active, actions == [expectedActions[0]], desk.studio.poster == initial
        else {
            throw DiveError("未在第一个真实回执后追问进度")
        }
        for packet in second { try await send(packet) }
        let secondEnd = timer.ms
        while timer.ms < secondEnd + 9500 && (bytes[2] ?? 0) <= 6400 { try await send(silence) }
        let progress = timer.ms - secondEnd
        let result = session.nativeAnswer
        let checked = result == desk.pilot.progressReport && result.contains("已核实 1 步") && result.contains("暂停")
        print(
            "progress", "cancel", (cancellation ?? middle) - middle, "answer", progress, "checked", checked, "steps",
            actions,
            "audio", bytes[2] ?? 0, "feedback", session.feedbackCount, "caption", result.brief())
        fflush(stdout)
        guard finals.count == 2, TaskControl(finals[1]) == .progress, checked, cancellation != nil,
            !desk.pilot.active, desk.pilot.approval == nil, actions == [expectedActions[0]],
            desk.studio.poster == initial, (bytes[2] ?? 0) > 6400, session.feedbackCount == 1
        else {
            throw DiveError("追问进度时未正确暂停、核对或收到语音反馈")
        }
        // Wait a moment while it is speaking. The user can barge in.
        for _ in 0..<24 { try await send(silence) }
        for packet in third { try await send(packet) }
        let lastEnd = timer.ms
        while timer.ms < lastEnd + 26000 {
            if finals.count >= 3 && !desk.pilot.active && ((bytes[3] ?? 0) > 6400 || !desk.pilot.goalVerified) { break }
            try await send(silence)
        }
        let asr = (finalTimes.count == 3 ? finalTimes[2] - lastEnd : -1)
        print(
            "resume", "ASR", asr, "action", desk.pilot.firstActionMS ?? -1, "elapsed", desk.pilot.elapsed,
            "actions", actions, "verified", desk.pilot.goalVerified, "correct", desk.studio.poster == expected,
            "undos", desk.studio.undoStack.count, "frames", session.frameCount, "audio", bytes[3] ?? 0,
            "feedback", session.feedbackCount, "turns", session.turnCount, "status", desk.pilot.status)
        for receipt in desk.pilot.receipts { print(receipt.ms, receipt.level.rawValue, receipt.text.brief()) }
        guard finals.count == 3, TaskControl(finals[2]) == .resume, session.open, session.turnCount == 3,
            session.frameCount >= 3, session.feedbackCount == 2, (bytes[3] ?? 0) > 6400, !desk.pilot.active,
            desk.pilot.goalVerified, desk.studio.poster == expected, desk.studio.undoStack.count == 2,
            actions == expectedActions
        else { throw DiveError("继续后目标未核实或操作次数不正确") }
        desk.stop()
        await session.waitUntilClosed()
        guard !session.open, desk.duplex == nil else { throw DiveError("会话未关闭") }
        print("PASS · progress from receipts, new plan, no repeated input")
    }

    /// The request contains no place name. All three scenes are shuffled
    /// after the executable has started. Only the scorer knows the target.
    static func runHistory() async throws {
        guard CommandLine.arguments.contains("--cloud") else { throw DiveError("此验收需要显式启用云端") }
        let desk = Workbench()
        desk.mode = .cloud
        desk.cloud.shareAudio = true
        desk.speak = false
        desk.pace = .fast
        var places = Poster.Place.allCases.shuffled()
        // A counterbalanced replay can force a different first picture.
        // No order or target is provided to any production interface.
        if let index = CommandLine.arguments.firstIndex(of: "--rotation"), index + 1 < CommandLine.arguments.count,
            let rotation = Int(CommandLine.arguments[index + 1]), places.indices.contains(rotation)
        {
            let all = Poster.Place.allCases
            places = Array(all[rotation...]) + Array(all[..<rotation])
        }
        let titles = ["旅途", "归来", "在路上", "日光", "远方", "周末"].shuffled()
        // In the live variant the view changes *during* the sentence. One
        // change puts onset at position two. Four changes would evict it
        // altogether in an ordinary three-picture rolling buffer.
        let atSpeech = CommandLine.arguments.contains("--onset")
        let indexed = CommandLine.arguments.contains("--indexed")
        let seconds = CommandLine.arguments.contains("--seconds")
        let compare = CommandLine.arguments.contains("--compare-frames")
        let pictures = CommandLine.arguments.contains("--pictures")
        let moving = CommandLine.arguments.contains("--moving")
        guard !pictures || (compare && !seconds), !moving || compare else { throw AgentRecord.invalid }
        guard !(atSpeech && indexed), !(seconds || compare) || indexed else { throw AgentRecord.invalid }
        desk.cloud.indexFrames = indexed
        let count = indexed ? 3 : atSpeech ? (CommandLine.arguments.contains("--brief") ? 1 : 4) : 0
        let request = try packets(
            compare
                ? (seconds ? "compare-times" : pictures ? "compare-pictures" : "compare-frames")
                : indexed
                    ? (seconds ? "duplex-seconds" : "duplex-number") : atSpeech ? "duplex-onset" : "duplex-history")
        desk.studio.poster = Poster(place: places[0], title: titles[0])
        let session = try desk.makeDuplex()
        defer { desk.stop() }
        let timer = Stopwatch()
        var finalTime: Int?, historyAtRequest = 0, anchor: Int?
        var viewsAtRequest = 0
        var sent = [Int](), spokenAt: Int?, referenced: Int?, offset: Int?
        var other: PictureHistory.Snapshot.Timed?
        if indexed {
            let frame = session.onFrame
            session.onFrame = { data, n in
                sent.append(timer.ms)
                frame(data, n)
            }
            let interrupt = session.onInterrupt
            session.onInterrupt = {
                if spokenAt == nil { spokenAt = timer.ms }
                interrupt()
            }
        }
        let receive = session.onFinal
        if atSpeech && CommandLine.arguments.contains("--audit-fixture") {
            let partial = session.onPartial
            session.onPartial = { [weak session] value in
                print("fixture partial", timer.ms, value.brief(72), "quiet", session?.sinceVoice?.ms ?? -1)
                partial(value)
            }
        }
        session.onFinal = { [weak session] text, turn in
            print("utterance", text.brief(160))
            let snapshot = session?.history(for: text)
            historyAtRequest = snapshot?.changes.count ?? 0
            anchor = snapshot?.speechStartFrame
            referenced = snapshot?.timed?.sent
            offset = snapshot?.timed?.beforeMS
            other = snapshot?.second
            viewsAtRequest = session?.frameCount ?? 0
            finalTime = timer.ms
            receive(text, turn)
        }
        session.start()
        let silence = Data(count: 640)
        func send(_ data: Data) async throws {
            guard session.open else { throw DiveError(desk.notes) }
            session.push(data)
            try await sleepMS(20)
        }
        while !session.connected && session.open && timer.ms < 9000 { try await sleepMS(20) }
        guard session.connected else { throw DiveError("未连接到实时服务") }
        let initial = atSpeech ? 2 : places.count
        for i in 0..<initial {
            desk.studio.poster = Poster(place: places[i], title: titles[i])
            let wait = Stopwatch()
            while wait.ms < 2300 && session.frameCount <= i { try await send(silence) }
            guard session.frameCount > i else { throw DiveError("视频帧未到达") }
            // Hold the middle view across the 2s lookback point, then
            // change it before speech and three more times during speech.
            let hold = compare && seconds && i == 0 ? 152 : indexed && i == 1 ? 124 : 38
            for _ in 0..<hold { try await send(silence) }
        }
        let target = places[atSpeech || indexed ? 1 : 0]
        let expected = Poster(place: target, title: titles[initial + count - 1])
        var changed = 0
        for (index, block) in request.enumerated() {
            if changed < count && index == 48 + 46 * changed {
                // Rendered changes come from outside the agent. The answer
                // must retain the latest title even though it came later.
                let alternate = changed.isMultiple(of: 2) ? places[2] : places[0]
                desk.studio.poster = Poster(place: alternate, title: titles[initial + changed])
                changed += 1
            }
            try await send(block)
        }
        let end = timer.ms
        var updates = 0
        var external = desk.studio.poster
        while timer.ms < end + 30_000
            && (finalTime == nil || desk.pilot.active || session.feedbackCount == 0 || session.playedBytes < 6400)
        {
            if compare, finalTime != nil, historyAtRequest != 2, !desk.pilot.active { break }
            if moving, let finalTime, desk.pilot.active, updates < 4, timer.ms - finalTime > 140 + 560 * updates {
                external = Poster(place: places[updates % places.count], title: "动态画面 " + String(updates + 1))
                desk.studio.poster = external
                updates += 1
            }
            try await send(silence)
        }
        print(
            "story", places.map(\.rawValue), "target", expected.place.rawValue, "result",
            desk.studio.poster.place.rawValue,
            "history", historyAtRequest, "uplink", session.frameCount, "ASR", finalTime.map { $0 - end } ?? -1,
            "firstAction", desk.pilot.firstActionMS ?? -1, "elapsed", desk.pilot.elapsed,
            "steps", desk.pilot.steps, "verified", desk.pilot.goalVerified, "feedback", session.feedbackCount,
            "down", session.playedBytes, "status", desk.pilot.status)
        if compare {
            // Ask in reverse order so a parser or a model that silently
            // assumes chronology cannot get credit. No production code
            // receives the expected titles or an answer set.
            let reply = desk.pilot.answer
            let observed = titles.compactMap { name in
                reply.range(of: name).map { (name, $0.lowerBound) }
            }.sorted { $0.1 < $1.1 }.map(\.0)
            let expectedNames = [titles[1], titles[0]]
            let current = moving ? external : Poster(place: places[2], title: titles[initial + count - 1])
            print(
                "compared", seconds ? "seconds" : pictures ? "pictures" : "number", "sent", sent, "onset",
                spokenAt ?? -1,
                "references", referenced ?? -1, other?.sent ?? -1, "offsets", offset ?? -1, other?.beforeMS ?? -1,
                "expected", expectedNames, "observed", observed, "answer", reply.brief(120),
                "untouched", desk.studio.poster == current, "updates", updates, "replans", desk.pilot.replans)
            guard let spokenAt, let offset, let other, indexed, sent.count >= initial + count,
                !moving || (updates > 0 && sent.count > initial + count && desk.pilot.replans == 0),
                changed == count, viewsAtRequest == initial + count, referenced == 2, other.sent == 1,
                abs(spokenAt - sent[1] - offset) <= 60, abs(spokenAt - sent[0] - other.beforeMS) <= 60,
                !seconds
                    || (sent[0] <= spokenAt - 5000 && sent[1] > spokenAt - 5000 && sent[1] <= spokenAt - 2000
                        && sent[2] > spokenAt - 2000),
                session.open, session.turnCount == 1, historyAtRequest == 2, observed == expectedNames,
                !desk.pilot.active, desk.pilot.steps == 0, desk.studio.poster == current, desk.studio.undoStack.isEmpty,
                session.feedbackCount == 1, session.playedBytes >= 6400
            else { throw DiveError("两张历史画面的时间、答案顺序或只读约束未通过") }
            desk.stop()
            await session.waitUntilClosed()
            print("PASS · two named past images, reverse request order, read only, one spoken reply")
            return
        }
        if atSpeech {
            print("timing overlap", desk.pilot.overlapMS, "firstToken", desk.pilot.firstTokenMS ?? -1)
            print(
                "onset changes", changed, "viewsAtRequest", viewsAtRequest, "anchor", anchor ?? 0,
                "titleRetained", desk.studio.poster.title == expected.title)
            guard changed == count, anchor == (count == 1 ? 2 : 1), viewsAtRequest == initial + count else {
                throw DiveError("说话期间的画面或起点未完整记录")
            }
        }
        if indexed {
            print(
                "indexed", seconds ? "seconds" : "number", "sent", sent, "onset", spokenAt ?? -1,
                "reference", referenced ?? -1, "msBefore", offset ?? -1, "viewsAtRequest", viewsAtRequest,
                "preserved", desk.studio.poster == expected)
            guard changed == count, viewsAtRequest == initial + count, referenced == 2, sent.count >= initial + count,
                let spokenAt, let offset, abs(spokenAt - sent[1] - offset) <= 60,
                !seconds || (sent[1] <= spokenAt - 2000 && sent[2] > spokenAt - 2000)
            else { throw DiveError("时钟回放与独立发送记录不符") }
        }
        guard session.open, session.turnCount == 1, session.frameCount > initial + count,
            historyAtRequest == (indexed ? 1 : 3),
            desk.pilot.goalVerified, !desk.pilot.active, desk.pilot.steps == 1,
            desk.studio.poster == expected, desk.studio.undoStack.count == 1, session.feedbackCount == 1,
            session.playedBytes >= 6400
        else { throw DiveError("早前画面指代任务未全部通过") }
        desk.stop()
        await session.waitUntilClosed()
        print("PASS · speech refers to a prior picture; one verified action with the current title intact")
    }

    static func input(for desk: Workbench, session: DuplexSession, queued: Bool) -> (Data) throws -> Void {
        // Replay through the real converter and tap-to-UI queue. This
        // feeds owned sample buffers, never a microphone or speaker.
        let stream =
            queued
            ? DuplexInput(session: session) { [weak desk] in
                desk?.voice.problem = "模拟音频队列溢出"
            } : nil
        if let stream { desk.voice.attachTestStream(stream) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)
        return { packet in
            guard session.open else { throw DiveError(desk.notes) }
            if let stream {
                guard let format, let buffer = StreamPlayer.samples(packet, format: format) else {
                    throw DiveError("无法模拟实时音频缓冲区")
                }
                stream.feed(buffer)
            } else {
                session.push(packet)
            }
        }
    }

    // The first server item is still open when the user speaks again.
    // Record the admission boundary before any planner can see the text.
    static func pendingCorrection(_ port: UInt16) async throws {
        let options = LiveOptions(
            vendor: .seed, model: LiveVendor.seed.model,
            gateway: "ws://127.0.0.1:\(port)/revised", shareImage: true, shareAudio: true)
        let session = try DuplexSession(
            options: options, scope: "studio", picture: LivePicture(studio: Studio()), validate: {})
        defer { session.close() }
        var finals = [String](), partials = [String]()
        var played = Data(), captions = [String]()
        session.onPCM = { played.append($0) }
        session.onCaption = { captions.append($0) }
        session.onFinal = { [weak session] text, turn in
            finals.append(text)
            // Stand in for a fresh read-only answer. Native audio that
            // arrived before the corrected transcript is not its source.
            guard let session, !session.canAnswerNatively else { return }
            session.report("已收到新问题", for: turn)
        }
        session.onPartial = { partials.append($0) }
        let timer = Stopwatch()
        session.start()
        while !session.connected && session.open && timer.ms < 5000 { try await sleepMS(10) }
        guard session.connected else { throw DiveError("本机转写回放连接失败") }
        let voiced = Data(repeating: 12, count: 640), quiet = Data(count: 640)
        func play(_ data: Data, packets: Int) async throws {
            for _ in 0..<packets {
                guard session.open else { throw DiveError("本机转写回放意外中断") }
                session.push(data)
                try await sleepMS(20)
            }
        }
        try await play(voiced, packets: 12)
        try await play(quiet, packets: 24)
        guard partials == ["旧请求"], finals.isEmpty else { throw DiveError("未收到首句暂定事件") }
        try await play(voiced, packets: 12)
        try await play(quiet, packets: 30)
        let wait = Stopwatch()
        while session.open && session.receivedBytes < 3200 && wait.ms < 1200 { try await sleepMS(15) }
        session.close()
        await session.waitUntilClosed()
        print(
            "pending correction", partials, "admitted", finals, "captions", captions,
            "received", session.receivedBytes, "played", played.count)
        guard partials == ["旧请求", "现在是什么画面？"], finals == ["现在是什么画面？"], session.turnCount == 1 else {
            throw DiveError("定稿迟到时误收旧请求或丢失修正")
        }
        guard captions == ["已收到新问题"], played == Data(repeating: 7, count: 640),
            session.receivedBytes == 3200, session.feedbackCount == 1
        else { throw DiveError("前后两次回复的音频或字幕混淆") }
        print("PASS · only the correction reached the planner, only its verified reply played")
    }

    static func run(port: UInt16? = nil, interrupt: Bool = false) async throws {
        if let port, CommandLine.arguments.contains("--pending-correction") {
            return try await pendingCorrection(port)
        }
        let desk = Workbench()
        desk.mode = .cloud
        desk.cloud.shareAudio = true
        desk.speak = false
        desk.pace = .fast
        if CommandLine.arguments.contains("--cold") { desk.cloud.prepareWhileSpeaking = false }
        desk.cloud.prepareChecks = CommandLine.arguments.contains("--prepare-checks")
        let during = port == nil && CommandLine.arguments.contains("--during")
        let follow = port == nil && !during && !interrupt && CommandLine.arguments.contains("--refer")
        let desert = CommandLine.arguments.contains("--alternate")
        let suggestion = desert ? "suggest-dune" : "suggest-sea"
        let first = try packets(
            follow ? suggestion : during ? "duplex-in-progress" : (interrupt ? "seed-task" : "duplex-question"))
        let second = try packets(
            follow ? "use-suggestion" : during ? "duplex-change" : (interrupt ? "command" : "seed-task"))
        var answerNames = [String]()
        var namedReplies = [[String]]()
        var statedGoal = ""
        var interruptedAtStep: Int?
        var actions = [String]()
        desk.pilot.onApplied = { op, target in actions.append(op.op.rawValue + " " + (target?.label ?? "")) }
        let session: DuplexSession
        if let port {
            let options = LiveOptions(
                vendor: .seed, model: LiveVendor.seed.model,
                gateway: "ws://127.0.0.1:\(port)/duplex", shareImage: true, shareAudio: true)
            session = try DuplexSession(
                options: options, scope: "studio", picture: LivePicture(studio: desk.studio), rememberPictures: true,
                validate: {})
            desk.bind(session)
        } else {
            guard CommandLine.arguments.contains("--cloud") else { throw DiveError("真实会话需要显式启用云端") }
            session = try desk.makeDuplex()
        }
        defer { desk.stop() }
        let timer = Stopwatch()
        var replies = [String](), finals = [Int](), firstPCM = [Int: Int](), bytes = [Int: Int](), cancelledAt: Int?
        let onWords = session.onFinal, onInterrupt = session.onInterrupt
        let onNames = session.onAnswerNames
        session.onAnswerNames = { [weak desk] names in
            onNames(names)
            if let desk, let names {
                answerNames = names.visible(in: Scene(scope: "studio", nodes: desk.studio.nodes))
                namedReplies.append(answerNames)
            }
        }
        let partial = session.onPartial
        session.onPartial = { [weak session] value in
            print("synthetic", timer.ms, "partial", value.brief(), "quiet", session?.sinceVoice?.ms ?? -1)
            partial(value)
        }
        session.onTrace = {
            print("wire", $0)
            fflush(stdout)
        }
        session.onFinal = { goal, turn in
            print("final", timer.ms, "turn", turn, goal)
            // A recognizer may restart an unfinished utterance. Its
            // generation token is not an ordinal for completed turns.
            if finals.count == 1 { statedGoal = goal }
            finals.append(timer.ms)
            onWords(goal, turn)
        }
        session.onPCM = { pcm in
            let turn = finals.count
            if firstPCM[turn] == nil { firstPCM[turn] = timer.ms }
            bytes[turn, default: 0] += pcm.count
        }
        session.onInterrupt = {
            if desk.pilot.active {
                interruptedAtStep = desk.pilot.steps
                cancelledAt = timer.ms
            }
            onInterrupt()
        }
        let feed = input(
            for: desk, session: session, queued: port != nil || CommandLine.arguments.contains("--capture-queue"))
        session.start()
        let silence = Data(count: 640)
        func send(_ packet: Data) async throws {
            try feed(packet)
            try await sleepMS(20)
        }
        while !session.connected && session.open && timer.ms < 9000 { try await sleepMS(20) }
        guard session.connected else { throw DiveError("无法建立会话 " + desk.notes) }
        if port != nil {
            // Exercise keyboard takeover against an out-of-order provider.
            // The peer must receive zeros in place of the loud test packet.
            desk.editDraft("修改中")
            for _ in 0..<10 { try await send(Data(repeating: 0x22, count: 640)) }
            // End the edit before the consumer sees this second burst.
            // The server must still receive silence for all five packets.
            for _ in 0..<5 { try feed(Data(repeating: 0x22, count: 640)) }
            desk.editDraft("")
            for _ in 0..<24 { try await send(silence) }
            guard session.open, finals.isEmpty, bytes.isEmpty, desk.studio.undoStack.isEmpty,
                !desk.pilot.active, session.turnCount == 0
            else { throw DiveError("编辑时收到了旧回复") }
        }
        for _ in 0..<25 { try await send(silence) }
        for block in first { try await send(block) }
        let firstEnd = timer.ms
        if port == nil, CommandLine.arguments.contains("--endpoint"), !session.requestSpeechEnd() {
            throw DiveError("未能请求本句定稿")
        }
        while session.open && timer.ms < firstEnd + (during ? 18000 : 6500) {
            // Do not delay the executor to make an interruption easier.
            // Wait for a real receipt and start speaking at the next packet.
            if during {
                if !finals.isEmpty
                    && (!desk.pilot.active || desk.pilot.receipts.contains(where: { $0.level == .verified }))
                {
                    break
                }
            } else if !finals.isEmpty && (interrupt || (bytes[1] ?? 0) > 4800) && (!follow || !answerNames.isEmpty) {
                break
            }
            try await send(silence)
        }
        replies.append(session.nativeAnswer)
        print(
            "turn1", "after-clip", finals.first.map { $0 - firstEnd } ?? -1, "ms", "PCM", bytes[1] ?? 0,
            "active", desk.pilot.active, "frames", session.frameCount, "caption", session.nativeAnswer.brief())
        guard !finals.isEmpty else {
            print(
                "diagnostic", "open", session.open, "received", session.receivedBytes, "uploaded", session.audioBytes,
                desk.notes)
            throw DiveError("实时服务未定稿首句")
        }
        if during {
            print(
                "midpoint", desk.pilot.steps, desk.pilot.active, "first dispatch", desk.pilot.firstActionMS ?? -1,
                actions)
            guard desk.pilot.active, desk.pilot.steps == 1, desk.studio.poster == Poster(place: .sea) else {
                throw DiveError("旧任务未按顺序走到可打断的阶段")
            }
        }
        if follow {
            print("last answer names", answerNames, "expected", desert ? "沙丘" : "海岸")
            guard answerNames == [desert ? "沙丘" : "海岸"], actions.isEmpty else {
                throw DiveError("上一轮未给出唯一匹配的名称，不能计作对话回指成功")
            }
        }
        let correction = timer.ms
        for packet in second { try await send(packet) }
        let secondEnd = timer.ms
        if port == nil, CommandLine.arguments.contains("--endpoint"), !session.requestSpeechEnd() {
            throw DiveError("未能请求本句定稿")
        }
        let framesNeeded = during ? 3 : 2
        while session.open && timer.ms < secondEnd + (during ? 28_000 : 17_000) {
            if finals.count >= 2 && !desk.pilot.active && session.frameCount >= framesNeeded && (bytes[2] ?? 0) > 6000
                && session.feedbackCount > 0
            {
                if timer.ms - (firstPCM[2] ?? timer.ms) > 550 { break }
            }
            // A real microphone keeps producing silence. VAD cannot infer
            // end-of-speech from a paused source or a busy polling loop.
            try await send(silence)
        }
        replies.append(session.nativeAnswer)
        print(
            "turn2", "after-clip", finals.count == 2 ? finals[1] - secondEnd : -1, "ms",
            "takeover", cancelledAt.map { $0 - correction } ?? -1, "frames", session.frameCount,
            "PCM in", session.audioBytes, "down", session.receivedBytes, "admitted", session.playedBytes,
            "replies", replies.map { $0.brief() }, "feedback", session.feedbackCount, "first PCM", firstPCM,
            "per-turn bytes", bytes,
            "turns", session.turnCount, "overlap", desk.pilot.overlapMS, "action", desk.pilot.firstActionMS ?? -1,
            desk.pilot.status, desk.notes)
        for receipt in desk.pilot.receipts { print(receipt.ms, receipt.level.rawValue, receipt.text.brief()) }
        if port != nil {
            guard namedReplies == [["雪山"]] else {
                throw DiveError("实时字幕串入另一轮记忆，或遗漏定稿前到达的完整回答")
            }
            guard bytes[1] == 9216, bytes[2] == 9216, session.receivedBytes == 27_648,
                session.playedBytes == 18_432
            else { throw DiveError("中断前的过期语音包进入了播放队列") }
        }
        let expected =
            during ? Poster(place: .sea, stars: false) : Poster(place: interrupt || (follow && !desert) ? .sea : .dune)
        if follow {
            print(
                "reference result", desk.studio.poster.place.rawValue, "steps", actions, "verified",
                desk.pilot.goalVerified,
                "elapsed", desk.pilot.elapsed)
            guard !statedGoal.isEmpty, !statedGoal.contains("海岸"), !statedGoal.contains("沙丘"),
                actions == ["click " + expected.place.rawValue], desk.pilot.goalVerified,
                desk.studio.undoStack.count == 1, session.feedbackCount == 1
            else {
                throw DiveError("语音问答未正确传递到下一次操作")
            }
        }
        if during {
            print("interrupted after", interruptedAtStep ?? -1, "steps", actions, "verified", desk.pilot.goalVerified)
            guard interruptedAtStep == 1, desk.pilot.steps == 1, desk.pilot.goalVerified,
                actions == ["click 海岸", "click 星光"],
                desk.studio.undoStack.count == 2, session.feedbackCount == 1
            else {
                throw DiveError("收到打断后仍有旧动作，或新指令的结果未被核实")
            }
        }
        guard session.open, session.turnCount == 2, session.frameCount >= framesNeeded, !desk.pilot.active,
            session.audioBytes > 64_000, session.feedbackCount > 0, (bytes[2] ?? 0) > 6000,
            desk.studio.poster == expected,
            during
                || (interrupt
                    ? (cancelledAt != nil && desk.studio.undoStack.count == 1 && replies.last?.contains("海岸") == true
                        && replies.last?.contains("沙漠") == false) : (bytes[1] ?? 0) > 0 && !replies[0].isEmpty)
        else { throw DiveError("持续对话回放未达到所有要求") }
        desk.stop()
        await session.waitUntilClosed()
        guard !session.open, !desk.pilot.active, desk.duplex == nil else { throw DiveError("会话未关闭") }
        print("PASS · one connection, two utterances, changed video, cloud PCM reply and task feedback")
    }
}
#endif
