import Foundation

/// Control utterances must cover the whole message. Quoted text, a new
/// instruction following a comma or an uncertain question cannot resume work.
enum TaskControl {
    case progress, resume, restore, markFrame, unmarkFrame

    var localReport: Bool { self == .progress || self == .markFrame || self == .unmarkFrame }

    init?(_ message: String) {
        let tail = CharacterSet(charactersIn: ".。!！")
        var text = message.folded
        while let last = text.unicodeScalars.last, tail.contains(last) { text.removeLast() }
        let question = text.hasSuffix("?") || text.hasSuffix("？")
        if question { text.removeLast() }
        switch text {
        case "记住这个画面", "请记住这个画面", "记住当前画面", "标记这个画面", "请标记当前画面", "标记当前画面",
            "记住这张画面", "标记这张画面", "记住现在的画面", "markthisview", "bookmarkthisframe", "rememberthisview":
            guard !question else { return nil }
            self = .markFrame
        case "清除画面标记", "取消画面标记", "忘掉标记的画面", "cleartheframemark", "clearthebookmark":
            guard !question else { return nil }
            self = .unmarkFrame
        case "进度", "进度怎么样", "进度如何", "任务进度", "汇报进度", "报告进度", "现在的进度", "现在进度怎么样",
            "做到哪了", "做到哪一步了", "刚才做到哪一步了", "你做到哪一步了", "你刚才做到哪一步了", "任务完成了吗",
            "whatstheprogress", "what'stheprogress", "whatistheprogress", "howfaralongareyou",
            "taskstatus", "progressreport", "whatsthecurrentstatus", "areyoudone":
            self = .progress
        case "还原上一组开关", "请还原上一组开关", "还原上次更改的开关", "撤销刚才的开关更改",
            "把刚才改的几项还原", "undothelastswitchchanges", "restoretheprevioustoggles":
            guard !question else { return nil }
            self = .restore
        case "继续刚才的任务", "请继续刚才的任务", "请继续完成刚才的任务", "继续完成刚才的任务", "继续上一个任务",
            "继续上次的任务", "接着做刚才的任务", "继续执行刚才的任务", "恢复刚才的任务",
            "resumethetask", "resumetheprevioustask", "resumethelasttask", "continuetheprevioustask",
            "continuethelasttask", "pleasecontinuetheprevioustask", "pleasecontinuewhereyouleftoff":
            guard !question else { return nil }
            self = .resume
        default: return nil
        }
    }
}

/// A paused task carries a goal and confirmed control states. It never
/// carries an id, open tool call, queue of actions, screenshot or approval.
/// The next plan starts from the current window and can be vetoed by this
/// evidence, but cannot take action on the basis of a past model proposal.
struct PausedWork {
    let request: String
    private let controls: [String: String]

    init?(goal: String, effects: [TaskEffect]) {
        guard (1...6).contains(effects.count), TaskControl(goal) == nil,
            !goal.isEmpty, goal == TaskMemory.safe(goal), !goal.contains("…"),
            ModelIntent.classify(goal) == .click, !ModelIntent.dependsOnContext(goal),
            !ModelIntent.requestsLabel(goal), !ModelIntent.requestsSpot(goal)
        else { return nil }
        var evidence = [String: String]()
        for item in effects {
            let label = item.target
            guard item.verified, item.operation == Op.click.rawValue, !label.isEmpty,
                label == TaskMemory.safe(label), !label.contains("…"), !label.hasPrefix("#"),
                item.postState == nil || ["on", "off"].contains(item.postState),
                evidence.keys.allSatisfy({ $0.folded != label.folded })
            else { return nil }
            evidence[label] = item.postState ?? "selected"
        }
        request = goal
        controls = evidence
    }

    func current(in scene: Scene) throws -> [Node] {
        let changed = DiveError("上次核对的状态已改变或无法识别，请查看窗口后重新说明任务。")
        guard !scene.truncated, !scene.captureResumed, scene.nodes.count <= 90 else { throw changed }
        return try controls.keys.sorted().map { name in
            let hits = scene.nodes.filter {
                ($0.kind == .toggle || $0.kind == .button) && $0.label.folded == name.folded
            }
            guard hits.count == 1, let node = hits.first, node.label == name, !node.anonymous,
                !Policy.mayCommit(Intent(.click, name), target: node), let state = controls[name],
                state == "selected"
                    ? (node.kind == .button && ["selected", "current"].contains(node.state))
                    : (node.kind == .toggle && node.state == state)
            else { throw changed }
            return node
        }
    }

    /// A correction may refer to the exact delta, not every checkbox
    /// currently on. Only expose verified changes that still match the
    /// live window. A changed switch may itself be undone by the next goal.
    func switchChanges(in scene: Scene) -> [String: String]? {
        guard let rows = try? current(in: scene), !rows.isEmpty,
            rows.allSatisfy({ $0.kind == .toggle && !$0.anonymous && $0.help != "exclusive" }),
            StateGoals.candidates(in: scene) != nil
        else { return nil }
        return controls
    }

    func protect(_ step: Intent, in scene: Scene) throws {
        guard step.changesUI else { return }
        let prior = try current(in: scene)
        if step.op == .click, let target = try? scene.resolve(step.value, for: .click),
            prior.contains(target)
        {
            throw AgentRun.Revision(reason: "这项修改在中断前已核实，当前仍有效。保留它，重新检查剩余目标。")
        }
        if step.op == .key && ["space", "return"].contains(step.value) && prior.contains(where: \.focused) {
            throw DiveError("焦点在已完成的控件上，未重复触发。")
        }
    }

    func facts(in scene: Scene) throws -> [[String: String]] {
        try current(in: scene).map { ["name": $0.label, "state": $0.state] }
    }

    func confirm(in scene: Scene, proof: Set<String>) throws {
        guard try current(in: scene).allSatisfy({ proof.contains(TaskVerdict.key($0)) }) else {
            throw AgentRun.Revision(reason: "完成证据还需要覆盖中断前已经核实并保留的每一项。")
        }
    }
}
