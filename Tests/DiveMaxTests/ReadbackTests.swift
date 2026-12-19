import Foundation
import Testing
@testable import DiveMax

private func receipt(_ target: String, _ state: String? = nil, id: Int = 1) -> TaskEffect {
    TaskEffect(id: id, operation: "click", target: target, effect: "confirmed", verified: true, postState: state)
}

@Test func selectionProofNeedsTheExactConfirmedTransitionAndAnUnchangedWindow() throws {
    let request = Readback.selection("B")
    let page = Scene(
        scope: "editor",
        nodes: [
            Node(id: 1, label: "A", kind: .button, state: "selected"), Node(id: 2, label: "B", kind: .button),
            Node(id: 3, label: "Mode", kind: .toggle, state: "on"), Node(id: 4, label: "Cost 20", kind: .label),
        ])
    var current = page
    current.nodes[0].state = ""
    current.nodes[1].state = "selected"
    let action = receipt("B")
    let result = try #require(request.verdict(before: page, after: current, effects: [action], goal: "恢复"))
    #expect(result.status == .met && result.proof == ["R1", "V2-selected"])
    #expect(request.verdict(before: page, after: page, effects: [action], goal: "restore") == nil)
    let unverified = TaskEffect(id: 1, operation: "click", target: "B", effect: "redrawn", verified: false)
    for effects in [[unverified], [receipt("A")], [action, action], [receipt("B", "on")], []] {
        #expect(request.verdict(before: page, after: current, effects: effects, goal: "restore") == nil)
    }
    let mutate: [(inout Scene) -> Void] = [
        { $0.truncated = true }, { $0.captureResumed = true }, { $0.inputs = [.click] },
        { $0.nodes[3] = Node(id: 4, label: "Cost 21", kind: .label) },
        { $0.nodes[1].state = "current" }, { $0.nodes[1].state = "visually-selected" },
        { $0.nodes[2].state = "off" }, { $0.nodes[1].focused = true }, { $0.nodes[0].state = "selected" },
        { $0.nodes.removeLast() }, { $0.nodes[1].frame.origin.x += 1 },
    ]
    for change in mutate {
        var other = current
        change(&other)
        #expect(request.verdict(before: page, after: other, effects: [action], goal: "restore") == nil)
    }
}

@Test func independentSwitchGoalsMustCoverPreservationsAndIndividualReceipts() throws {
    let first = Scene(
        scope: "panel",
        nodes: ["Blue", "Amber", "Rose", "Mint"].enumerated().map {
            Node(id: $0.offset + 1, label: $0.element, kind: .toggle, state: "off")
        })
    var now = first
    now.nodes[0].state = "on"
    now.nodes[2].state = "on"
    let effects = [receipt("Blue", "on"), receipt("Rose", "on", id: 2)]
    let request = Readback.switches(["Blue": "on", "Amber": "off", "Rose": "on", "Mint": "off"])
    let proof = try #require(request.verdict(before: first, after: now, effects: effects, goal: "switch"))
    #expect(proof.proof == ["V1-on", "V2-off", "V3-on", "V4-off", "R1", "R2"])
    #expect(request.verdict(before: first, after: now, effects: [effects[0]], goal: "switch") == nil)
    #expect(
        request.verdict(
            before: first, after: now, effects: [effects[0], receipt("Rose", "off", id: 2)], goal: "switch") == nil)
    #expect(
        Readback.switches(["Blue": "on", "Rose": "on"]).verdict(
            before: first, after: now, effects: effects, goal: "switch") == nil)
    now.nodes[3].state = "on"
    #expect(request.verdict(before: first, after: now, effects: effects, goal: "switch") == nil)
}
