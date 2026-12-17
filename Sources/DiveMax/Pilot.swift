import Foundation
import Combine

struct Approval: Identifiable {
    let id = UUID()
    let reason: String
    let action: String
    let details: String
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
}

@MainActor
final class Pilot: ObservableObject {
    @Published private(set) var active = false
    @Published private(set) var status = "准备就绪"
    @Published private(set) var receipts = [Receipt]()
    @Published private(set) var approval: Approval?
    @Published private(set) var firstReadyMS: Int?
    @Published private(set) var firstActionMS: Int?
    @Published private(set) var elapsed = 0
    @Published private(set) var steps = 0
    @Published private(set) var answer = ""
    private(set) var speech: SpeechContext?
    @Published private(set) var engine = "本机"
    private var stopwatch = Stopwatch()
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
        let reply: CheckedContinuation<Bool, Never>
    }
    private var pendingReview: PendingReview?
    #if DEBUG
    var testReviewLimit: Duration?
    #endif
    var didFinish: ((Receipt.Level, String) -> Void)?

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
        review.reply.resume(returning: approved && now < review.deadline)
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
        reviewMS = 0
        elapsed = 0
        firstActionMS = nil
        let clicks = options.speech?.clicks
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
        let plan =
            speech != nil
            ? clicks?.plan
            : Commands.agenda(goal, semantic: options.planner?.selectsOne == true, namedEdits: world.supportsNamedEdits)
        let semantic =
            plan?.contains {
                if case .choose = $0 { return true }
                return false
            } ?? false
        engine = clicks != nil ? "云端听写" : semantic ? "本机模型" : (plan == nil && options.planner != nil ? "模型" : "本机")
        run = Task { [weak self] in
            guard let self, current == self.generation else { return }
            do {
                let (message, keep) = try await self.execute(goal, plan, prior, world, options)
                try Task.checkCancellation()
                self.end(current, message, .info, keep: keep)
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
        elapsed = stopwatch.ms
        status = message
        approval = nil
        active = false
        run = nil
        if level == .failed { record(.failed, message) }
        if keep { surface?.finish(keepMarks: true) } else { clearMarks() }
        didFinish?(level, message)
    }

    private func confirm(_ step: Intent, _ target: Node?, reason: String) async throws {
        let prompt = Approval(
            reason: reason, action: step.title,
            details: [target?.hint, step.op == .type ? step.value : nil].compactMap { $0 }.joined(separator: "  ·  "))
        status = "等待确认"
        try Task.checkCancellation()
        let accepted = await withCheckedContinuation { reply in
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
        guard accepted else { throw DiveError("确认已超时，未执行该步骤") }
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
        guard plan != nil || options.planner?.selectsOne == false else {
            throw DiveError("试试「显示编号」「点击 搜索」「输入 你好」，或在设置中启用模型")
        }
        try Task.checkCancellation()
        try await world.start()
        let freePlan = plan == nil
        let oneChoice = freePlan && options.speech == nil && ModelIntent.singleChoice(goal)
        let evidence = oneChoice && options.planner is HTTPPlanner ? ChoiceEvidence.route(goal) : nil
        var history = [String](), repeats = [String: Int](), lastShown = prior
        var keep = false, observations = 0
        var labeled = false
        for index in 0..<(plan?.count ?? Commands.maxSteps) {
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
            let image = freePlan && options.planner?.needsImage == true && evidence?.needsPixels != false
            var scene = try await world.observe(vision: scan, image: image)
            try Task.checkCancellation()
            try clicks?.validate(scene, from: index)
            let step: Intent
            let viaModel: Bool
            var evidenceReason: String?
            if case .action(let explicit) = part {
                step = explicit
                viaModel = false
            } else if case .choose(let clause) = part, let planner = options.planner {
                viaModel = true
                status = planner.selectsOne ? "本机模型正在定位控件" : "模型思考中"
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
                let latest = try await world.observe(vision: overlay ? .none : scan, image: reference != nil)
                try Task.checkCancellation()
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
                        guard case .bars(let tallest) = evidence, evidenceReason != nil, step.op == .click,
                            try BarSelection.remeasured(step.value, tallest: tallest, before: scene, current: latest)
                        else { throw DiveError("等待建议时选项已变化或不完整，请重新选择") }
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
                try await sleepMS(450)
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
                guard !viaModel, step.op == .type else { throw DiveError("只接受明确指定字段的替换") }
                node = try scene.resolve(field, for: .focus)
            } else {
                node =
                    step.targeted
                    ? try scene.resolve(step.value, for: step.op) : (step.op == .type ? scene.focused : nil)
            }
            if !viaModel && step.targeted && step.value.hasPrefix("#") {
                guard numberTime.ms <= 12_000, let lastShown, lastShown.scope == scene.scope,
                    let node, lastShown.nodes.contains(node)
                else { throw DiveError("编号对应的控件已变化，请先说「显示编号」") }
            }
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
                if clicks != nil {
                    review = .ask("云端听写的点击，请确认目标")
                } else if options.requireEveryStep {
                    review = .ask("逐步确认已开启")
                }
            }
            if case .ask(let reason) = review { try await confirm(step, node, reason: evidenceReason ?? reason) }
            if options.pace.delay > 0 { try await sleepMS(options.pace.delay) }
            try Task.checkCancellation()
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
            let dispatch = stopwatch.ms
            try await world.apply(step, to: node, in: scene)
            try Task.checkCancellation()
            if firstActionMS == nil { firstActionMS = dispatch }
            steps += 1
            keep = false
            numbered = nil
            lastShown = nil
            status = "正在核对"
            let evidence = try await world.verify(step, target: node, before: scene)
            try Task.checkCancellation()
            let title =
                step.op == .type
                ? "输入 \(step.value.count) 个字符" : (viaModel && step.targeted ? Intent(step.op, desc).title : step.title)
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
        if freePlan { throw DiveError("已达到 \(Commands.maxSteps) 步上限") }
        if observations > 0 { return ("已执行 \(steps) 步，\(observations) 步仅观察到界面变化", keep) }
        return (steps == 0 ? (receipts.last?.text ?? "已完成") : "已核对 \(steps) 步", keep)
    }
}
