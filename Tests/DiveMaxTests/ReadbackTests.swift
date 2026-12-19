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

private actor ChangeOne: AgentModel {
    nonisolated let needsImage = false
    let target: String
    let planned: Bool
    private(set) var requests = [AgentQuery.Purpose]()

    init(extra: Bool, planned: Bool) {
        self.planned = planned
        target = extra ? "on" : "keep"
    }

    func generate(_ query: AgentQuery, fragment: @escaping @MainActor (String) -> Void) async throws -> String {
        requests.append(query.purpose)
        switch query.purpose {
        case .criteria:
            return
                ##"{"scope":"group","states":{"#1":"keep","#2":"on","#3":"\##(target)","#4":"off"},"first":"","after":""}"##
        case .plan:
            let items = planned ? #"["choose pear","review another page"]"# : "[]"
            return
                ##"{"plan":\##(items),"op":"click","value":"#2","name":"Pear","to":"on","expect":"Pear selected","checkAfter":true}"##
        case .verify:
            return #"{"status":"unsure","summary":"Need a fresh review"}"#
        default: throw DiveError("Unexpected request")
        }
    }
}

@MainActor @Test func oneFinalSwitchUsesFullReadbackOnlyWhenAllEvidenceAgrees() async throws {
    for mutation in ["none", "warning", "other switch", "another goal", "more steps", "observed", "moved"] {
        let model = ChangeOne(extra: mutation == "another goal", planned: mutation == "more steps")
        let agent = AgentRun(model: model, overlapReview: true)
        let goal = "Choose pear, keep all other settings as they are"
        let world = Studio()
        var page = Scene(
            scope: "settings",
            nodes: ["Berry", "Pear", "Plum", "Peach"].enumerated().map {
                Node(id: $0.offset + 1, label: $0.element, kind: .toggle, state: "off")
            })
        let action = try await agent.next(goal: goal, scene: page, world: world)
        #expect(action == Intent(.click, "#2"))
        try agent.validate(action, in: page)
        let button = page.nodes[1]
        var dispatch = page
        if mutation == "moved" { dispatch.nodes[0].frame.origin.x += 3 }
        agent.willApply(in: dispatch)
        let signal: ResultCheck = mutation == "observed" ? .observed("redraw") : .verified("checked")
        agent.applied(action, target: button, evidence: signal)
        page.nodes[1].state = "on"
        if mutation == "warning" { page.nodes.append(Node(id: 7, label: "Expired", kind: .label)) }
        if mutation == "other switch" { page.nodes[3].state = "on" }
        let finish = try await agent.next(goal: goal, scene: page, world: world)
        #expect(finish.op == .done)
        let result = try await agent.check(scene: page, world: world)
        let requested = await model.requests
        #expect(requested.contains(.criteria) && requested.contains(.plan))
        #expect(requested.contains(.verify) == (mutation != "none"))
        #expect((result.status == .met) == (mutation == "none"))
        if mutation == "none" {
            #expect(Set(page.nodes.map(TaskVerdict.key)).isSubset(of: result.proof))
        }
        agent.close("done")
    }
}

@MainActor @Test func aPreparedReviewIsOptionalIndependentAndBoundToItsInputs() async throws {
    #expect(!CloudSettings().prepareChecks)
    let goal = "Choose only the pear and leave all other settings unchanged"
    let page = Scene(
        scope: "settings",
        nodes: ["Berry", "Pear", "Plum", "Peach"].enumerated().map {
            Node(id: $0.offset + 1, label: $0.element, kind: .toggle, state: "off")
        })
    for mode in ["default", "both", "new words", "new evidence", "rejected"] {
        let warm = ChangeOne(extra: false, planned: false)
        let draft = try AgentRun.prepare(goal, scene: page, model: warm, memory: nil, prepareChecks: mode != "default")
        _ = try await draft.worker.value
        _ = try await draft.review?.value
        let billed = await warm.requests
        #expect(billed.count == (mode == "default" ? 1 : 2))
        #expect(billed.contains(.plan) && billed.contains(.criteria) == (mode != "default"))
        if mode == "rejected" {
            draft.cancel()
            #expect(draft.worker.isCancelled && draft.review?.isCancelled == true)
            continue
        }
        let current = ChangeOne(extra: false, planned: false)
        let run = AgentRun(model: current, overlapReview: true)
        run.warmPlan = draft
        let words = goal + (mode == "new words" ? "." : "")
        var now = page
        if mode == "new evidence" { now.revision = "new" }
        let action = try await run.next(goal: words, scene: now, world: Studio())
        #expect(action == Intent(.click, "#2"))
        let fresh = await current.requests
        switch mode {
        case "default": #expect(fresh == [.criteria])
        case "both": #expect(fresh.isEmpty)
        default: #expect(fresh.count == 2 && fresh.contains(.plan) && fresh.contains(.criteria))
        }
        #expect(run.warmPlan == nil)
        run.close("done")
    }

    let model = ChangeOne(extra: false, planned: false)
    let small = Scene(scope: page.scope, nodes: Array(page.nodes.prefix(2)))
    let draft = try AgentRun.prepare(goal, scene: small, model: model, memory: nil, prepareChecks: true)
    _ = try await draft.worker.value
    #expect(draft.review == nil && CloudSettings().prepareWhileSpeaking)
    #expect(await model.requests == [.plan])
    draft.cancel()
}
