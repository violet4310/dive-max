import Foundation
import Testing
@testable import DiveMax

private func controls(_ item: String = "Lake", state: String = "on", id: Int = 10) -> Scene {
    Scene(
        scope: "editor",
        nodes: [
            Node(id: id, label: item, kind: .toggle, state: state),
            Node(id: 4, label: "Stone", kind: .toggle, state: "off"),
            Node(id: 8, label: "Notes", kind: .field, state: "empty"),
        ])
}

private func change(_ target: String = "Lake", op: String = "click", verified: Bool = true, state: String? = "on")
    -> TaskEffect
{
    TaskEffect(id: 1, operation: op, target: target, effect: "confirmed", verified: verified, postState: state)
}

private func recorded() throws -> SwitchReceipt {
    let origin = try #require(SwitchReceipt.Origin(controls(state: "off")))
    return try #require(SwitchReceipt(from: origin, scene: controls(), effects: [change()]))
}

@Test func switchReceiptOnlyAcceptsCompleteExplicitCommands() throws {
    for phrase in ["还原上一组开关。", "请还原上一组开关", "Undo the last switch changes!"] {
        #expect(TaskControl(phrase) == .restore)
        try ModelIntent.guardReadOnly(phrase, Intent(.click, "#1"))
    }
    for phrase in ["还原上一组开关？", "先还原上一组开关再发送", "输入 还原上一组开关", "还原上次", "撤销", "restore the previous toggles?"] {
        #expect(TaskControl(phrase) != .restore)
    }
}

@Test func switchReceiptRejectsUnaccountedAndCommittingChanges() throws {
    let origin = try #require(SwitchReceipt.Origin(controls(state: "off")))
    for actions in [
        [], [change(op: "type")], [change(verified: false)], [change(state: nil)], [change(state: "off")],
        [change(), change()], [change(), change("Stone", state: "off")],
    ] {
        #expect(SwitchReceipt(from: origin, scene: controls(), effects: actions) == nil)
    }
    var linked = controls()
    linked.nodes[1].state = "on"
    #expect(SwitchReceipt(from: origin, scene: linked, effects: [change()]) == nil)
    let risk = try #require(SwitchReceipt.Origin(controls("发送", state: "off")))
    #expect(SwitchReceipt(from: risk, scene: controls("发送"), effects: [change("发送")]) == nil)
}

@Test func switchReceiptRebindsIDsButRejectsChangedEvidence() throws {
    let receipt = try recorded()
    let current = controls(id: 23)
    var inverse = try receipt.inverse(in: current)
    let step = try inverse.next(in: current)
    #expect(step == Intent(.click, "#23"))
    var duplicate = current, clipped = current, warning = current, resumed = current
    duplicate.nodes.append(Node(id: 24, label: "lake", kind: .toggle, state: "off"))
    clipped.truncated = true
    warning.nodes.append(Node(id: 24, label: "Warning", kind: .button))
    resumed.captureResumed = true
    for invalid in [
        duplicate, clipped, warning, resumed, controls(state: "off"), Scene(scope: "other", nodes: current.nodes),
    ] {
        #expect(throws: DiveError.self) { try receipt.inverse(in: invalid) }
    }
    let after = controls(state: "off")
    let success = try receipt.check(after, desired: inverse.outcomes, effects: [change(state: "off")])
    #expect(success.status == .met)
    #expect(throws: DiveError.self) { try receipt.check(after, desired: inverse.outcomes, effects: []) }
    var changed = after
    changed.nodes[1].state = "on"
    #expect(throws: DiveError.self) {
        try receipt.check(changed, desired: inverse.outcomes, effects: [change(state: "off")])
    }
}

private struct NoModel: AgentModel {
    let needsImage = false
    func generate(_ query: AgentQuery, fragment: @escaping @MainActor (String) -> Void) async throws -> String {
        Issue.record("Restore must not consult any model")
        throw DiveError("unexpected")
    }
}

@MainActor @Test func switchReceiptExpiresEvenDuringApprovalAndCannotBeReplaced() async throws {
    let memory = TaskMemory(), p = Pilot(), w = FakeWindow()
    w.nodes = controls().nodes
    w.scope = "editor"
    _ = memory.recall(w.scope)
    let receipt = try recorded()
    func save(_ receipt: SwitchReceipt) {
        memory.save(scope: w.scope, goal: "change", result: "done", effects: [change()], switches: receipt)
    }
    save(receipt)
    p.submit("还原上一组开关", to: w, options: RunOptions(pace: .fast, agent: AgentRun(model: NoModel(), memory: memory)))
    try await waitUntil { p.approval != nil || !p.active }
    let approval = try #require(p.approval)
    save(try recorded())
    p.accept(approval.id)
    try await waitUntil { !p.active }
    #expect(p.steps == 0 && !p.goalVerified && w.actions.isEmpty)
    let brief = TaskMemory(retention: .milliseconds(40))
    _ = brief.recall(w.scope)
    brief.save(scope: w.scope, goal: "change", result: "done", effects: [change()], switches: receipt)
    try await waitUntil { brief.recentSwitches == nil }
    #expect(throws: DiveError.self) { try brief.checkTime(receipt) }
}
