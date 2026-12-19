import Foundation

/// A correction can overturn the ordering criterion without changing the
/// list. A second reader gets the new instruction and observed facts, never
/// the planner's proposed replacement or the superseded ranking.
struct SelectionReview {
    let target: Node

    private var compared = [String: [String]]()

    private(set) var calculation: [String: Any]?

    init(calculated rank: Comparison.Ranking, among table: Comparison) {
        target = rank.best
        calculation = rank.evidence
        compared = Dictionary(uniqueKeysWithValues: table.rows.map { ($0.node.label, $0.evidence) })
    }

    /// A completed ranking stops being an instruction as soon as its set
    /// changes. Keep only observed names and columns. A later plan
    /// cannot oscillate between otherwise unchanged alternatives.
    struct Applied {
        let name: String
        // The receipt page can replace the candidate list. Preserve the
        // corresponding read-only observations without ids, rule, scores
        // or eligibility decisions, only for this task's independent check.
        private let facts: [String: [String]]
        private var alternatives: Set<String> { Set(facts.keys) }

        init(name: String, facts: [String: [String]]) {
            self.name = name
            self.facts = facts
        }

        func observations(beforePress nodes: [Node]) -> [String: [String]]? {
            stillSelected(in: nodes) ? facts : nil
        }

        func present(in scene: Scene) -> Bool {
            !scene.truncated && stillSelected(in: scene.nodes)
        }

        private func stillSelected(in nodes: [Node]) -> Bool {
            let rows = nodes.filter { $0.kind == .button && facts[$0.label] != nil }
            return rows.count == alternatives.count && Set(rows.map(\.label)) == alternatives
                && rows.filter(\.indicatesSelection).map(\.label) == [name]
        }

        func forbids(_ node: Node) -> Bool {
            node.kind == .button && node.label != name && alternatives.contains(node.label)
        }
    }

    func receipt(for node: Node) -> Applied? {
        guard compared.count > 1, node.id == target.id, node.label == target.label,
            node.kind == .button
        else { return nil }
        return Applied(name: target.label, facts: compared)
    }

    static func applies(goal: String, scene: Scene, previous: String?) -> Bool {
        guard let previous, !previous.isEmpty, ModelIntent.refersToPriorWork(goal),
            !scene.truncated, scene.nodes.count <= 90
        else { return false }
        let buttons = scene.nodes.filter { $0.kind == .button && !Policy.sensitive($0.label) }
        let original = buttons.filter { $0.label == previous }
        return buttons.count >= 2 && original.count == 1 && original[0].indicatesSelection
    }

    init?(_ raw: String, in scene: Scene) throws {
        let record = try AgentRecord.object(raw, required: ["kind"], optional: ["id", "name"])
        if record["kind"] as? String == "other", record.count == 1 { return nil }
        guard record["kind"] as? String == "select", let id = record["id"] as? String,
            let name = record["name"] as? String, let row = try? scene.resolve(id, for: .click),
            row.kind == .button, row.label == name, "#\(row.id)" == id, !row.indicatesSelection,
            !name.isEmpty, !Policy.sensitive(name), !Policy.mayCommit(Intent(.click, id), target: row),
            scene.nodes.filter({ $0.kind == .button && $0.label.folded == name.folded }).count == 1
        else { throw AgentRecord.invalid }
        target = row
    }

    func check(_ proposal: Intent) throws {
        guard proposal.changesUI else { return }
        guard proposal == Intent(.click, "#\(target.id)") else {
            throw AgentRun.Revision(reason: "这一步没有执行。按最新要求独立核对所有候选及边界条件。若计算与证据一致，请重新提出正确的选择。")
        }
    }
}

extension ViewNotes {
    /// Link otherwise disjoint pages only at an exact name boundary. An
    /// earlier label is a clue for comparison, never a current observation.
    static func references(_ views: [[String: Any]], for nodes: [Node]) -> [[String: Any]] {
        let names = nodes.filter { [.toggle, .button, .field].contains($0.kind) }.map(\.label)
        let unique = Dictionary(grouping: names, by: \.folded)
        let lines = views.flatMap { $0["pastText"] as? [String] ?? [] }
        guard !lines.isEmpty else { return [] }
        // Multiple matching prefixes make the association ambiguous, e.g.
        // "Port" and "Port Royal". Exclude the line instead of guessing.
        let valid = names.filter { (2...72).contains($0.count) && !Policy.sensitive($0) }
        var linked = [String: [String]]()
        for line in lines.suffix(80) {
            let matches = valid.filter { name in
                guard line.hasPrefix(name), let separator = line.dropFirst(name.count).first else { return false }
                return separator.isWhitespace || "：:·|—".contains(separator)
            }
            guard matches.count == 1, let name = matches.first, unique[name.folded]?.count == 1 else { continue }
            if linked[name]?.last != line { linked[name, default: []].append(line) }
        }
        return linked.keys.sorted().prefix(16).compactMap { name in
            guard let matches = linked[name] else { return nil }
            return ["name": name, "observedPreviously": Array(matches.suffix(3))]
        }
    }
}
