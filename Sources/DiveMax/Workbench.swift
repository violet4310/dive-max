import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

@MainActor
final class Workbench: ObservableObject {
    enum Tab: String, CaseIterable { case studio = "画布", desktop = "桌面" }
    let pilot = Pilot()
    let studio = Studio()
    let voice = Voice()
    let marks = Marks()
    private let speaker = AVSpeechSynthesizer()
    private var hint: Task<Void, Never>?
    private var preparation: Task<Void, Never>?
    private var primed: Scene?
    private var pending: PendingChoice?
    #if DEBUG
    var allowTentative = true
    var testVoicePort: UInt16?
    #endif
    @Published var tab = Tab.studio
    @Published var draft = ""
    @Published var lastCommand = ""
    @Published var notes = ""
    @Published var running = [NSRunningApplication]()
    @Published var target: NSRunningApplication?
    @Published var access = Access()
    @Published var preview = true
    @Published var pace: Pace = .fast
    @Published var vision = false
    @Published var askEvery = false
    enum Mode: String, CaseIterable {
        case cloud = "云端 API", live = "实时会话", service = "流式接口", local = "本机模型", off = "仅指令"
    }
    let worker = MLXWorker()
    @Published var mode: Mode = CloudSettings.present ? .cloud : .off {
        didSet {
            guard mode != oldValue else { return }
            stop()
            if mode != .live {
                liveOptions.token = ""
                liveOptions.shareImage = false
                liveOptions.shareAudio = false
            }
            handsFree = false
            if mode != .cloud { cloud = CloudSettings() }
            if mode != .local { Task { await worker.stop() } }
            if mode != .service {
                model.token = ""
                model.shareImage = false
            }
        }
    }
    var planner: Planner? {
        switch mode {
        case .off: return nil
        case .cloud: return live
        case .local: return LocalPlanner(worker: worker, pending: pending)
        case .service: return HTTPPlanner(options: model)
        case .live: return live
        }
    }
    @Published var cloud = CloudSettings() {
        didSet {
            if oldValue.shareAudio && !cloud.shareAudio { handsFree = false }
            if cloud != oldValue && mode == .cloud && (live != nil || pilot.active || voice.listening || voice.starting)
            {
                stop()
            }
        }
    }
    @Published var model = ModelOptions() {
        didSet { if mode == .service && pilot.active { stop() } }
    }
    @Published var liveOptions = LiveOptions() {
        didSet { if oldValue != liveOptions && live != nil { stop() } }
    }
    @Published private(set) var liveStatus = ""
    private(set) var live: LiveTurn?
    @Published var handsFree = false {
        didSet { if oldValue && !handsFree && (voice.starting || voice.listening) { stop() } }
    }
    @Published var language = "zh-CN"
    @Published var speak = false
    @Published var prediction = ""
    @Published var shortcutsReady = true
    var showSettings: () -> Void = {}
    var showMain: () -> Void = {}
    var showPanel: () -> Void = {}
    var closePanel: () -> Void = {}

    var targetName: String { target?.localizedName ?? "选择应用" }
    var privacy: String {
        if mode == .cloud {
            if !liveStatus.isEmpty { return liveStatus }
            let view = tab == .studio ? "画布" : cloud.shareWindow ? "窗口" : "控件文字"
            return "云端 · " + (cloud.shareAudio ? "语音 + " : "") + view
        }
        if mode == .live {
            if !liveStatus.isEmpty { return liveStatus }
            let media = [liveOptions.shareAudio ? "语音" : nil, liveOptions.shareImage ? "画面" : nil].compactMap { $0 }
                .joined(separator: " + ")
            return liveOptions.vendor.rawValue + " · " + (media.isEmpty ? "控件文字" : media)
        }
        guard mode == .service else { return mode == .local ? "本机 · MLX" : "仅本机" }
        return model.shareImage ? "模型 · 窗口图像" : "模型 · 控件文字"
    }

    init() {
        voice.onPartial = { [weak self] text in
            guard let self else { return }
            if self.pilot.active { self.pilot.cancel("听到新指令，已取消旧任务") }
            self.speaker.stopSpeaking(at: .immediate)
            self.draft = text
            self.predict(text)
        }
        voice.onProblem = { [weak self] in self?.stop() }
        voice.onIdle = { [weak self] in self?.notes = "连续指令已暂停，麦克风已关闭" }
        voice.onStop = { [weak self] in self?.stop() }
        voice.onFinal = { [weak self] text in
            guard let self else { return }
            self.prediction = ""
            let scope = self.live?.speechScope
            self.send(text)
            if self.handsFree, self.mode == .cloud, self.cloud.shareAudio, self.pilot.active, let scope {
                self.listenForNext(scope: scope)
            }
        }
        pilot.didFinish = { [weak self] level, message in
            guard let self else { return }
            if self.mode == .cloud && self.handsFree
                && (level == .failed || self.pilot.receipts.last?.level == .pending)
            {
                self.voice.stop()
            }
            guard self.speak, !self.voice.listening, !self.handsFree else { return }
            let speech = AVSpeechUtterance(string: self.pilot.answer.isEmpty ? message : self.pilot.answer.brief(200))
            speech.voice = AVSpeechSynthesisVoice(language: self.language)
            self.speaker.speak(speech)
        }
    }

    // A partial transcript can highlight a unique exact match, never commit an
    // action. The final transcript starts a fresh read with normal policy checks.
    private func predict(_ text: String) {
        cancelHint()
        guard let steps = Commands.parse(text) else {
            anticipate(text)
            return
        }
        prediction = steps.map(\.title).joined(separator: " → ")
        guard let first = steps.first, first.targeted, !first.value.hasPrefix("#"),
            !Policy.sensitive(first.value)
        else { return }
        if tab == .studio {
            if let item = studio.nodes.first(where: { $0.label.folded == first.value.folded }) {
                studio.mark([item], numbered: false)
                studio.finish(keepMarks: true)
            }
            return
        }
        guard let target, target.isActive, Desktop.allowed(target), AXIsProcessTrusted() else { return }
        let pid = target.processIdentifier
        hint = Task { [weak self] in
            do {
                try await sleepMS(150)
                let reader = Task.detached(priority: .userInitiated) { try AXReader.scan(pid) }
                let page = try await withTaskCancellationHandler(
                    operation: { try await reader.value }, onCancel: { reader.cancel() })
                try Task.checkCancellation()
                guard let self, self.voice.listening, self.draft == text, target.isActive,
                    self.target == target, !self.pilot.active
                else { return }
                let exact = page.nodes.filter { $0.label.folded == first.value.folded }
                guard exact.count == 1 else { return }
                self.marks.show(exact, numbered: false)
                self.marks.bind(page.pid)
                self.marks.linger(1200)
            } catch { return }
        }
    }

    private func anticipate(_ text: String) {
        #if DEBUG
        guard allowTentative else { return }
        #endif
        guard mode == .local, voice.listening, text.count >= 5, text.count < 300,
            let scene = primed, !pilot.active, !vision || tab == .studio,
            case .choose(let clause) = Commands.agenda(text, semantic: true)?.first,
            let packet = try? LocalPlanner.request(clause, scene: scene, op: ModelIntent.classify(clause).rawValue)
        else { return }
        hint = Task { [weak self] in
            do { try await sleepMS(115) } catch { return }
            guard let self, self.mode == .local, self.voice.listening, self.draft == text,
                !self.pilot.active, self.pending?.packet != packet
            else { return }
            let worker = self.worker
            self.pending = PendingChoice(
                packet: packet, scene: scene,
                job: Task { try await worker.ask(packet, tentative: true) })
        }
    }

    private func clearPreparation(cancel: Bool = true) {
        preparation?.cancel()
        preparation = nil
        if cancel { pending?.job.cancel() }
        pending = nil
        primed = nil
    }

    private func cancelHint() {
        hint?.cancel()
        hint = nil
        prediction = ""
        if !pilot.active {
            marks.clear()
            studio.finish(keepMarks: false)
        }
    }

    func refresh() {
        access = Access()
        running = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && Desktop.allowed($0) && $0.localizedName != nil
        }.sorted { ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "") == .orderedAscending }
        if target?.isTerminated == true { target = nil }
    }

    func pick(_ app: NSRunningApplication?) {
        stop()
        target = app
        notes = ""
    }

    func switchTo(_ new: Tab) {
        if tab != new {
            stop()
            draft = ""
            notes = ""
            lastCommand = ""
            tab = new
        }
        if new == .desktop { refresh() }
    }

    // Precompute visible controls only. No tentative words, model actions,
    // audio or images are sent to the local worker during preparation.
    func prepareLocal(delayed: Bool = false) {
        guard mode == .local, !pilot.active, preparation == nil else { return }
        let tab = self.tab, target = self.target, planner = LocalPlanner(worker: worker)
        preparation = Task { [weak self] in
            defer { if !Task.isCancelled { self?.preparation = nil } }
            do {
                if delayed { try await sleepMS(240) }
                guard let self, self.mode == .local, !self.pilot.active, tab == self.tab, self.target == target else {
                    return
                }
                let scene: Scene
                if tab == .studio {
                    scene = try await self.studio.observe(vision: .none, image: false)
                } else {
                    guard let target, Desktop.allowed(target), AXIsProcessTrusted() else { return }
                    let pid = target.processIdentifier
                    let snapshot = try await Task.detached { try AXReader.scan(pid) }.value
                    guard !snapshot.privateFields, self.target == target else { return }
                    scene = Scene(scope: snapshot.scope, nodes: snapshot.nodes)
                }
                try Task.checkCancellation()
                guard !self.pilot.active, self.mode == .local else { return }
                self.primed = scene
                await planner.prepare(scene)
            } catch { return }
        }
    }

    private func sessionOptions() throws -> LiveOptions {
        #if DEBUG
        if let port = testVoicePort {
            return LiveOptions(
                vendor: .seed, model: LiveVendor.seed.model, gateway: "ws://127.0.0.1:\(port)/follow", shareImage: true,
                shareAudio: true)
        }
        #endif
        return mode == .cloud ? try cloud.voiceOptions(studio: tab == .studio) : liveOptions
    }

    func makeLive() throws -> LiveTurn {
        let config = try sessionOptions()
        var picture: LivePicture?
        if config.shareImage {
            if tab == .studio {
                picture = LivePicture(studio: studio)
            } else if let target, Desktop.allowed(target) {
                picture = LivePicture(application: target)
            } else {
                throw DiveError("请选择要共享的应用")
            }
        }
        let locator =
            mode == .cloud && config.gateway == CloudSettings.realtime && config.shareImage
            ? try cloud.chatOptions(studio: tab == .studio) : nil
        let turn = try LiveTurn(options: config, picture: picture, spotOptions: locator, fastMode: pace == .fast)
        if turn.cloudSpeech {
            let tab = self.tab, target = self.target
            // A disposable, clearly marked overlay may accompany the
            // partial transcript. Any revision, stop or failure clears it.
            turn.onOverlayDraft = { [weak self, weak turn] scope, text in
                guard let self, self.live === turn, self.voice.listening, self.tab == tab, self.target == target,
                    !self.pilot.active
                else { return }
                self.cancelHint()
                self.prediction = "候选 · " + text.brief(18)
                if tab == .studio, scope == "studio" {
                    self.studio.showDraft(text)
                } else if let target, target.isActive, Desktop.allowed(target),
                    let page = try? AXReader.root(target.processIdentifier), page.scope == scope
                {
                    guard (try? self.marks.label(text, in: page.bounds, draft: true)) != nil else { return }
                    self.marks.bind(page.pid)
                    self.marks.linger(1800)
                }
            }
            turn.onProvisional = { [weak self, weak turn] item in
                guard let self, self.live === turn, self.voice.listening, self.tab == tab, self.target == target,
                    !self.pilot.active
                else { return }
                self.cancelHint()
                self.prediction = "候选 · " + item.label.brief(14)
                if tab == .studio, self.studio.nodes.contains(item) {
                    self.studio.mark([item], numbered: false)
                    self.studio.finish(keepMarks: true)
                }
            }
            turn.observeStart = { [weak self] in
                guard let self, self.tab == tab, self.target == target else { throw CancellationError() }
                if tab == .studio { return try await self.studio.observe(vision: .none, image: false) }
                guard let target, Desktop.allowed(target), AXIsProcessTrusted() else {
                    throw DiveError("实时桌面语音需要选择应用并授权辅助功能")
                }
                let pid = target.processIdentifier
                let page = try await Task.detached(priority: .userInitiated) { try AXReader.scan(pid) }.value
                guard !page.privateFields else { throw DiveError("当前窗口含受保护输入框，已停止") }
                return Scene(scope: page.scope, nodes: page.nodes, truncated: page.truncated)
            }
        }
        live = turn
        turn.onStatus = { [weak self, weak turn] status in
            guard let self, self.live === turn else { return }
            self.liveStatus = status
            if status.isEmpty { self.live = nil }
        }
        turn.onFailure = { [weak self] message in
            guard let self else { return }
            self.pilot.cancel(message)
            self.voice.stop()
            self.notes = message
            self.cancelHint()
        }
        return turn
    }

    func stop() {
        clearPreparation()
        pilot.cancel()
        live?.close()
        voice.stop()
        cancelHint()
        speaker.stopSpeaking(at: .immediate)
        prediction = ""
    }

    // Only reached after a final cloud transcript from an explicitly
    // started microphone session. No background socket while waiting.
    private func listenForNext(scope: String) {
        let tab = self.tab, target = self.target
        voice.begin(
            language: language, continuous: false,
            wake: { [weak self] in
                guard let self, self.mode == .cloud, self.handsFree, self.cloud.shareAudio,
                    self.tab == tab, self.target == target
                else { throw CancellationError() }
                self.pilot.cancel("听到新的语音，已中止上一项")
                self.live?.close()
                self.cancelHint()
                if tab == .desktop {
                    guard let target, target.isActive, Desktop.allowed(target),
                        let root = try? AXReader.root(target.processIdentifier), root.scope == scope
                    else {
                        throw DiveError("目标不在前台或窗口已变化，连续指令已停止")
                    }
                }
                let turn = try self.makeLive()
                turn.requiredScope = scope
                return turn
            })
    }

    func mic() {
        if voice.listening || voice.starting {
            if voice.waiting || voice.starting || (handsFree && mode != .cloud) {
                stop()
            } else {
                voice.finishTurn()
            }
        } else {
            speaker.stopSpeaking(at: .immediate)
            if pilot.active { pilot.cancel("语音接管") }
            prepareLocal()
            if (mode == .live && (liveOptions.shareAudio || liveOptions.shareImage))
                || (mode == .cloud && cloud.shareAudio)
            {
                do {
                    if tab == .desktop && target == nil { throw DiveError("请先选择目标应用") }
                    let turn = try makeLive()
                    voice.begin(
                        language: language, continuous: false, forwarding: turn.cloudSpeech ? nil : turn.microphone(),
                        remote: turn.cloudSpeech ? turn : nil, onReady: { [weak turn] in turn?.start() }
                    )
                } catch { notes = error.localizedDescription }
            } else {
                voice.begin(language: language, continuous: handsFree && mode != .live && mode != .cloud)
            }
        }
    }

    func send(_ text: String) {
        let goal = text.trimmed
        guard !goal.isEmpty else { return }
        if Commands.stop(goal) {
            stop()
            draft = ""
            return
        }
        if voice.listening || voice.starting {
            if !voice.starting { voice.finishTurn() }
            return
        }
        speaker.stopSpeaking(at: .immediate)
        voice.problem = nil
        notes = ""
        cancelHint()
        if pilot.active { pilot.cancel() }
        var submitted = false
        defer {
            clearPreparation(cancel: !submitted)
            if !submitted { live?.close() }
        }
        let world: Surface
        if tab == .studio {
            world = studio
        } else {
            refresh()
            let launch: Bool
            if case .action(let first) = Commands.agenda(goal, semantic: mode == .local)?.first {
                launch = first.op == .launch
            } else {
                launch = false
            }
            guard target != nil || launch else {
                notes = "先选一个应用，或说「打开计算器」"
                return
            }
            guard access.accessibility else {
                notes = "请在设置中开启辅助功能"
                return
            }
            world = Desktop(
                target: launch ? nil : target, marks: marks, preview: preview,
                reviewing: { [weak self] in self?.pilot.approval != nil },
                onStop: { [weak self] in self?.stop() },
                onLaunch: { [weak self] app in self?.target = app })
            showPanel()
        }
        if mode == .live && live?.cloudSpeech != true {
            if Commands.agenda(goal, semantic: false) != nil {
                live?.close()
            } else {
                guard !Policy.sensitive(goal) else {
                    notes = "此请求包含敏感内容，已停止"
                    return
                }
                if live == nil {
                    do { _ = try makeLive() } catch {
                        notes = error.localizedDescription
                        return
                    }
                }
            }
        }
        var selected = planner
        if mode == .cloud, live == nil, Commands.agenda(goal, semantic: false) == nil {
            do { selected = HTTPPlanner(options: try cloud.chatOptions(studio: tab == .studio)) } catch {
                notes = error.localizedDescription
                return
            }
        }
        lastCommand = goal
        draft = ""
        submitted = true
        let options = RunOptions(
            pace: pace, preview: preview, vision: vision,
            planner: selected, requireEveryStep: askEvery, speech: live?.speechContext)
        pilot.submit(goal, to: world, options: options)
    }

    func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Dive Max · \(studio.poster.place.rawValue).png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try PosterArtwork.png(studio.poster).write(to: url, options: .atomic)
            notes = "已导出 \(url.lastPathComponent)"
        } catch { notes = error.localizedDescription }
    }
}

extension PosterArtwork {
    @MainActor static func jpeg(_ poster: Poster) throws -> Data {
        let renderer = ImageRenderer(content: PosterArtwork(poster: poster).frame(width: 960, height: 540))
        renderer.scale = 1
        guard let cg = renderer.cgImage,
            let data = NSBitmapImageRep(cgImage: cg).representation(
                using: .jpeg, properties: [.compressionFactor: 0.72])
        else { throw DiveError("无法生成视觉模型输入") }
        return data
    }
    @MainActor static func png(_ poster: Poster) throws -> Data {
        let renderer = ImageRenderer(content: PosterArtwork(poster: poster).frame(width: 960, height: 540))
        renderer.scale = 2
        guard let cg = renderer.cgImage,
            let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
        else {
            throw DiveError("无法生成海报")
        }
        return data
    }
}
