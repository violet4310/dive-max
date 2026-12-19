import Foundation

/// A historic screen or answer is evidence, never a click address. Bind
/// one independently understood selection to a current choice before input.
struct SpeechSelection {
    enum Source: String { case onset = "restore", answer = "select" }
    let source: Source
    let name: String
    private let preserved: [Node]

    static func choices(_ scene: Scene) -> [Node] {
        scene.nodes.filter { node in
            node.kind == .button && !node.anonymous && !node.label.isEmpty && !node.label.contains("…")
                && node.label.count <= 96 && TaskMemory.safe(node.label) == node.label
                && !Policy.mayCommit(Intent(.click, node.label), target: node)
        }
    }

    static func matched(_ names: [String], in scene: Scene) -> [String] {
        guard !scene.truncated, scene.nodes.count <= 90 else { return [] }
        let buttons = choices(scene)
        return names.filter { name in
            names.filter { $0.folded == name.folded }.count == 1
                && scene.nodes.filter { $0.kind == .button && $0.label.folded == name.folded }.count == 1
                && buttons.contains { $0.label == name }
        }
    }

    private static func settings(_ scene: Scene) -> [Node] {
        scene.nodes.filter { [.field, .toggle, .number].contains($0.kind) }
    }

    init?(_ raw: String, names: [String], scene: Scene, source: Source = .onset) throws {
        let obj = try AgentRecord.object(raw, required: ["kind"], optional: ["name"])
        if obj["kind"] as? String == "other", obj.count == 1 { return nil }
        guard obj["kind"] as? String == source.rawValue, let value = obj["name"] as? String,
            Self.matched(names, in: scene).contains(value)
        else {
            throw DiveError("无法将语音所指与当前选项唯一对应，请指定目标。")
        }
        self.source = source
        name = value
        preserved = Self.settings(scene)
    }

    func check(_ step: Intent, in scene: Scene) throws {
        guard step.changesUI else { return }
        guard step.op == .click, Self.matched([name], in: scene) == [name],
            let current = try? scene.resolve(step.value, for: .click), current.kind == .button,
            !current.indicatesSelection, current.label == name
        else {
            throw AgentRun.Revision(reason: "尚未执行。请核对语音所指，只选中明确要求的一项，保留其他设置。")
        }
    }

    func confirm(in scene: Scene, proof: Set<String>) throws {
        let facts = Self.settings(scene)
        guard Self.matched([name], in: scene) == [name],
            let node = Self.choices(scene).first(where: { $0.label == name }),
            node.indicatesSelection, proof.contains(TaskVerdict.key(node)),
            facts.count == preserved.count,
            zip(facts, preserved).allSatisfy({ a, b in
                a.kind == b.kind && a.label == b.label && a.state == b.state && a.valueRevision == b.valueRevision
                    && a.sliderRange == b.sliderRange
            })
        else {
            throw DiveError("未确认选中了语音所指的选项，或其他设置发生了变化，请核对。")
        }
    }
}
