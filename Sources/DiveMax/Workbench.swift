import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

@MainActor
final class Workbench: ObservableObject {
    enum Tab: String, CaseIterable { case desktop = "桌面", studio = "画布" }
    let pilot = Pilot()
    let memory = TaskMemory()
    let studio = Studio()
    let voice = Voice()
    let marks = Marks()
    private var hint: Task<Void, Never>?
    #if DEBUG
    var testVoicePort: UInt16?
    // A separate non-activating process can stand in for the chosen app
    // during an end-to-end audio replay. It must pass bindTestProcess.
    var testPanel: PanelTrial?
    var testBoard: Process?
    weak var testExecutor: Desktop?
    #endif
    @Published var tab: Tab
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
        case cloud = "云端 API", live = "实时会话", service = "流式接口", off = "仅指令"
    }
    @Published var mode: Mode = CloudSettings.present ? .cloud : .off {
        didSet {
            guard mode != oldValue else { return }
            memory.clear()
            stop()
            if mode != .live {
                liveOptions.token = ""
                liveOptions.shareImage = false
                liveOptions.shareAudio = false
            }
            handsFree = mode == .cloud && cloud.shareAudio
            if mode != .cloud { cloud = CloudSettings() }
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
        case .service: return HTTPPlanner(options: model)
        case .live: return live
        }
    }
    @Published var cloud = CloudSettings() {
        didSet {
            if oldValue != cloud { memory.clear() }
            if oldValue.shareAudio != cloud.shareAudio { handsFree = cloud.shareAudio }
            if cloud != oldValue && mode == .cloud
                && (duplex != nil || live != nil || pilot.active || voice.listening || voice.starting)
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
    @Published var liveStatus = ""
    // The workbench may show the most recent JPEG already written to the
    // active duplex socket. Never capture a second image for the preview.
    @Published var sentFrame: SentFrame?
    struct SentFrame {
        let image: NSImage
        let number: Int
    }

    @Published var duplex: DuplexSession? {
        didSet { pilot.microphone = duplex?.microphone }
    }
    @Published var nativeCaption = ""
    var voiceTurn: Int?
    var anticipation = SpeechPreparation()
    var waitingForAnswer: Task<Void, Never>?
    private(set) var live: LiveTurn?
    @Published var handsFree = false {
        didSet { if oldValue && !handsFree && (voice.starting || voice.listening) { stop() } }
    }
    @Published var speak = true {
        didSet { if duplex != nil && oldValue != speak { stop() } }
    }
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
        guard mode == .service else { return "仅指令" }
        return model.shareImage ? "模型 · 窗口图像" : "模型 · 控件文字"
    }

    init(tab: Tab = .studio) {
        self.tab = tab
        voice.onPartial = { [weak self] text in
            guard let self else { return }
            if self.pilot.active { self.pilot.cancel("听到新指令，已取消旧任务") }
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
            #if DEBUG
            if self.voice.simulateFollowUp, self.handsFree, self.mode == .cloud, self.cloud.shareAudio,
                self.pilot.active, let scope
            {
                self.listenForNext(scope: scope)
            }
            #endif
        }
        pilot.didFinish = { [weak self] level, message in
            guard let self else { return }
            guard let session = self.duplex, let turn = self.voiceTurn else { return }
            let checked =
                self.pilot.goalVerified
                || (!self.pilot.receipts.isEmpty && self.pilot.receipts.allSatisfy { $0.level == .verified })
            let result: String
            if level == .failed || self.pilot.receipts.last?.level == .pending {
                result = "任务已暂停，未核实完成。请用户查看界面"
            } else if checked {
                let details = self.pilot.receipts.suffix(3).map {
                    $0.text.replacingOccurrences(of: #"#\d+\s*"#, with: "", options: .regularExpression)
                        .replacingOccurrences(of: " · ", with: "，")
                }.joined(separator: "。")
                result = self.pilot.goalVerified ? "已核对。" + self.pilot.answer : details
            } else if self.pilot.steps == 0 && message == "已回答" {
                result = self.pilot.answer
            } else {
                result = "请用户核对界面。" + message
            }
            session.report(result, for: turn)
            self.voiceTurn = nil

        }
    }

    // A partial transcript can highlight a unique exact match, never commit an
    // action. The final transcript starts a fresh read with normal policy checks.
    private func predict(_ text: String) {
        cancelHint()
        guard let steps = Commands.parse(text) else {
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
        if target?.isTerminated == true { pick(nil) }
    }

    func pick(_ app: NSRunningApplication?) {
        guard target != app else { return }
        stop()
        memory.clear()
        pilot.clearResult()
        lastCommand = ""
        if target != nil { draft = "" }
        target = app
        notes = ""
    }

    func switchTo(_ new: Tab) {
        if tab != new {
            stop()
            memory.clear()
            pilot.clearResult()
            draft = ""
            notes = ""
            lastCommand = ""
            tab = new
        }
        if new == .desktop { refresh() }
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
        anticipation.clear()
        waitingForAnswer?.cancel()
        waitingForAnswer = nil
        voiceTurn = nil
        duplex?.close()
        duplex = nil
        sentFrame = nil
        nativeCaption = ""
        pilot.cancel()
        memory.discardInterruptedViews()
        live?.close()
        voice.stop()
        cancelHint()
        prediction = ""
    }

    #if DEBUG
    // Legacy reconnect fixtures still assert the original microphone guard.
    // Only reached after a final cloud transcript from an explicitly
    // started microphone session. No background socket while waiting.
    private func listenForNext(scope: String) {
        let tab = self.tab, target = self.target
        voice.begin(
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

    #endif

    func mic() {
        if voice.listening || voice.starting {
            if duplex != nil || voice.waiting || voice.starting || (handsFree && mode != .cloud) {
                stop()
            } else {
                voice.finishTurn()
            }
        } else {
            guard mode == .cloud, cloud.shareAudio else {
                notes = "请在设置中选择云端 API 并开启实时语音"
                return
            }
            if pilot.active { pilot.cancel("语音接管") }
            do {
                if tab == .desktop && target == nil { throw DiveError("请先选择目标应用") }
                if handsFree {
                    let session = try makeDuplex()
                    voice.begin(duplex: session, play: speak, onReady: { [weak session] in session?.start() })
                    return
                }
                let turn = try makeLive()
                voice.begin(remote: turn, onReady: { [weak turn] in turn?.start() })
            } catch { notes = error.localizedDescription }
        }
    }

    // Only edits originating in the keyboard binding take ownership.
    // Programmatic transcript updates must never cancel their own turn.
    func editDraft(_ value: String) {
        guard value != draft else { return }
        draft = value
        if let duplex {
            duplex.setComposing(!value.isEmpty)
        } else if pilot.active && !value.isEmpty {
            pilot.cancel("正在输入新的指令，已停止旧任务")
        }
    }

    func send(_ text: String, spokenTurn: Int? = nil, reference: ReferenceRequest? = nil) {
        let goal = text.trimmed
        guard !goal.isEmpty else { return }
        if let reference {
            guard mode == .cloud, tab == .desktop, target != nil,
                !pilot.active, !voice.listening, !voice.starting, live == nil, duplex == nil,
                spokenTurn == nil, reference.goal.trimmed == goal, !Policy.sensitive(goal),
                TaskControl(goal) == nil, !ModelIntent.requestsLabel(goal), !ModelIntent.requestsSpot(goal)
            else {
                notes = "任务状态已改变或指令不适合引用资料，请重新检查"
                return
            }
        }
        if Commands.stop(goal) {
            stop()
            draft = ""
            return
        }
        if let session = duplex {
            guard session.open else { return }
            if let spokenTurn {
                guard spokenTurn == session.generation else { return }
                voiceTurn = spokenTurn
            } else {
                session.typedCorrection()
                guard session.open else { return }
                voiceTurn = nil
            }
        } else if voice.listening || voice.starting {
            if !voice.starting { voice.finishTurn() }
            return
        }
        voice.problem = nil
        notes = ""
        cancelHint()
        if pilot.active { pilot.cancel() }
        if let control = TaskControl(goal), control.localReport {
            // Use the same on-screen receipt for typed and spoken status.
            // A status check cannot apply input, lose a pause or restart it.
            let report: String
            if control == .progress {
                report = pilot.progressReport
            } else if mode != .cloud || !cloud.remember || !cloud.indexFrames || duplex == nil {
                report = "请在连续对话开始前开启记忆和按时间回看，并共享画面。"
            } else if control == .unmarkFrame {
                report = duplex?.markFrame(nil) == true ? "画面标记已清除。" : "当前无法清除标记。"
            } else if let n = duplex?.markCurrent(turn: spokenTurn) {
                report = "已标记第 \(n) 张共享画面，仍按原来的时间到期。"
            } else {
                report = "这次没有可标记的画面，请等画面发出后再试。"
            }
            lastCommand = goal
            if let spokenTurn, let duplex {
                duplex.report(report, for: spokenTurn)
                voiceTurn = nil
            } else {
                draft = ""
                notes = report
            }
            return
        }
        if (TaskControl(goal) == .resume || TaskControl(goal) == .restore)
            && (mode != .cloud || !cloud.remember || live != nil)
        {
            notes = "需要启用云端 API 和同一窗口记忆。请重新说明目标。"
            return
        }
        let frameRequest = FrameReference.parse(goal)
        let timedHistory = frameRequest == nil ? nil : duplex?.history(for: goal)
        if let frameRequest {
            guard frameRequest != .ambiguous else {
                notes = frameRequest.hint
                return
            }
            guard mode == .cloud, cloud.remember, cloud.indexFrames, reference == nil, live == nil,
                timedHistory?.request == frameRequest
            else {
                if frameRequest.points.contains(.marked) {
                    notes = "请先开启按时间回看，说「记住这个画面」。在画面改变后、标记到期前再比较。"
                    return
                }
                if frameRequest.comparing {
                    notes = "需要两张不同的已共享画面。请先开启「按时间回看」，选择近 30 秒内两个有效的帧号或时间点。"
                    return
                }
                notes = "找不到" + frameRequest.hint + "。请在连续共享前开启「按时间回看」，仅限 30 秒内已发出的画面。"
                return
            }
        }
        var submitted = false
        defer {
            if !submitted { live?.close() }
        }
        let world: Surface
        #if DEBUG
        let panel: Surface? = testPanel ?? (tab == .studio ? studio as Surface : nil)
        #else
        let panel: Surface? = tab == .studio ? studio : nil
        #endif
        if let panel {
            world = panel
        } else {
            refresh()
            let launch: Bool
            let direct = mode == .cloud ? Commands.cloudAgenda(goal) : Commands.agenda(goal, semantic: false)
            if case .action(let first) = direct?.first {
                launch = first.op == .launch
            } else {
                launch = false
            }
            if launch && reference != nil {
                notes = "带资料的任务只能操作已选应用"
                return
            }
            guard target != nil || launch else {
                notes = "先选一个应用，或说「打开计算器」"
                return
            }
            guard access.accessibility else {
                notes = "请在设置中开启辅助功能"
                return
            }
            let desktop = Desktop(
                target: launch ? nil : target, marks: marks, preview: preview,
                shared: !launch && mode == .cloud && cloud.shareWindow ? duplex?.liveProducer : nil,
                allowVisualAreas: !launch && mode == .cloud && live == nil && cloud.shareWindow
                    && cloud.allowVisualAreas,
                reviewing: { [weak self] in self?.pilot.approval != nil },
                onStop: { [weak self] in self?.stop() },
                onLaunch: { [weak self] app in self?.target = app })
            #if DEBUG
            if let testBoard {
                guard !launch, duplex?.liveProducer != nil,
                    (try? desktop.bindTestProcess(testBoard)) != nil
                else {
                    notes = "隔离测试窗口或授权画面不可用"
                    return
                }
                testExecutor = desktop
            }
            #endif
            world = desktop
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
        if mode == .cloud, live == nil,
            reference != nil || frameRequest != nil || TaskControl(goal) == .restore
                || Commands.cloudAgenda(goal) == nil
        {
            do { selected = HTTPPlanner(options: try cloud.chatOptions(studio: tab == .studio, goal: goal)) } catch {
                notes = error.localizedDescription
                return
            }
        }
        lastCommand = goal
        if spokenTurn == nil { draft = "" }
        submitted = true
        var options = RunOptions(
            pace: pace, preview: preview, vision: mode == .cloud ? false : vision,
            planner: selected, requireEveryStep: askEvery || TaskControl(goal) == .restore, speech: live?.speechContext)
        options.requiredScope = reference?.scope ?? duplex?.scope
        if let timed = timedHistory?.timed {
            options.requireEveryStep = true
            if let second = timedHistory?.second {
                notes = "只读对比第 \(timed.sent) 帧和第 \(second.sent) 帧，不执行操作。"
            } else {
                notes = "引用已发出的第 \(timed.sent) 帧。操作前将逐项核对当前窗口。"
            }
        }
        if reference != nil {
            options.requireEveryStep = true
            notes = "只向本次任务提供勾选的文字，每一步都需核对"
        }
        options.fromMicrophone = spokenTurn != nil
        if let spokenTurn, duplex?.recoveredTurn == spokenTurn {
            // Independent recognition recovered missing audio. Require an
            // individual decision for each desktop operation after review.
            options.requireEveryStep = true
            notes = "已用整句语音复核，请核对指令并逐步确认。"
        }
        options.memory = mode == .cloud && cloud.remember && reference == nil ? memory : nil
        if mode == .cloud, let planner = selected as? HTTPPlanner {
            let agent = AgentRun(
                model: planner, memory: options.memory, overlapReview: true, reference: reference?.text)
            if cloud.remember { agent.history = timedHistory ?? duplex?.history(for: goal) }
            if let spokenTurn { agent.warmPlan = anticipation.take(spokenTurn) }
            options.agent = agent
        }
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
