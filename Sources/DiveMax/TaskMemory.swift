import Combine
import Foundation

/// Deliberately scoped, ephemeral memory. Don't carry old ids, user-entered
/// field contents, tool arguments, images or unconfirmed plans into new calls.
@MainActor
final class TaskMemory: ObservableObject {
    @Published private(set) var recentSwitches: SwitchReceipt?
    private var switchDeadline: ContinuousClock.Instant?
    private var scope: String?
    private var turns = [(saved: ContinuousClock.Instant, fields: [String: String])]()
    private let retention: Duration
    // Briefly retain headings and visible lines from interrupted navigation.
    // A correction can reuse facts, never a previous id, command or approval.
    private var interrupted: (deadline: ContinuousClock.Instant, notes: ViewNotes)?
    private var pause: (deadline: ContinuousClock.Instant, work: PausedWork)?
    private var spoken: (deadline: ContinuousClock.Instant, references: AnswerMentions)?
    init(retention: Duration = .seconds(600)) { self.retention = retention }
    private var expiry: Task<Void, Never>?
    var count: Int { turns.count }
    private func expire() {
        let now = ContinuousClock.now
        if let switchDeadline, switchDeadline <= now {
            self.switchDeadline = nil
            recentSwitches = nil
        }
        turns.removeAll { $0.saved.duration(to: now) >= retention }
        if let interrupted, interrupted.deadline <= now { self.interrupted = nil }
        if let pause, pause.deadline <= now { self.pause = nil }
        if let spoken, spoken.deadline <= now { self.spoken = nil }
    }
    private func scheduleExpiry() {
        expiry?.cancel()
        let natural = turns.first?.saved.advanced(by: retention)
        let deadlines = [natural, switchDeadline, interrupted?.deadline, spoken?.deadline, pause?.deadline].compactMap {
            $0
        }
        guard let until = deadlines.min() else {
            expiry = nil
            return
        }
        expiry = Task { [weak self] in
            do { try await Task.sleep(until: until, clock: .continuous) } catch { return }
            self?.expire()
            self?.scheduleExpiry()
        }
    }

    nonisolated static func safe(_ text: String) -> String {
        guard !Policy.sensitive(text) else { return "" }
        return text.replacingOccurrences(of: #"#\d+"#, with: "…", options: .regularExpression)
            .replacingOccurrences(of: #"[a-zA-Z0-9_\-+/=]{28,}"#, with: "…", options: .regularExpression)
            .brief(240)
    }

    func snapshot(_ current: String) -> [[String: String]] {
        guard current == scope else { return [] }
        expire()
        return turns.map { $0.fields }
    }

    func recall(_ current: String) -> [[String: String]] {
        if current != scope { clear() }
        scope = current
        expire()
        return turns.map { $0.fields }
    }

    func interruptedViews(for goal: String, in scene: Scene) -> [[String: Any]] {
        guard scope == scene.scope, !scene.truncated, ModelIntent.refersToPriorWork(goal) else { return [] }
        expire()
        guard let interrupted else { return [] }
        return Array(interrupted.notes.prior(to: scene).suffix(3))
    }

    func heardAnswer(_ references: AnswerMentions?, scope: String) {
        _ = recall(scope)
        discardSwitches()
        pause = nil
        spoken = references.map { (ContinuousClock.now.advanced(by: min(.seconds(30), retention)), $0) }
        scheduleExpiry()
    }

    func mentions(for goal: String, in scene: Scene) -> [String] {
        guard scope == scene.scope, ModelIntent.dependsOnContext(goal) else { return [] }
        expire()
        return spoken?.references.visible(in: scene) ?? []
    }

    func answerChoice(for goal: String, in scene: Scene) -> String? {
        guard scope == scene.scope, ModelIntent.dependsOnContext(goal), !ModelIntent.refersToSpeechStart(goal),
            !scene.captureResumed, !scene.truncated,
            scene.nodes.filter({ $0.kind == .button && $0.state == "selected" }).count == 1
        else { return nil }
        expire()
        return spoken?.references.soleAnswer(in: scene)
    }

    func switchChanges(for goal: String, in scene: Scene) -> [String: String]? {
        guard scope == scene.scope, ModelIntent.refersToPriorWork(goal) else { return nil }
        expire()
        if let pause { return pause.work.switchChanges(in: scene) }
        return recentSwitches?.matches(scene) == true ? recentSwitches?.changed : nil
    }

    func restorable(in scene: Scene) throws -> SwitchReceipt {
        expire()
        guard scope == scene.scope, let recentSwitches, recentSwitches.matches(scene) else {
            throw DiveError("没有可以安全还原的上一组开关。请检查窗口或重新指定要修改的项目。")
        }
        return recentSwitches
    }

    func checkTime(_ receipt: SwitchReceipt) throws {
        expire()
        guard recentSwitches == receipt else { throw DiveError("本次还原已过期，请检查当前状态。") }
    }

    func discardSwitches() {
        guard recentSwitches != nil else { return }
        recentSwitches = nil
        switchDeadline = nil
        scheduleExpiry()
    }

    func discardPause() {
        guard pause != nil else { return }
        pause = nil
        scheduleExpiry()
    }

    func takePause(in scene: Scene) throws -> PausedWork {
        expire()
        defer { discardPause() }
        guard scope == scene.scope, let pause else {
            throw DiveError("没有可核实的暂停任务。请在当前窗口重新说明目标。")
        }
        _ = try pause.work.current(in: scene)
        return pause.work
    }

    func discardInterruptedViews() {
        discardSwitches()
        interrupted = nil
        pause = nil
        spoken = nil
        scheduleExpiry()
    }

    func save(
        scope: String, goal: String, result: String, effects: [TaskEffect], interruptedViews: ViewNotes? = nil,
        interruptedGoal: Bool = false, switches: SwitchReceipt? = nil
    ) {
        guard self.scope == scope, !Policy.sensitive(goal) else { return }
        let progress = effects.suffix(6).filter(\.verified).map {
            [$0.operation, $0.target, $0.effect].joined(separator: " ")
        }.joined(separator: " · ")
        // Do not keep dictated text or a typed payload inside a future prompt.
        let request = effects.contains { $0.operation == Op.type.rawValue } ? "文本编辑" : Self.safe(goal)
        expire()
        var fields = ["request": request, "status": Self.safe(result), "confirmed": Self.safe(progress)]
        // Keep only observed effects in ordinary history. A cancelled goal
        // may be recovered only through the explicit, revalidated resume path.
        if interruptedGoal || interruptedViews != nil { fields.removeValue(forKey: "request") }
        if let last = effects.last, last.verified, last.postState != nil {
            fields["lastTarget"] = Self.safe(last.target)
            fields["lastState"] = last.postState
        }
        let now = ContinuousClock.now
        recentSwitches = interruptedGoal ? nil : switches
        switchDeadline = recentSwitches == nil ? nil : now.advanced(by: min(.seconds(30), retention))
        interrupted = nil
        pause = nil
        spoken = nil
        if interruptedViews != nil, let work = PausedWork(goal: goal, effects: effects) {
            pause = (now.advanced(by: min(.seconds(30), retention)), work)
        }
        if let notes = interruptedViews, !effects.isEmpty,
            effects.allSatisfy({ $0.operation == Op.click.rawValue && $0.verified && $0.postState == nil })
        {
            interrupted = (now.advanced(by: min(.seconds(30), retention)), notes)
            if let name = effects.last?.target, !name.isEmpty { fields["lastButton"] = Self.safe(name) }
        }
        turns.append((now, fields))
        if turns.count > 5 { turns.removeFirst() }
        scheduleExpiry()
    }

    func recordClick(_ node: Node, in scope: String, receipt: String) {
        guard !node.anonymous, !Policy.sensitive(node.label), node.kind == .toggle || node.kind == .button else {
            return
        }
        _ = recall(scope)
        let state =
            node.kind == .toggle && ["on", "off"].contains(node.state) ? (node.state == "on" ? "off" : "on") : nil
        let step = TaskEffect(
            id: 1, operation: Op.click.rawValue, target: Self.safe(node.label), effect: Self.safe(receipt),
            verified: true, postState: state)
        save(scope: scope, goal: "点击控件", result: "已核对", effects: [step])
    }

    func clear() {
        expiry?.cancel()
        expiry = nil
        scope = nil
        switchDeadline = nil
        recentSwitches = nil
        interrupted = nil
        pause = nil
        spoken = nil
        turns.removeAll()
    }
}
