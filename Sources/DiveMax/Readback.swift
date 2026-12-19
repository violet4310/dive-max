import Foundation

/// Two independent interpretations can sometimes specify a complete,
/// finite postcondition before input. The executor can then check it on
/// the fresh UI without asking a third model what "selected" means.
/// Any ambiguity falls back to the ordinary independent verification.
enum Readback {
    case selection(String)
    case switches([String: String])

    func verdict(before: Scene, after: Scene, effects: [TaskEffect], goal: String) -> TaskVerdict? {
        guard !before.truncated, !after.truncated, !before.captureResumed, !after.captureResumed,
            before.nodes.count == after.nodes.count, !before.nodes.isEmpty, before.nodes.count <= 90,
            before.scope == after.scope, before.bounds == after.bounds, before.inputs == after.inputs,
            Set(before.nodes.map(\.id)).count == before.nodes.count,
            (1...8).contains(effects.count),
            effects.allSatisfy({ $0.verified && $0.operation == "click" }),
            Set(effects.map(\.target)).count == effects.count
        else { return nil }
        var changes = [(Node, Node)]()
        for (old, new) in zip(before.nodes, after.nodes) {
            // A changed warning, a different field, a new menu, a reorder
            // or an unnamed graphic requires the full verifier.
            guard !old.anonymous, old.kind != .vision, !Policy.sensitive(old.label) else { return nil }
            guard old != new else { continue }
            var expected = old
            expected.state = new.state
            guard old.state != new.state, expected == new else { return nil }
            changes.append((old, new))
        }
        var proof = Set(effects.map(\.key))
        let chinese = goal.range(of: #"\p{Han}"#, options: .regularExpression) != nil
        let summary: String
        switch self {
        case .selection(let name):
            // Restrict to an exact one-for-one, native selected-state
            // transition. Neither a current page nor a highlighted pixel
            // proves which option a remote operation saved.
            guard changes.count == 2, effects.count == 1, effects[0].target == name,
                effects[0].postState == nil, TaskMemory.safe(name) == name, !name.isEmpty,
                let target = changes.first(where: { $0.0.label == name }),
                let source = changes.first(where: { $0.0.label != name }),
                target.0.kind == .button, source.0.kind == .button,
                target.0.state.isEmpty, target.1.state == "selected",
                source.0.state == "selected", source.1.state.isEmpty,
                after.nodes.filter({ $0.kind == .button && $0.indicatesSelection }).count == 1,
                !Policy.mayCommit(Intent(.click, name), target: target.0),
                SpeechSelection.matched([name], in: after) == [name]
            else { return nil }
            proof.insert(TaskVerdict.key(target.1))
            summary = chinese ? "已选中「\(name)」，其他可见设置未变" : "Selected \(name). Other visible settings are unchanged."
        case .switches(let desired):
            guard let controls = StateGoals.candidates(in: after), controls.count == desired.count,
                controls.allSatisfy({ desired[$0.label] == $0.state }),
                changes.count == effects.count,
                changes.allSatisfy({ old, new in
                    new.confirmsToggle(from: old)
                        && effects.contains(where: { $0.target == new.label && $0.postState == new.state })
                })
            else { return nil }
            proof.formUnion(controls.map(TaskVerdict.key))
            summary =
                chinese
                ? "已更改 \(changes.count) 项，核对了全部 \(controls.count) 个开关"
                : "Changed \(changes.count) and checked all \(controls.count) switches."
        }
        return TaskVerdict(readback: summary, proof: proof)
    }
}
