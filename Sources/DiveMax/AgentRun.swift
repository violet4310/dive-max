import Foundation

extension Scene {
    // UI identity alone is insufficient: a button can retain its id after
    // the image, value, or neighbouring rows have been replaced.
    func sameEvidence(as other: Scene) -> Bool {
        scope == other.scope && nodes == other.nodes && revision == other.revision
            && inputs == other.inputs && bounds == other.bounds && truncated == other.truncated
            && captureResumed == other.captureResumed && image == other.image
    }
}

@MainActor
final class AgentRun {
    struct Stale: Error {
        var reason = "界面已变化，已丢弃旧建议"
    }
    struct Revision: Error { let reason: String }

    var warmPlan: WarmPlan?
    var history: PictureHistory.Snapshot?
    private(set) var overlapMS = 0

    static func prepare(
        _ goal: String, scene: Scene, model: AgentModel, memory: TaskMemory?, history: PictureHistory.Snapshot? = nil,
        prepareChecks: Bool = false
    ) throws -> WarmPlan {
        guard TaskControl(goal) == nil, FrameReference.parse(goal) == nil, !Policy.sensitive(goal), !scene.truncated,
            !goal.trimmed.isEmpty,
            !model.needsImage || scene.image?.isEmpty == false,
            ModelIntent.classify(goal) == .click, !ModelIntent.singleChoice(goal),
            !ModelIntent.requestsSpot(goal), !ModelIntent.requestsLabel(goal),
            Commands.cloudAgenda(goal) == nil, !Commands.stop(goal)
        else { throw AgentRecord.invalid }
        let trial = AgentRun(model: model, memory: memory)
        trial.history = history
        trial.scope = scene.scope
        trial.goal = goal
        trial.prior = memory?.snapshot(scene.scope) ?? []
        trial.changedBeforeCorrection = memory?.switchChanges(for: goal, in: scene)
        let request = try trial.query(.plan, scene: scene)
        // Use the same observation predicate as the final group reader.
        // No eligible group means no additional speculative request.
        let criteria =
            prepareChecks && trial.canReviewSwitches(in: scene, source: ReferenceText.visible(in: scene))
            ? try trial.query(.criteria, scene: scene) : nil
        return WarmPlan(goal: goal, scene: scene, model: model, plan: request, criteria: criteria)
    }

    private func canReviewSwitches(in scene: Scene, source: ReferenceText?) -> Bool {
        guard let controls = StateGoals.candidates(in: scene) else { return false }
        return controls.count >= 4 || !prior.isEmpty || source != nil
    }

    let model: AgentModel
    private(set) var referenceText: ReferenceText?
    // A cited table belongs to its observation. Filters may change the
    // surrounding labels, but the rows used for the decision must survive.
    private var reviewedTable: [String]?
    private func checkPicture(_ scene: Scene) throws {
        guard let requested = FrameReference.parse(goal) else { return }
        guard requested != .ambiguous, let history, history.request == requested,
            history.past(in: scene, allowImages: model.needsImage).count == requested.points.count
        else {
            throw DiveError("指定的历史画面已不可用。请重新选择依据。")
        }
    }
    func validateAnswer(_ scene: Scene, now fresh: Scene) throws {
        if history?.request?.comparing == true {
            // Two frozen references cannot be invalidated by a new visible
            // slide. Losing the shared surface or either picture is fatal.
            guard scene.scope == fresh.scope, history?.request == FrameReference.parse(goal) else {
                throw AgentRecord.invalid
            }
            try checkPicture(fresh)
            return
        }
        guard scene.sameEvidence(as: fresh) else { throw Stale() }
    }

    private func checkSource(_ scene: Scene) throws {
        try checkPicture(scene)
        guard let rows = reviewedTable, rows != ReferenceText.visible(in: scene)?.lines else { return }
        guard effects.count == groupStart else {
            throw DiveError("本轮操作期间表格内容已变化。请核对已经修改的选项后再继续。")
        }
        reviewedTable = nil
        criteria = nil
        reviewedInitialGroup = false
        reconciledGroup = false
        throw Stale(reason: "表格内容已更新，重新核对后再操作")
    }
    private let memory: TaskMemory?
    private let overlapReview: Bool
    private var needsReview = false
    private var checked: (scene: Scene, result: TaskVerdict)?
    private var initialControls: [[String: Any]]?
    private var scope: String?
    private var goal = ""
    private var resuming: PausedWork?
    private var prior = [[String: String]]()
    private var changedBeforeCorrection: [String: String]?
    private var closed = false
    private var submitted = false
    private(set) var pendingCommit = false
    private var beforeDispatch = [Node]()
    private var clippedBeforeDispatch = false
    private var fixedBeforeDispatch = false
    private var sections = SectionVisits()
    private var scrolling = ScrollTrail()
    private var enteredFormLabel: String?
    private var priorClicks = [ViewProgress]()
    private var areaHistory = AreaHistory()
    private var areaChecked: (scene: Scene, node: Node)?
    private var viewNotes = ViewNotes()
    private var spatial = SpatialNotes()
    private var pageImages: PictureHistory?
    private var scrolledView: PictureHistory?
    private var scrollArchive: PictureHistory?
    private var overviewSteps = [Int]()
    private var pendingImage: Data?
    private var clickContext = [Int: [String: Any]]()
    private var visualPositions = [Int: [Int]]()
    private var dispatchBounds: CGRect?
    // The model already supplied these literals. Return its own value only
    // after exact readback on an empty named field. Never send surrounding
    // text, pre-existing values or an AX readout as part of this receipt.
    private var filled = [Int: String]()
    private var feedback = [String]()
    // A model may alternate between incompatible repairs. Never ask another
    // reviewer to bless the same rejected change against identical evidence.
    private var rejectedScene: Scene?
    private var rejected = Set<String>()
    private var failures = 0
    private var retryingConnection = false
    private var requests = 0
    private var lastReview = 0
    // A second opinion can be wrong. It cannot refute a previous finding
    // of missing work until an action or a material observation has changed.
    private var incomplete: ReviewEvidence?
    private var lastExpected = ""
    private var checkAfterAction = false
    private var finalStepReadBack = false
    private var pendingCheck = false
    private var switchOrigin: SwitchReceipt.Origin?
    private var restoration: SwitchReceipt?
    private var completedChanges: SwitchReceipt?
    var isRestoring: Bool { restoration != nil }
    private var controls: ControlPlan?
    private var outcomes = [String: String]()
    private var replacement: (scene: Scene, review: SelectionReview?)?
    // Retain only the identity of fields that both readers agreed on and
    // the native editor actually verified. Permission never survives a turn.
    private var checkedEntries = CheckedEntries()
    private var readingFields = false
    private var rereadRequested = false
    private var formReview: (scene: Scene, review: FormReview?)?
    private var settledChoice: SelectionReview.Applied?
    private var speechSelection: SpeechSelection?
    private var referenceScene: Scene?
    private var reviewedInitialGroup = false
    private var groupStart = 0
    private var reconciledGroup = false
    private var reviewedScene: Scene?
    private var criteria: StateGoals?
    private(set) var group: ControlPlan.Group?
    private var lastClick: Node?
    private var clock = Stopwatch()
    private(set) var effects = [TaskEffect]()
    private(set) var plan = [String]()
    private(set) var replans = 0
    private(set) var verdict: TaskVerdict?
    private(set) var firstTokenMS: Int?
    private(set) var reviewMS = 0
    private var previewText = ""
    private var excerpt = PlanExcerpt()
    var onFirstToken: (() -> Void)?
    var onDraftStep: ((String) -> Void)?
    var onText: ((String) -> Void)?
    var onProgress: ((String) -> Void)?
    var onRecovery: ((String) -> Void)?

    init(model: AgentModel, memory: TaskMemory? = nil, overlapReview: Bool = false, reference: ReferenceText? = nil) {
        self.model = model
        self.overlapReview = overlapReview
        // A reference belongs to one command. Neither recall across windows
        // nor persistence of text derived from it is authorized.
        self.referenceText = reference
        self.memory = reference == nil ? memory : nil
    }

    func close(_ result: String, interrupted: Bool = false) {
        guard !closed else { return }
        closed = true
        referenceText = nil
        reviewedTable = nil
        history = nil
        areaChecked = nil
        areaHistory = AreaHistory()
        resuming = nil
        changedBeforeCorrection = nil
        let carry = interrupted && !isRestoring && !submitted && !pendingCommit ? viewNotes : nil
        viewNotes = ViewNotes()
        sections = SectionVisits()
        scrolling = ScrollTrail()
        enteredFormLabel = nil
        beforeDispatch.removeAll()
        spatial = SpatialNotes()
        visualPositions.removeAll()
        filled.removeAll()
        pageImages?.clear()
        pageImages = nil
        scrolledView?.clear()
        scrolledView = nil
        scrollArchive?.clear()
        scrollArchive = nil
        overviewSteps = []
        pendingImage = nil
        warmPlan?.cancel()
        warmPlan = nil
        rejected.removeAll()
        rejectedScene = nil
        reviewedScene = nil
        replacement = nil
        settledChoice = nil
        speechSelection = nil
        referenceScene = nil
        formReview = nil
        checkedEntries = CheckedEntries()
        readingFields = false
        initialControls = nil
        checked = nil
        excerpt = PlanExcerpt()
        onFirstToken = nil
        onDraftStep = nil
        onText = nil
        onProgress = nil
        onRecovery = nil
        // Cancelling before the first observation must also retire the
        // previous pause. Otherwise a later turn could resume the wrong work.
        guard let scope else {
            memory?.discardPause()
            return
        }
        // A preview or refusal cannot invalidate a verified change. A
        // partially dispatched undo is never replayed or offered as redo.
        if TaskControl(goal) == .restore && effects.isEmpty && !submitted { return }
        let status = submitted ? "动作已发出，结果未知。先检查，不得重放。" : result
        memory?.save(
            scope: scope, goal: goal, result: status, effects: effects, interruptedViews: carry,
            interruptedGoal: interrupted && !isRestoring,
            switches: !interrupted && !submitted && !pendingCommit ? completedChanges : nil)
    }

    func confirmed(in scene: Scene) {
        guard !closed, !isRestoring, !submitted, !pendingCommit, referenceText == nil,
            verdict?.status == .met, let switchOrigin
        else { return }
        completedChanges = SwitchReceipt(from: switchOrigin, scene: scene, effects: effects)
    }

    func checkTimeBeforeDispatch() throws {
        if let history, history.timed != nil, ContinuousClock.now >= history.deadline {
            throw DiveError("还未执行的操作需要重新确认，历史画面已过期。")
        }
        if let restoration {
            guard let memory else { throw DiveError("更改记录已清除。") }
            try memory.checkTime(restoration)
        }
    }

    func willApply(in scene: Scene) {
        if effects.isEmpty, memory != nil, !isRestoring { switchOrigin = SwitchReceipt.Origin(scene) }
        areaChecked = nil
        submitted = true
        pendingImage = memory != nil && model.needsImage && history == nil && !scene.truncated ? scene.image : nil
        beforeDispatch = scene.nodes
        clippedBeforeDispatch = scene.truncated
        fixedBeforeDispatch = scene.inputs?.contains(.scroll) == false
        dispatchBounds = scene.bounds
    }

    // Only the native executor can certify a stale frame before any input.
    // Cancellation, timeouts and missing receipts remain ambiguous.
    func notDispatched() throws {
        guard submitted else { throw InputNotSent() }
        submitted = false
        pendingImage = nil
        try recover("画面已变化，未发出输入")
    }

    func observedScroll(_ step: Intent, before: Scene, after: Scene) -> ResultCheck {
        guard !closed, submitted, !pendingCommit, scrolling.stationary(step, from: before, to: after) else {
            return .unknown
        }
        return .observed("同向滚动后画面保持不变，仍需确认目标")
    }

    func applied(_ step: Intent, target: Node?, evidence: ResultCheck, before: Scene? = nil) {
        let effect: String
        let verified: Bool
        switch evidence {
        case .verified(let text):
            effect = text
            verified = true
        case .observed(let text):
            effect = text
            verified = false
        case .unknown:
            pendingImage = nil
            return
        }
        // A viewport from before a state change cannot describe the
        // status of an icon afterwards. Even exact overlaps can mislead.
        scrolledView?.clear()
        scrolledView = nil
        overviewSteps = []
        scrolling.record(step, before: before, step: effects.count + 1)
        if step.op != .scroll && !(step.op == .click && target?.kind == .button) { pendingImage = nil }
        if step.op == .click || step.op == .scroll || step.op == .key {
            viewNotes.record(
                beforeDispatch, beforeStep: effects.count + 1, clipped: clippedBeforeDispatch,
                fixedPage: fixedBeforeDispatch)
        }
        if verified, step.op == .type, let target, target.kind == .field, target.state == "empty",
            step.replacing == "#\(target.id)", !Policy.sensitive(target.label), !step.value.isEmpty,
            AgentRecord.valid(step.value, limit: 120), TaskMemory.safe(step.value) == step.value
        {
            filled[effects.count + 1] = step.value
            if readingFields { checkedEntries.record(target, receipt: effects.count + 1) }
        }
        if controls == nil || !verified { readingFields = false }
        formReview = nil
        finalStepReadBack = verified && checkAfterAction
        lastClick = step.op == .click ? target : nil
        if let lastClick, let dispatchBounds, !lastClick.frame.isEmpty,
            memory != nil, model.needsImage, lastClick.graphic || beforeDispatch.contains(where: \.graphic)
        {
            visualPositions[effects.count + 1] = lastClick.center(in: dispatchBounds)
        }
        // Location reuse is unsafe even if a click happened to expose an
        // exact selection receipt instead of a plain redraw.
        if let lastClick { areaHistory.record(lastClick, in: dispatchBounds) }
        if let lastClick, !verified {
            priorClicks.append(ViewProgress(button: lastClick, nodes: beforeDispatch))
            clickContext[effects.count + 1] = ViewProgress.context(for: lastClick, in: beforeDispatch)
            if let first = clickContext.keys.min(), clickContext.count > 3 { clickContext[first] = nil }
        }
        // An observed redraw can be the only acknowledgement of a remote
        // submission. Allow a read-only check, never another input event.
        // A selected button is a local UI state, not a remote receipt.
        // Never repeat a possible submission because its button toggled.
        pendingCommit = Policy.mayCommit(step, target: target) && (!verified || target?.kind == .button)
        if pendingCommit {
            controls = nil
            checkAfterAction = true
        }
        let label =
            target?.anonymous == true ? "" : target?.label ?? (step.op == .key || step.op == .scroll ? step.value : "")
        effects.append(
            TaskEffect(
                id: effects.count + 1, operation: step.op.rawValue, target: TaskMemory.safe(label),
                effect: TaskMemory.safe(effect), verified: verified,
                postState: lastClick?.kind == .toggle && verified ? (lastClick?.state == "off" ? "on" : "off") : nil))
        submitted = false
        if verified, let lastClick, let applied = replacement?.review?.receipt(for: lastClick) {
            settledChoice = applied
        }
        replacement = nil
        // Only a verified individual transition permits consuming a later
        // proposal. A redraw or disappearing switch invalidates the tail.
        if !verified { controls = nil }
        lastReview = 0
        needsReview = overlapReview && step.op != .focus && step != Intent(.key, "cmd+a")
        checked = nil
        rejected.removeAll()
        rejectedScene = nil
        feedback.removeAll()
        failures = 0
        retryingConnection = false
    }

    /// One network retry per newly observed action. The outer work loop
    /// always acquires fresh evidence. In particular, a missing completion
    /// check can only repeat the read, never the potentially sent input.
    func recoverConnection() throws {
        guard !retryingConnection else {
            throw DiveError("云端连接连续失败，已暂停。请检查当前结果和网络后再试。")
        }
        try recover("云端响应中断，重新观察后重试一次")
        retryingConnection = true
    }

    /// Retry only work which cannot have emitted an input event. Invalid
    /// syntax and changing screens must never replay an in-flight click.
    func recover(_ reason: String) throws {
        try Task.checkCancellation()
        guard TaskControl(goal) != .restore else {
            throw DiveError("还原已暂停，请检查当前开关。" + reason)
        }
        guard !closed, !submitted, failures < 3, replans < 7 else {
            throw DiveError("已暂停，未能安全推进任务。\(reason)")
        }
        failures += 1
        replans += 1
        feedback.append(reason)
        // An unexecuted draft is neither a goal nor an effect. Repeating
        // it as context after a veto made some models treat it as applied.
        plan.removeAll()
        lastExpected = ""
        controls = nil
        readingFields = false
        group = nil
        checkAfterAction = false
        finalStepReadBack = false
        checked = nil
        verdict = nil
        previewText = ""
        onText?("")
        onRecovery?(reason)
    }

    // Ask for the relation without the answer key the planner sees. A
    // reader of the headers cannot pick a plausible row and fit a rule to it.
    private func measures(_ scene: Scene) -> MeasuredOrder? {
        guard effects.isEmpty, !scene.captureResumed,
            Set(scene.nodes.map(\.id)).count == scene.nodes.count,
            let rows = StateGoals.candidates(in: scene)
        else { return nil }
        return MeasuredOrder(rows, changes: changedBeforeCorrection)
    }

    private func query(
        _ purpose: AgentQuery.Purpose, scene: Scene, proposal: String? = nil, repair: ReferenceChoices.Failure? = nil,
        repairRanking: Bool = false
    ) throws -> AgentQuery {
        guard !closed, scene.scope == scope, !submitted else { throw DiveError("任务上下文已失效") }
        guard requests < 32, clock.ms < 180_000 else { throw DiveError("已达到本轮任务预算，未继续执行") }
        requests += 1
        let goal = resuming?.request ?? self.goal
        try checkPicture(scene)
        if let history, let first = history.timed, let second = history.second {
            // A frozen comparison has no live subject. Keep current controls,
            // unrelated conversation and the new image out of this request.
            guard purpose == .answer, history.request == FrameReference.parse(goal), model.needsImage else {
                throw AgentRecord.invalid
            }
            let pictures = history.past(in: scene, allowImages: true)
            guard pictures.count == 2 else { throw AgentRecord.invalid }
            // Keep the real capture order in the serials and timestamps.
            // Never ask the model to mentally remap a reversed image list.
            let marks = [first, second]
            let metadata = history.referenceIndices.enumerated().map { image, index in
                let point = marks[index]
                return [
                    "historicalImage": image + 1, "requestedOrder": index + 1, "streamFrame": point.sent,
                    "sentBeforeRequestMS": point.beforeMS, "requested": point.reference.hint,
                ] as [String: Any]
            }
            let packet: [String: Any] = ["goal": goal, "comparedFrames": metadata]
            return AgentQuery(
                purpose: .answer, context: try HTTPPlanner.json(packet), image: nil, previous: pictures,
                retry: failures > 0, topics: Set(packet.keys))
        }
        if purpose == .reference || purpose == .spokenChoice {
            guard let proposal else { throw AgentRecord.invalid }
            return AgentQuery(purpose: purpose, context: proposal, image: nil, retry: failures > 0)
        }
        let source =
            referenceText
            ?? ([.plan, .criteria, .reconcile, .verify, .answer].contains(purpose)
                ? ReferenceText.visible(in: scene) : nil)
        if purpose == .reconcile, let source,
            var independent = ReferenceChoices(source, in: scene)?.columnCheck(goal, source: source)
        {
            // This flag reveals no answer, prior expression or candidate
            // labels. Disagreements receive a genuinely independent read.
            if proposal == nil {
                independent["retryReason"] =
                    repair?.instruction
                    ?? "The previous expressions could not uniquely resolve all items. Check fields, boundaries and scope."
            }
            return AgentQuery(
                purpose: purpose, context: try HTTPPlanner.json(independent), image: nil,
                retry: failures > 0, topics: Set(independent.keys))
        }
        if purpose == .criteria, let source, let choices = ReferenceChoices(source, in: scene) {
            // On an unreadable query, give the reader a column-oriented
            // copy of the same cells without revealing the planner's answer.
            let alternate = failures > 0 ? choices.columnCheck(goal, source: source) : nil
            let sources = alternate ?? choices.context(goal, source: source, inline: referenceText == nil)
            return AgentQuery(
                purpose: purpose, context: try HTTPPlanner.json(sources), image: nil,
                retry: failures > 0, topics: Set(sources.keys))
        }
        // The initial reader needs all labels, units and visual context.
        // Hide values only for a disputed rule or an independent syntax
        // repair. The presence of numbers does not imply a ranking task.
        if (purpose == .criteria && repairRanking) || purpose == .reconcile,
            proposal == nil, source == nil, repair == nil, let order = measures(scene)
        {
            let fixed = changedBeforeCorrection?.values.map { $0 } ?? []
            var data: [String: Any] = [
                "goal": goal, "measureNames": order.all.keys.sorted(),
                "totalRows": scene.nodes.filter { $0.kind == .toggle }.count,
                "justChecked": fixed.filter { $0 == "on" }.count,
                "justUnchecked": fixed.filter { $0 == "off" }.count,
            ]
            // A direction is enough for the rule. Only Swift maps relative
            // positions to controls, using the original layout.
            data["screenOrder"] = VisibleOrder(scene)?.axis
            if purpose == .criteria {
                data["visibleButtons"] = scene.nodes.filter {
                    $0.kind == .button && !$0.anonymous && !Policy.sensitive($0.label)
                }.map { ["id": "#\($0.id)", "name": $0.label] }
            }
            return AgentQuery(purpose: purpose, context: try HTTPPlanner.json(data), image: nil, topics: Set(data.keys))
        }
        if purpose == .destination {
            // A tie-breaker about navigation only needs the current user
            // request and visible controls. A prior rejected action, review
            // or checked state can anchor it to an unrelated interpretation.
            let choices = scene.nodes.prefix(90).filter {
                $0.kind == .button && !$0.anonymous && !Policy.sensitive($0.label)
            }.map { ["id": "#\($0.id)", "name": $0.label, "state": $0.state] }
            let input: [String: Any] = [
                "goal": goal, "visibleButtons": choices, "partialView": scene.truncated || scene.nodes.count > 90,
            ]
            return AgentQuery(
                purpose: purpose, context: try HTTPPlanner.json(input), image: nil,
                retry: failures > 0, topics: Set(input.keys))
        }
        if purpose == .compare {
            guard let proposal else { throw AgentRecord.invalid }
            // This call describes a common rule, not a destination. Omit the
            // old ranking, editable text, ids, and every previous image.
            return AgentQuery(purpose: purpose, context: proposal, image: nil, retry: failures > 0)
        }
        if memory != nil, model.needsImage {
            spatial.update(after: effects.count, click: lastClick, before: beforeDispatch, now: scene)
        }
        if purpose == .derive || purpose == .reread {
            // Keep proposed actions and earlier plans out of this context.
            let visible = scene.nodes.filter { ($0.kind == .field || $0.kind == .label) && !Policy.sensitive($0.label) }
            let fields = visible.filter { $0.kind == .field }.map(\.label)
            let notes = viewNotes.prior(to: scene)
            let captions = visible.filter { $0.kind == .label }.map(\.label)
            var sources: [String: Any] = [
                "goal": goal, "earlierViews": notes, "fields": fields, "currentText": captions,
            ]
            referenceText?.attach(to: &sources, blind: true)
            let links = CaptionGrid.links(notes, other: captions + [goal])
            if !links.isEmpty { sources["literalMatches"] = links }
            sources["columnEvidence"] = ColumnEvidence.summary(notes, other: [goal] + captions)
            let context = try HTTPPlanner.json(sources)
            if purpose == .reread {
                return AgentQuery(
                    purpose: purpose, context: context, image: nil, retry: failures > 0, topics: Set(sources.keys))
            }
            let past =
                history?.past(in: scene, allowImages: model.needsImage)
                ?? (model.needsImage && memory != nil ? pageImages?.earlierPages(in: scene) : nil)
            return AgentQuery(
                purpose: purpose, context: context, image: model.needsImage ? scene.image : nil,
                previous: past ?? [], retry: failures > 0, topics: Set(sources.keys))
        }
        let addressesForLabels = purpose == .plan && ModelIntent.classify(goal) == .mark
        let observations = scene.nodes.prefix(90).filter { !Policy.sensitive($0.label) }.map { node in
            var item: [String: Any] = ["id": "#\(node.id)", "role": node.kind.rawValue, "name": node.label]
            // Static text is evidence, not a failed click waiting to happen.
            // Only a request for a read-only marker needs its live address.
            if node.kind == .label && !addressesForLabels { item["id"] = nil }
            if purpose == .reselect
                && (node.kind != .button || node.indicatesSelection
                    || Policy.mayCommit(Intent(.click, node.label), target: node))
            {
                item["id"] = nil
            }
            if node.kind == .button, purpose == .plan, !node.indicatesSelection, !effects.isEmpty,
                viewNotes.sawSelection(node.label)
            {
                item["earlierSection"] = true
            }
            if node.focused { item["focused"] = true }
            if let bounds = node.sliderRange { item["sliderRange"] = [bounds.lowerBound, bounds.upperBound] }
            if node.help == "exclusive" { item["exclusive"] = true }
            if node.help == "listOption" { item["listOption"] = true }
            if node.anonymous { item["unnamed"] = true }
            if node.visualArea {
                item["imageRegion"] = true
                if !areaHistory.permits(node, in: scene.bounds) { item["alreadyClicked"] = true }
            }
            if node.graphic {
                item["graphic"] = true
                item["previouslyDisplayed"] = spatial.previouslyDisplayed(on: node)
                if scene.image == nil { item["id"] = nil }
            }
            // Don't force the model to reconstruct a deictic reference from
            // a summary. Only bind it to a unique, unchanged live control.
            if node.kind == .toggle, let last = prior.last, last["lastTarget"] == node.label,
                last["lastState"] == node.state,
                scene.nodes.filter({ $0.kind == .toggle && $0.label == node.label }).count == 1
            {
                item["changedByPreviousTurn"] = true
            }
            if node.kind == .field, !node.frame.isEmpty {
                let neighbors = scene.nodes.prefix(90).filter { other in
                    other.kind == .label && other.frame.maxX <= node.frame.minX + 3
                        && node.frame.minX - other.frame.maxX <= 160
                        && abs(node.frame.midY - other.frame.midY) < node.frame.height * 0.55
                        && !Policy.sensitive(other.label)
                }
                if neighbors.count == 1 { item["nearby"] = neighbors.first?.label }
            }
            if !node.state.isEmpty { item["state"] = node.state }
            if purpose == .verify {
                item["id"] = nil
                item["proof"] = TaskVerdict.key(node)
                if scene.nodes.contains(where: \.graphic)
                    || scene.nodes.contains(where: {
                        $0.kind == node.kind && $0.id != node.id && $0.label == node.label
                    })
                {
                    item["pos"] = scene.position(node)
                }
            } else {
                item["pos"] = scene.position(node)
            }
            return item
        }
        if purpose == .areaReview {
            // No earlier model replies, planned actions, old images or
            // private memory go to this independent visual reader.
            guard model.needsImage, let guide = AreaGuide(in: scene) else { throw AgentRecord.invalid }
            let regions = observations.filter { $0["imageRegion"] as? Bool == true }.map { entry in
                entry.filter { ["id", "pos", "alreadyClicked"].contains($0.key) }
            }
            let context = try HTTPPlanner.json(["goal": goal, "imageRegions": regions] as [String: Any])
            return AgentQuery(purpose: purpose, context: context, image: scene.image, retry: failures > 0, guide: guide)
        }
        // Keep the actual user command intact, including punctuation and
        // literal edits. Only the speculative request may predict a stop.
        var input: [String: Any] = ["goal": goal, "observations": observations]
        source?.attach(to: &input, inline: referenceText == nil)
        if purpose == .plan, referenceText != nil, FormReview.applies(scene: scene, pages: [], hasReference: true) {
            input["sourceForm"] = true
        }
        if [.plan, .criteria, .reconcile, .verify].contains(purpose) {
            if let current = VisibleOrder(scene) { input["visibleListOrder"] = current.report }
            if !effects.isEmpty, let reviewedScene, let initial = VisibleOrder(reviewedScene) {
                input["orderAtReview"] = initial.report
            }
        }
        if [.plan, .criteria, .reconcile, .preflight].contains(purpose),
            let rows = StateGoals.candidates(in: scene)
        {
            let priorChanges = effects.isEmpty ? changedBeforeCorrection : nil
            if let order = MeasuredOrder(rows, changes: priorChanges) {
                input["orderedFields"] = order.all
                if purpose == .criteria, source == nil, effects.isEmpty, !scene.captureResumed {
                    input["measureNames"] = order.all.keys.sorted()
                    input["screenOrder"] = VisibleOrder(scene)?.axis
                }
                if !order.remaining.isEmpty { input["remainingOrder"] = order.remaining }
            } else if let order = Comparison.orderedColumn(rows) {
                input["observedAscendingGroups"] = order
            }
        }
        if let resuming {
            input["confirmedBeforePause"] = try resuming.facts(in: scene)
        }
        if scene.bounds != nil {
            input["positionUnit"] = "centers [x,y] in thousandths of current window, from top left"
        }
        if let changes = changedBeforeCorrection {
            // The same verified delta must survive planning, a fresh
            // approval and the final read, even after the list is filtered.
            if effects.isEmpty {
                guard let rows = StateGoals.candidates(in: scene),
                    changes.allSatisfy({ name, value in
                        rows.contains { $0.label == name && $0.state == value }
                    })
                else { throw DiveError("刚才更改的选项已变化，无法确认指代，请重新说明目标。") }
            }
            input["changedBeforeCorrection"] = changes
            if purpose != .reconcile && purpose != .criteria && effects.isEmpty {
                input["otherOnAtCorrection"] = scene.nodes.filter {
                    $0.kind == .toggle && $0.state == "on" && changes[$0.label] == nil
                }.map(\.label)
            }
        }
        if !prior.isEmpty {
            if changedBeforeCorrection != nil {
                // Earlier unexecuted instructions can bias both independent
                // readers toward a step the user explicitly interrupted.
                if purpose != .reconcile && purpose != .criteria {
                    input["priorTurns"] = prior.suffix(1).map { $0.filter { $0.key != "request" } }
                }
            } else if purpose == .reselect {
                input["supersededChoice"] = prior.last?["lastButton"]
            } else {
                input["priorTurns"] = prior
            }
            if let pages = memory?.interruptedViews(for: goal, in: scene), !pages.isEmpty {
                input["interruptedViews"] = pages
            }
        }
        if let mentions = memory?.mentions(for: goal, in: scene), !mentions.isEmpty {
            input["mentionedInLastAnswer"] = mentions
        }
        // A fresh accessibility scan can reassign every id. The baseline
        // contains no ids and can never be used as a click destination.
        if initialControls == nil {
            initialControls = observations.map { entry in entry.filter { !["pos", "id", "proof"].contains($0.key) } }
        }
        if !effects.isEmpty {
            if purpose == .verify { input["beforeTask"] = initialControls }
            if purpose != .answer {
                let notes = viewNotes.prior(to: scene)
                if !notes.isEmpty { input["earlierViews"] = notes }
                if [.plan, .verify, .preflight].contains(purpose) {
                    let captions = scene.nodes.prefix(90).filter { $0.kind == .label }.map { TaskMemory.safe($0.label) }
                    if purpose == .plan,
                        FormReview.applies(scene: scene, pages: notes, hasReference: referenceText != nil),
                        (formReview?.review != nil || referenceText != nil
                            || notes.contains(where: { $0["sameTextByColumn"] != nil }))
                    {
                        input["sourceForm"] = true
                    }
                    if scene.nodes.contains(where: { $0.kind == .field }) || purpose != .plan {
                        input["columnEvidence"] = ColumnEvidence.summary(notes, other: [goal] + captions)
                    }
                    let links = CaptionGrid.links(notes, other: captions + [goal])
                    if !links.isEmpty { input["literalMatches"] = links }
                }
            }
            input["effects"] = effects.map { effect in
                var info: [String: Any] = [
                    "action": effect.operation, "target": effect.target, "result": effect.effect,
                    "verified": effect.verified,
                ]
                if let state = effect.postState { info["state"] = state }
                if let value = filled[effect.id] { info["confirmedEntry"] = value }
                if purpose == .verify || purpose == .plan { info["sourceView"] = clickContext[effect.id] }
                info["pressedAt"] = visualPositions[effect.id]
                if purpose == .verify && effect.verified { info["proof"] = effect.key }
                return info
            }
        }
        if !scene.truncated, [.plan, .verify, .reselect, .preflight, .criteria].contains(purpose) {
            let past =
                (input["interruptedViews"] as? [[String: Any]] ?? [])
                + (input["earlierViews"] as? [[String: Any]] ?? [])
            let linked = ViewNotes.references(past, for: scene.nodes.prefix(90).map { $0 })
            if !linked.isEmpty { input["pastMatches"] = linked }
        }
        input["partialView"] = scene.nodes.count > 90 || scene.truncated
        let hidden = HiddenState.filtered(from: beforeDispatch, by: lastClick, now: scene)
        if !hidden.isEmpty {
            input["beforeViewChange"] = hidden.map { row in
                ["name": row.label, "state": row.state, "proof": row.key]
            }
        }
        if purpose == .preflight, let proposal {
            // A structured object gives the reviewer a prospective ordered
            // change, not an escaped string it might misread as history.
            guard let change = try JSONSerialization.jsonObject(with: Data(proposal.utf8)) as? [String: Any] else {
                throw AgentRecord.invalid
            }
            input["proposedChange"] = change
        }
        if purpose == .reconcile, let proposal {
            // Derive the desired world without revealing the conflicting
            // candidates or letting a current checkmark anchor the answer.
            input["observations"] = observations.map { row -> [String: Any] in
                guard row["role"] as? String == "toggle" else { return row }
                return row.filter { $0.key != "state" }
            }
            let names = try JSONDecoder().decode([String].self, from: Data(proposal.utf8))
            if names.count == 1 {
                input["onlySubject"] = names.first
            } else {
                input["disputedIDs"] = try StateGoals.subjects(names, in: scene).keys.sorted()
            }
            // Removing the state fields is insufficient if the reviewer
            // can also see every checkmark in the image. Prior commands
            // may contain a superseded target, retain proof of edits only.
            if !prior.isEmpty && changedBeforeCorrection == nil {
                input["priorTurns"] = prior.map { turn in
                    turn.filter { ["lastTarget", "lastState", "confirmed", "lastButton"].contains($0.key) }
                }
            }
            return AgentQuery(
                purpose: purpose, context: try HTTPPlanner.json(input), image: nil,
                retry: failures > 0, topics: Set(input.keys))
        }
        if purpose == .criteria, changedBeforeCorrection != nil {
            // The independent reader compares names against a verified
            // transition, without older pictures from the superseded task.
            return AgentQuery(
                purpose: purpose, context: try HTTPPlanner.json(input), image: nil,
                retry: failures > 0, topics: Set(input.keys))
        }
        if let settledChoice, settledChoice.present(in: scene), [.plan, .preflight, .verify].contains(purpose) {
            input["verifiedRankedSelection"] = settledChoice.name
        }
        if purpose == .verify {
            if !pendingCommit, !clippedBeforeDispatch, hidden.isEmpty || dispatchBounds == scene.bounds {
                // Only observed proof keys may identify ranks after a view change.
                if let facts = MeasuredOrder.evidence(
                    now: scene, reviewed: reviewedScene, before: beforeDispatch,
                    hidden: hidden, changes: changedBeforeCorrection)
                {
                    input["measuredEvidence"] = facts
                } else if hidden.isEmpty, changedBeforeCorrection == nil, let rows = StateGoals.candidates(in: scene) {
                    input["observedAscendingGroups"] = Comparison.orderedColumn(rows)
                }
            }
            input["submissionAwaitingConfirmation"] = pendingCommit
            input["observedSourceCells"] = source?.grid?.observedCells(scene, hidden: hidden)
            if pendingCommit {
                // Report facts immediately before the real press. The
                // reviewer receives no expected answer or proposed values.
                input["switchReadback"] = criteria?.observedChanges(beforePress: beforeDispatch)
                input["candidateObservations"] = settledChoice?.observations(beforePress: beforeDispatch)
            }
            input["reviewPhase"] =
                pendingCommit ? "afterSubmission" : (needsReview && !checkAfterAction ? "progress" : "goal")
        }
        if [.plan, .preflight, .verify].contains(purpose) {
            input["scrollWithoutDisplacement"] = scrolling.noMotion(in: scene)
        }
        if purpose == .plan {
            let returned = scrolling.revisits(scene)
            if !returned.isEmpty { input["earlierScrollFromThisView"] = returned }
            if let speechSelection {
                input[speechSelection.source == .onset ? "restoreSelection" : "spokenSelection"] = speechSelection.name
            }
            input["independentlySupportedFields"] = formReview?.review?.independentlySupported
            input["availableInputs"] = scene.inputs?.map(\.rawValue).sorted()
            let reviewed = checkedEntries.visible(in: scene)
            if !reviewed.isEmpty { input["independentlyCheckedEdits"] = reviewed }
            let repeated = sections.repeated(in: scene, step: effects.count)
            if !repeated.isEmpty { input["unchangedSectionsAlreadyRechecked"] = repeated.sorted() }
            if failures > 0 || !repeated.isEmpty {
                input["clickableNow"] = scene.nodes.prefix(90).filter {
                    $0.supports(.click) && !$0.indicatesSelection && !Policy.sensitive($0.label)
                        && (!$0.graphic || scene.image != nil)
                        && settledChoice?.forbids($0) != true && ($0.kind != .button || !repeated.contains($0.label))
                }.map { ["id": "#\($0.id)", "name": $0.label] }
            }
            if let review = replacement?.review {
                let chosen = review.target
                input["independentChoiceToCheck"] = ["name": chosen.label, "id": "#\(chosen.id)"]
                input["conditionalCalculation"] = review.calculation
                input["noChangeAppliedSinceLastEffect"] = true
            }
            if let criteria {
                input["requiredStates"] = criteria.desired
                input["requiredFirst"] = effects.count == groupStart ? criteria.first : nil
                input["requiredLast"] = criteria.destination
            }
            if let criteria, failures > 0 || (!effects.isEmpty && criteria.desired == outcomes) {
                let pending = scene.nodes.filter {
                    $0.kind == .toggle && criteria.desired[$0.label] != nil && criteria.desired[$0.label] != $0.state
                }
                input["remainingBeforeAnyViewChange"] = pending.map { $0.label }
                if pending.isEmpty,
                    let remaining = criteria.remainingButton(in: scene, effects: Array(effects.dropFirst(groupStart)))
                {
                    input["remainingButton"] = ["id": "#\(remaining.id)", "name": remaining.label]
                }
            }
            if !outcomes.isEmpty { input["lockedFinalSwitchStates"] = outcomes }
            input["previousPlanMayAlreadyBeSatisfied"] = plan.map(TaskMemory.safe)
            input["notifications"] = Array(feedback.suffix(3))
            if !lastExpected.isEmpty { input["lastIntendedEffect"] = lastExpected }
        }
        let temporal = history?.past(in: scene, allowImages: model.needsImage) ?? []
        let earlier =
            history == nil && memory != nil && model.needsImage
            ? (scrolledView?.earlierPages(in: scene) ?? pageImages?.earlierPages(in: scene) ?? []) : temporal
        if !earlier.isEmpty, scrolledView != nil {
            input["justBeforeScroll"] = effects.count
            if earlier.count == 2, !overviewSteps.isEmpty { input["earlierScrollSteps"] = overviewSteps }
        }
        if !earlier.isEmpty { input["earlierImageCount"] = earlier.count }
        if !earlier.isEmpty, let history {
            input["earlierSelectedControls"] = history.referenceIndices.enumerated().map {
                ["frame": $0.offset + 1, "selected": history.selected[$0.element]] as [String: Any]
            }
            if let time = history.timed {
                input["requestedFrame"] = [
                    "historicalImage": 1, "streamFrame": time.sent, "sentBeforeRequestMS": time.beforeMS,
                ]
            }
            input["lastFrameSentAtSpeechStart"] = history.speechStartFrame
            if history.includeOnset, let source = history.onset {
                input["selectedAtSpeechStart"] = history.selected[source]
            }
        }
        var topics = Set(input.keys)
        for node in scene.nodes.prefix(90) where !Policy.sensitive(node.label) {
            topics.insert(node.kind.rawValue)
            if node.graphic { topics.insert("graphic") }
            if node.visualArea { topics.insert("imageRegion") }
            if node.anonymous { topics.insert("unnamed") }
            if node.kind == .field && node.state == "empty" { topics.insert("emptyField") }
            if node.kind == .field && node.state == "picker" { topics.insert("picker") }
        }
        if !filled.isEmpty { topics.insert("confirmedEntry") }
        if !visualPositions.isEmpty { topics.insert("pressedAt") }
        let guide = model.needsImage && purpose == .plan ? AreaGuide(in: scene) : nil
        return AgentQuery(
            purpose: purpose, context: try HTTPPlanner.json(input), image: model.needsImage ? scene.image : nil,
            previous: earlier, retry: failures > 0 || (purpose == .verify && lastReview > 1), topics: topics,
            guide: guide)
    }

    private func fragment(_ text: String, purpose: AgentQuery.Purpose) {
        guard !closed, !Task.isCancelled else { return }
        if firstTokenMS == nil, (purpose == .plan || purpose == .answer), overlapMS == 0, !text.isEmpty {
            firstTokenMS = clock.ms
            onFirstToken?()
        }
        if purpose == .plan, !needsReview, let draft = excerpt.receive(text) {
            onDraftStep?(draft)
        }
        if purpose == .answer, previewText.count < 2400 {
            previewText += text
            onText?(previewText)
        }
    }

    /// Stop paying for an obsolete plan as soon as a live change is detected.
    /// The watcher is read-only. The execution path also re-reads after the
    /// network response, including the gap after this watcher has stopped.
    private func ask(
        _ purpose: AgentQuery.Purpose, scene: Scene, world: Surface, proposal: String? = nil,
        repair: ReferenceChoices.Failure? = nil, repairRanking: Bool = false
    ) async throws
        -> String
    {
        var built = try query(purpose, scene: scene, proposal: proposal, repair: repair, repairRanking: repairRanking)
        if repairRanking { built.topics.insert("repairRanking") }
        built.transportRetry = retryingConnection
        let request = built
        let model = self.model
        #if DEBUG
        let timing = Stopwatch()
        defer {
            if CommandLine.arguments.contains("--audit-fixture") && CommandLine.arguments.contains("--spoken-board") {
                print("wire request", String(describing: purpose), timing.ms)
            }
        }
        #endif
        let candidate = warmPlan
        let warm = candidate?.take(request, scene: scene, model: model)
        #if DEBUG
        if CommandLine.arguments.contains("--audit-fixture"),
            (world is Studio && CommandLine.arguments.contains("--duplex-check"))
                || (CommandLine.arguments.contains("--workflow-check")
                    && CommandLine.arguments.contains("--spoken-board")),
            purpose == .plan || purpose == .criteria
        {
            // Log timing and reuse on synthetic inputs only, never dictated words.
            print("warm input", purpose.rawValue, warm != nil, candidate?.since.ms ?? 0)
        }
        #endif
        defer { if purpose == .plan { candidate?.preview.discard() } }
        if purpose == .plan { excerpt = PlanExcerpt() }
        if purpose == .plan, warm != nil, let candidate {
            overlapMS = candidate.since.ms
            // A complete item may arrive before ASR final. Bind this
            // display-only preview after comparing every request input.
            candidate.preview.connect { [weak self] item in
                guard let self, !self.closed, !self.needsReview, !Task.isCancelled else { return }
                self.onDraftStep?(item)
            }
        }
        let result = try await withThrowingTaskGroup(of: String.self) { group in
            defer { group.cancelAll() }
            group.addTask { [weak self] in
                if let warm {
                    // Cancelling a waiter does not cancel an unstructured task.
                    // Explicitly propagate a scene change or barge-in.
                    return try await withTaskCancellationHandler(
                        operation: {
                            try await warm.value
                        }, onCancel: { warm.cancel() })
                }
                return try await model.generate(request) { [weak self] text in
                    self?.fragment(text, purpose: purpose)
                }
            }
            group.addTask {
                while true {
                    try await sleepMS(285)
                    // Always poll for scope and sharing failures. A content
                    // change alone is irrelevant to two historical pictures.
                    if try await world.planIsStale(scene), !request.comparesHistory { throw Stale() }
                }
            }
            guard let text = try await group.next() else { throw CancellationError() }
            return text
        }
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        #if DEBUG
        if CommandLine.arguments.contains("--audit-fixture")
            && ((world is Studio
                && (CommandLine.arguments.contains("--api-check") || CommandLine.arguments.contains("--duplex-check")))
                || CommandLine.arguments.contains("--workflow-check"))
        {
            print(purpose.rawValue, result.brief(650))
            fflush(stdout)
        }
        #endif
        #if DEBUG
        if CommandLine.arguments.contains("--panel-check"), CommandLine.arguments.contains("--audit-fixture") {
            let summary = "\(purpose.rawValue) history=\(request.previous.count) " + result.brief(520) + "\n"
            FileHandle.standardError.write(Data(summary.utf8))
        }
        #endif
        return result
    }

    private func preflight(_ candidate: String, scene: Scene, world: Surface, prepared: String? = nil) async throws {
        let timer = Stopwatch()
        defer { reviewMS += timer.ms }
        if rejectedScene?.sameEvidence(as: scene) != true {
            rejected.removeAll()
            rejectedScene = scene
        }
        guard !rejected.contains(candidate) else {
            throw DiveError("提交前核对出现分歧，已暂停。请确认需要修改的内容。")
        }
        onProgress?("提交前核对请求和拟议操作")
        let reply: String
        if let prepared {
            reply = prepared
        } else {
            reply = try await ask(.preflight, scene: scene, world: world, proposal: candidate)
        }
        let review = try AgentRecord.object(reply, required: ["status", "summary"])
        guard let result = review["status"] as? String, let summary = review["summary"] as? String,
            AgentRecord.valid(summary, limit: 350), !summary.trimmed.isEmpty
        else { throw AgentRecord.invalid }
        switch result {
        case "ready": return
        case "revise":
            rejected.insert(candidate)
            throw Revision(reason: summary)
        case "unsure": throw DiveError("提交前需要核对。" + summary)
        default: throw AgentRecord.invalid
        }
    }

    // A later model response cannot silently expand a final plan to
    // controls it agreed to preserve. A user correction creates a new run.
    func validate(_ step: Intent, in scene: Scene) throws {
        try checkSource(scene)
        guard scene.supports(step) else {
            throw Revision(reason: "当前界面不支持此操作，尚未执行。只可从 availableInputs 中选择，无法继续时请询问。")
        }
        if step.op == .click, let node = try? scene.resolve(step.value, for: .click), node.visualArea {
            guard let areaChecked, areaChecked.node == node, areaChecked.scene.sameEvidence(as: scene),
                step.value == "#\(node.id)", !scene.captureResumed, scene.image?.isEmpty == false,
                areaHistory.permits(node, in: scene.bounds)
            else { throw DiveError("无法独立确认当前图形，或已在同一位置操作过。未点击。") }
        }
        if step.op == .scroll, scrolling.noMotion(in: scene) == step.value {
            throw Revision(reason: "刚才同向滚动没有可见位移。请核对其他步骤，不能确定时先询问。")
        }
        if step.op == .scroll, let past = scrolling.revisits(scene)[step.value], past.count >= 2 {
            throw Revision(reason: "已两次从同一画面向该方向滚动并返回，本次未滚动。请根据已看过的画面核对进度，证据不足时询问。")
        }
        try resuming?.protect(step, in: scene)
        try speechSelection?.check(step, in: scene)
        try checkedEntries.protect(step, in: scene)
        if step.op == .click, let button = try? scene.resolve(step.value, for: .click), button.kind == .button,
            sections.repeated(in: scene, step: effects.count).contains(button.label)
        {
            throw Revision(reason: "该页面已重复阅读，内容未变，本次没有点击。请使用已有材料继续，缺少信息时先询问。")
        }
        if let enteredFormLabel, step.op == .click,
            let node = try? scene.resolve(step.value, for: .click), node.label.folded == enteredFormLabel
        {
            throw DiveError("刚才的页面已进入，未重复点击可能提交的控件。")
        }
        if pendingCommit && step.changesUI { throw DiveError("刚才的操作结果未明确，已阻止再次提交") }
        if step.op == .click, let target = try? scene.resolve(step.value, for: .click),
            priorClicks.contains(where: { !$0.permits(target, now: scene.nodes) })
        {
            let button = target
            guard button.kind == .button, !Policy.mayCommit(step, target: button) else {
                throw DiveError("上次点击效果不明，未重复操作")
            }
            throw Revision(
                reason: "已按过「" + TaskMemory.safe(button.label) + "」，有界面反馈但效果未核实，禁止重按。若还有独立的下一步，请核对后继续，否则只核对或询问。")
        }
        if step.op == .click, let target = try? scene.resolve(step.value, for: .click), target.kind == .button,
            target.indicatesSelection
        {
            throw Revision(reason: "该控件已经选中。请先阅读当前页面，继续未完成的独立步骤，或核对目标。")
        }
        if let settledChoice, settledChoice.present(in: scene), step.op == .click,
            let target = try? scene.resolve(step.value, for: .click), settledChoice.forbids(target)
        {
            throw Revision(reason: "当前选择已按条件计算并核实，选项仍在。不要反复改选，请核对剩余步骤和本次用户指令。")
        }
        try replacement?.review?.check(step)
        try criteria?.check(step, scene: scene, effects: Array(effects.dropFirst(groupStart)))
        guard !outcomes.isEmpty else { return }
        if step.op == .key && ["space", "return"].contains(step.value) { throw AgentRecord.invalid }
        guard step.op == .click, let node = try? scene.resolve(step.value, for: .click),
            node.kind == .toggle, let state = outcomes[node.label]
        else { return }
        if state == node.state || !["on", "off"].contains(state) {
            throw DiveError("新建议会改变原计划要求保留的状态，已暂停")
        }
    }

    private func nextControl(scene: Scene) throws -> Intent {
        guard var pending = controls else { throw AgentRecord.invalid }
        let step = try pending.next(in: scene)
        controls = pending.hasMore ? pending : nil
        checkAfterAction = !pending.hasMore && pending.final
        if let step, step.op == .type, let field = step.replacing {
            lastExpected = "填写空白输入框 " + field
            onProgress?(lastExpected)
            return step
        }
        if let step, let node = try? scene.resolve(step.value, for: .click) {
            if node.kind == .toggle, effects.contains(where: { $0.target == node.label && $0.postState == node.state })
            {
                controls = nil
                return Intent(.done)
            }
            lastExpected = node.kind == .toggle ? (node.state == "on" ? "关闭 " : "开启 ") + node.label : "点击 " + node.label
            onProgress?(lastExpected)
            return step
        }
        return Intent(.done)
    }

    // Defer compression until a page changed. Avoid adding identical pictures
    // to every toggle, focus or scroll request. A voice reference, when
    // supplied, takes precedence and stays frozen until the end of the task.
    private func rememberPageChange(_ scene: Scene) async throws {
        guard let image = pendingImage else { return }
        pendingImage = nil
        guard !scene.truncated, scene.image != nil, image != scene.image,
            history == nil, memory != nil, model.needsImage
        else { return }
        // Icon-only lists can scroll through new content without a single
        // accessible label changing. The full image comparison above still
        // rejects an unchanged frame.
        let moved = effects.last?.operation == Op.scroll.rawValue
        if !moved {
            guard ViewProgress.changedReadingSurface(before: beforeDispatch, after: scene) else { return }
            scrollArchive?.clear()
        }
        let jpeg = await Task.detached(priority: .userInitiated) { try? Frame.transmissionJPEG(image) }.value
        try Task.checkCancellation()
        guard !closed, let jpeg else { return }
        if moved {
            // Keep a short visual record of the approach. The current
            // viewport remains the only source for locating controls.
            if scrollArchive == nil { scrollArchive = PictureHistory(scope: scene.scope) }
            let older = scrollArchive?.departures(in: scene) ?? []
            let sent = ContinuousClock.now
            scrollArchive?.append(jpeg, number: effects.count, at: sent)
            guard effects.contains(where: { $0.operation != Op.scroll.rawValue }) || !scrolling.revisits(scene).isEmpty
            else { return }
            let overview = await Task.detached(priority: .userInitiated) {
                ScrollOverview.make(older.map(\.jpeg))
            }.value
            try Task.checkCancellation()
            guard !closed else { return }
            scrolledView = PictureHistory(scope: scene.scope)
            if let overview, let first = older.first {
                scrolledView?.append(overview, at: first.sent)
                overviewSteps = older.map(\.step)
            }
            scrolledView?.append(jpeg, at: sent)
            return
        }
        if pageImages == nil { pageImages = PictureHistory(scope: scene.scope) }
        pageImages?.append(jpeg)
    }

    private func comparison(in scene: Scene) -> Comparison? {
        guard overlapReview, replacement == nil, !needsReview, criteria == nil, scene.nodes.count <= 90,
            !scene.truncated, !pendingCommit
        else { return nil }
        let related = memory?.interruptedViews(for: goal, in: scene) ?? []
        let notes = related + viewNotes.prior(to: scene)
        let matches = ViewNotes.references(notes, for: scene.nodes)
        guard let table = Comparison(matches: matches, scene: scene) else { return nil }
        // A selected row needs another comparison only if the user
        // interrupted to change that choice. Review final commits separately.
        guard
            !table.rows.contains(where: { $0.node.indicatesSelection })
                || (effects.isEmpty && !related.isEmpty && ModelIntent.refersToPriorWork(goal))
        else { return nil }
        return table
    }

    func next(goal: String, scene: Scene, world: Surface) async throws -> Intent {
        // A different interpretation can bypass the switch reader entirely.
        // Never carry unused work past the first decision or into a retry.
        defer {
            warmPlan?.cancel()
            warmPlan = nil
        }
        guard !Policy.sensitive(goal) else { throw DiveError("可能包含敏感信息，未提交给模型") }
        if scope == nil {
            scope = scene.scope
            self.goal = goal
            if TaskControl(goal) == .restore {
                guard let memory, referenceText == nil else { throw DiveError("同一窗口记忆未开启，请重新说明目标。") }
                let receipt = try memory.restorable(in: scene)
                let undo = try receipt.inverse(in: scene)
                restoration = receipt
                controls = undo
                outcomes = undo.outcomes
                plan = undo.summary
                onProgress?("已核对上次更改，将逐项还原")
            } else if TaskControl(goal) == .resume {
                guard let memory else { throw DiveError("记忆已关闭，请重新说明任务。") }
                resuming = try memory.takePause(in: scene)
                onProgress?("核对了中断前的状态，正在重新规划剩余任务")
            } else {
                prior = memory?.recall(scene.scope) ?? []
                changedBeforeCorrection = memory?.switchChanges(for: goal, in: scene)
                memory?.discardPause()
            }
            clock = Stopwatch()
        }
        guard scope == scene.scope, self.goal == goal else { throw DiveError("任务目标已切换，请重新发起") }
        if TaskControl(goal) == .restore {
            guard isRestoring else { throw DiveError("无法核对要还原的更改。") }
            guard controls != nil else { return Intent(.done) }
            try checkTimeBeforeDispatch()
            return try nextControl(scene: scene)
        }
        guard TaskControl(goal) != .resume || resuming != nil else {
            throw DiveError("先确认中断前的目标和状态，未继续。")
        }
        try checkSource(scene)
        try await rememberPageChange(scene)
        if ModelIntent.classify(goal) == .answer {
            let reply = try await ask(.answer, scene: scene, world: world)
            try checkPicture(scene)
            return try ReplyFormat.answer.decode(reply, scene: scene)
        }
        if controls != nil { return try nextControl(scene: scene) }
        group = nil
        // A tab named like a transaction still received preflight and a
        // human approval. Continue only after independent navigation
        // evidence and a new blank form. Never permit repeating that click.
        if pendingCommit, !pendingCheck, !finalStepReadBack, enteredFormLabel == nil,
            !clippedBeforeDispatch, let lastClick, criteria == nil, !effects.isEmpty,
            effects.allSatisfy({ $0.operation == Op.click.rawValue && $0.verified && $0.postState == nil }),
            sections.enteredForm(lastClick, before: beforeDispatch, now: scene, step: effects.count, goal: goal)
        {
            enteredFormLabel = lastClick.label.folded
            pendingCommit = false
            checkAfterAction = false
            onProgress?("已核对标签切换和空白表单，后续提交仍需确认")
        }
        // An independently required view may have been omitted from an
        // otherwise complete switch plan. Re-observe and request a fresh
        // proposal for a reversible button, never supply the click locally.
        if needsReview, !pendingCheck, !pendingCommit, incomplete == nil,
            failures > 0 || checkAfterAction, let criteria, outcomes == criteria.desired,
            let remaining = criteria.remainingButton(in: scene, effects: Array(effects.dropFirst(groupStart))),
            !Policy.mayCommit(Intent(.click, remaining.label), target: remaining)
        {
            needsReview = false
            checkAfterAction = false
        }
        // Scheduling a check as soon as the last intended action has a
        // receipt saves an entire round trip. It cannot skip verification.
        if pendingCheck || pendingCommit || (checkAfterAction && !effects.isEmpty) {
            checkAfterAction = false
            return Intent(.done)
        }
        let raw: String
        // An independently read-back tab change is progress. Asking if an
        // unfilled form is complete at this point used to abort valid plans.
        // Pending submissions, uncertainty and explicit checks always win.
        if needsReview, effects.last?.verified == true, criteria == nil, outcomes.isEmpty,
            let lastClick, ViewProgress.switchedSection(lastClick, before: beforeDispatch, after: scene)
        {
            sections.switched(
                lastClick, before: beforeDispatch, after: scene, step: effects.count, clipped: clippedBeforeDispatch)
            needsReview = false
            if effects.allSatisfy({ $0.operation == Op.click.rawValue && $0.postState == nil && $0.verified }) {
                groupStart = effects.count
            }
        }
        if effects.count == groupStart, let reviewedScene, !reviewedScene.sameEvidence(as: scene) {
            criteria = nil
            reviewedTable = nil
            reviewedInitialGroup = false
            reconciledGroup = false
        }
        if replacement?.scene.sameEvidence(as: scene) != true { replacement = nil }
        if settledChoice?.present(in: scene) != true { settledChoice = nil }
        if formReview?.scene.sameEvidence(as: scene) != true { formReview = nil }
        let groupSource = referenceText ?? ReferenceText.visible(in: scene)
        let reviewGroup =
            overlapReview && !reviewedInitialGroup && effects.count == groupStart
            && canReviewSwitches(in: scene, source: groupSource)
        let reviewChoice =
            overlapReview && effects.isEmpty && replacement == nil && criteria == nil
            && SelectionReview.applies(goal: goal, scene: scene, previous: prior.last?["lastButton"])
            && memory?.interruptedViews(for: goal, in: scene).isEmpty == false
        if effects.isEmpty, referenceScene?.sameEvidence(as: scene) != true {
            referenceScene = nil
            speechSelection = nil
        }
        // On a drawing with several candidates, match areas while the
        // planner works. Dropping the result for a non-graphical proposal
        // cancels the reader. It has no input authority or queued actions.
        let readAreas =
            overlapReview && model.needsImage && requests < 29
            && scene.nodes.lazy.filter(\.visualArea).prefix(2).count == 2
        async let visualRead = readAreas ? ask(.areaReview, scene: scene, world: world) : nil
        // Start at most one extra read, bound to this scene, after a verified
        // selection. An unused answer has no side effects. On interruption
        // the structured task is cancelled with the planner and verifier.
        let early =
            overlapReview && needsReview && !readAreas && requests < 28 && resuming == nil && !clippedBeforeDispatch
                && effects.last?.verified == true && failures == 0 && rejected.isEmpty && replacement == nil
                && criteria == nil
            ? CommitReview.expected(after: lastClick, before: beforeDispatch, in: scene, goal: goal) : nil
        async let earlyReply = early != nil ? ask(.preflight, scene: scene, world: world, proposal: early) : nil
        if resuming == nil, overlapReview, effects.isEmpty, referenceScene == nil,
            let history, let index = history.selectedIndex,
            !history.past(in: scene, allowImages: model.needsImage).isEmpty,
            !history.selected[index].isEmpty
        {
            let names = SpeechSelection.matched(history.selected[index], in: scene)
            let context = try HTTPPlanner.json(
                [
                    "goal": goal, (history.timed == nil ? "selectedAtSpeechStart" : "selectedAtRequestedTime"): names,
                    "currentChoices": SpeechSelection.choices(scene).map(\.label),
                ] as [String: Any])
            async let proposal = ask(.plan, scene: scene, world: world)
            let answer = try await ask(.reference, scene: scene, world: world, proposal: context)
            speechSelection = try SpeechSelection(answer, names: names, scene: scene)
            referenceScene = scene
            raw = try await proposal
        } else if overlapReview, effects.isEmpty, referenceScene == nil, !reviewGroup, !reviewChoice,
            let answer = memory?.answerChoice(for: goal, in: scene)
        {
            // A single spoken option is useful evidence for both readers.
            // Neither reader sees the other's proposal or has action authority.
            let context = try HTTPPlanner.json(
                [
                    "goal": goal, "lastSpokenOption": answer,
                    "currentChoices": SpeechSelection.choices(scene).map(\.label),
                ] as [String: Any])
            async let proposal = ask(.plan, scene: scene, world: world)
            let interpretation = try await ask(.spokenChoice, scene: scene, world: world, proposal: context)
            speechSelection = try SpeechSelection(interpretation, names: [answer], scene: scene, source: .answer)
            referenceScene = scene
            raw = try await proposal
        } else if let table = comparison(in: scene) {
            let context = try HTTPPlanner.json(["goal": goal, "table": table.context] as [String: Any])
            async let proposal = ask(.plan, scene: scene, world: world)
            let rule = try await ask(.compare, scene: scene, world: world, proposal: context)
            let preferred = try table.rank(rule, goal: goal)
            raw = try await proposal
            let review = preferred.flatMap {
                $0.best.indicatesSelection ? nil : SelectionReview(calculated: $0, among: table)
            }
            replacement = (scene, review)
        } else if reviewGroup || reviewChoice {
            // A correction can preserve the previous choice and change only a
            // setting. Read the two possibilities on the same immutable scene.
            // A complete switch specification owns its scope. Otherwise the
            // choice check is mandatory, including a veto on a different choice.
            let concurrent = reviewGroup && reviewChoice && !readAreas && requests < 28
            async let proposal = ask(.plan, scene: scene, world: world)
            async let choiceRead = concurrent ? ask(.reselect, scene: scene, world: world) : nil
            var reviewed: StateGoals?
            var selection: SelectionReview?
            if reviewGroup {
                let reply = try await ask(.criteria, scene: scene, world: world)
                if let choices = ReferenceChoices(groupSource, in: scene) {
                    var issue: ReferenceChoices.Failure?
                    do {
                        reviewed = try choices.read(reply, in: scene) { issue = $0 }
                    } catch let error as DiveError where choices.usesQuery && error == AgentRecord.invalid {
                        // Only the independent read failed. Keep the concurrent
                        // proposal bound to this scene, unseen by the second
                        // reader, and re-evaluate the table in column order.
                        // A successful projection with conflicting values
                        // is not a parser error. Retrying with the same facts
                        // can hide the conflict by picking a convenient row.
                        guard failures == 0, issue?.issue != .multiple, issue?.issue != .outside else {
                            throw DiveError(issue?.help ?? "无法从表格唯一确定所需项目。请检查空值、名称或并列结果。")
                        }
                        let alternate = try await ask(.reconcile, scene: scene, world: world, repair: issue)
                        issue = nil
                        do {
                            reviewed = try choices.read(alternate, in: scene) { issue = $0 }
                        } catch let retry as DiveError where retry == AgentRecord.invalid {
                            throw DiveError(issue?.help ?? "再次核对仍无法从表格唯一确定所需项目。请检查空值、名称或并列结果。")
                        }
                    }
                } else {
                    let changes = effects.isEmpty ? changedBeforeCorrection : nil
                    if StateGoals.usesRanking(reply), groupSource != nil || measures(scene) == nil {
                        throw AgentRecord.invalid
                    }
                    do {
                        reviewed = try StateGoals(reply, scene: scene, changes: changes)
                    } catch let error as DiveError where error == AgentRecord.invalid && StateGoals.usesRanking(reply) {
                        // Keep the concurrent plan private. A syntax repair may
                        // not silently become a label vote or alter the scene.
                        let repaired = try await ask(.criteria, scene: scene, world: world, repairRanking: true)
                        guard StateGoals.usesRanking(repaired),
                            let resolved = try? StateGoals(repaired, scene: scene, changes: changes)
                        else { throw DiveError("未能核实排序规则。请说明比较的列、范围和数量。") }
                        reviewed = resolved
                    }
                }
            }
            if reviewChoice && reviewed == nil {
                let reply: String
                if let prepared = try await choiceRead {
                    reply = prepared
                } else {
                    reply = try await ask(.reselect, scene: scene, world: world)
                }
                selection = try SelectionReview(reply, in: scene)
            }
            // Publish reviews together. A fast reviewer must never become
            // part of the planner input while its sibling is starting up.
            raw = try await proposal
            if reviewGroup {
                criteria = reviewed
                reviewedTable = referenceText == nil && reviewed != nil ? groupSource?.lines : nil
                reviewedInitialGroup = true
                reviewedScene = scene
            }
            if reviewChoice && reviewed == nil { replacement = (scene, selection) }
        } else if overlapReview, !needsReview, formReview == nil, replacement == nil, criteria == nil,
            !effects.isEmpty || referenceText != nil,
            FormReview.applies(scene: scene, pages: viewNotes.prior(to: scene), hasReference: referenceText != nil)
        {
            async let proposal = ask(.plan, scene: scene, world: world)
            let read = try await ask(.derive, scene: scene, world: world)
            let interpretation = try FormReview(read, scene: scene, reference: referenceText)
            raw = try await proposal
            formReview = (scene, interpretation)
        } else if needsReview {
            // Overlap latency, never authority. A finished or uncertain goal
            // cancels the speculative request before any proposal can escape.
            async let speculative = ask(.plan, scene: scene, world: world)
            let result = try await evaluate(scene: scene, world: world)
            needsReview = false
            checked = (scene, result)
            if result.status != .more { return Intent(.done) }
            raw = try await speculative
        } else {
            raw = try await ask(.plan, scene: scene, world: world)
        }
        // A verifier, navigation or choice review may have occupied the
        // concurrent read above. Never let that scheduling choice skip the
        // independent check for a selected source on a freshly visible form.
        if let referenceText, formReview == nil,
            FormReview.applies(scene: scene, pages: [], hasReference: true)
        {
            let read = try await ask(.derive, scene: scene, world: world)
            formReview = (scene, try FormReview(read, scene: scene, reference: referenceText))
        }
        if AgentRecord.isControlPlan(raw) {
            var prepared = try ControlPlan(raw, scene: scene)
            if referenceText?.numericTable == true, prepared.writesFields,
                formReview?.review == nil || prepared.proposedFields == nil
            {
                throw DiveError("引用表格的目标字段无法独立核对，尚未写入。请使用有明确名称的空白字段。")
            }
            if var independent = formReview?.review {
                if independent.disputes(prepared) {
                    // A disagreement may originate on either side. A blind
                    // reader gets no draft, actions, or permission to edit.
                    guard !rereadRequested else { throw DiveError("已重读一次，字段仍未确认，未写入。") }
                    rereadRequested = true
                    onProgress?("两份记录不一致，正在单独重读原始文字")
                    let raw = try await ask(.reread, scene: scene, world: world)
                    let review = try? FormReview(raw, scene: scene, allowEmptyNonEdits: true, reference: referenceText)
                    independent = try independent.reviewed(review, against: prepared)
                    formReview = (scene, independent)
                }
                try independent.check(prepared)
                if prepared.proposedFields != nil {
                    prepared.requireUnchangedSource(in: scene)
                    readingFields = true
                }
            }
            if let goals = criteria, !reconciledGroup, effects.count == groupStart, !prepared.outcomes.isEmpty,
                prepared.outcomes != goals.desired
            {
                // A review can be the wrong one. A third, differently framed
                // read sees neither candidate and has no action authority.
                let names = goals.desired.keys.filter { prepared.outcomes[$0] != goals.desired[$0] }.sorted()
                // If the tie-breaker fails (including a broken stream),
                // never feed either disputed answer into a new planner.
                // That would manufacture agreement with an unverified draft.
                criteria = nil
                reviewedInitialGroup = false
                let readRule = goals.ranked && effects.isEmpty && groupSource == nil
                let reply = try await ask(
                    .reconcile, scene: scene, world: world,
                    proposal: readRule ? nil : try HTTPPlanner.json(names))
                do {
                    let table = ReferenceChoices(groupSource, in: scene)
                    let resolved: StateGoals
                    if readRule {
                        // Two independent readings of a rule can inform a
                        // new plan. Neither authorizes this disputed one.
                        try goals.confirmRanking(reply)
                        resolved = goals
                    } else if let table, table.usesQuery {
                        // Do not allow a vote on a single name to override
                        // a computed query. Recompute the entire set first.
                        resolved = try table.read(reply, in: scene)
                    } else {
                        resolved = try goals.resolving(names, against: prepared.outcomes, reply: reply, in: scene)
                    }
                    if table != nil
                        && (resolved.desired != goals.desired || resolved.first != goals.first
                            || resolved.destination != goals.destination)
                    {
                        throw DiveError("表格单元格与独立复核不一致，未执行。请确认哪些行对应所需的选项。")
                    }
                    criteria = resolved
                } catch let error as DiveError where error == AgentRecord.invalid {
                    throw DiveError("复核没有覆盖所有分歧项，未执行。请说明要修改哪些选项。")
                }
                reviewedInitialGroup = true
                reconciledGroup = true
            }
            if let goals = criteria, let label = prepared.destination, label != goals.destination,
                prepared.outcomes == goals.desired
            {
                // Missing or conflicting last button. Ask about the user's
                // requested destination independently before allowing a plan.
                let answer = try await ask(.destination, scene: scene, world: world)
                criteria = try goals.confirmingButton(label, scene: scene, reply: answer)
            }
            try criteria?.check(prepared)
            if let submission = prepared.submission {
                // Accept an exact independent full-table review only on its
                // original observation. Revised or partial matches fall back
                // to a separate preflight, including all text submissions.
                let covered =
                    effects.count == groupStart && failures == 0 && rejected.isEmpty
                    && reviewedScene?.sameEvidence(as: scene) == true
                    && criteria?.reviewedSubmission(prepared) == true
                if !covered { try await preflight(submission, scene: scene, world: world) }
            }
            if prepared.final {
                for (name, value) in prepared.outcomes {
                    if let prior = outcomes[name], prior != value { throw AgentRecord.invalid }
                }
                outcomes.merge(prepared.outcomes) { prior, _ in prior }
            }
            group = prepared.group
            controls = prepared
            plan = prepared.summary
            return try nextControl(scene: scene)
        }
        let proposal = try TaskProposal(raw, scene: scene)
        if formReview?.review != nil || referenceText?.numericTable == true {
            let step = proposal.action
            let item = step.targeted ? try? scene.resolve(step.value, for: step.op) : nil
            if [.type, .focus, .key].contains(step.op) || (step.op == .click && item?.kind == .field)
                || (formReview?.review != nil && Policy.mayCommit(step, target: item))
            {
                throw Revision(reason: "有待交叉核对的空字段。请使用 fill 明确列出每个字段和原文，不得跳过核对或直接提交。")
            }
        }
        if let prior = lastClick, proposal.action.op == .click,
            let node = try? scene.resolve(proposal.action.value, for: .click),
            node.kind == prior.kind, node.label == prior.label,
            (node.kind == .toggle && !node.state.isEmpty && node.state != prior.state)
                || node.indicatesSelection
                || (node.kind == .button && node.id != prior.id && effects.last?.verified == false
                    && (!node.graphic || node.frame == prior.frame) && !ViewProgress.navigates(node)
                    && priorClicks.last?.distinct(node, now: scene.nodes) != true)
        {
            onProgress?("刚刚已切换，先核对目标")
            return Intent(.done)
        }
        let target = proposal.action.targeted ? try? scene.resolve(proposal.action.value, for: proposal.action.op) : nil
        // An abstention carries no positive evidence for a changed choice.
        // Inspect the concrete candidate before touching the previous draft.
        let needsSpecificReview =
            replacement != nil && replacement?.review == nil
            && proposal.action.op == .click && target?.kind == .button
        let committing = Policy.mayCommit(proposal.action, target: target)
        areaChecked = nil
        if let target, target.visualArea, proposal.action.op == .click {
            guard model.needsImage, !scene.truncated, !scene.captureResumed, scene.image?.isEmpty == false,
                proposal.action.value == "#\(target.id)"
            else { throw AgentRecord.invalid }
            onProgress?("正在独立核对画面区域")
            guard areaHistory.permits(target, in: scene.bounds) else { throw DiveError("已在这个位置操作过，未重复点击。") }
            let response: String
            if let read = try await visualRead {
                response = read
            } else {
                response = try await ask(.areaReview, scene: scene, world: world)
            }
            guard try AreaReview(response, in: scene).confirms(target) else {
                throw DiveError("两次判断未能一致确认这个图形，已停止。")
            }
            areaChecked = (scene, target)
        } else if needsSpecificReview || committing {
            var proposed = [
                "op": proposal.action.op.rawValue, "value": proposal.action.value, "name": target?.label ?? "",
            ]
            // The interpreter must judge this one draft change. A future
            // submit needs a fresh preflight and a separate human decision.
            if needsSpecificReview && !committing { proposed["phase"] = "intermediateSelection" }
            let candidate = try HTTPPlanner.json(proposed)
            // Compare the complete proposal, including id and phase. Treat
            // errors and negative reviews like ordinary preflight failures.
            let prepared = candidate == early ? try await earlyReply : nil
            try await preflight(candidate, scene: scene, world: world, prepared: prepared)
        }
        if let list = proposal.plan, !list.isEmpty { plan = list }
        checkAfterAction = proposal.checkAfter && proposal.action.changesUI
        lastExpected = proposal.expect
        if !proposal.expect.isEmpty { onProgress?(proposal.expect) }
        return proposal.action
    }

    func check(scene: Scene, world: Surface) async throws -> TaskVerdict {
        try checkSource(scene)
        if let restoration {
            let result = try restoration.check(scene, desired: outcomes, effects: effects)
            verdict = result
            return result
        }
        if let checked {
            self.checked = nil
            guard checked.scene.sameEvidence(as: scene) else { throw Stale() }
            return checked.result
        }
        // If the final network read fails, retry the read-only check, never
        // ask the planner for another action until the check has completed.
        pendingCheck = true
        do {
            let result = try await evaluate(scene: scene, world: world)
            pendingCheck = false
            needsReview = false
            return result
        } catch let issue as Revision {
            // A semantic mismatch is actionable, unlike a truncated response.
            // A pending submission still blocks new input in next/validate.
            pendingCheck = pendingCommit
            needsReview = false
            throw issue
        }
    }

    private func directResult(in scene: Scene) -> TaskVerdict? {
        guard resuming == nil, finalStepReadBack, !pendingCommit, incomplete == nil, replans == 0, groupStart == 0,
            failures == 0, lastReview == 1, controls == nil, rejected.isEmpty
        else { return nil }
        if let speechSelection, let before = referenceScene, criteria == nil {
            return Readback.selection(speechSelection.name).verdict(
                before: before, after: scene, effects: effects, goal: goal)
        }
        if let criteria, !reconciledGroup, let before = reviewedScene, speechSelection == nil {
            if criteria.destination != nil {
                guard outcomes == criteria.desired, !clippedBeforeDispatch, dispatchBounds == scene.bounds else {
                    return nil
                }
                return criteria.filteredResult(
                    reviewed: before, before: beforeDispatch, after: scene, effects: effects, goal: goal)
            }
            // A final click has an explicit target and "to" state, just
            // like a singleton set. The independent reader must have
            // specified the entire window's switch group before dispatch.
            // Never infer completion from a receipt or one matching bit.
            if outcomes != criteria.desired {
                guard outcomes.isEmpty, effects.count == 1, plan.count <= 1,
                    referenceText == nil, reviewedTable == nil, criteria.shown == nil,
                    !clippedBeforeDispatch, dispatchBounds == before.bounds, before.nodes == beforeDispatch,
                    let target = lastClick, target.kind == .toggle,
                    !Policy.mayCommit(Intent(.click, "#\(target.id)"), target: target),
                    criteria.coversOnly(target)
                else { return nil }
            }
            return Readback.switches(criteria.desired).verdict(
                before: before, after: scene, effects: effects, goal: goal)
        }
        return nil
    }

    private func evaluate(scene: Scene, world: Surface) async throws -> TaskVerdict {
        guard lastReview < 3 else { throw DiveError("多次核对仍缺少证据，已暂停") }
        lastReview += 1
        let timer = Stopwatch()
        defer { reviewMS += timer.ms }
        let hidden = HiddenState.filtered(from: beforeDispatch, by: lastClick, now: scene)
        let result: TaskVerdict
        if let direct = directResult(in: scene) {
            onProgress?("按独立目标逐项核对了当前控件")
            result = direct
        } else {
            let reply = try await ask(.verify, scene: scene, world: world)
            result = try TaskVerdict(reply, scene: scene, effects: effects, hidden: hidden)
        }
        let evidence = ReviewEvidence(scene: scene, actionCount: effects.count)
        if result.status == .more {
            incomplete = evidence
            // Every permissible action is already accounted for. A contrary
            // verifier cannot authorize reversing a previously reviewed
            // switch. Preserve its veto without retrying an impossible edit.
            if !pendingCommit, let criteria, !effects.isEmpty,
                (try? criteria.confirm(scene: scene, effects: effects, hidden: hidden)) != nil
            {
                let pause = TaskVerdict(unresolved: "已核对的选项与最终复核有分歧，未继续更改。请检查结果。")
                verdict = pause
                return pause
            }
        }
        if result.status == .met {
            guard incomplete != evidence else {
                throw DiveError("同一状态的两次核对相互矛盾，尚未证实完成。")
            }
            try resuming?.confirm(in: scene, proof: result.proof)
            try speechSelection?.confirm(in: scene, proof: result.proof)
            if let criteria {
                if pendingCommit {
                    try criteria.confirmSubmission(before: beforeDispatch, scene: scene, effects: effects)
                } else {
                    try criteria.confirm(scene: scene, effects: effects, hidden: hidden)
                }
            }
            if pendingCommit || (lastClick?.kind == .button && effects.last?.verified == false) {
                let newStatement = scene.nodes.contains { node in
                    node.kind == .label && result.proof.contains(TaskVerdict.key(node))
                        && !beforeDispatch.contains { $0.kind == node.kind && $0.label == node.label }
                }
                if pendingCommit && !newStatement {
                    throw DiveError("看不到新的结果回执，请手动核对，未重复提交")
                }
                if !newStatement, let lastClick {
                    let selected = scene.nodes.filter { $0.kind == lastClick.kind && $0.label == lastClick.label }
                    guard selected.count == 1, let current = selected.first, current.indicatesSelection,
                        !lastClick.indicatesSelection, result.proof.contains(TaskVerdict.key(current))
                    else {
                        incomplete = evidence
                        throw Revision(reason: "仅有重绘或菜单展开，未核实选择。请检查新选项和子菜单；不要重复刚才的点击。")
                    }
                }
            }
            for node in scene.nodes where node.kind == .toggle {
                if let expected = outcomes[node.label], node.state != expected {
                    throw DiveError("目标状态与当前开关不一致，无法确认完成")
                }
            }
        }
        verdict = result
        return result
    }
}
