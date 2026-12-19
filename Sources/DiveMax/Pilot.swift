import Foundation
import Combine

struct Approval: Identifiable {
    let id = UUID()
    let reason: String
    let action: String
    let details: String
    var grouped = false
}

/// Avoid OCR for keyboard/focus operations. Numbered targets must be resolved
/// against the same complete recognition mode used when drawing their badges.
enum TextScan: Equatable {
    case none, full, match(String, needsPress: Bool = false)

    // Exact native controls have precedence. Duplicate native names remain
    // ambiguous and are reported by Scene.resolve without reading pixels.
    func afterControls(_ nodes: [Node]) -> TextScan {
        guard case .match(let name, let needsPress) = self else { return self }
        let term = name.folded
        let hits = nodes.filter { $0.label.folded == term }
        guard let first = hits.first else { return self }
        if hits.count == 1 && needsPress && first.kind == .label { return self }
        return .none
    }

    static func needed(for part: Commands.Part, enabled: Bool) -> TextScan {
        guard enabled else { return .none }
        guard case .action(let step) = part else { return .full }
        switch step.op {
        case .show: return .full
        case .mark, .click, .awaitTarget:
            let term = step.value.trimmed
            guard !term.isEmpty, !term.hasPrefix("#") else { return .full }
            return .match(term, needsPress: step.op == .click)
        default: return .none
        }
    }
}

struct SpeechContext {
    let from: Stopwatch
    let firstProposalMS: Int?
    let detected: Bool
    let clicks: SpokenClicks?
}

struct RunOptions {
    var pace: Pace = .normal
    var preview = false
    var vision = false
    var planner: Planner?
    var requireEveryStep = false
    var speech: SpeechContext?
    var agent: AgentRun?
    var requiredScope: String?
    var fromMicrophone = false
    var memory: TaskMemory?
}

@MainActor
final class Pilot: ObservableObject {
    @Published private(set) var active = false
    @Published private(set) var status = "准备就绪"
    @Published private(set) var receipts = [Receipt]()
    @Published private(set) var approval: Approval?
    @Published private(set) var firstTokenMS: Int?
    @Published private(set) var firstReadyMS: Int?
    @Published private(set) var firstActionMS: Int?
    @Published private(set) var elapsed = 0
    @Published private(set) var steps = 0
    #if DEBUG
    // An approval can expire before dispatch. The benchmark must measure
    // actual inputs separately from how many confirmations were granted.
    var onApplied: ((Intent, Node?) -> Void)?
    var onCaptureVeto: (() -> Void)?
    var preparationLeadMS: Int { activeAgent?.overlapMS ?? overlapMS }
    #endif
    @Published private(set) var answer = ""
    @Published private(set) var draftAnswer = ""
    @Published private(set) var remaining = [String]()
    @Published private(set) var replans = 0
    @Published private(set) var goalVerified = false
    @Published private(set) var verificationMS = 0
    private(set) var overlapMS = 0
    // The UI log also contains verifier summaries and speculative
    // messages. Only the executor can increase this receipt count.
    private var verifiedInputs = 0
    private var dispatchedWithoutReceipt = false
    var progressReport: String {
        let count = "已核实 \(verifiedInputs) 步。"
        if dispatchedWithoutReceipt || steps > verifiedInputs {
            return count + "有操作结果未核实，请先查看窗口。"
        }
        if goalVerified { return count + "目标已核实完成。" }
        if receipts.last?.level == .stopped { return count + "任务已暂停，整体目标尚未核实。" }
        if steps == 0 { return "没有已核实的操作。" }
        return count + "没有单独核实整个目标。"
    }
    private var activeAgent: AgentRun?
    private(set) var speech: SpeechContext?
    @Published private(set) var engine = "本机"
    private var stopwatch = Stopwatch()
    weak var microphone: MicrophoneCapture?
    private var run: Task<Void, Never>?
    private var generation = 0
    private var surface: Surface?
    private var activePlanner: Planner?
    private var numbered: Scene?
    private var numberTime = Stopwatch()
    @Published private(set) var reviewMS = 0
    private struct PendingReview {
        let id: UUID
        let start: ContinuousClock.Instant
        let deadline: ContinuousClock.Instant
        let timer: Task<Void, Never>
        let reply: CheckedContinuation<ContinuousClock.Instant?, Never>
    }
    private var pendingReview: PendingReview?
    #if DEBUG
    var testReviewLimit: Duration?
    #endif
    var didFinish: ((Receipt.Level, String) -> Void)?

    // Only reset results after cancellation. Otherwise a prior receipt
    // or live answer can appear under a different application's name.
    func clearResult() {
        guard !active else { return }
        speech = nil
        remaining = []
        goalVerified = false
        steps = 0
        verifiedInputs = 0
        dispatchedWithoutReceipt = false
        answer = ""
        draftAnswer = ""
        receipts.removeAll()
        firstTokenMS = nil
        firstReadyMS = nil
        firstActionMS = nil
        status = "准备就绪"
        engine = "本机"
        elapsed = 0
        reviewMS = 0
        verificationMS = 0
        overlapMS = 0
        replans = 0
    }

    func beginConversationReply() {
        guard !active else { return }
        clearMarks()
        clearResult()
        status = "实时对话"
        engine = "胜算云 · 实时视听"
    }

    func record(_ level: Receipt.Level, _ text: String) {
        receipts.append(Receipt(text: text, level: level, ms: stopwatch.ms))
        if receipts.count > 60 { receipts.removeFirst() }
    }

    func clearMarks() {
        numbered = nil
        surface?.finish(keepMarks: false)
        surface = nil
    }

    func cancel(_ message: String = "已停止，控制权交还给你") {
        generation += 1
        run?.cancel()
        activeAgent?.close("中断", interrupted: true)
        activeAgent = nil
        draftAnswer = ""
        remaining = []
        activePlanner?.close()
        activePlanner = nil
        run = nil
        if let pendingReview { resolve(pendingReview.id, approved: false) }
        clearMarks()
        if active {
            elapsed = stopwatch.ms
            active = false
            status = message
            record(.stopped, message)
        }
    }

    func accept(_ id: UUID) {
        resolve(id, approved: true)
    }

    // Resume exactly one waiter. A queued click cannot authorize a newer
    // request, even when a deadline and a button event arrive together.
    private func resolve(_ id: UUID, approved: Bool) {
        guard let review = pendingReview, review.id == id else { return }
        let now = ContinuousClock.now
        let duration = review.start.duration(to: now).components
        pendingReview = nil
        review.timer.cancel()
        reviewMS += Int(duration.seconds * 1_000 + duration.attoseconds / 1_000_000_000_000_000)
        approval = nil
        review.reply.resume(returning: approved && now < review.deadline ? now : nil)
    }

    func submit(_ text: String, to world: Surface, options: RunOptions) {
        let goal = text.trimmed
        guard !goal.isEmpty else { return }
        if Commands.stop(goal) {
            cancel()
            return
        }
        let prior = active || numberTime.ms > 12_000 ? nil : numbered
        cancel()
        let current = generation
        speech = options.speech
        stopwatch = speech?.from ?? Stopwatch()
        active = true
        steps = 0
        verifiedInputs = 0
        dispatchedWithoutReceipt = false
        replans = 0
        goalVerified = false
        verificationMS = 0
        overlapMS = 0
        reviewMS = 0
        elapsed = 0
        firstActionMS = nil
        let clicks = options.speech?.clicks
        firstTokenMS = nil
        firstReadyMS = ModelIntent.requestsSpot(goal) || clicks != nil ? nil : speech?.firstProposalMS
        if clicks != nil {
            // Discard any concurrent live proposal. This closes the uplink
            // before approval or a change to the target surface.
            options.planner?.close()
        } else {
            activePlanner = options.planner
        }
        receipts.removeAll()
        answer = ""
        status = "正在理解"
        surface = world
        // A literal command alone cannot account for attached source data.
        let hasSource = options.agent?.referenceText != nil || FrameReference.parse(goal) != nil
        let restoring = TaskControl(goal) == .restore
        let plan =
            hasSource || restoring
            ? nil
            : speech != nil
                ? clicks?.plan
                : options.agent != nil
                    ? Commands.cloudAgenda(goal, namedEdits: world.supportsNamedEdits)
                    : Commands.agenda(
                        goal, semantic: options.planner?.selectsOne == true, namedEdits: world.supportsNamedEdits)
        let semantic =
            plan?.contains {
                if case .choose = $0 { return true }
                return false
            } ?? false
        engine = clicks != nil ? "云端听写" : semantic ? "控件选择" : (plan == nil && options.planner != nil ? "模型" : "本机")
        if plan == nil, let agent = options.agent,
            !ModelIntent.requestsSpot(goal), !ModelIntent.requestsLabel(goal),
            hasSource || restoring || !ModelIntent.singleChoice(goal)
        {
            activeAgent = agent
            engine = restoring ? "本机 · 逐项还原" : "胜算云 · 智能任务"
            agent.onFirstToken = { [weak self] in
                guard let self, self.generation == current else { return }
                self.firstTokenMS = self.stopwatch.ms
            }
            agent.onDraftStep = { [weak self] item in
                guard let self, self.generation == current, self.approval == nil else { return }
                self.status = "正在拟定 · " + item
            }
            agent.onText = { [weak self] text in
                guard let self, self.generation == current else { return }
                self.draftAnswer = text
            }
            agent.onProgress = { [weak self, weak agent] text in
                guard let self, self.generation == current else { return }
                self.status = text
                self.remaining = agent?.plan ?? []
            }
            agent.onRecovery = { [weak self, weak agent] reason in
                guard let self, self.generation == current else { return }
                self.status = "正在重新观察"
                self.replans = agent?.replans ?? 0
                self.record(.info, "重新规划 · " + reason)
            }
        }
        // The agent consumes any interrupted work only after observing
        // the new window. A direct command has no such check or handoff.
        if activeAgent == nil { options.memory?.discardPause() }
        if !restoring && activeAgent == nil { options.memory?.discardSwitches() }
        let turn = microphone?.turn
        run = Task { [weak self] in
            guard let self, current == self.generation else { return }
            do {
                let (message, keep) = try await MicrophoneCapture.$current.withValue(turn) {
                    try MicrophoneCapture.check()
                    let result = try await self.execute(goal, plan, prior, world, options)
                    try MicrophoneCapture.check()
                    return result
                }
                self.end(current, message, .info, keep: keep)
            } catch is MicrophoneCapture.Interrupted {
                guard current == self.generation else { return }
                #if DEBUG
                self.onCaptureVeto?()
                #endif
                self.cancel("语音输入已变化，旧任务已停止")
            } catch {
                guard current == self.generation else { return }
                self.end(current, error.localizedDescription, .failed, keep: false)
            }
        }
    }

    private func end(_ current: Int, _ message: String, _ level: Receipt.Level, keep: Bool) {
        guard current == generation else { return }
        activePlanner?.close()
        activePlanner = nil
        overlapMS = activeAgent?.overlapMS ?? 0
        verificationMS = activeAgent?.reviewMS ?? 0
        activeAgent?.close(level == .failed ? "未完成" : message)
        activeAgent = nil
        draftAnswer = ""
        remaining = []
        elapsed = stopwatch.ms
        status = message
        approval = nil
        active = false
        run = nil
        if level == .failed { record(.failed, message) }
        if keep { surface?.finish(keepMarks: true) } else { clearMarks() }
        didFinish?(level, message)
    }

    private func confirm(
        _ step: Intent, _ target: Node?, reason: String, lastEffect: ContinuousClock.Instant?,
        group: ControlPlan.Group? = nil
    ) async throws
        -> ContinuousClock.Instant
    {
        let prompt: Approval
        if let group {
            prompt = Approval(
                reason: "请核对整组开关，其他操作将另行确认", action: "变更以下 \(group.switches.count) 个开关", details: group.details,
                grouped: true)
        } else {
            prompt = Approval(
                reason: reason, action: step.title,
                details: [target?.hint, step.op == .type ? step.value : nil].compactMap { $0 }.joined(
                    separator: "  ·  "))
        }
        // After an effect, a single quiet packet can precede a spoken
        // correction. Let verification and planning overlap one detection
        // window. Only an active tap needs to deliver fresh samples.
        if let lastEffect {
            let boundary = lastEffect.advanced(by: .milliseconds(SpeechOnset.confirmationMS))
            try await MicrophoneCapture.waitForOnset(since: max(.now, boundary))
        }
        status = "等待确认"
        try Task.checkCancellation()
        let accepted: ContinuousClock.Instant? = await withCheckedContinuation { reply in
            let start = ContinuousClock.now
            var limit = Duration.seconds(45)
            #if DEBUG
            if let testReviewLimit { limit = min(limit, testReviewLimit) }
            #endif
            let deadline = start.advanced(by: limit)
            let timer = Task { [weak self] in
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                self?.resolve(prompt.id, approved: false)
            }
            pendingReview = PendingReview(id: prompt.id, start: start, deadline: deadline, timer: timer, reply: reply)
            approval = prompt
        }
        try Task.checkCancellation()
        guard let accepted else { throw DiveError("确认已超时，未执行该步骤") }
        // Capture can progress while the actor is busy. Preserve the actual
        // time of consent instead of starting a new wait on resumption.
        return accepted
    }

    private func execute(
        _ goal: String, _ plan: [Commands.Part]?, _ prior: Scene?, _ world: Surface,
        _ options: RunOptions
    ) async throws -> (String, Bool) {
        let clicks = options.speech?.clicks
        if let clicks {
            guard options.pace == .fast, options.speech?.detected == true, clicks.goal == goal else {
                throw DiveError("语音定稿与当前指令不符，未执行")
            }
        }
        guard goal.count <= 3000 else { throw DiveError("指令过长，请拆成几步") }
        let agent = activeAgent
        if FrameReference.parse(goal) != nil && (agent?.history?.timed == nil || clicks != nil) {
            throw DiveError("找不到指定时刻的共享画面。")
        }
        if TaskControl(goal) == .restore && (agent == nil || clicks != nil) {
            throw DiveError("还原需要同一窗口的已验证更改记录。")
        }
        guard plan != nil || agent != nil || options.planner?.selectsOne == false else {
            throw DiveError("试试「显示编号」「点击 搜索」「输入 你好」，或在设置中启用模型")
        }
        try Task.checkCancellation()
        try await world.start()
        let freePlan = plan == nil
        let namedClick = NamedClick(goal)
        let oneChoice =
            freePlan && agent?.referenceText == nil && agent?.history?.timed == nil && options.speech == nil
            && ModelIntent.singleChoice(goal)
        let evidence = oneChoice && options.planner is HTTPPlanner ? ChoiceEvidence.route(goal) : nil
        var history = [String](), repeats = [String: Int](), lastShown = prior
        var keep = false, observations = 0
        var approvedGroup: UUID?
        var lastEffect: ContinuousClock.Instant?
        var labeled = false
        let limit = plan?.count ?? (agent == nil ? Commands.maxSteps : 32)
        for index in 0..<limit {
            try Task.checkCancellation()
            let part = plan?[index] ?? .choose(goal)
            var expected: Op = .awaitTarget
            var scan: TextScan =
                freePlan && ModelIntent.requestsSpot(goal) ? .none : TextScan.needed(for: part, enabled: options.vision)
            if case .action(let wait) = part, wait.op == .awaitTarget,
                let plan, index + 1 < plan.count, case .action(let following) = plan[index + 1],
                following.targeted, following.value.folded == wait.value.folded
            {
                // A mention of the target in the page instructions is not a button.
                expected = following.op
                if expected == .click { scan = TextScan.needed(for: plan[index + 1], enabled: options.vision) }
            }
            if clicks != nil || evidence != nil { scan = .none }
            status = scan == .none ? "正在观察" : "正在识别文字，首次加载可能较慢"
            let image =
                freePlan && (agent?.model.needsImage ?? options.planner?.needsImage) == true
                && evidence?.needsPixels != false
            var scene = try await world.observe(vision: scan, image: image)
            try Task.checkCancellation()
            if let required = options.requiredScope, required != scene.scope {
                throw DiveError("本次任务绑定的窗口已变更，未执行")
            }
            try clicks?.validate(scene, from: index)
            let step: Intent
            let viaModel: Bool
            var evidenceReason: String?
            if case .action(let explicit) = part {
                step = explicit
                viaModel = false
            } else if let agent {
                viaModel = true
                status = history.isEmpty ? "正在规划任务" : "根据新画面核对下一步"
                do {
                    let candidate = try await agent.next(goal: goal, scene: scene, world: world)
                    try ModelIntent.guardReadOnly(goal, candidate)
                    try agent.validate(candidate, in: scene)
                    try Task.checkCancellation()
                    if candidate.op == .done {
                        status = "正在独立核对目标"
                        let observed = try await world.observe(vision: scan, image: image)
                        try Task.checkCancellation()
                        guard scene.sameEvidence(as: observed) else { throw AgentRun.Stale() }
                        let result = try await agent.check(scene: observed, world: world)
                        let fresh = try await world.observe(vision: scan, image: image)
                        try Task.checkCancellation()
                        guard observed.sameEvidence(as: fresh) else { throw AgentRun.Stale() }
                        switch result.status {
                        case .more:
                            if agent.pendingCommit {
                                record(.pending, "操作已发出，结果未证实。请核对，未重复提交。")
                                return ("等待核对提交结果", false)
                            }
                            try agent.recover("目标未满足 · " + result.summary)
                            continue
                        case .unsure:
                            record(.pending, result.summary)
                            return ("结果未证实，已暂停", false)
                        case .met:
                            agent.confirmed(in: fresh)
                            goalVerified = true
                            answer = result.summary
                            record(.verified, "目标核对 · " + result.summary)
                            return ("已核对目标", false)
                        }
                    }
                    if candidate.op == .answer {
                        let fresh = try await world.observe(vision: scan, image: image)
                        try Task.checkCancellation()
                        try agent.validateAnswer(scene, now: fresh)
                        if ModelIntent.classify(goal) != .answer {
                            record(.pending, candidate.value)
                            return ("需要你核对或补充信息", false)
                        }
                    }
                    step = candidate
                } catch let issue as AgentRun.Revision {
                    try agent.recover("目标复核 · " + issue.reason)
                    continue
                } catch let change as AgentRun.Stale {
                    try agent.recover(change.reason)
                    continue
                } catch let error as DiveError where error == AgentRecord.invalid {
                    try agent.recover("请从当前观察复制编号和名称，点击开关须带 to 字段声明相反状态。核对时只引用真实状态和已验证回执")
                    continue
                } catch let error as DiveError
                    where [EventStream.truncated, EventStream.cutOff, EventStream.transient].contains(error)
                {
                    if error == EventStream.truncated {
                        try agent.recover(error.message)
                    } else {
                        try agent.recoverConnection()
                    }
                    try await sleepMS(160 * agent.replans)
                    continue
                } catch let error as URLError
                    where [.timedOut, .networkConnectionLost, .cannotConnectToHost].contains(error.code)
                {
                    try agent.recoverConnection()
                    try await sleepMS(200 * agent.replans)
                    continue
                }
                let key = "\(scene.signature)|\(step.op.rawValue)|\(step.value)"
                repeats[key, default: 0] += 1
                if repeats[key, default: 0] > (step.op == .wait ? 3 : 1) {
                    try agent.recover("已阻止在相同界面重复上次动作，请检查已有结果或请求澄清")
                    continue
                }
            } else if case .choose(let clause) = part, let planner = options.planner {
                viaModel = true
                status = planner.selectsOne ? "控件选择正在定位控件" : "模型思考中"
                if let proposal = try await evidence?.proposal(in: scene) {
                    step = proposal.step
                    evidenceReason = proposal.reason
                    engine = "本机核对"
                } else {
                    step = try await planner.next(goal: clause, scene: scene, history: history)
                }
                try ModelIntent.guardReadOnly(clause, step)
                if oneChoice && ![.click, .answer].contains(step.op) {
                    throw DiveError("本次选择只接受一个可见按钮")
                }
                try Task.checkCancellation()
                let key = "\(scene.signature)|\(step.op.rawValue)|\(step.value)"
                repeats[key, default: 0] += 1
                if repeats[key, default: 0] > (step.op == .wait ? 3 : 1) { throw DiveError("界面没有推进，已拦截重复动作") }
            } else {
                throw DiveError("未选择模型")
            }
            status = step.title
            if firstReadyMS == nil { firstReadyMS = stopwatch.ms }
            if labeled && freePlan && step.op != .done && step.op != .answer {
                throw DiveError("标签已显示，忽略多余操作")
            }
            let overlay = step.op == .label || step.op == .point
            if viaModel && (step.changesUI || step.targeted || overlay) {
                // A proposal may arrive after the user or app has changed the
                // window. Do not show an outdated highlight or approval.
                let reference =
                    overlay ? (scene.image ?? options.planner?.referenceFrame) : (oneChoice ? scene.image : nil)
                if step.op == .point && (reference?.isEmpty != false || !freePlan || !history.isEmpty) {
                    throw DiveError("请允许共享目标画面，单独发起画面标注")
                }
                let latest = try await world.observe(
                    vision: overlay ? .none : scan, image: agent == nil ? reference != nil : image)
                try Task.checkCancellation()
                if agent != nil, !scene.sameEvidence(as: latest) {
                    guard scene.scope == latest.scope else { throw DiveError("等待建议时窗口已切换") }
                    try agent?.recover("建议到达时界面已变化，未提交")
                    continue
                }
                if let reference, latest.image != reference {
                    throw DiveError(overlay ? "画面已经变化，未显示旧标注" : "选项画面已变化，已丢弃旧建议")
                }
                guard latest.scope == scene.scope else { throw DiveError("等待建议时窗口已切换，请重新发起") }
                if oneChoice {
                    guard latest.nodes == scene.nodes, !scene.truncated, !latest.truncated else {
                        throw DiveError("等待建议时选项已变化或不完整，请重新选择")
                    }
                    if reference != nil
                        && (latest.revision != scene.revision || latest.captureResumed != scene.captureResumed)
                    {
                        throw DiveError("等待建议时选项已变化或不完整，请重新选择")
                    }
                }
                if step.targeted {
                    let original = try scene.resolve(step.value, for: step.op)
                    guard latest.nodes.contains(original),
                        original.kind != .vision || latest.revision == scene.revision
                    else {
                        throw DiveError("等待建议时目标已更新，已丢弃旧建议")
                    }
                } else if !overlay {
                    guard scene.nodes == latest.nodes else { throw DiveError("等待建议时控件已更新，请核对后重试") }
                }
                scene = latest
            }
            try MicrophoneCapture.check()
            keep = false
            switch step.op {
            case .point:
                guard viaModel else { throw DiveError("没有本轮图像定位结果") }
                try world.point(Spot(step.value))
                firstActionMS = stopwatch.ms
                record(.info, "画面已复核 · 仅标注，无点击")
                return ("已圈出画面位置，请核对", true)
            case .label:
                try Policy.checkLabel(step.value)
                try Task.checkCancellation()
                let dispatch = stopwatch.ms
                try world.label(step.value)
                if firstActionMS == nil { firstActionMS = dispatch }
                record(.info, "已显示标签 · " + step.value)
                labeled = true
                keep = true
                if freePlan && options.speech != nil {
                    history.append("Displayed one label at window center: " + step.value + ". Task complete.")
                    continue
                }
                if freePlan { return ("标签已显示", true) }
                continue
            case .answer, .done:
                if !freePlan && step.op == .done && index + 1 < (plan?.count ?? 0) {
                    record(.info, step.value)
                    continue
                }
                answer = step.value
                record(.info, step.value)
                return (step.op == .done ? "模型已结束，请核对结果" : "已回答", labeled)
            case .awaitTarget:
                let timer = Stopwatch()
                while (try? scene.resolve(step.value, for: expected)) == nil {
                    if timer.ms >= 5000 { throw DiveError("等待超时或有多个同名目标，已停止") }
                    try await sleepMS(min(260, 65 + timer.ms / 8))
                    scene = try await world.observe(vision: scan, image: false)
                    try Task.checkCancellation()
                }
                record(.verified, "已找到「" + step.value + "」")
                continue
            case .wait:
                if agent != nil {
                    let delay = Stopwatch()
                    while delay.ms < 1100 {
                        try await sleepMS(85)
                        if try await world.planIsStale(scene) { break }
                    }
                } else {
                    try await sleepMS(450)
                }
                history.append("wait")
                record(.info, step.title)
                continue
            case .show:
                guard !scene.nodes.isEmpty else { throw DiveError("没有找到控件，可在设置中打开窗口识别") }
                try world.mark(scene.nodes, numbered: true)
                scene.image = nil
                numbered = scene
                numberTime = Stopwatch()
                lastShown = scene
                keep = true
                record(.verified, "已显示 \(scene.nodes.count) 个编号")
                continue
            default: break
            }

            let node: Node?
            if let field = step.replacing {
                guard step.op == .type else { throw DiveError("只接受明确指定字段的替换") }
                let bound = try scene.resolve(field, for: .focus)
                if viaModel {
                    guard agent != nil, world.supportsNamedEdits, !scene.truncated,
                        field == "#\(bound.id)", bound.kind == .field, bound.state == "empty"
                    else {
                        throw DiveError("云端填写只支持可核实的空白输入框")
                    }
                }
                node = bound
            } else {
                node =
                    step.targeted
                    ? try scene.resolve(step.value, for: step.op) : (step.op == .type ? scene.focused : nil)
            }
            // Enforce an explicitly quoted target after binding and before
            // either highlighting it or soliciting any approval.
            try namedClick?.check(step, target: node, in: scene, previousInputs: steps)
            if !viaModel && step.targeted && step.value.hasPrefix("#") {
                guard numberTime.ms <= 12_000, let lastShown, lastShown.scope == scene.scope,
                    let node, lastShown.nodes.contains(node)
                else { throw DiveError("编号对应的控件已变化，请先说「显示编号」") }
            }
            if node?.graphic == true && step.changesUI {
                // A label or ordinal alone cannot bind a graphic. Require
                // a full image and the normal post-approval scene recheck.
                guard agent != nil, viaModel, !scene.truncated, scene.bounds != nil, scene.image?.isEmpty == false
                else {
                    throw DiveError("图形操作需要智能任务与本次窗口画面，请手动核对")
                }
            }
            var decision = ContinuousClock.now
            var review = Policy.review(step, target: node, viaModel: viaModel, sandbox: world.sandbox)
            if oneChoice, node?.kind != .button && node?.kind != .toggle {
                throw DiveError("本次选择只接受按钮或开关")
            }
            if case .deny(let reason) = review { throw DiveError(reason) }
            if let node {
                do {
                    try world.mark([node], numbered: false)
                    keep = true
                } catch let issue as DiveError where options.preview && !world.sandbox && step.changesUI {
                    // A background window can still be described in a
                    // text-only preview. Never project its bounds over another app.
                    record(.info, issue.message)
                }
            }
            let desc = step.targeted ? (node?.hint ?? step.value) : step.title
            if step.op == .mark {
                record(.verified, "已标注 " + desc)
                history.append("marked " + desc)
                if freePlan { return ("已标出目标", true) }
                if index + 1 < (plan?.count ?? 0) { try await sleepMS(max(200, options.pace.delay)) }
                continue
            }
            if options.preview && !world.sandbox {
                let detail = step.replacing.map { "整段替换「" + $0 + "」  " } ?? ""
                record(.pending, "预览 · " + detail + step.title + (step.targeted ? "  " + desc : ""))
                return ("仅预览下一步，未执行", keep)
            }
            if step.op == .type, let node { try world.prepareWrite(to: node, whole: step.replacing != nil) }
            if !world.sandbox && review == .allow {
                if clicks != nil || options.fromMicrophone {
                    review = .ask("云端听写的点击，请确认目标")
                } else if agent?.isRestoring == true {
                    review = .ask("还原上次更改，请确认当前开关")
                } else if options.requireEveryStep || agent?.history?.timed != nil {
                    review = .ask("逐步确认已开启")
                }
            }
            if case .ask(let reason) = review {
                if !options.requireEveryStep, agent?.isRestoring != true, agent?.history?.timed == nil, viaModel,
                    step.op == .click, let node,
                    let group = agent?.group, group.contains(node)
                {
                    if approvedGroup != group.id {
                        decision = try await confirm(step, node, reason: reason, lastEffect: lastEffect, group: group)
                        approvedGroup = group.id
                    }
                } else {
                    decision = try await confirm(step, node, reason: evidenceReason ?? reason, lastEffect: lastEffect)
                }
            }
            if options.pace.delay > 0 { try await sleepMS(options.pace.delay) }
            try await MicrophoneCapture.waitForOnset(since: decision)
            if oneChoice {
                let fresh = try await world.observe(vision: scan, image: scene.image != nil)
                try Task.checkCancellation()
                guard !fresh.truncated, fresh.scope == scene.scope, fresh.nodes == scene.nodes,
                    fresh.captureResumed == scene.captureResumed, fresh.revision == scene.revision,
                    fresh.image == scene.image
                else {
                    throw DiveError("确认期间选项发生变化，请重新选择")
                }
                scene = fresh
            }
            if let clicks, !world.sandbox {
                scene = try await world.observe(vision: .none, image: false)
                try Task.checkCancellation()
                try clicks.validate(scene, from: index)
            }
            if let agent {
                let fresh = try await world.observe(vision: scan, image: image)
                try Task.checkCancellation()
                guard fresh.scope == scene.scope else { throw DiveError("操作窗口已更换") }
                guard scene.sameEvidence(as: fresh) else {
                    try agent.recover("确认期间界面已改变，旧确认失效")
                    continue
                }
                scene = fresh
                try agent.checkTimeBeforeDispatch()
            }
            try MicrophoneCapture.checkInput()
            agent?.willApply(in: scene)
            let dispatch = stopwatch.ms
            dispatchedWithoutReceipt = true
            do {
                try await world.apply(step, to: node, in: scene)
                lastEffect = .now
            } catch is InputNotSent {
                if !Task.isCancelled { dispatchedWithoutReceipt = false }
                guard let agent else { throw InputNotSent() }
                try agent.notDispatched()
                continue
            }
            #if DEBUG
            onApplied?(step, node)
            #endif
            try Task.checkCancellation()
            if firstActionMS == nil { firstActionMS = dispatch }
            steps += 1
            keep = false
            numbered = nil
            lastShown = nil
            status = "正在核对"
            var evidence = try await world.verify(step, target: node, before: scene)
            if evidence == .unknown, step.op == .scroll, let agent, scene.image != nil {
                // Only a scroll can be re-observed this way. An unconfirmed
                // click, edit or key press must still halt the executor.
                try Task.checkCancellation()
                let after = try await world.observe(vision: scan, image: true)
                evidence = agent.observedScroll(step, before: scene, after: after)
            }
            try Task.checkCancellation()
            dispatchedWithoutReceipt = false
            if case .verified = evidence { verifiedInputs += 1 }
            agent?.applied(step, target: node, evidence: evidence, before: scene)
            // Direct, exactly parsed clicks skip the cloud. A later correction
            // can still refer to the effect without retaining literal text.
            if agent == nil, step.op == .click, let node, case .verified(let text) = evidence {
                options.memory?.recordClick(node, in: scene.scope, receipt: text)
            }
            let title =
                step.op == .type
                ? "输入 \(step.value.count) 个字符"
                : (viaModel && step.targeted ? Intent(step.op, desc, amount: step.amount).title : step.title)
            let entry: String
            switch evidence {
            case .verified(let effect):
                entry = title + " · " + effect
                record(.verified, entry)
            case .observed(let effect):
                await options.planner?.discardPredictions()
                try Task.checkCancellation()
                entry = title + " · " + effect
                record(.observed, entry)
                observations += 1
            case .unknown:
                record(.pending, title + " · 未观察到预期变化")
                return ("结果未证实，已暂停后续步骤", false)
            }
            history.append(entry)
            if oneChoice {
                return (observations == 0 ? "已核对选项" : "已点击 \(desc)，请核对界面变化", false)
            }
        }
        if freePlan { throw DiveError("已达到 \(limit) 步上限") }
        if observations > 0 { return ("已执行 \(steps) 步，\(observations) 步仅观察到界面变化", keep) }
        return (steps == 0 ? (receipts.last?.text ?? "已完成") : "已核对 \(steps) 步", keep)
    }
}
