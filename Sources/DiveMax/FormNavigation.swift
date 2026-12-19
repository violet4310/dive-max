import Foundation

/// A word such as "Publish" may label both a risky action and a section.
/// A selected appearance alone is not a receipt. Require a whole preceding
/// switch of the same tab strip plus a separately requested submit button.
/// Neither approval nor preflight is waived for either click.
struct FormNavigation {
    private let tabs: [String: CGRect]
    private let selected: String

    private static func strip(_ nodes: [Node]) -> [String: CGRect]? {
        let buttons = nodes.filter { $0.kind == .button }
        guard (3...12).contains(buttons.count),
            Set(buttons.map { $0.label.folded }).count == buttons.count,
            buttons.allSatisfy({
                !$0.anonymous && !$0.frame.isEmpty && !$0.label.isEmpty && !Policy.sensitive($0.label)
            }),
            buttons.filter({ $0.state == "selected" || $0.state == "current" }).count == 1,
            buttons.allSatisfy({ $0.state.isEmpty || $0.state == "selected" || $0.state == "current" })
        else { return nil }
        return Dictionary(uniqueKeysWithValues: buttons.map { ($0.label, $0.frame) })
    }

    init?(before: [Node], after: Scene, target: Node) {
        guard !after.captureResumed, !after.truncated,
            before.allSatisfy({ $0.kind == .button || $0.kind == .label }),
            after.nodes.allSatisfy({ $0.kind == .button || $0.kind == .label }),
            let tabs = Self.strip(before), Self.strip(after.nodes) == tabs,
            ViewProgress.switchedSection(target, before: before, after: after)
        else { return nil }
        self.tabs = tabs
        selected = target.label
    }

    func entered(_ target: Node, before: [Node], now: Scene, goal: String) -> Bool {
        guard !now.captureResumed, !now.truncated, now.nodes.count <= 90,
            tabs[target.label] == target.frame, before.contains(target), target.label != selected,
            Self.strip(before) == tabs, before.first(where: { $0.indicatesSelection })?.label == selected,
            before.allSatisfy({ $0.kind == .button || $0.kind == .label }),
            ViewProgress.switchedSection(target, before: before, after: now)
        else { return false }

        let namedView = ["页", "视图", "选项卡", "面板", "tab", "page", "section", "panel", "view"]
            .contains { goal.folded.contains(target.label.folded + $0) }
        guard namedView else { return false }
        let strip = now.nodes.filter { $0.kind == .button && tabs[$0.label] != nil }
        guard Self.strip(strip) == tabs else { return false }
        let body = now.nodes.filter { !strip.contains($0) }
        let fields = body.filter { $0.kind == .field }
        let actions = body.filter { $0.kind == .button }
        guard (2...8).contains(fields.count), fields.count + 1 == body.count,
            fields.allSatisfy({
                $0.state == "empty" && !$0.anonymous && !$0.frame.isEmpty && !$0.label.isEmpty
                    && !Policy.sensitive($0.label)
            }),
            Set(fields.map { $0.label.folded }).count == fields.count,
            actions.count == 1, let submit = actions.first, !submit.anonymous, !submit.indicatesSelection,
            !submit.label.isEmpty, !submit.frame.isEmpty, !Policy.sensitive(submit.label),
            !tabs.keys.contains(where: { $0.folded == submit.label.folded }),
            Policy.mayCommit(Intent(.click, submit.label), target: submit),
            goal.folded.contains(submit.label.folded)
        else { return false }
        return true
    }
}
