import AppKit

extension Workbench {
    /// Capture one explicitly chosen surface. Closing a window or switching
    /// the sharing configuration ends the microphone, not just video.
    func makeDuplex() throws -> DuplexSession {
        guard mode == .cloud, cloud.shareAudio, duplex == nil else { throw DiveError("请先启用胜算云语音") }
        let selected = tab, app = target
        let config = try cloud.voiceOptions(studio: selected == .studio)
        let scope: String
        let picture: LivePicture?
        if selected == .studio {
            scope = "studio"
            picture = LivePicture(studio: studio)
        } else {
            guard let app, Desktop.allowed(app), AXIsProcessTrusted() else {
                throw DiveError("请先选择应用并授权辅助功能")
            }
            let page = try AXReader.scan(app.processIdentifier)
            guard !page.privateFields else { throw DiveError("目标窗口有受保护输入框，语音未启动") }
            if config.shareImage && (!CGPreflightScreenCaptureAccess() || page.truncated) {
                throw DiveError("请确认已授权录屏且窗口控件可完整识别")
            }
            scope = page.scope
            picture = config.shareImage ? LivePicture(application: app) : nil
        }
        let session = try DuplexSession(
            options: config, scope: scope, picture: picture, rememberPictures: cloud.remember,
            checkTranscript: cloud.checkTranscript, indexFrames: cloud.indexFrames
        ) { [weak self] in
            guard let self, self.mode == .cloud, self.cloud.shareAudio, self.tab == selected,
                selected == .studio || self.target == app
            else { throw DiveError("会话目标已切换") }
            if selected == .desktop {
                guard let app, Desktop.allowed(app), app.isActive || NSApp.isActive,
                    let root = try? AXReader.root(app.processIdentifier), root.scope == scope
                else {
                    throw DiveError("目标已离开前台或窗口发生变化，连续对话已停止")
                }
            }
        }
        bind(session)
        return session
    }

    func bind(_ session: DuplexSession) {
        sentFrame = nil
        duplex = session
        notes = ""
        session.onFrame = { [weak self, weak session] data, number in
            guard let self, let session, session.open, self.duplex === session,
                self.tab == .desktop, self.cloud.shareWindow, self.mode == .cloud,
                let image = NSImage(data: data)
            else { return }
            self.sentFrame = SentFrame(image: image, number: number)
        }
        nativeCaption = ""
        session.busy = { [weak self] in self?.pilot.active == true }
        session.onStatus = { [weak self, weak session] text in
            guard let self, self.duplex === session else { return }
            self.liveStatus = text
            if text.isEmpty { self.sentFrame = nil }
        }
        session.onInterrupt = { [weak self, weak session] in
            guard let self, self.duplex === session else { return }
            self.anticipation.clear()
            self.waitingForAnswer?.cancel()
            self.voiceTurn = nil
            self.pilot.cancel("已收到新的输入，旧任务已停止")
            self.nativeCaption = ""
            self.voice.showTranscript("")
            self.prediction = ""
        }
        session.onPartial = { [weak self, weak session] text in
            guard let self, self.duplex === session else { return }
            if Commands.stop(text) {
                self.stop()
                return
            }
            self.voice.showTranscript(text)
            self.prediction = text.brief(32)
            if let session { self.anticipation.listen(text, desk: self, session: session) }
        }
        session.onUncertain = { [weak self, weak session] message in
            guard let self, self.duplex === session else { return }
            self.notes = message
            self.voice.showTranscript(message)
        }
        session.onFinal = { [weak self, weak session] goal, turn in
            guard let self, let session, self.duplex === session else { return }
            self.voice.showTranscript("")
            self.prediction = ""
            defer { self.anticipation.clear() }
            guard !Policy.sensitive(goal) else {
                self.stop()
                self.notes = "可能包含敏感内容，已停止共享"
                return
            }
            if session.canAnswerNatively {
                // Preserve temporal context for questions about what was just
                // seen or heard. A silent provider gets one read-only fallback.
                if self.cloud.remember { self.memory.heardAnswer(nil, scope: session.scope) }
                self.lastCommand = goal
                self.pilot.beginConversationReply()
                self.waitingForAnswer = Task { [weak self, weak session] in
                    do { try await sleepMS(2400) } catch { return }
                    guard let self, let session, self.duplex === session, session.open, session.generation == turn,
                        session.claimAnswerFallback(for: turn)
                    else { return }
                    self.send(goal, spokenTurn: turn)
                }
            } else {
                self.send(goal, spokenTurn: turn)
                if !self.pilot.active && session.open && TaskControl(goal)?.localReport != true {
                    session.report("尚未执行，请用户查看提示", for: turn)
                }
            }
        }
        session.onAnswerNames = { [weak self, weak session] names in
            guard let self, let session, session.open, self.duplex === session, self.cloud.remember else { return }
            self.memory.heardAnswer(names, scope: session.scope)
        }
        session.onCaption = { [weak self, weak session] text in
            guard let self, self.duplex === session else { return }
            self.nativeCaption = text
        }
        session.onFailure = { [weak self, weak session] message in
            guard let self, self.duplex === session else { return }
            self.stop()
            self.notes = message
        }
    }
}

/// At most one draft per utterance, optionally with one independent read. ASR can
/// revise a partial at any time. The normal final path performs a second,
/// independent equality check on every model input and the underlying scene.
@MainActor final class SpeechPreparation {
    private var waiting: Task<Void, Never>?
    private var attempted: Int?
    private var plan: AgentRun.WarmPlan?

    func clear() {
        waiting?.cancel()
        waiting = nil
        plan?.cancel()
        plan = nil
        attempted = nil
    }

    func stage(_ draft: AgentRun.WarmPlan, for turn: Int) {
        plan?.cancel()
        attempted = turn
        plan = draft
    }

    // New words can supersede a partial well before the final event.
    // Retain the spent turn even when cancelling its request. Otherwise
    // every revision during the same utterance could incur a new charge.
    func canStart(_ partial: String, for turn: Int) -> Bool {
        guard attempted == turn else { return true }
        if plan?.goal != Self.anticipatedGoal(partial) {
            plan?.cancel()
            plan = nil
        }
        return false
    }

    func take(_ turn: Int) -> AgentRun.WarmPlan? {
        guard attempted == turn else { return nil }
        defer { plan = nil }
        return plan
    }

    // The realtime recognizer often publishes its sentence stop only in
    // the final event. Predict that one character on the *draft* side.
    // A different final, even by one comma, requires a completely new read.
    static func anticipatedGoal(_ partial: String) -> String {
        guard let last = partial.unicodeScalars.last, (0x4E00...0x9FFF).contains(last.value),
            !partial.contains(where: { "「」『』“”\\\"".contains($0) })
        else { return partial }
        return partial + "。"
    }

    static func eligible(_ text: String) -> Bool {
        TaskControl(text) == nil && FrameReference.parse(text) == nil && (6...500).contains(text.count)
            && !Policy.sensitive(text)
            && ModelIntent.classify(text) == .click && Commands.cloudAgenda(text) == nil
    }

    static func settleMS(_ length: Int) -> Int { min(860, 500 + 15 * length) }

    func listen(_ text: String, desk: Workbench, session: DuplexSession) {
        let turn = session.generation
        guard session.supportsPlanning, desk.cloud.prepareWhileSpeaking, canStart(text, for: turn) else { return }
        waiting?.cancel()
        guard Self.eligible(text) else { return }
        waiting = Task { [weak self, weak desk, weak session] in
            do {
                // An ASR delta often lags the last syllable by several
                // hundred milliseconds. Debounce against actual PCM quiet
                // time as well as text changes. Start a single draft.
                guard let voice = session?.sinceVoice, voice.ms < 2000 else { return }
                let settle = Self.settleMS(text.count)
                try await sleepMS(max(100, settle - voice.ms))
                // A new syllable can arrive without an immediate ASR delta.
                // Move the deadline with the audio, not the prior partial.
                while let quiet = session?.sinceVoice, quiet.ms < settle {
                    try await sleepMS(max(10, settle - quiet.ms))
                }
                guard let self, let desk, let session, session.open, desk.duplex === session,
                    turn == session.generation, self.attempted != turn,
                    let since = session.sinceVoice, (settle...2200).contains(since.ms),
                    session.allowsPreparation(text)
                else { return }
                let candidate = Self.anticipatedGoal(text)
                let options = try desk.cloud.chatOptions(studio: desk.tab == .studio, goal: candidate)
                let scene: Scene
                if options.shareImage {
                    guard let captured = try await session.planningSnapshot() else { return }
                    scene = captured
                } else {
                    guard let target = desk.target, Desktop.allowed(target) else { return }
                    let pid = target.processIdentifier
                    let page = try await Task.detached(priority: .userInitiated) { try AXReader.scan(pid) }.value
                    guard !page.truncated, !page.privateFields, target.isActive || NSApp.isActive else { return }
                    scene = Scene(scope: page.scope, nodes: page.nodes, bounds: page.bounds)
                }
                try Task.checkCancellation()
                guard desk.duplex === session, session.allowsPreparation(text),
                    turn == session.generation, scene.scope == session.scope
                else { return }
                let draft = try AgentRun.prepare(
                    candidate, scene: scene, model: HTTPPlanner(options: options),
                    memory: desk.cloud.remember ? desk.memory : nil, history: session.history(for: candidate),
                    prepareChecks: desk.cloud.prepareChecks)
                self.stage(draft, for: turn)
                #if DEBUG
                if CommandLine.arguments.contains("--spoken-board") && CommandLine.arguments.contains("--audit-fixture")
                {
                    print("prepared", turn, "chars", text.count, "quiet", since.ms)
                }
                #endif
            } catch {
                // Preparation is optional, no partial may fail or execute a task.
            }
        }
    }
}
