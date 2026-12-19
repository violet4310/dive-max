import Foundation

/// Evidence for a short-lived correction. This is never an old plan,
/// element handle or authorization. Only verifiably reversed two-state
/// controls are eligible. A new action always needs fresh UI evidence.
struct SwitchReceipt: Equatable {
    // Repeating identical changes must not revive an expired approval.
    private let id = UUID()
    struct Origin {
        fileprivate let signature: Int
        fileprivate let initial: [String: String]
        init?(_ scene: Scene) {
            guard !scene.captureResumed, let rows = StateGoals.candidates(in: scene) else { return nil }
            signature = SwitchReceipt.signature(scene)
            initial = Dictionary(uniqueKeysWithValues: rows.map { ($0.label, $0.state) })
        }
    }
    let changed: [String: String]
    private let layout: Int
    private let scope: String

    private static func signature(_ scene: Scene) -> Int {
        // A second page in the same window may have identical switches.
        // Include nearby visible controls but keep no copy of their text.
        var stamp = Hasher()
        stamp.combine(scene.scope)
        stamp.combine(scene.bounds?.minX)
        stamp.combine(scene.bounds?.minY)
        stamp.combine(scene.bounds?.width)
        stamp.combine(scene.bounds?.height)
        for item in scene.nodes {
            stamp.combine(item.kind)
            stamp.combine(item.label)
            stamp.combine(item.frame.minX)
            stamp.combine(item.frame.minY)
            stamp.combine(item.frame.width)
            stamp.combine(item.frame.height)
            stamp.combine(item.help)
            if item.kind != .toggle { stamp.combine(item.state) }
        }
        return stamp.finalize()
    }

    init?(from start: Origin, scene: Scene, effects: [TaskEffect]) {
        guard start.signature == Self.signature(scene), !scene.captureResumed,
            let controls = StateGoals.candidates(in: scene),
            (1...8).contains(effects.count)
        else { return nil }
        var values = [String: String]()
        for effect in effects {
            guard effect.verified, effect.operation == Op.click.rawValue,
                let observed = effect.postState,
                let item = controls.first(where: { $0.label == effect.target }), item.state == observed,
                values[item.label] == nil, !item.label.contains("…"), item.label == TaskMemory.safe(item.label),
                !Policy.mayCommit(Intent(.click, item.label), target: item),
                Policy.review(Intent(.click, item.label), target: item, viaModel: false, sandbox: false) == .allow
            else { return nil }
            values[item.label] = observed
        }
        // A linked or manually changed neighbour makes this a different
        // transition from the one we observed through native receipts.
        guard
            controls.allSatisfy({ row in
                guard let old = start.initial[row.label] else { return false }
                return (values[row.label] != nil) == (old != row.state)
            })
        else { return nil }
        changed = values
        layout = Self.signature(scene)
        scope = scene.scope
    }

    var details: [String] {
        changed.keys.sorted().map { (changed[$0] == "on" ? "关 → 开   " : "开 → 关   ") + $0 }
    }

    func matches(_ scene: Scene) -> Bool {
        guard scope == scene.scope, !scene.captureResumed, Self.signature(scene) == layout,
            let rows = StateGoals.candidates(in: scene)
        else { return false }
        return changed.allSatisfy { name, state in
            rows.contains { $0.label == name && $0.state == state }
        }
    }

    /// Build exactly the inverse of confirmed transitions. Preserve even
    /// a manually changed *unrelated* switch as it is in this fresh scene.
    func inverse(in scene: Scene) throws -> ControlPlan {
        guard matches(scene) else { throw DiveError("窗口内容或上次更改的开关已经变化，请重新说明目标。") }
        let triples = scene.nodes.compactMap { node -> [String]? in
            guard node.kind == .toggle, let state = changed[node.label] else { return nil }
            return ["#\(node.id)", node.label, state == "on" ? "off" : "on"]
        }
        let raw = try HTTPPlanner.json(["op": "set", "states": triples, "checkAfter": true] as [String: Any])
        var plan = try ControlPlan(raw, scene: scene)
        plan.requireUnchangedSource(in: scene)
        return plan
    }

    func check(_ scene: Scene, desired: [String: String], effects: [TaskEffect]) throws -> TaskVerdict {
        guard scene.scope == scope, Self.signature(scene) == layout, !scene.captureResumed,
            let rows = StateGoals.candidates(in: scene),
            rows.count == desired.count, rows.allSatisfy({ desired[$0.label] == $0.state }),
            effects.count == changed.count, Set(effects.map(\.target)) == Set(changed.keys),
            effects.allSatisfy({
                $0.verified && $0.operation == Op.click.rawValue && $0.postState != nil
                    && $0.postState == desired[$0.target] && $0.postState != changed[$0.target]
            })
        else { throw DiveError("还原尚未完整核实，请检查当前开关。") }
        let proof = Set(rows.map(TaskVerdict.key) + effects.map(\.key))
        return TaskVerdict(readback: "已还原 \(changed.count) 项，并核对全部 \(rows.count) 个开关", proof: proof)
    }
}
