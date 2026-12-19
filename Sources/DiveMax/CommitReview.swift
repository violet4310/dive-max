import Foundation

/// Some applications reveal a single submit button only after a selection.
/// This prediction can start a read-only review. It never authorizes input.
enum CommitReview {
    static func expected(after prior: Node?, before: [Node], in scene: Scene, goal: String) -> String? {
        guard let prior, prior.kind == .button, !prior.indicatesSelection, !prior.anonymous,
            !prior.frame.isEmpty, !scene.captureResumed, !scene.truncated, scene.nodes.count <= 90,
            before.contains(prior), !Policy.mayCommit(Intent(.click), target: prior),
            scene.nodes.contains(where: {
                $0.id == prior.id && $0.kind == prior.kind && $0.label == prior.label && $0.frame == prior.frame
                    && !$0.anonymous && $0.indicatesSelection
            })
        else { return nil }

        // Switching panels usually replaces multiple controls. Stay on the
        // ordinary path unless exactly one interactive element was added.
        let old = before.filter { $0.kind != .label }
        let current = scene.nodes.filter { $0.kind != .label }
        guard current.count == old.count + 1,
            old.allSatisfy({ item in
                current.contains(where: { now in
                    if item == prior { return now.id == item.id }
                    return now == item
                })
            })
        else { return nil }
        let ids = Set(old.map(\.id))
        let added = current.filter { !ids.contains($0.id) }
        guard ids.count == old.count, added.count == 1, let button = added.first,
            button.kind == .button, !button.anonymous, !button.frame.isEmpty, !button.indicatesSelection,
            !button.label.trimmed.isEmpty, !Policy.sensitive(button.label),
            current.filter({ $0.label.folded == button.label.folded }).count == 1,
            goal.folded.contains(button.label.folded),
            Policy.mayCommit(Intent(.click), target: button)
        else { return nil }
        return try? HTTPPlanner.json(["op": "click", "value": "#\(button.id)", "name": button.label])
    }
}
