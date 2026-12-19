import Foundation

/// Independent, read-only extraction for forms filled from earlier views.
/// The planner and reader get the same observation, but the reader never
/// sees the draft, controls to press, or old field values. Agreement can
/// veto a proposed edit. It does not provide an edit or approval itself.
struct FormReview {
    private let values: [String: String]
    var needsEvidence: Bool { values.isEmpty }
    private var resolved = false
    var independentlySupported: [String: String]? { resolved && !values.isEmpty ? values : nil }

    func disputes(_ plan: ControlPlan) -> Bool {
        guard !needsEvidence, !resolved, let proposal = plan.proposedFields else { return false }
        return proposal != values
    }

    /// Only an exact third reading of an entire candidate can resolve a
    /// disagreement. Never concatenate convenient parts of three replies.
    func reviewed(_ reading: FormReview?, against plan: ControlPlan) throws -> FormReview {
        guard disputes(plan), var reading, !reading.needsEvidence,
            reading.values == plan.proposedFields || reading.values == values
        else {
            throw DiveError("独立重读仍无法确认整组字段，未写入。请核对原始资料。")
        }
        reading.resolved = true
        return reading
    }

    static func applies(scene: Scene, pages: [[String: Any]], hasReference: Bool = false) -> Bool {
        guard !scene.truncated, scene.nodes.count <= 90,
            hasReference
                || pages.contains(where: { page in
                    (page["pastText"] as? [String])?.contains(where: { !$0.hasPrefix("[selected] ") }) == true
                })
        else { return false }
        let fields = scene.nodes.filter { $0.kind == .field }
        // An isolated search box next to a list is not by itself a form.
        let minimum = hasReference && StateGoals.candidates(in: scene) == nil ? 1 : 2
        return (minimum...8).contains(fields.count)
            && fields.allSatisfy {
                $0.state == "empty" && !$0.frame.isEmpty && !$0.anonymous
                    && !$0.label.isEmpty && !$0.label.hasSuffix("…") && !Policy.sensitive($0.label)
            }
            && Set(fields.map { $0.label.folded }).count == fields.count
    }

    init?(_ raw: String, scene: Scene, allowEmptyNonEdits: Bool = false, reference: ReferenceText? = nil) throws {
        let requiresProof = reference?.numericTable == true
        let content = try AgentRecord.object(
            raw, required: ["kind"], optional: requiresProof ? ["values", "formulas"] : ["values"])
        if content["kind"] as? String == "other", content.count == 1, !requiresProof { return nil }
        if let kind = content["kind"] as? String, ["missing", "other"].contains(kind), content.count == 1 {
            // A reader who abstains cannot supply a licence to fill or submit.
            values = [:]
            return
        }
        guard content["kind"] as? String == "values",
            var entries = (content["values"] ?? [String: String]()) as? [String: String],
            let formulas = (content["formulas"] ?? [String: String]()) as? [String: String],
            (1...8).contains(entries.count + formulas.count),
            Set(entries.keys).isDisjoint(with: formulas.keys)
        else { throw AgentRecord.invalid }
        if requiresProof {
            // A direct numeric string would let two plausible but equally
            // mistaken guesses bypass the calculation. Accept only a cited
            // source cell or an operation over an exact, complete row set.
            guard !entries.values.contains(where: { $0.contains(where: \.isNumber) }) else {
                throw DiveError("数字字段缺少可复算的来源，尚未写入。")
            }
            for (field, id) in formulas {
                guard let exact = reference?.ledger?.value(for: id) else {
                    throw DiveError("资料中的行列或计算范围无法确认，尚未写入。")
                }
                entries[field] = exact
            }
        }
        var requested = [String: String]()
        for (label, value) in entries {
            let fields = scene.nodes.filter { $0.kind == .field && $0.label.folded == label.folded }
            guard fields.count == 1, let field = fields.first, field.label == label, field.state == "empty",
                !field.anonymous, !Policy.sensitive(label), AgentRecord.valid(value, limit: 240)
            else { throw AgentRecord.invalid }
            // A reader may spell out preservation of an already empty
            // field. It can never authorize a clear or count as a value.
            if allowEmptyNonEdits && value.isEmpty { continue }
            guard !value.trimmed.isEmpty else { throw AgentRecord.invalid }
            requested[label] = value
        }
        guard !requested.isEmpty else { throw AgentRecord.invalid }
        values = requested
    }

    func check(_ plan: ControlPlan) throws {
        guard let drafts = plan.proposedFields else {
            if plan.submission != nil { throw AgentRun.Revision(reason: "尚有字段需要核实，不能提前提交。") }
            return
        }
        guard !needsEvidence else {
            throw AgentRun.Revision(reason: "原始资料不能确认所有字段，尚未写入。请补充观察缺失的来源，无法获取时先询问。")
        }
        // Accept the whole proposed set only. A partial write would remove
        // the empty-field precondition that protects the remaining fields.
        guard drafts == values else {
            // A disagreement can originate in either model. Neither draft
            // can become a source of truth by being echoed to the other.
            throw AgentRun.Revision(reason: "尚未写入。两次独立读取的字段或内容不一致。按原始资料逐列核对名称、单位、条件及用户指定的格式，重新计算。")
        }
    }
}

/// Reopening a completed field can undo a previously checked edit. Track
/// just the stable field identity, never the text of an unrelated control.
struct CheckedEntries {
    private var fields = [Int: Node]()

    mutating func record(_ node: Node, receipt: Int) {
        guard node.kind == .field, node.state == "empty", !node.frame.isEmpty else { return }
        fields[receipt] = node
    }

    private func matches(_ prior: Node, _ now: Node) -> Bool {
        now.kind == .field && now.label == prior.label && now.frame == prior.frame && now.state == "filled"
    }

    func visible(in scene: Scene) -> [String] {
        fields.keys.sorted().compactMap { id in
            guard let prior = fields[id], scene.nodes.contains(where: { matches(prior, $0) }) else { return nil }
            return prior.label
        }
    }

    func protect(_ step: Intent, in scene: Scene) throws {
        guard !fields.isEmpty else { return }
        let item: Node?
        switch step.op {
        case .click, .focus: item = try? scene.resolve(step.value, for: step.op)
        case .type where step.replacing != nil: item = try? scene.resolve(step.replacing ?? "", for: .focus)
        case .key, .type: item = scene.focused
        default: return
        }
        if let item, fields.values.contains(where: { matches($0, item) }) {
            throw AgentRun.Revision(reason: "这项输入已经独立核对并回读。不要重复填写或改写，有新证据冲突时先询问。")
        }
    }
}
