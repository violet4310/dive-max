import Foundation

/// A second, action-free interpretation of a finite set of switches. It
/// can veto a proposed transition, never originate an input. Requiring every
/// row, including unchanged ones, catches omissions that a click log hides.
struct StateGoals {
    private(set) var desired: [String: String]
    let first: String?
    private(set) var destination: String?
    private let initial: [String: String]
    private var reviewedButton: String?
    private var totalOn: Int?
    private var ranking: String?
    private var layout: VisibleOrder?
    var ranked: Bool { ranking != nil }

    private static let ruleKeys: Set<String> = [
        "field", "order", "base", "count", "positions", "offsets", "subtract", "where",
    ]

    func confirmRanking(_ raw: String) throws {
        // Two different sorting rules may agree on today's rows by
        // coincidence. Require identical semantics, not merely a winner.
        guard let ranking, var rule = try? AgentRecord.object(raw, required: ["scope"], optional: Self.ruleKeys),
            rule.removeValue(forKey: "scope") as? String == "rank", try HTTPPlanner.json(rule) == ranking
        else { throw DiveError("两次读取的排序规则不一致，未执行。请确认范围、方向和数量。") }
    }

    // Only a reader that explicitly identified a filter may specify this.
    // A button title alone cannot tell us what should remain visible.
    private(set) var shown: String?

    static func candidates(in scene: Scene) -> [Node]? {
        guard !scene.truncated, scene.nodes.count <= 90 else { return nil }
        let group = scene.nodes.filter { $0.kind == .toggle }
        guard (2...16).contains(group.count),
            group.allSatisfy({
                !$0.anonymous && $0.help != "exclusive" && ["on", "off"].contains($0.state)
                    && !Policy.sensitive($0.label) && !$0.label.isEmpty
            }),
            Set(group.map { $0.label.folded }).count == group.count
        else { return nil }
        return group
    }

    // Count the complete resulting group, including unchanged members.
    // The extra condition can only veto a proposed set, never fill in a
    // missing member. Invalid counts must not be silently dropped on retry.
    @discardableResult
    static func checkTotal(_ raw: Any?, states: [String: String]) throws -> Int? {
        guard let raw else { return nil }
        guard let value = raw as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
            let count = Int(value.stringValue), !states.isEmpty,
            states.values.allSatisfy({ ["on", "off"].contains($0) }),
            states.values.filter({ $0 == "on" }).count == count
        else { throw DiveError("勾选总数与逐项结果不一致，已暂停。请核对目标数量。") }
        return count
    }

    static func usesRanking(_ raw: String) -> Bool {
        let record = try? AgentRecord.object(
            raw, required: ["scope"], optional: ruleKeys.union(["after", "shown", "totalOn"]))
        return record?["scope"] as? String == "rank"
    }

    init?(_ raw: String, scene: Scene, changes: [String: String]? = nil) throws {
        let obj = try AgentRecord.object(
            raw, required: ["scope"],
            optional: Self.ruleKeys.union(["states", "first", "after", "consent", "shown", "totalOn"]))
        if obj["scope"] as? String == "other", obj.count == 1 { return nil }
        guard let nodes = Self.candidates(in: scene) else { throw AgentRecord.invalid }
        let states: [String: String]
        if obj["scope"] as? String == "rank" {
            guard obj["states"] == nil, obj["first"] == nil, obj["consent"] == nil, !scene.captureResumed,
                Set(scene.nodes.map(\.id)).count == scene.nodes.count,
                let order = MeasuredOrder(nodes, changes: changes)
            else { throw AgentRecord.invalid }
            let rule = obj.filter { Self.ruleKeys.contains($0.key) }
            let visual = rule["offsets"] == nil ? nil : VisibleOrder(scene)
            states = try order.targets(rule, layout: visual)
            layout = visual
            ranking = try HTTPPlanner.json(rule)
        } else {
            guard obj["scope"] as? String == "group", Self.ruleKeys.isDisjoint(with: obj.keys),
                let values = obj["states"] as? [String: String], values.count == nodes.count
            else {
                throw AgentRecord.invalid
            }
            states = values
        }
        var targets = [String: String]()
        for node in nodes {
            guard let value = states["#\(node.id)"], ["on", "off", "keep"].contains(value) else {
                throw AgentRecord.invalid
            }
            targets[node.label] = value == "keep" ? node.state : value
        }
        func reference(_ key: String, _ role: Node.Kind) throws -> Node? {
            guard let raw = obj[key] else { return nil }
            guard let id = raw as? String else { throw AgentRecord.invalid }
            if id.isEmpty { return nil }
            guard let node = scene.nodes.first(where: { "#\($0.id)" == id && $0.kind == role }),
                !Policy.sensitive(node.label),
                scene.nodes.filter({ $0.kind == role && $0.label.folded == node.label.folded }).count == 1
            else { throw AgentRecord.invalid }
            return node
        }
        totalOn = try Self.checkTotal(obj["totalOn"], states: targets)
        desired = targets
        initial = Dictionary(uniqueKeysWithValues: nodes.map { ($0.label, $0.state) })
        first = try reference("first", .toggle).flatMap { targets[$0.label] == $0.state ? nil : $0.label }
        let view = try reference("after", .button)
        destination = view?.label
        if let raw = obj["shown"] {
            guard let state = raw as? String, ["", "on", "off"].contains(state) else { throw AgentRecord.invalid }
            if !state.isEmpty {
                guard let view, !view.anonymous,
                    !Policy.mayCommit(Intent(.click, view.label), target: view)
                else { throw AgentRecord.invalid }
                shown = state
            }
        }
        if let consent = obj["consent"] {
            guard let value = consent as? String, ["explicit", "unknown"].contains(value) else {
                throw AgentRecord.invalid
            }
            // A view interpretation must never confer consent to submit.
            if value == "explicit", shown == nil, let destination { reviewedButton = destination }
        }
    }

    // The current observation is the only source of ids. Never parse
    // numbers in a label as an id, or let a stale binding change a vote.
    static func subjects(_ disputed: [String], in scene: Scene) throws -> [String: String] {
        guard let rows = candidates(in: scene), (2...rows.count).contains(disputed.count),
            Set(disputed).count == disputed.count, Set(scene.nodes.map(\.id)).count == scene.nodes.count
        else { throw AgentRecord.invalid }
        let pairs = rows.filter { disputed.contains($0.label) }.map { ("#\($0.id)", $0.label) }
        guard pairs.count == disputed.count else { throw AgentRecord.invalid }
        return Dictionary(uniqueKeysWithValues: pairs)
    }

    func resolving(_ disputed: [String], against alternative: [String: String], reply: String, in scene: Scene? = nil)
        throws -> Self
    {
        // A decisive result must match an entire independent candidate.
        // Never splice a novel plan together by voting on individual rows.
        let result = try AgentRecord.object(reply, required: [], optional: ["required", "byID"])
        guard result.count == 1 else { throw AgentRecord.invalid }
        let values: [String: String]
        if let pairs = result["byID"] as? [[String]], let scene {
            let mapping = try Self.subjects(disputed, in: scene)
            guard pairs.count == mapping.count else { throw AgentRecord.invalid }
            var votes = [String: String]()
            for pair in pairs {
                guard pair.count == 2, let name = mapping[pair[0]], votes[name] == nil else {
                    throw AgentRecord.invalid
                }
                votes[name] = pair[1]
            }
            values = votes
        } else if disputed.count == 1, let name = disputed.first, let state = result["required"] as? String {
            // The client supplied a single subject. A scalar cannot be
            // applied to a different object or expanded into several votes.
            values = [name: state]
        } else if let states = result["required"] as? [String: String] {
            values = states
        } else {
            throw AgentRecord.invalid
        }
        guard !disputed.isEmpty, disputed.count == values.count, Set(values.keys) == Set(disputed),
            Set(desired.keys) == Set(alternative.keys),
            Set(disputed) == Set(desired.keys.filter { desired[$0] != alternative[$0] })
        else { throw AgentRecord.invalid }
        let resolved = values.map { name, state -> (String, String) in
            guard let now = initial[name] else { return (name, "unclear") }
            switch state {
            case "keep": return (name, now)
            case "invert": return (name, now == "on" ? "off" : "on")
            default: return (name, state)
            }
        }
        let reading = Dictionary(uniqueKeysWithValues: resolved)
        guard reading.values.allSatisfy({ $0 == "on" || $0 == "off" }) else {
            throw DiveError("两次理解有分歧，请说明要保留或改变的项目。")
        }
        var output = self
        output.reviewedButton = nil
        if disputed.allSatisfy({ reading[$0] == alternative[$0] }) {
            // Re-voting on labels must never silently undo the result
            // of a complete, reproducible query.
            guard !ranked else { throw DiveError("拟议选择与数值排序不一致，请确认排序范围和数量。") }
            try Self.checkTotal(totalOn, states: alternative)
            output.desired = alternative
        } else if !disputed.allSatisfy({ reading[$0] == desired[$0] }) {
            throw DiveError("暂时无法确定整组项目的目标状态，未执行。")
        }
        return output
    }

    func confirmingButton(_ button: String, scene: Scene, reply: String) throws -> Self {
        let raw = try AgentRecord.object(reply, required: ["after"])
        guard let id = raw["after"] as? String, let node = try? scene.resolve(id, for: .click),
            id == "#\(node.id)", node.kind == .button, node.label == button,
            !Policy.sensitive(button),
            scene.nodes.filter({ $0.kind == .button && $0.label.folded == button.folded }).count == 1
        else { throw DiveError("尚不能确定最后一步，未点击。") }
        var corrected = self
        corrected.destination = button
        corrected.shown = nil
        corrected.reviewedButton = nil
        return corrected
    }

    /// The independent reviewer can cover the complete change in parallel
    /// with planning. Compare the full proposal locally, never ask a language
    /// model to perform a second diff from a partial list of clicks. This
    /// check carries no user consent: Pilot still asks for the final press.
    func reviewedSubmission(_ plan: ControlPlan) -> Bool {
        guard let button = reviewedButton, button == destination, plan.destination == button,
            plan.submission != nil, plan.outcomes == desired, !desired.isEmpty
        else { return false }
        return true
    }

    /// Reconstruct the only final state implied by the planner's one
    /// explicit toggle. A remaining filter, a second difference or a
    /// mismatched original value makes the ordinary verifier necessary.
    func coversOnly(_ target: Node) -> Bool {
        guard destination == nil, shown == nil, target.kind == .toggle,
            target.state == initial[target.label], ["off", "on"].contains(target.state)
        else { return false }
        var expected = initial
        expected[target.label] = target.state == "on" ? "off" : "on"
        return expected == desired
    }

    func check(_ plan: ControlPlan) throws {
        guard plan.outcomes == desired else {
            throw AgentRun.Revision(reason: "拟议改动与独立核对的逐项最终状态不一致。请重新检查遗漏、例外和保留项。")
        }
        if let last = plan.destination, last != destination {
            throw AgentRun.Revision(reason: "最后的按键与目标不符。")
        }
    }

    /// Recovery cannot reuse an old id. When every required switch has
    /// been read back, point out the remaining agreed goal on the NEW page.
    /// This is a planning hint only. A fresh proposal and approval still apply.
    func remainingButton(in scene: Scene, effects: [TaskEffect]) -> Node? {
        let changed = Set(initial.keys.filter { initial[$0] != desired[$0] })
        guard let destination, let switches = Self.candidates(in: scene), !scene.captureResumed,
            switches.count == desired.count, switches.allSatisfy({ desired[$0.label] == $0.state }),
            // A view can be the only outstanding requirement on entry.
            // Zero receipts prove enough only when zero changes were needed.
            changed.count == effects.count, Set(effects.map(\.target)) == changed,
            effects.allSatisfy({
                $0.operation == Op.click.rawValue && $0.verified && $0.postState != nil
                    && $0.postState == desired[$0.target]
            })
        else { return nil }
        let buttons = scene.nodes.filter { $0.kind == .button && $0.label.folded == destination.folded }
        guard buttons.count == 1, let match = buttons.first, match.label == destination, !match.anonymous,
            !match.indicatesSelection, !Policy.sensitive(match.label),
            !Policy.mayCommit(Intent(.click, destination), target: match)
        else { return nil }
        return match
    }

    func check(_ action: Intent, scene: Scene, effects: [TaskEffect]) throws {
        guard action.changesUI else { return }
        if ranked {
            // Another process can reorder or update a row between approved
            // actions. Check every operand, even rows we will never click.
            guard let rows = Self.candidates(in: scene), !scene.captureResumed,
                rows.count == initial.count,
                rows.allSatisfy({ row in
                    let last = effects.last { $0.target == row.label && $0.postState != nil }
                    guard let origin = initial[row.label] else { return false }
                    return (last?.verified ?? true) && row.state == (last?.postState ?? origin)
                }),
                layout?.stillApplies(in: scene) ?? true
            else { throw DiveError("比较依据或屏幕顺序已变化，已暂停。请重新核对。") }
        }
        guard action.op == .click, let node = try? scene.resolve(action.value, for: .click) else {
            throw AgentRun.Revision(reason: "此目标只需要修改已核对的选项。")
        }
        if node.kind == .toggle {
            if let first, effects.isEmpty, first != node.label {
                throw AgentRun.Revision(reason: "请先执行用户指定的首项。")
            }
            guard let state = desired[node.label], ["on", "off"].contains(node.state), node.state != state else {
                throw AgentRun.Revision(reason: "这一步会改变应保留的状态。请检查当前值。")
            }
        } else {
            guard node.kind == .button, node.label == destination, !node.indicatesSelection,
                Self.candidates(in: scene)?.count == desired.count,
                scene.nodes.filter({ $0.kind == .toggle }).allSatisfy({ desired[$0.label] == $0.state })
            else { throw AgentRun.Revision(reason: "此时切换视图会遮住尚未处理的控件。请先用 set 提交整组目标状态，把视图变更放入 after。") }
        }
    }

    // A form can disappear after submitting. Verify the state that was
    // actually presented immediately before the approved press. No prior
    // checkbox state can substitute for a new acknowledgement after it.
    func observedChanges(beforePress rows: [Node]) -> [[String: String]]? {
        let controls = rows.filter { $0.kind == .toggle }
        guard controls.count == initial.count, Set(controls.map(\.label)) == Set(initial.keys),
            controls.allSatisfy({ ["on", "off"].contains($0.state) && !$0.anonymous })
        else { return nil }
        return controls.map { row in
            ["name": row.label, "whenOpened": initial[row.label] ?? "", "beforePress": row.state]
        }
    }

    func confirmSubmission(before: [Node], scene: Scene, effects: [TaskEffect]) throws {
        guard let destination, let last = effects.last, last.operation == "click", last.target == destination,
            before.contains(where: { $0.kind == .button && $0.label == destination }),
            scene.nodes.filter({ $0.kind == .toggle && desired[$0.label] != nil }).allSatisfy({
                desired[$0.label] == $0.state
            })
        else { throw DiveError("无法核实刚才提交的选项，已暂停") }
        try confirm(scene: Scene(scope: scene.scope, nodes: before), effects: effects, hidden: [])
    }

    func confirm(scene: Scene, effects: [TaskEffect], hidden: [HiddenState]) throws {
        for (label, state) in desired {
            let visible = scene.nodes.filter { $0.kind == .toggle && $0.label == label }
            let observed = visible.isEmpty ? hidden.first { $0.label == label }?.state : visible.first?.state
            let changed = effects.last { $0.target == label && $0.postState != nil }
            guard visible.count <= 1, observed == state,
                initial[label] == state || (changed?.verified == true && changed?.postState == state)
            else { throw DiveError("无法核实所有请求和保留项，已暂停") }
        }
        if let destination {
            let pressed = effects.last?.operation == "click" && effects.last?.target == destination
            let selected = scene.nodes.contains {
                $0.kind == .button && $0.label == destination && $0.indicatesSelection
            }
            guard pressed || selected else { throw AgentRun.Revision(reason: "尚未完成要求的最后一步") }
        }
    }
}

/// Snapshot taken immediately before a selected view hid part of the list.
/// A value now visible always supersedes history. Never use an old id for input.
struct HiddenState {
    let label: String
    let state: String
    let key: String

    static func filtered(from before: [Node], by last: Node?, now scene: Scene) -> [HiddenState] {
        guard let last, last.kind == .button, !scene.truncated,
            !Policy.mayCommit(Intent(.click, last.label), target: last),
            scene.nodes.contains(where: { $0.kind == .button && $0.label == last.label && $0.indicatesSelection })
        else { return [] }
        let prior = before.filter { $0.kind == .toggle }
        let current = scene.nodes.filter { $0.kind == .toggle }
        guard !prior.isEmpty, prior.count <= 24, prior.allSatisfy({ !$0.anonymous }), prior.count > current.count,
            Set(prior.map { $0.label.folded }).count == prior.count,
            current.allSatisfy({ row in prior.contains { $0.label == row.label && $0.state == row.state } })
        else { return [] }
        return prior.enumerated().compactMap { index, row in
            guard ["on", "off"].contains(row.state), !Policy.sensitive(row.label),
                !current.contains(where: { $0.label == row.label })
            else { return nil }
            return HiddenState(label: row.label, state: row.state, key: "H\(index + 1)-\(row.state)")
        }
    }
}

// A filter hides the very evidence we need to verify a list. Check the
// complete group immediately before the click, then demand exact membership
// and an observed, non-submitting view transition. Anything else still goes
// to the normal reviewer, including a new alert or unexplained extra row.
extension StateGoals {
    func filteredResult(reviewed: Scene, before: [Node], after: Scene, effects: [TaskEffect], goal: String)
        -> TaskVerdict?
    {
        guard let shown, ["on", "off"].contains(shown), let destination,
            !reviewed.truncated, !after.truncated, !reviewed.captureResumed, !after.captureResumed,
            reviewed.scope == after.scope, reviewed.bounds == after.bounds, reviewed.inputs == after.inputs,
            let original = Self.candidates(in: reviewed), original.count == initial.count,
            original.allSatisfy({ initial[$0.label] == $0.state }),
            before.count <= 90, after.nodes.count <= 90,
            let last = effects.last, last.target == destination, last.postState == nil,
            effects.allSatisfy({ $0.verified && $0.operation == "click" }),
            Set(effects.map(\.target)).count == effects.count
        else { return nil }
        let changes = Array(effects.dropLast())
        let full = Scene(scope: reviewed.scope, nodes: before)
        guard let target = remainingButton(in: full, effects: changes), target.state.isEmpty,
            let all = Self.candidates(in: full), all.map(\.label) == original.map(\.label),
            let button = after.nodes.first(where: { $0.kind == .button && $0.label == destination }),
            ["selected", "current"].contains(button.state)
        else { return nil }
        let expected = all.filter { $0.state == shown }
        let visible = after.nodes.filter { $0.kind == .toggle }
        let hidden = HiddenState.filtered(from: before, by: target, now: after)
        guard !expected.isEmpty, !hidden.isEmpty, expected.count + hidden.count == all.count,
            visible.map(\.label) == expected.map(\.label),
            visible.allSatisfy({ !$0.anonymous && $0.state == shown && !Policy.sensitive($0.label) })
        else { return nil }

        // Row removal can renumber and reflow the remaining controls. Compare
        // the complete ordered content outside the list, ignoring geometry.
        let prior = before.filter { $0.kind != .toggle }
        let current = after.nodes.filter { $0.kind != .toggle }
        guard prior == reviewed.nodes.filter({ $0.kind != .toggle }),
            prior.count == current.count,
            prior.filter({ $0.kind == .button && $0.indicatesSelection }).count == 1,
            current.filter({ $0.kind == .button && $0.indicatesSelection }).count == 1
        else { return nil }
        for (a, b) in zip(prior, current) {
            guard a.kind == b.kind, a.label == b.label, a.help == b.help,
                a.valueRevision == b.valueRevision && a.sliderRange == b.sliderRange,
                !a.anonymous, !b.anonymous, a.kind != .vision, !Policy.sensitive(a.label),
                a.focused == b.focused || a.kind == .button
            else { return nil }
            if a.state == b.state { continue }
            guard a.kind == .button,
                (a.label == destination && b == button)
                    || (["selected", "current"].contains(a.state) && b.state.isEmpty)
            else { return nil }
        }
        var proof = Set(effects.map(\.key))
        proof.formUnion(visible.map(TaskVerdict.key))
        proof.formUnion(hidden.map(\.key))
        proof.insert(TaskVerdict.key(button))
        let message =
            goal.range(of: #"\p{Han}"#, options: .regularExpression) != nil
            ? "已核对 \(all.count) 项，筛选后显示 \(visible.count) 项"
            : "Checked all \(all.count) items. The requested view shows \(visible.count)."
        return TaskVerdict(readback: message, proof: proof)
    }
}
