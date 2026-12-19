import AppKit

/// A separate read-only producer. Calling observe does not install event
/// monitoring, raise windows, or emit input. A live turn owns exactly one scope.
@MainActor
final class LivePicture {
    private let studio: Studio?
    private let desktop: Desktop?
    private var seenPoster: Poster?
    private var lastDigest: Int?
    private var latestScene: Scene?
    private(set) var scope: String?

    #if DEBUG
    private(set) weak var panel: PanelTrial?
    init(panel: PanelTrial) {
        studio = nil
        desktop = nil
        self.panel = panel
    }
    private var simulatedFrame: (() -> Data)?
    init(testSource: @escaping () -> Data) {
        studio = nil
        desktop = nil
        simulatedFrame = testSource
    }
    #endif
    init(studio: Studio) {
        self.studio = studio
        desktop = nil
    }
    init(application: NSRunningApplication) {
        studio = nil
        desktop = Desktop(target: application, marks: Marks(), preview: true, reviewing: { false }, onStop: {})
    }

    var signal: RevisionSignal? {
        #if DEBUG
        if let panel { return panel.pictures }
        #endif
        return studio?.pictures ?? desktop?.pictureSignal
    }

    func changed() async throws -> Data? {
        let image: Data
        if let studio {
            guard studio.poster != seenPoster else { return nil }
            let poster = studio.poster
            image = try studio.image()
            seenPoster = poster
            scope = "studio"
        } else if let desktop {
            let frame = try await desktop.liveFrame()
            try Task.checkCancellation()
            scope = frame.scope
            if frame.image != nil {
                latestScene = frame
            } else if frame.revision == latestScene?.revision {
                var updated = frame
                updated.image = latestScene?.image
                latestScene = updated
            }
            guard let data = frame.image else { return nil }
            image = data
        } else {
            #if DEBUG
            if let panel, let data = panel.view.image {
                image = data
                latestScene = panel.view
                scope = panel.scope
            } else {
                guard let simulatedFrame else { throw DiveError("没有选择共享窗口") }
                image = simulatedFrame()
                scope = "simulator"
            }
            #else
            throw DiveError("没有选择共享窗口")
            #endif
        }
        guard image.count < 1_500_000 else { throw DiveError("单帧过大，请缩小窗口") }
        let digest = image.hashValue
        guard digest != lastDigest else { return nil }
        lastDigest = digest
        return image
    }
    #if DEBUG
    var testFrame: Frame? { desktop?.testFrame }
    func bindTestProcess(_ child: Process) throws {
        guard let desktop else { throw DiveError("需要独立的测试窗口") }
        try desktop.bindTestProcess(child)
    }
    #endif
    var selectedNames: [String] {
        let nodes = studio?.nodes ?? latestScene?.nodes ?? []
        return nodes.filter { $0.kind == .button && ["selected", "current"].contains($0.state) }.map(\.label)
    }

    func mentions(in answer: String) -> AnswerMentions? {
        if let studio { return AnswerMentions(answer, in: studio.nodes) }
        guard let latestScene, !latestScene.truncated else { return nil }
        return AnswerMentions(answer, in: latestScene.nodes)
    }

    var liveProducer: WindowCaptureLease? { desktop?.liveProducer }

    func requireActiveCapture() throws {
        if let desktop { _ = try desktop.currentFrame() }
    }
    func planningSnapshot() async throws -> Scene? {
        #if DEBUG
        if let panel { return panel.view }
        #endif
        if let studio { return try await studio.observe(vision: .none, image: true) }
        guard let desktop, let latestScene, try await !desktop.planIsStale(latestScene) else { return nil }
        return latestScene
    }

    func stop() {
        latestScene = nil
        desktop?.finish(keepMarks: false)
    }
}

/// A WebSocket lives for one user task, including speech, approval, execution,
/// and feedback. It cannot accept a command without a pending observation.
@MainActor
final class LiveTurn: Planner {
    nonisolated let needsImage = false
    private var submittedFrame: Data?
    private let spotOptions: ModelOptions?
    private var lookup: SpotLookup?
    private var lookupDelay: Task<Void, Never>?
    private(set) var locatorMS: Int?
    private(set) var reusedLocator = false
    private(set) var referenceFrame: Data?
    private let wire: LiveWire
    private let session: URLSession
    private let socket: URLSessionWebSocketTask
    private struct Packet {
        let json: String
        let frame: Data?
    }
    private let stream: AsyncStream<Packet>
    private let channel: AsyncStream<Packet>.Continuation
    private let picture: LivePicture?
    private let canSendAudio: Bool
    private var reader: Task<Void, Never>?
    private var writer: Task<Void, Never>?
    private var video: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var muted = false
    private let fastMode: Bool
    private var pause = OverlayPause()
    var localEndpoint: Bool { pause.committed != nil }
    private(set) var endInputMS: Int?
    private var requestedSample = 0
    private var sampled = 0
    private var idleSample: Task<Void, Never>?
    private(set) var textDoneMS: Int?
    private var initial: Scene?
    private var offeredIDs = Set<String>()
    var speechScope: String? { initial?.scope }
    var requiredScope: String?
    private var spokenGoal: String?
    private var replyText = ""
    private var turnEnded = false
    private var partialWords = ""
    private(set) var proposedFor: String?
    private var confirmedAudio = false
    private var committedAtProposal = false
    private(set) var refreshed = false
    private var signal = Stopwatch()
    private(set) var signalMS: Int?
    var speechContext: SpeechContext? {
        guard cloudSpeech else { return nil }
        let early = firstCallMS.map { max(0, $0 - (signalMS ?? 0)) }
        var clicks: SpokenClicks?
        if fastMode, open, signalMS != nil, pause.committed == nil, let spokenGoal, let initial {
            clicks = SpokenClicks(spokenGoal, in: initial)
        }
        #if DEBUG
        if CommandLine.arguments.contains("--force-planning") { clicks = nil }
        #endif
        return SpeechContext(from: signal, firstProposalMS: early, detected: signalMS != nil, clicks: clicks)
    }
    var onProvisional: ((Node) -> Void)?
    var onOverlayDraft: ((String, String) -> Void)?
    private var speechStarted = false
    var cloudSpeech: Bool { wire.vendor == .seed }
    var observeStart: (() async throws -> Scene)?
    var onTranscript: SpeechUpdate?
    private(set) var firstWordsMS: Int?
    private(set) var finalWordsMS: Int?
    private(set) var firstCallMS: Int?
    var ageMS: Int { clock.ms }
    private var open = true
    private var connected = false
    private var sendingAudio = true
    private var waitingTicket: String?
    private var received: LiveCall?
    private var usedIDs = Set<String>()
    private var previous: String?
    private var responseOpen = false
    private var problem: DiveError?
    private var clock = Stopwatch()
    private(set) var connectionMS: Int?
    private(set) var audioBytes = 0
    private(set) var frameCount = 0
    private(set) var ignored = 0
    private(set) var firstTicketMS: Int?
    var onStatus: ((String) -> Void)?
    var onFailure: ((String) -> Void)?
    #if DEBUG
    var testFrame: Frame? { picture?.testFrame }
    #endif

    init(options: LiveOptions, picture: LivePicture?, spotOptions: ModelOptions? = nil, fastMode: Bool = false)
        throws
    {
        let request = try options.request()
        guard !options.shareImage || picture != nil else { throw DiveError("请先选好要共享的窗口") }
        // Never forward an image from a custom live endpoint to the relay.
        if let spotOptions {
            guard options.vendor == .seed, options.gateway == CloudSettings.realtime,
                options.shareImage, spotOptions.shareImage, spotOptions.endpoint == CloudSettings.chat,
                CloudSettings.available.contains(spotOptions.model)
            else { throw DiveError("实时画面与视觉模型配置不一致") }
        }
        self.spotOptions = spotOptions
        self.fastMode = options.vendor == .seed && fastMode
        self.picture = options.shareImage ? picture : nil
        canSendAudio = options.shareAudio
        wire = LiveWire(options)
        session = Transport.session()
        socket = session.webSocketTask(with: request)
        socket.maximumMessageSize = 2_000_000
        (stream, channel) = AsyncStream<Packet>.makeStream(bufferingPolicy: .bufferingOldest(192))
    }

    func start() {
        guard open, reader == nil else { return }
        clock = Stopwatch()
        signal = clock
        onStatus?("正在连接 " + wire.vendor.rawValue)
        socket.resume()
        let socket = self.socket, wire = self.wire, stream = self.stream
        reader = Task { [weak self] in
            do {
                let header = try await self?.prepareContext()
                try Task.checkCancellation()
                try await socket.send(.string(try HTTPPlanner.json(wire.setup(seedContext: header))))
                while !Task.isCancelled {
                    let message = try await socket.receive()
                    let data: Data
                    switch message {
                    case .string(let text): data = Data(text.utf8)
                    case .data(let bytes): data = bytes
                    @unknown default: throw DiveError("未知实时消息")
                    }
                    guard let self, self.open else { return }
                    try self.receive(wire.receive(data))
                }
            } catch { self?.fail(error) }
        }
        writer = Task { [weak self] in
            do {
                for await packet in stream {
                    while self?.connected == false {
                        guard self?.open == true else { return }
                        try await sleepMS(8)
                    }
                    guard self?.open == true else { return }
                    try Task.checkCancellation()
                    // A window may have stopped sharing while a frame was
                    // being encoded or waiting behind audio in this queue.
                    if packet.frame != nil { try self?.picture?.requireActiveCapture() }
                    try await socket.send(.string(packet.json))
                    // A frame waiting behind audio in the queue cannot be
                    // the source of a visual answer we already received.
                    if let frame = packet.frame, self?.open == true {
                        self?.submittedFrame = frame
                    }
                }
            } catch { self?.fail(error) }
        }
        deadline = Task { [weak self] in
            do { try await sleepMS(12_000) } catch { return }
            guard let self, self.open, !self.connected else { return }
            self.fail(DiveError("实时连接超时"))
        }
        if let picture {
            video = Task { [weak self] in
                do {
                    // Tie pictures to the window used for the voice ticket before any upload.
                    while self?.cloudSpeech == true && self?.initial == nil {
                        guard self?.open == true else { return }
                        try await sleepMS(5)
                    }
                    let boundScope = self?.initial?.scope
                    while !Task.isCancelled {
                        guard let generation = self?.requestedSample, self?.open == true else { return }
                        if let frame = try await picture.changed() {
                            try Task.checkCancellation()
                            guard let self, self.open else { return }
                            guard boundScope == nil || picture.scope == boundScope else {
                                throw DiveError("实时画面与初始窗口不一致")
                            }
                            if self.frameCount >= 30 { throw DiveError("达到单次共享 30 帧上限，请重新发起任务") }
                            let data =
                                wire.vendor == .seed
                                ? try await Task.detached { try Frame.transmissionJPEG(frame) }.value : frame
                            try Task.checkCancellation()
                            try self.send(wire.image(data), frame: frame)
                            self.frameCount += 1
                            self.notify()
                            self.sampled = generation
                            // Respect the provider's frame-rate cap.
                            try await sleepMS(wire.vendor.periodMS)
                        } else {
                            self?.sampled = generation
                            // No frame sent. An action can wake this idle
                            // sampler early without increasing wire FPS.
                            if self?.requestedSample == generation {
                                let idle = Task<Void, Never> { do { try await sleepMS(wire.vendor.periodMS) } catch {} }
                                self?.idleSample = idle
                                await idle.value
                                self?.idleSample = nil
                            }
                        }
                    }
                } catch { if !Task.isCancelled { self?.fail(error) } }
            }
        }
    }

    // Compact the voice context. Coordinate injection is unavailable, so
    // screen coordinates have no value to this speech planner.
    nonisolated static func voiceContext(goal: String, scene: Scene, history: [String], includeStatic: Bool = false)
        throws -> [String: Any]
    {
        var context = try HTTPPlanner.observation(goal: goal, scene: scene, history: history)
        let all = context["observations"] as? [[String: Any]] ?? []
        var result = [[String: Any]]()
        // At session start the instruction and UI snapshot share a
        // provider-side limit. Keep accessible controls first. Static
        // text still matters on windows without image sharing.
        var remaining = 1800
        let ordered =
            goal.isEmpty
            ? all.filter { $0["role"] as? String != "label" }
                + (includeStatic ? all.filter { $0["role"] as? String == "label" } : []) : all
        for var node in ordered {
            node["pos"] = nil
            if node["focused"] as? Bool == false { node["focused"] = nil }
            if node["state"] as? String == "" { node["state"] = nil }
            if goal.isEmpty {
                let cost = try HTTPPlanner.json(node).utf8.count + 1
                if cost > remaining {
                    context["limited"] = true
                    continue
                }
                remaining -= cost
            }
            result.append(node)
        }
        context["observations"] = result
        return context
    }

    func prepareContext() async throws -> String? {
        guard cloudSpeech else { return nil }
        guard let observeStart else { throw DiveError("缺少实时界面上下文") }
        let page = try await observeStart()
        try Task.checkCancellation()
        guard requiredScope == nil || requiredScope == page.scope else { throw DiveError("窗口发生变化，连续指令已停止") }
        initial = page
        let ticket = "T" + String(UUID().uuidString.prefix(5))
        waitingTicket = ticket
        var payload = try Self.voiceContext(goal: "", scene: page, history: [], includeStatic: picture == nil)
        let entries = payload["observations"] as? [[String: Any]] ?? []
        offeredIDs = Set(entries.compactMap { $0["id"] as? String })
        payload["ticket"] = ticket
        let header = try HTTPPlanner.json(payload)
        #if DEBUG
        if CommandLine.arguments.contains("--probe") { print("initial data bytes", header.utf8.count) }
        #endif
        return header
    }

    // A commit asks Seed to finish decoding. A mute tells the server to
    // keep the session alive without any further audio during approval.
    private func mute() throws {
        guard !muted else { return }
        sendingAudio = false
        try send(["type": "input_audio_mute.commit"])
        muted = true
    }
    private func prepareSpot() {
        guard open, spokenGoal == nil, lookup == nil, let spotOptions, let frame = submittedFrame,
            ModelIntent.requestsSpot(partialWords),
            let job = try? SpotLookup(goal: partialWords, frame: frame, planner: HTTPPlanner(options: spotOptions))
        else { return }
        locatorMS = clock.ms
        #if DEBUG
        if CommandLine.arguments.contains("--api-check") {
            print("image draft", partialWords, "at", clock.ms, "ms")
        }
        #endif
        lookup = job
    }
    // Wait briefly for the final syllables after release. Speculation here
    // can only produce a read-only box. Never draw while the user is speaking.
    private func scheduleSpot() {
        lookupDelay?.cancel()
        guard spotOptions != nil, lookup == nil, spokenGoal == nil, endInputMS != nil || confirmedAudio,
            ModelIntent.requestsSpot(partialWords)
        else { return }
        let grace = max(110, (endInputMS ?? clock.ms) + 380 - clock.ms)
        lookupDelay = Task { [weak self] in
            do { try await sleepMS(grace) } catch { return }
            self?.prepareSpot()
        }
    }
    func endAudio() {
        guard cloudSpeech, open, !muted, spokenGoal == nil else { return }
        do {
            endInputMS = clock.ms
            try send(["type": "input_audio_buffer.commit"])
            try mute()
            scheduleSpot()
        } catch { fail(error) }
    }

    func microphone() -> LivePCM? {
        guard canSendAudio else { return nil }
        return LivePCM(
            rate: wire.vendor.sampleRate,
            onFailure: { [weak self] in
                guard let self, self.open else { return }
                self.fail(DiveError("音频转换不完整，本轮已取消"))
            }
        ) { [weak self] bytes in
            DispatchQueue.main.async { self?.push(bytes) }
        }
    }

    func push(_ pcm: Data) {
        guard open, canSendAudio else { return }
        if fastMode, localEndpoint, spokenGoal == nil {
            if pause.receive(pcm, words: partialWords) == .interrupted {
                fail(DiveError("检测到继续说话，已取消刚才的标注。请重试或使用标准节奏。"))
            }
            return
        }
        guard sendingAudio else { return }
        do {
            if audioBytes == 0 && wire.vendor == .gemini { try send(wire.activity(true)) }
            let previousSecond = audioBytes / (wire.vendor.sampleRate * 2)
            if cloudSpeech
                && pcm.withUnsafeBytes({ raw in
                    raw.bindMemory(to: Int16.self).contains { $0 > 327 || $0 < -327 }
                })
            {
                signal = Stopwatch()
                signalMS = clock.ms
            }
            audioBytes += pcm.count
            try send(wire.audio(pcm))
            if previousSecond != audioBytes / (wire.vendor.sampleRate * 2) { notify() }
            if fastMode, !confirmedAudio, pause.receive(pcm, words: partialWords) == .finish {
                endAudio()
                guard open else { return }
                onStatus?("已暂停上传 · 正在核对标注")
                deadline?.cancel()
                deadline = Task { [weak self] in
                    do { try await sleepMS(4500) } catch { return }
                    guard let self, self.open, self.spokenGoal == nil else { return }
                    self.fail(DiveError("没有收到最终转写，已取消标注"))
                }
            }
        } catch { fail(error) }
    }

    private func notify() {
        guard connected else { return }
        let audio = canSendAudio ? " · 语音 \(audioBytes / (wire.vendor.sampleRate * 2))s" : ""
        let frames = picture == nil ? "" : " · 画面 \(frameCount) 帧"
        onStatus?("实时已连接" + audio + frames)
    }

    private func send(_ value: LiveWire.Object, frame: Data? = nil) throws {
        guard open else { throw problem ?? DiveError("连接已关闭") }
        let json = try HTTPPlanner.json(value)
        guard case .enqueued = channel.yield(Packet(json: json, frame: frame)) else { throw DiveError("实时链路拥堵，已停止发送") }
    }

    private func receive(_ event: LiveEvent) throws {
        switch event {
        case .ready:
            guard !connected else { return }
            connected = true
            connectionMS = clock.ms
            deadline?.cancel()
            notify()
        case .ignore: return
        case .committed:
            confirmedAudio = true
            scheduleSpot()
        case .words(let text, let final):
            guard cloudSpeech, spokenGoal == nil, audioBytes > 0, !text.trimmed.isEmpty else { return }
            speechStarted = true
            partialWords = text.trimmed
            if firstWordsMS == nil { firstWordsMS = clock.ms }
            if final {
                guard pause.accepts(text) || Commands.stop(text) else {
                    throw DiveError("听写定稿已改变任务类型，未操作桌面")
                }
                try mute()
                finalWordsMS = clock.ms
                spokenGoal = text.trimmed
            }
            scheduleSpot()
            onTranscript?(text.trimmed, final, false)
        case .textDelta(let text):
            if cloudSpeech, replyText.count < 2000 { replyText += text }
        case .textDone(let text):
            // The app never plays remote TTS. A complete spoken answer is
            // read-only and need not wait for audio synthesis or playback.
            guard cloudSpeech, speechStarted else { return }
            if !text.trimmed.isEmpty { replyText = text.brief(2000) }
            if !replyText.trimmed.isEmpty {
                textDoneMS = clock.ms
                turnEnded = true
            }
        case .responseEnd:
            responseOpen = false
            if cloudSpeech && speechStarted { turnEnded = true }
        case .cancel:
            throw DiveError("服务已中断本轮，后续建议已丢弃")
        case .call(let call):
            guard (!cloudSpeech || speechStarted), let waitingTicket, waitingTicket == call.ticket, received == nil,
                !usedIDs.contains(call.id)
            else {
                ignored += 1
                return
            }
            usedIDs.insert(call.id)
            referenceFrame = submittedFrame
            received = call
            if firstCallMS == nil { firstCallMS = clock.ms }
            if cloudSpeech && spokenGoal == nil {
                proposedFor = partialWords
                committedAtProposal = confirmedAudio
                if confirmedAudio || endInputMS != nil { prepareSpot() }
                if let initial, let step = try? HTTPPlanner.parseAction(call.proposal, scene: initial),
                    (try? ModelIntent.guardReadOnly(partialWords, step)) != nil
                {
                    if step.op == .label
                        && (picture == nil || (referenceFrame != nil && picture?.scope == initial.scope))
                    {
                        onOverlayDraft?(initial.scope, step.value)
                    } else if step.targeted, offeredIDs.contains(step.value),
                        let node = try? initial.resolve(step.value, for: step.op),
                        !Policy.sensitive(node.label)
                    {
                        onProvisional?(node)
                    }
                }
            }
        }
    }

    func next(goal: String, scene: Scene, history: [String]) async throws -> Intent {
        try Task.checkCancellation()
        guard open else { throw problem ?? DiveError("实时连接已关闭") }
        let firstSpeech = cloudSpeech && previous == nil
        if firstSpeech {
            guard let initial, waitingTicket != nil, spokenGoal == goal.trimmed, initial.scope == scene.scope else {
                throw DiveError("未收到与当前窗口一致的最终语音指令")
            }
        } else if waitingTicket != nil {
            throw DiveError("上一条建议尚未完成")
        }
        let observation =
            try cloudSpeech
            ? Self.voiceContext(goal: goal, scene: scene, history: history)
            : HTTPPlanner.observation(goal: goal, scene: scene, history: history)
        start()
        sendingAudio = false
        let timer = Stopwatch()
        let needsFrame = cloudSpeech && previous != nil && picture != nil && !history.isEmpty
        if needsFrame {
            requestedSample += 1
            idleSample?.cancel()
        }
        while !connected || (picture != nil && submittedFrame == nil) || (needsFrame && sampled < requestedSample)
            || (wire.vendor == .openAI && responseOpen)
        {
            guard open else { throw problem ?? DiveError("实时连接已关闭") }
            if timer.ms > 14_000 { throw DiveError("未能准备实时画面或等待上轮结束超时") }
            try await sleepMS(6)
        }
        guard picture?.scope == nil || picture?.scope == scene.scope else {
            throw DiveError("实时画面与操作窗口不一致")
        }
        if firstSpeech, let spotOptions, ModelIntent.requestsSpot(goal), let frame = submittedFrame {
            try ModelIntent.checkSpotRequest(goal)
            waitingTicket = nil
            received = nil
            let job: SpotLookup
            if let lookup, lookup.matches(goal, frame: frame) {
                job = lookup
                reusedLocator = true
            } else {
                #if DEBUG
                if let lookup, CommandLine.arguments.contains("--api-check") {
                    print("discarded image draft", lookup.frame == frame ? "words changed" : "frame changed")
                }
                #endif
                lookup?.close()
                locatorMS = clock.ms
                job = try SpotLookup(goal: goal, frame: frame, planner: HTTPPlanner(options: spotOptions))
                lookup = job
            }
            referenceFrame = frame
            video?.cancel()
            onStatus?("正在定位画面中的物体")
            let answer = try await job.result()
            guard open else { throw CancellationError() }
            return answer
        }
        lookup?.close()
        lookup = nil
        var payload = observation
        if refreshed && history.isEmpty {
            payload["tool_status"] = "未执行。旧建议基于未完的语音，请依据 goal 内的完整指令和当前控件用新 ticket 重新提出一步建议。"
        }
        let ticket =
            waitingTicket
            ?? (cloudSpeech ? "T" + String(UUID().uuidString.prefix(5)) : String(UUID().uuidString.prefix(8)))
        payload["ticket"] = ticket
        let context = try HTTPPlanner.json(payload)
        waitingTicket = ticket
        firstTicketMS = firstTicketMS ?? clock.ms
        responseOpen = true
        defer {
            waitingTicket = nil
            received = nil
        }
        if !firstSpeech {
            replyText = ""
            turnEnded = false
        }
        for item in wire.prompt(context, prior: previous, audioBytes: audioBytes) { try send(item) }
        while received == nil {
            guard open else { throw problem ?? DiveError("实时连接已关闭") }
            if cloudSpeech && turnEnded {
                if !replyText.trimmed.isEmpty { return Intent(.answer, replyText.brief(1500)) }
                throw DiveError("本轮没有提出可执行建议")
            }
            if timer.ms > (cloudSpeech ? 10000 : 38000) { throw DiveError("未收到本轮完整的工具建议") }
            if wire.vendor == .openAI && !responseOpen { throw DiveError("实时服务未返回工具建议") }
            try await sleepMS(4)
        }
        try Task.checkCancellation()
        guard let call = received, open else { throw problem ?? DiveError("实时建议已过期") }
        let result = try HTTPPlanner.parseAction(call.proposal, scene: scene)
        if [.label, .point].contains(result.op), picture != nil, referenceFrame == nil {
            throw DiveError("收到建议时画面尚未发出，已取消标注")
        }
        if let op = pause.committed, ![op, .answer, .done].contains(result.op) {
            throw DiveError("快速判停仅用于标注，已拦截其他操作")
        }
        if firstSpeech, let initial {
            if let proposedFor,
                !Self.sameUtterance(proposedFor, goal, overlay: result.op == .label || result.op == .point)
            {
                // A forced endpoint can finish decoding before ASR shows
                // the last noun. Reject the old call. A strict extension
                // or a confirmed read-only overlay request may ask once
                // for a fresh, bound tool using the full goal.
                let completeOverlay =
                    (result.op == .label || result.op == .point)
                    && (try? ModelIntent.guardReadOnly(goal, result)) != nil
                guard !refreshed, completeOverlay || (committedAtProposal && goal.hasPrefix(proposedFor)) else {
                    throw DiveError("候选动作产生后，语音内容发生变化，已丢弃旧建议")
                }
                refreshed = true
                previous = call.id
                waitingTicket = nil
                received = nil
                self.initial = nil
                return try await next(goal: goal, scene: scene, history: [])
            }
            if result.targeted {
                guard offeredIDs.contains(result.value) else { throw DiveError("目标未包含在本轮可见控件中，请缩小范围后重试") }
                let expected = try initial.resolve(result.value, for: result.op)
                guard scene.nodes.contains(expected) else { throw DiveError("语音期间目标已变更，请重新发起") }
            } else if result.changesUI && initial.nodes != scene.nodes {
                throw DiveError("语音期间控件已变化，未执行")
            }
            self.initial = nil
        }
        previous = call.id
        return result
    }

    // Ignore recognizer punctuation at the end only. A changed object,
    // negation, number, or a second clause must invalidate an early call.
    static func sameUtterance(_ draft: String, _ final: String, overlay: Bool = false) -> Bool {
        func normalize(_ text: String) -> String {
            var value = text.trimmed
            while let last = value.last, "。！？.?!，,".contains(last) { value.removeLast() }
            // For a transient overlay only, ASR may change a comma
            // into a sentence break and capitalize the next word. Preserve
            // word boundaries, numbers, direct quotes and every other edit.
            if overlay, !value.contains(where: { "“”‘’「」\"'".contains($0) }) {
                return value.trimmed.replacingOccurrences(of: ", ", with: ". ").lowercased()
            }
            return value.trimmed
        }
        let early = normalize(draft), confirmed = normalize(final)
        if early == confirmed { return true }
        // Occasionally ASR returns a single run of letters instead of the
        // spaced English caption. Do not infer boundaries in an edit,
        // number, quoted string, or any operation on the target app.
        guard overlay, confirmed.count >= 20, confirmed.allSatisfy({ $0.isASCII && $0.isLetter }),
            early.split(separator: " ").count >= 4,
            early.allSatisfy({ ($0.isLetter && $0.isASCII) || $0 == " " || $0 == "." })
        else { return false }
        return String(early.filter(\.isLetter)) == confirmed
    }

    private func fail(_ error: Error) {
        guard open else { return }
        let message = (error as? DiveError)?.message ?? "实时连接断开，请核对网络、接口和模型"
        problem = DiveError(message)
        let callback = onFailure
        close()
        callback?(message)
    }
    func close() {
        guard open else { return }
        open = false
        onProvisional = nil
        onOverlayDraft = nil
        onTranscript = nil
        observeStart = nil
        writer?.cancel()
        video?.cancel()
        idleSample?.cancel()
        deadline?.cancel()
        channel.finish()
        if cloudSpeech && connected {
            let socket = self.socket, session = self.session, reader = self.reader
            Task {
                try? await socket.send(.string(#"{"type":"session.close"}"#))
                reader?.cancel()
                socket.cancel(with: .normalClosure, reason: nil)
                session.invalidateAndCancel()
            }
        } else {
            reader?.cancel()
            socket.cancel(with: .goingAway, reason: nil)
            session.invalidateAndCancel()
        }
        picture?.stop()
        lookupDelay?.cancel()
        lookup?.close()
        lookup = nil
        submittedFrame = nil
        referenceFrame = nil
        onStatus?("")
        onStatus = nil
        onFailure = nil
    }
    deinit {
        if open {
            socket.cancel(with: .goingAway, reason: nil)
            session.invalidateAndCancel()
        }
        channel.finish()
    }
}
