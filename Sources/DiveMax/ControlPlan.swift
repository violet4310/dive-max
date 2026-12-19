import Foundation

/// Compile a declarative change to independent switches or empty fields. The model can
/// describe a desired state once. Only Pilot can issue, authorize and verify
/// one action at a time. A new view, ambiguous name or side effect invalidates
/// the remainder instead of letting stale ids cross a redraw.
struct ControlPlan {
    private struct Entry {
        let node: Node
        let desired: String
    }
    private let kind: Node.Kind
    private var remaining: [Entry]
    private var expected: [Node]
    private let scope: String
    private let bounds: CGRect?
    private var after: Node?
    // No confirmation is transferable to another plan, even if the model
    // emits the same labels after a manual edit or a correction.
    struct Group {
        let id = UUID()
        let switches: [Node]
        var details: String {
            switches.map { ($0.state == "on" ? "关闭  " : "开启  ") + $0.label }.joined(separator: "\n")
        }
        func contains(_ node: Node) -> Bool {
            switches.contains {
                $0.label == node.label && $0.frame == node.frame && $0.kind == node.kind && $0.state == node.state
            }
        }
    }
    let group: Group?
    let outcomes: [String: String]
    let final: Bool
    let summary: [String]
    let submission: String?
    private var reviewedContext: [Node]?

    mutating func requireUnchangedSource(in scene: Scene) {
        reviewedContext = scene.nodes.filter { $0.kind != kind }
    }
    var destination: String? { after?.label }
    var writesFields: Bool { kind == .field }

    // Use only during initial review. Equal names cannot be safely merged.
    var proposedFields: [String: String]? {
        guard kind == .field, Set(remaining.map { $0.node.label.folded }).count == remaining.count else { return nil }
        return Dictionary(uniqueKeysWithValues: remaining.map { ($0.node.label, $0.desired) })
    }

    /// Positional triples remove repeated JSON property names from the
    /// stream. Expand them before binding so ids, exact labels, enumerated
    /// states, duplicate checks and consent are identical in both formats.
    private static func entries(_ raw: Any?, field: Bool) -> [[String: String]]? {
        if let rows = raw as? [[String: String]] { return rows }
        guard !field, let rows = raw as? [[String]], (1...8).contains(rows.count),
            rows.allSatisfy({ $0.count == 3 })
        else { return nil }
        return rows.map { ["id": $0[0], "name": $0[1], "to": $0[2]] }
    }

    init(_ raw: String, scene: Scene) throws {
        let object = try AgentRecord.object(
            raw, required: ["op"], optional: ["states", "fields", "after", "checkAfter", "plan", "expect", "totalOn"])
        let isFill = object["op"] as? String == "fill"
        let role: Node.Kind = isFill ? .field : .toggle
        guard (isFill || object["op"] as? String == "set"), !scene.truncated, scene.nodes.count <= 90,
            object[isFill ? "states" : "fields"] == nil,
            let changes = Self.entries(object[isFill ? "fields" : "states"], field: isFill),
            (1...8).contains(changes.count)
        else { throw AgentRecord.invalid }
        kind = role
        if let message = object["expect"] {
            guard let text = message as? String, AgentRecord.valid(text, limit: 180) else { throw AgentRecord.invalid }
        }
        if let explanation = object["plan"] {
            guard let parts = explanation as? [String], parts.count <= 8,
                parts.allSatisfy({ AgentRecord.valid($0, limit: 140) })
            else { throw AgentRecord.invalid }
        }
        scope = scene.scope
        bounds = scene.bounds
        expected = scene.nodes.filter { $0.kind == role }
        guard
            isFill
                || (expected.allSatisfy { !$0.anonymous && $0.help != "exclusive" }
                    && Set(expected.map { $0.label.folded }).count == expected.count)
        else { throw AgentRecord.invalid }
        final = try AgentRecord.flag(object["checkAfter"])
        func bind(_ reference: [String: String], kind: Node.Kind) throws -> Node {
            guard let id = reference["id"], let label = reference["name"],
                let node = try? scene.resolve(id, for: .click), node.kind == kind,
                "#\(node.id)" == id, node.label == label, !Policy.sensitive(label),
                kind == .field || scene.nodes.filter({ $0.kind == kind && $0.label.folded == label.folded }).count == 1
            else { throw AgentRecord.invalid }
            return node
        }
        var ids = Set<Int>(), entries = [Entry]()
        for change in changes {
            let node = try bind(change, kind: role)
            guard ids.insert(node.id).inserted, change.count == 3,
                let desired = change[isFill ? "value" : "to"]
            else { throw AgentRecord.invalid }
            if isFill {
                guard node.state == "empty", !desired.trimmed.isEmpty, AgentRecord.valid(desired, limit: 1000),
                    !node.frame.isEmpty, expected.filter({ $0.frame == node.frame }).count == 1
                else { throw AgentRecord.invalid }
                entries.append(Entry(node: node, desired: desired))
            } else {
                guard ["on", "off"].contains(node.state), ["on", "off"].contains(desired) else {
                    throw AgentRecord.invalid
                }
                if node.state != desired { entries.append(Entry(node: node, desired: desired)) }
            }
        }
        var states = [String: String]()
        if !isFill {
            states = Dictionary(uniqueKeysWithValues: expected.map { ($0.label, $0.state) })
            for entry in entries { states[entry.node.label] = entry.desired }
        }
        // A form and a partial list cannot establish a final count.
        if object["totalOn"] != nil {
            guard !isFill, final else { throw AgentRecord.invalid }
            try StateGoals.checkTotal(object["totalOn"], states: states)
        }
        outcomes = states
        let switches = entries.map(\.node)
        if !isFill && (2...4).contains(switches.count)
            && switches.allSatisfy({ node in
                node.label.count <= 48 && !node.label.contains("…") && AgentRecord.valid(node.label, limit: 48)
                    && Policy.review(Intent(.click, node.label), target: node, viaModel: false, sandbox: false)
                        == .allow
            })
        {
            group = Group(switches: switches)
        } else {
            group = nil
        }
        remaining = entries
        if let last = object["after"] {
            guard let reference = last as? [String: String], reference.count == 2 else { throw AgentRecord.invalid }
            let node = try bind(reference, kind: .button)
            guard !node.anonymous else { throw AgentRecord.invalid }
            if !node.indicatesSelection { after = node }
        }
        if let after, Policy.mayCommit(Intent(.click, after.label), target: after) {
            // The review sees the proposed changes, never the planner's
            // explanation, suggested success or claim of completeness.
            // Compare effects, ignoring order and redundant no-op entries.
            let key = isFill ? "fields" : "states"
            let changes = entries.sorted { $0.node.id < $1.node.id }.map { entry in
                ["id": "#\(entry.node.id)", "name": entry.node.label, isFill ? "value" : "to": entry.desired]
            }
            var change: [String: Any] = [key: changes, "after": ["id": "#\(after.id)", "name": after.label]]
            if !isFill {
                // A delta omits every already-correct item. Project the full table
                // locally so the reviewer can check preservation without guessing.
                guard expected.allSatisfy({ ["on", "off"].contains($0.state) && !Policy.sensitive($0.label) })
                else { throw AgentRecord.invalid }
                change["switchProjection"] = expected.map { row in
                    [
                        "id": "#\(row.id)", "name": row.label, "before": row.state,
                        "atPress": states[row.label] ?? row.state,
                    ]
                }
            }
            submission = try HTTPPlanner.json(change)
            reviewedContext = scene.nodes.filter { $0.kind != role }
        } else {
            submission = nil
            reviewedContext = nil
        }
        var steps = entries.map { entry in
            isFill ? "填写 " + entry.node.hint : (entry.desired == "on" ? "开启 " : "关闭 ") + entry.node.label
        }
        if let after { steps.append("点击 " + after.label) }
        summary = steps
    }

    mutating func next(in scene: Scene) throws -> Intent? {
        guard scene.scope == scope, scene.bounds == bounds, !scene.truncated, scene.nodes.count <= 90 else {
            throw AgentRun.Stale()
        }
        let expectedKind = kind
        let current = scene.nodes.filter { $0.kind == expectedKind }
        guard current.count == expected.count else { throw AgentRun.Stale(reason: "表单项目数量变化，重新绑定目标") }
        // A price, recipient or warning may change after a verified edit.
        // Ask for a fresh review before carrying a proposal across that change.
        if let reviewedContext {
            let live = scene.nodes.filter { $0.kind != expectedKind }
            guard live.count == reviewedContext.count,
                zip(reviewedContext, live).allSatisfy({ a, b in
                    a.kind == b.kind && a.label == b.label && a.frame == b.frame && a.state == b.state
                        && a.valueRevision == b.valueRevision && a.sliderRange == b.sliderRange && a.help == b.help
                })
            else { throw AgentRun.Stale(reason: "提交前的界面内容有变化，需重新核对") }
        }
        // Web views may renumber siblings after a verified click. Match
        // changes of number only when names, geometry and *all* states agree.
        for (before, now) in zip(expected, current) {
            guard before.label == now.label, before.frame == now.frame, before.state == now.state,
                before.help == now.help
            else {
                throw AgentRun.Stale(reason: "表单项目的位置或状态发生变化，正在重新核对")
            }
        }
        if let entry = remaining.first {
            guard let index = expected.firstIndex(where: { $0.id == entry.node.id }) else { throw AgentRecord.invalid }
            remaining.removeFirst()
            if kind == .field {
                guard current[index].state == "empty", current[index].id == entry.node.id else {
                    throw AgentRun.Stale()
                }
                expected[index].state = "filled"
                return Intent(.type, entry.desired, replacing: "#\(current[index].id)")
            }
            expected[index].state = entry.desired
            return Intent(.click, "#\(current[index].id)")
        }
        if let last = after {
            after = nil
            let matches = scene.nodes.filter { $0.kind == .button && $0.label.folded == last.label.folded }
            guard matches.count == 1, let fresh = matches.first, fresh.label == last.label,
                fresh.state == last.state, fresh.frame == last.frame
            else {
                throw AgentRun.Stale(reason: "最后一步的控件或位置已变化，正在重新定位")
            }
            return Intent(.click, "#\(fresh.id)")
        }
        return nil
    }

    var hasMore: Bool { !remaining.isEmpty || after != nil }
}

extension Node {
    var indicatesSelection: Bool { ["current", "selected", "visually-selected"].contains(state) }
}

/// A filled flag cannot distinguish "12" from "21". Track only controls
/// written by this run, without keeping plaintext or reading other fields.
struct PendingWrites<ID: Equatable> {
    private var entries: [(id: ID, proof: TextEditProof)] = []
    var isEmpty: Bool { entries.isEmpty }

    mutating func remember(_ id: ID, value: String) throws {
        let proof = try TextEditProof(selection: TextEditProof.all(value), text: value)
        entries.removeAll { $0.id == id }
        entries.append((id, proof))
    }

    func validate(read: (ID) -> String?) throws {
        for entry in entries {
            guard let value = read(entry.id),
                try TextEditProof(selection: TextEditProof.all(value), text: value) == entry.proof
            else {
                throw DiveError("先前写入的内容已改变或无法核实，已停止后续操作。请检查表单。")
            }
        }
    }

    mutating func clear() { entries.removeAll() }
}
