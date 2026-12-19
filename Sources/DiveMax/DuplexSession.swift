import Foundation

/// One microphone session, many independent tasks. Only an authenticated
/// final user transcript can reach onFinal. Neither the response audio nor
/// a tool call can directly invoke Pilot or approve a desktop action.
@MainActor
final class DuplexSession {
    let scope: String
    private let wire: LiveWire
    private let picture: LivePicture?
    let supportsPlanning: Bool
    var liveProducer: WindowCaptureLease? {
        guard open, connected, picture?.scope == scope else { return nil }
        return picture?.liveProducer
    }
    func planningSnapshot() async throws -> Scene? {
        guard open, connected, speech.hearing, supportsPlanning else { return nil }
        try validate()
        return try await picture?.planningSnapshot()
    }
    private let transport: URLSession
    private let socket: URLSessionWebSocketTask
    private let validate: () throws -> Void
    private var reader: Task<Void, Never>?
    private var closing: Task<Void, Never>?
    func waitUntilClosed() async { await closing?.value }
    private var writer: Task<Void, Never>?
    private var camera: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var feedbackTimer: Task<Void, Never>?
    private var mailbox = MediaOutbox()
    private var timeline: PictureHistory?
    private var pendingSelection: (jpeg: Data, names: [String])?
    func history(for goal: String) -> PictureHistory.Snapshot? {
        guard open, connected, supportsPlanning else { return nil }
        return timeline?.snapshot(for: goal, spokenTurn: submittedTurn)
    }
    var markedFrame: Int? {
        guard open, connected, supportsPlanning else { return nil }
        return timeline?.mark
    }

    @discardableResult
    func markFrame(_ number: Int?) -> Bool {
        guard open, connected, supportsPlanning, (try? validate()) != nil else { return false }
        return timeline?.setMark(number) == true
    }

    func markCurrent(turn: Int?) -> Int? {
        guard open, connected, supportsPlanning, turn == submittedTurn, (try? validate()) != nil else { return nil }
        return timeline?.markCurrent(turn: turn)
    }
    var availableFrames: [Int] {
        guard open, connected, supportsPlanning else { return [] }
        return timeline?.availableFrames ?? []
    }

    func picture(_ n: Int) -> (jpeg: Data, ageMS: Int)? {
        guard open, connected, supportsPlanning else { return nil }
        return timeline?.picture(n)
    }
    private var recentImage: Stopwatch?
    private var clock = Stopwatch()
    private var lastActivity = Stopwatch()
    let microphone = MicrophoneCapture()
    private var gate = SpeechOnset()
    private var speech = Utterance()
    private var integrity = SpeechIntegrity()
    private let reviewRequest: URLRequest?
    private var secondReader: TranscriptReader?
    private var reviewing: Task<Void, Never>?
    private var reviewDraft: String?
    private var reviewID: UUID?
    // Agreement can suppress a speculative request. It never replaces the
    // primary transcript, supplies content or relaxes the final equality test.
    static func agrees(_ partial: String, with review: String?) -> Bool? {
        guard let review, !review.isEmpty else { return nil }
        func words(_ text: String) -> String { text.filter { !"，。".contains($0) } }
        return words(partial) == words(review)
    }
    func allowsPreparation(_ partial: String) -> Bool {
        guard open, speech.hearing else { return false }
        return Self.agrees(partial, with: reviewDraft) != false
    }
    #if DEBUG
    var draftSpelling: String? { open && speech.hearing && secondReader != nil ? reviewDraft : nil }
    #endif
    private var preRoll = AudioPreroll()
    private(set) var recoveredTurn: Int?
    private(set) var composing = false
    private var waitingForQuiet = false
    private var holdingAudio: Bool { composing || waitingForQuiet }
    private var previousReplies = Set<String>()
    private var activeReply = ""
    private var speaking = false
    private var pendingCall: String?
    private var answered = Set<String>()
    private var taskResult: String?
    private var responseEnabled = false
    private var finishedCaption = false
    private var early = EarlyResponse()
    private var deliveredTurn: Int?
    private var finalAt: Stopwatch?
    private var submittedTurn: Int?
    private var revisedTurn: Int?
    private(set) var open = true
    private(set) var connected = false
    private(set) var frameCount = 0
    private(set) var audioBytes = 0
    private(set) var receivedBytes = 0
    private(set) var playedBytes = 0
    private(set) var interruptions = 0
    private(set) var nativeAnswer = ""
    private(set) var firstAudioMS: Int?
    private(set) var turnCount = 0
    private(set) var feedbackCount = 0
    var generation: Int { speech.generation }
    var canAnswerNatively: Bool { responseEnabled && picture != nil }
    var sinceVoice: Stopwatch? { gate.lastVoice }
    var onInterrupt: () -> Void = {}
    var onPartial: (String) -> Void = { _ in }
    var onUncertain: (String) -> Void = { _ in }
    var onFinal: (String, Int) -> Void = { _, _ in }
    var onCaption: (String) -> Void = { _ in }
    var onAnswerNames: (AnswerMentions?) -> Void = { _ in }
    var onFrame: (Data, Int) -> Void = { _, _ in }
    var onPCM: (Data) -> Void = { _ in }
    var flushPCM: () -> Void = {}
    var onStatus: (String) -> Void = { _ in }
    var onFailure: (String) -> Void = { _ in }
    var busy: () -> Bool = { false }
    #if DEBUG
    var onTrace: ((String) -> Void)?
    // Only set by the isolated replay harness to exercise damaged finals.
    var testFinal: ((String) -> String)?
    #endif

    init(
        options: LiveOptions, scope: String, picture: LivePicture?, rememberPictures: Bool = false,
        checkTranscript: Bool = false, indexFrames: Bool = false,
        validate: @escaping () throws -> Void
    ) throws {
        guard options.vendor == .seed, options.shareAudio, options.shareImage == (picture != nil), !scope.isEmpty else {
            throw DiveError("实时对话的语音和窗口权限不匹配")
        }
        let request = try options.request()
        supportsPlanning = options.gateway == CloudSettings.realtime
        reviewRequest = checkTranscript ? try TranscriptWire.request(options) : nil
        self.scope = scope
        self.picture = picture
        // Retention is opt-in and scoped to an active video stream.
        // It grants no planner access to cloud credentials.
        if rememberPictures, picture != nil { timeline = PictureHistory(scope: scope, indexed: indexFrames) }
        self.validate = validate
        wire = LiveWire(options)
        transport = Transport.session()
        socket = transport.webSocketTask(with: request)
        socket.maximumMessageSize = 2_000_000
    }

    func start() {
        guard open, reader == nil else { return }
        clock = Stopwatch()
        lastActivity = clock
        onStatus("连接胜算云 · 实时对话")
        let socket = self.socket, video = picture != nil
        socket.resume()
        reader = Task { [weak self] in
            do {
                let intro = try HTTPPlanner.json(DuplexWire.setup(video: video))
                try await socket.send(.string(intro))
                while !Task.isCancelled {
                    let message = try await socket.receive()
                    let data: Data
                    switch message {
                    case .string(let text): data = Data(text.utf8)
                    case .data(let bytes): data = bytes
                    @unknown default: throw DiveError("未知的实时数据格式")
                    }
                    guard let self, self.open else { return }
                    #if DEBUG
                    if let report = self.onTrace,
                        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                        let type = json["type"] as? String, !type.hasSuffix("audio.delta")
                    {
                        report(
                            "\(self.clock.ms) \(type) id=\(json["item_id"] != nil) reply=\(json["response_id"] != nil)")
                    }
                    #endif
                    #if DEBUG
                    if let report = self.onTrace,
                        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                        json["type"] == nil
                    {
                        report("envelope fields " + json.keys.sorted().joined(separator: ","))
                    }
                    #endif
                    let event = try DuplexWire.decode(data)
                    if case .audio(_, let bytes) = event { self.receivedBytes += bytes.count }
                    try self.handle(event)
                }
            } catch { self?.fail(error) }
        }
        deadline = Task { [weak self] in
            do {
                while true {
                    try await sleepMS(350)
                    guard let self, self.open else { return }
                    try self.validate()
                    if !self.connected && self.clock.ms > 10_000 { throw DiveError("实时会话连接超时") }
                    if self.clock.ms > 600_000 { throw DiveError("实时对话已达 10 分钟上限，麦克风已关闭") }
                    if self.lastActivity.ms > 75_000 && !self.busy() {
                        throw DiveError("连续 75 秒没有对话，已关闭麦克风和共享")
                    }
                    self.notify()
                    self.drain()
                }
            } catch { self?.fail(error) }
        }
    }

    private func capture() {
        guard let picture, camera == nil else { return }
        let scope = self.scope
        camera = Task(priority: .utility) { [weak self] in
            do {
                while !Task.isCancelled {
                    let nextCheck = ContinuousClock.now.advanced(by: .milliseconds(515))
                    let signal = picture.signal
                    let seen = signal?.revision
                    try self?.validate()
                    if let jpeg = try await picture.changed() {
                        guard picture.scope == scope else { throw DiveError("所选窗口已改变，停止视频流") }
                        let selection = picture.selectedNames
                        let image = try await Task.detached(priority: .userInitiated) {
                            try Frame.transmissionJPEG(jpeg)
                        }.value
                        try Task.checkCancellation()
                        guard let self, self.open else { return }
                        if self.timeline != nil { self.pendingSelection = (image, selection) }
                        try self.enqueue(.image(image))
                    } else if let signal, let seen {
                        // An idle sample spent no video slot. Respond to
                        // changes immediately and still refresh AX on a
                        // deadline if only the accessibility tree changes.
                        try await signal.wait(after: seen, until: nextCheck)
                        // Give a just-finished input's receipt and any
                        // microphone packets priority over the next render.
                        await Task.yield()
                        continue
                    }
                    // Sampling and encoding count toward the frame period.
                    // The writer separately enforces the wire limit.
                    try await Task.sleep(until: nextCheck, clock: .continuous)
                }
            } catch { self?.fail(error) }
        }
    }

    #if DEBUG
    // Synthetic streams use the identical detector without a device tap.
    func push(_ pcm: Data) {
        guard open else { return }
        _ = consume(microphone.receive(pcm))
    }
    #endif

    func consume(_ packet: MicrophoneCapture.Packet) -> Bool {
        let delivery = microphone.consume(packet)
        guard delivery != .closed else { return false }
        gate = packet.gate
        push(packet, muted: delivery == .mute)
        return true
    }

    private func push(_ packet: MicrophoneCapture.Packet, muted: Bool) {
        let pcm = packet.data
        guard open else { return }
        do {
            if muted || holdingAudio {
                waitingForQuiet = gate.recentlyVoiced
                // Retain WSS and the video timeline. Never send the user's
                // speech (or a tail of it) while a keyboard edit owns input.
                try enqueue(.audio(Data(count: pcm.count)))
                return
            }
            let wasHearing = speech.hearing
            let decision = speech.advance(gate)
            if decision == .restart {
                integrity.split()
                timeline?.beganSpeaking(turn: generation, at: packet.referenceTime)
                try interrupt()
            } else if case .deliver(let text) = decision {
                try deliverFinal(text)
                guard open else { return }
            } else if wasHearing && !speech.hearing {
                try rejectSpeech("语音分段不清，未执行。请重新说完整目标。")
            } else if packet.onset {
                let newTurn = speech.onset()
                timeline?.beganSpeaking(turn: generation, at: packet.referenceTime)
                if newTurn {
                    clearReview(keepPreRoll: true)
                    try interrupt()
                    if speech.revised { revisedTurn = generation }
                }
                integrity.begin(gate)
                if let reviewRequest, secondReader == nil, !speech.unresolved {
                    #if DEBUG
                    onTrace?("review start \(generation)")
                    #endif
                    let id = UUID()
                    reviewID = id
                    reviewDraft = nil
                    let next = TranscriptReader(request: reviewRequest) { [weak self] text in
                        guard let self, self.open, self.reviewID == id, self.speech.hearing else { return }
                        self.reviewDraft = !text.isEmpty && text.count <= 500 ? text : nil
                    }
                    preRoll.drain(next.push)
                    secondReader = next
                }
            }
            guard open else { return }
            secondReader?.push(pcm)
            if reviewRequest != nil {
                // Even with a reader already open, the next correction
                // needs the first 80 ms captured before its local onset.
                preRoll.append(pcm)
            }
            if speech.takeEnd(gate, queuedAudio: mailbox.audioBytes) {
                try enqueue(.control(#"{"type":"input_audio_buffer.commit"}"#))
            }
            try enqueue(.audio(pcm))
        } catch { fail(error) }
    }

    @discardableResult
    func requestSpeechEnd() -> Bool {
        guard open, connected, !holdingAudio, reviewing == nil else { return false }
        return speech.requestEnd(gate)
    }

    private func enqueue(_ packet: MediaOutbox.Packet) throws {
        guard open else { return }
        try mailbox.push(packet, ready: connected)
        drain()
    }

    private func drain() {
        guard open, connected, writer == nil else { return }
        writer = Task(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            defer { self.writer = nil }
            do {
                while self.open && !Task.isCancelled,
                    let packet = self.mailbox.pop(videoAllowed: (self.recentImage?.ms ?? 1000) >= 505)
                {
                    let text: String
                    var selected = [String]()
                    switch packet {
                    case .control(let value): text = value
                    case .image(let data):
                        if self.pendingSelection?.jpeg == data { selected = self.pendingSelection?.names ?? [] }
                        self.pendingSelection = nil
                        try self.validate()
                        try self.picture?.requireActiveCapture()
                        text = try HTTPPlanner.json(self.wire.image(data))
                        self.recentImage = Stopwatch()
                    case .audio(let data):
                        text = try HTTPPlanner.json(self.wire.audio(data))
                        self.audioBytes += data.count
                    }
                    try Task.checkCancellation()
                    try await self.socket.send(.string(text))
                    // Count frames accepted by the local transport, never
                    // frames superseded in the queue or failed sends.
                    if self.open, case .image(let jpeg) = packet {
                        self.frameCount += 1
                        self.timeline?.append(jpeg, selected: selected, number: self.frameCount)
                        self.onFrame(jpeg, self.frameCount)
                    }
                }
            } catch { self.fail(error) }
        }
    }

    private func notify() {
        guard connected else { return }
        let frames = picture == nil ? "" : " · \(frameCount) 帧"
        if holdingAudio {
            let mode = composing ? "键入中 · 暂停上传声音" : "等待语音停顿"
            onStatus(mode + frames)
            return
        }
        if reviewing != nil {
            onStatus("语音可能被截断 · 正在复核" + frames)
            return
        }
        onStatus("实时 · \(audioBytes / 32_000)s" + frames + " · \(turnCount) 轮")
    }

    func setComposing(_ active: Bool) {
        guard open, composing != active else { return }
        microphone.muteCapturedAudio()
        mailbox.mutePendingAudio()
        composing = active
        waitingForQuiet = gate.recentlyVoiced
        if active {
            timeline?.releaseSpeech()
            clearReview()
            speech.invalidate()
            do { try interrupt() } catch {
                fail(error)
                return
            }
        }
        notify()
    }

    /// A typed correction also invalidates a pending transcript. It cannot
    /// cause a new socket to open, nor turn an earlier partial into a command.
    func typedCorrection() {
        guard open else { return }
        if composing {
            setComposing(false)
            return
        }
        microphone.muteCapturedAudio()
        mailbox.mutePendingAudio()
        waitingForQuiet = gate.recentlyVoiced
        timeline?.releaseSpeech()
        clearReview()
        speech.invalidate()
        do { try interrupt() } catch { fail(error) }
    }

    private func interrupt() throws {
        let cancelReply = speaking || (deliveredTurn != nil && firstAudioMS == nil)
        mailbox.interrupt()
        feedbackTimer?.cancel()
        feedbackTimer = nil
        if submittedTurn != nil || speaking { interruptions += 1 }
        retireReply()
        recoveredTurn = nil
        revisedTurn = nil
        submittedTurn = nil
        responseEnabled = false
        taskResult = nil
        deliveredTurn = nil
        early = EarlyResponse()
        pendingCall = nil
        nativeAnswer = ""
        finishedCaption = false
        firstAudioMS = nil
        finalAt = nil
        lastActivity = Stopwatch()
        flushPCM()
        onInterrupt()
        if cancelReply && open { try enqueue(.control(#"{"type":"response.cancel"}"#)) }
    }

    private func retireReply() {
        if !activeReply.isEmpty { previousReplies.insert(activeReply) }
        activeReply = ""
        speaking = false
    }

    private func accepts(_ id: String) -> Bool {
        !previousReplies.contains(id) && (id.isEmpty || activeReply.isEmpty || id == activeReply)
    }

    private func clearReview(keepPreRoll: Bool = false) {
        reviewID = nil
        reviewDraft = nil
        integrity = SpeechIntegrity()
        reviewing?.cancel()
        reviewing = nil
        secondReader?.cancel()
        secondReader = nil
        if !keepPreRoll { preRoll.clear() }
    }

    private func rejectSpeech(_ message: String) throws {
        clearReview()
        timeline?.releaseSpeech()
        try interrupt()
        onUncertain(message)
    }

    private func deliverFinal(_ text: String) throws {
        let evidence = integrity
        let verdict = evidence.check(text, gate: gate)
        #if DEBUG
        onTrace?(
            "review turn \(generation) \(verdict) primary \(text.count) peak \(evidence.peak) bytes \(secondReader?.sentBytes ?? 0)"
        )
        #endif
        // Keep the ordinary path fast. Only a suspect endpoint can add a
        // second network wait, and the main reader never awaits this task.
        guard let warning = verdict.warning else {
            clearReview()
            try acceptFinal(text)
            return
        }
        guard verdict == .incomplete, let alternate = secondReader else {
            try rejectSpeech(warning)
            return
        }
        secondReader = nil
        reviewID = nil
        reviewDraft = nil
        integrity = SpeechIntegrity()
        let turn = generation
        // The status request belongs to this turn. Keep it so the provider
        // can finish its tool exchange, but withhold all native answers.
        // A correction during review still invokes the ordinary interrupt.
        responseEnabled = false
        early = EarlyResponse()
        flushPCM()
        onInterrupt()
        reviewing = Task { [weak self] in
            let result: TranscriptWire.Result?
            do { result = try await alternate.finish() } catch {
                #if DEBUG
                self?.onTrace?("review ended \((error as? DiveError)?.message ?? "network")")
                #endif
                result = nil
            }
            #if DEBUG
            self?.onTrace?("review result \(result?.text.count ?? -1) duration \(result?.durationMS ?? -1)")
            #endif
            guard let self, !Task.isCancelled, self.open, self.generation == turn,
                !self.speech.hearing, !self.holdingAudio
            else { return }
            self.reviewing = nil
            do {
                guard let result, !self.gate.recentlyVoiced, evidence.recover(result.text, gate: self.gate) else {
                    try self.rejectSpeech(warning)
                    return
                }
                self.recoveredTurn = turn
                try self.acceptFinal(result.text)
            } catch { self.fail(error) }
        }
        notify()
    }

    private func acceptFinal(_ text: String) throws {
        // The audio callback may already be ahead of the UI queue.
        // An independent transcript review can finish in that gap too.
        guard microphone.turn.valid || Commands.stop(text) else { return }
        try validate()
        lastActivity = Stopwatch()
        finalAt = lastActivity
        submittedTurn = generation
        turnCount += 1
        // Reply ids cannot be joined to input item ids. An answer
        // racing a correction must be generated from the new text.
        responseEnabled =
            recoveredTurn != generation && revisedTurn != generation && picture != nil && TaskControl(text) == nil
            && !Commands.stop(text) && ModelIntent.classify(text) == .answer
            && !ModelIntent.requestsLabel(text)
            && !ModelIntent.requestsSpot(text) && !Policy.sensitive(text)
            && FrameReference.parse(text) == nil
            && !(ModelIntent.refersToSpeechStart(text) && history(for: text)?.speechStartFrame != nil)
        let buffered = early
        early = EarlyResponse()
        onFinal(text, generation)
        // The synchronous final handler has frozen its own snapshot.
        // Subsequent changes can use the full rolling buffer again.
        timeline?.releaseSpeech()
        // The cloud can start answering while its final ASR event is
        // in flight. Hold that prefix until this utterance is admissible.
        if open && responseEnabled && submittedTurn == generation {
            if !buffered.caption.isEmpty { try handle(.caption(activeReply, buffered.caption)) }
            if !buffered.audio.isEmpty { try handle(.audio(activeReply, buffered.audio)) }
            if let text = buffered.completedText { try handle(.captionDone(activeReply, text)) }
        }
    }

    private func handle(_ event: DuplexWire.Event) throws {
        guard open else { return }
        if holdingAudio {
            switch event {
            case .ready, .closed: break
            case .started(let id), .partial(let id, _), .failed(let id), .final(let id, _):
                speech.retire(id)
                return
            case .audio(let id, _), .speaking(let id), .caption(let id, _), .captionDone(let id, _), .ended(let id),
                .interrupted(let id):
                if !id.isEmpty { previousReplies.insert(id) }
                return
            case .status(_, let call):
                answered.insert(call)
                return
            case .ignore: return
            }
        }
        if revisedTurn == generation, let id = event.playbackID {
            // A free-form reply racing a late endpoint may belong to
            // either utterance. Only play a newly started, identified
            // stream after submitting a verified replacement. If the
            // service omits that boundary the on-screen answer remains.
            guard !id.isEmpty else { return }
            guard deliveredTurn == generation else {
                previousReplies.insert(id)
                return
            }
            if case .speaking = event {
                guard !previousReplies.contains(id) else { return }
            } else if id != activeReply {
                return
            }
        }
        switch event {
        case .ready:
            guard !connected else { throw DiveError("实时服务重复创建会话") }
            try validate()
            connected = true
            notify()
            drain()
            capture()
        case .closed: throw DiveError("实时服务已关闭")
        case .ignore: return
        case .started(let id):
            // Late provider events must not interrupt a typed correction
            // after local speech was invalidated.
            if speech.hearing || submittedTurn != nil || !busy() {
                let replacing = speech.hearing
                if speech.startRemote(id, gate: gate) {
                    if replacing { integrity.split() } else { clearReview(keepPreRoll: true) }
                    try interrupt()
                }
            }
        case .partial(let id, let text):
            if !speech.hearing, submittedTurn != nil, speech.startRemote(id, gate: gate) {
                clearReview(keepPreRoll: true)
                try interrupt()
            }
            if speech.update(text, id: id) {
                lastActivity = Stopwatch()
                integrity.observe(speech.partial)
                onPartial(speech.partial)
            }
        case .failed(let id):
            if speech.complete(id) {
                try rejectSpeech("语音识别失败，未执行。请重新说完整目标。")
            }
        case .final(let id, let text):
            #if DEBUG
            let text = testFinal?(text) ?? text
            #endif
            guard connected, audioBytes > 0, microphone.turn.valid || Commands.stop(text),
                case .deliver(let confirmed) = speech.finish(id, text: text, gate: gate)
            else { return }
            try deliverFinal(confirmed)
        case .interrupted(let id):
            guard accepts(id) else { return }
            retireReply()
            early = EarlyResponse()
            flushPCM()
        case .status(let response, let id):
            if revisedTurn == generation && submittedTurn != generation {
                answered.insert(id)
                return
            }
            guard deliveredTurn != generation, !answered.contains(id), pendingCall == nil,
                !previousReplies.contains(response),
                speech.hearing || reviewing != nil || submittedTurn != nil
            else { return }
            pendingCall = id
            try deliver()
        case .speaking(let id):
            guard speech.hearing || submittedTurn != nil, accepts(id) else { return }
            if !id.isEmpty { activeReply = id }
            speaking = true
        case .audio(let id, let pcm):
            guard accepts(id) else { return }
            if speech.hearing {
                if !id.isEmpty { activeReply = id }
                try early.append(audio: pcm)
                return
            }
            guard submittedTurn == generation, !speech.hearing, responseEnabled, accepts(id) else { return }
            if !id.isEmpty { activeReply = id }
            speaking = true
            if firstAudioMS == nil { firstAudioMS = finalAt?.ms }
            playedBytes += pcm.count
            onPCM(pcm)
        case .caption(let id, let text):
            guard deliveredTurn != generation, !finishedCaption, accepts(id) else { return }
            if speech.hearing {
                if !id.isEmpty { activeReply = id }
                try early.append(text: text)
                return
            }
            guard submittedTurn == generation, responseEnabled, !speech.hearing, accepts(id),
                nativeAnswer.count + text.count <= 3000
            else { return }
            if !id.isEmpty { activeReply = id }
            nativeAnswer += text
            onCaption(nativeAnswer)
        case .captionDone(let id, let text):
            // An untagged delta can still be displayed, but only a
            // matching finished reply can be remembered by a later task.
            guard !id.isEmpty, id == activeReply, accepts(id), deliveredTurn != generation,
                !finishedCaption
            else { return }
            if speech.hearing {
                if early.completedText == nil { early.completedText = text }
                return
            }
            guard submittedTurn == generation, responseEnabled else { return }
            finishedCaption = true
            if !text.trimmed.isEmpty {
                nativeAnswer = text
                onCaption(text)
            }
            if timeline != nil {
                onAnswerNames(picture?.mentions(in: nativeAnswer))
            }
        case .ended(let id):
            guard accepts(id) else { return }
            speaking = false
        }
    }

    func claimAnswerFallback(for turn: Int) -> Bool {
        guard open, generation == turn, submittedTurn == turn, responseEnabled, nativeAnswer.isEmpty,
            firstAudioMS == nil, !speech.hearing
        else { return false }
        responseEnabled = false
        retireReply()
        return true
    }

    func report(_ result: String, for turn: Int) {
        guard open, submittedTurn == turn, generation == turn, !speech.hearing, taskResult == nil else { return }
        taskResult = TaskMemory.safe(result)
        do { try deliver() } catch { fail(error) }
        // The provider may answer verbally instead of requesting status.
        // A verified result must still reach the user, once, even then.
        guard open, deliveredTurn == nil else { return }
        feedbackTimer = Task { [weak self] in
            do { try await sleepMS(400) } catch { return }
            guard let self, self.generation == turn else { return }
            do { try self.deliver(allowNoCall: true) } catch { self.fail(error) }
        }
    }

    private func deliver(allowNoCall: Bool = false) throws {
        guard let result = taskResult, let turn = submittedTurn,
            turn == generation, deliveredTurn == nil, !speech.hearing, pendingCall != nil || allowNoCall
        else { return }
        let text = result.isEmpty ? "需要用户核对" : result
        #if DEBUG
        onTrace?("review feedback requested \(pendingCall != nil) active \(!activeReply.isEmpty) turn \(turn)")
        #endif
        if let call = pendingCall {
            guard answered.insert(call).inserted else { return }
            let receipt = try HTTPPlanner.json(["播报文本": text])
            for item in wire.prompt(receipt, prior: call, audioBytes: audioBytes) {
                try enqueue(.control(HTTPPlanner.json(item)))
            }
        }
        feedbackTimer?.cancel()
        feedbackTimer = nil
        // The tool result updates conversation context. Replacement TTS
        // reads exactly the verified receipt, not a free-form recap of an
        // older request. This mode sends PCM without a text-delta channel.
        try enqueue(.control(HTTPPlanner.json(["type": "speech_text_buffer.replacement.append", "text": text])))
        try enqueue(.control(HTTPPlanner.json(["type": "speech_text_buffer.replacement.commit"])))
        nativeAnswer = text
        onCaption(text)
        responseEnabled = true
        deliveredTurn = turn
        feedbackCount += 1
        pendingCall = nil
    }

    private func fail(_ error: Error) {
        guard open else { return }
        let text = (error as? DiveError)?.message ?? "实时会话已断开，未自动重连"
        let callback = onFailure
        close()
        callback(text)
    }

    func close() {
        guard open else { return }
        open = false
        microphone.close()
        camera?.cancel()
        deadline?.cancel()
        feedbackTimer?.cancel()
        writer?.cancel()
        picture?.stop()
        timeline?.clear()
        timeline = nil
        pendingSelection = nil
        mailbox = MediaOutbox()
        early = EarlyResponse()
        clearReview()
        speech.invalidate()
        flushPCM()
        onStatus("")
        let socket = self.socket, transport = self.transport, reader = self.reader
        if connected {
            // Signal stop immediately. Bound shutdown even if the provider
            // doesn't acknowledge close or sends late billing events.
            closing = Task {
                let sent = Inbox<Bool>(1)
                let request = Task {
                    try? await socket.send(.string(#"{"type":"session.close"}"#))
                    sent.put(true)
                }
                let delivered = (try? await sent.take(timeout: 530)) == true
                if delivered { try? await sleepMS(120) }
                request.cancel()
                reader?.cancel()
                socket.cancel(with: delivered ? .normalClosure : .goingAway, reason: nil)
                transport.invalidateAndCancel()
            }
        } else {
            reader?.cancel()
            socket.cancel(with: .goingAway, reason: nil)
            transport.invalidateAndCancel()
        }
        connected = false
    }

    deinit {
        if open {
            socket.cancel(with: .goingAway, reason: nil)
            transport.invalidateAndCancel()
        }
    }
}
