import Foundation
import Testing
@testable import DiveMax

private func orderForm() -> Scene {
    let fields = ["Count", "Plant", "Note"].enumerated().map {
        Node(
            id: $0.offset + 1, label: $0.element, kind: .field,
            frame: CGRect(x: 20, y: 30 + $0.offset * 35, width: 260, height: 26), state: "empty")
    }
    return Scene(scope: "sample", nodes: fields + [Node(id: 4, label: "Save", kind: .button)])
}

private let sourceValues = #"{"kind":"values","values":{"Plant":"Alder","Count":"23"}}"#
private let draftFields =
    ##"{"op":"fill","fields":[{"id":"#1","name":"Count","value":"23"},{"id":"#2","name":"Plant","value":"Alder"}],"after":{"id":"#4","name":"Save"}}"##

@Test func crossedFieldsMustAgreeOnValueAndPreservedCells() throws {
    let scene = orderForm()
    let review = try #require(try FormReview(sourceValues, scene: scene))
    try review.check(ControlPlan(draftFields, scene: scene))
    for bad in [
        draftFields.replacingOccurrences(of: "23", with: "32"),
        draftFields.replacingOccurrences(of: "Alder", with: "Alder."),
        ##"{"op":"fill","fields":[{"id":"#1","name":"Count","value":"23"}],"after":{"id":"#4","name":"Save"}}"##,
        ##"{"op":"fill","fields":[{"id":"#3","name":"Note","value":"unasked"}]}"##,
    ] {
        let draft = try ControlPlan(bad, scene: scene)
        #expect(throws: AgentRun.Revision.self) { try review.check(draft) }
    }
    #expect(try FormReview(#"{"kind":"other"}"#, scene: scene) == nil)
    for invalid in [
        sourceValues.replacingOccurrences(of: "Plant", with: "Unknown"),
        sourceValues.replacingOccurrences(of: "Alder", with: ""),
        sourceValues.replacingOccurrences(of: "Alder", with: "Secret key"),
        sourceValues.replacingOccurrences(of: "Alder", with: String(repeating: "X", count: 241)),
        ##"{"kind":"values","values":{"Plant":"Alder"},"op":"click","value":"#4"}"##,
    ] {
        #expect(throws: DiveError.self) { try FormReview(invalid, scene: scene) }
    }
}

@Test func independentExtractionRequiresReadableHistoryAndUnambiguousFields() throws {
    let pages = [["pastText": ["Log", "Growing 23 Alder trees"]]]
    let scene = orderForm()
    #expect(FormReview.applies(scene: scene, pages: pages))
    #expect(!FormReview.applies(scene: scene, pages: []))
    #expect(!FormReview.applies(scene: scene, pages: [["pastText": ["[selected] Log"]]]))
    var mixed = scene
    mixed.nodes[0].state = "filled"
    #expect(!FormReview.applies(scene: mixed, pages: pages))
    #expect(throws: DiveError.self) { try FormReview(sourceValues, scene: mixed) }
    var duplicate = scene
    duplicate.nodes[2] = Node(id: 3, label: "COUNT", kind: .field, frame: mixed.nodes[2].frame, state: "empty")
    #expect(!FormReview.applies(scene: duplicate, pages: pages))
    #expect(throws: DiveError.self) { try FormReview(sourceValues, scene: duplicate) }
    var partial = scene
    partial.truncated = true
    #expect(!FormReview.applies(scene: partial, pages: pages))
}

@Test func sourceChangesAndRepeatedEditsInvalidateOldFormAuthority() throws {
    let scene = orderForm()
    var plan = try ControlPlan(draftFields, scene: scene)
    plan.requireUnchangedSource(in: scene)
    #expect(try plan.next(in: scene) == Intent(.type, "23", replacing: "#1"))
    var latest = scene
    latest.nodes[0].state = "filled"
    latest.nodes[0].focused = true
    var checked = CheckedEntries()
    checked.record(scene.nodes[0], receipt: 1)
    #expect(checked.visible(in: latest) == ["Count"])
    for edit in [
        Intent(.focus, "#1"), Intent(.click, "#1"), Intent(.key, "cmd+a"), Intent(.type, "32"),
        Intent(.type, "32", replacing: "#1"),
    ] {
        #expect(throws: AgentRun.Revision.self) { try checked.protect(edit, in: latest) }
    }
    try checked.protect(Intent(.type, "Alder", replacing: "#2"), in: latest)
    try checked.protect(Intent(.click, "#4"), in: latest)
    latest.nodes.append(Node(id: 5, label: "Values updated", kind: .label))
    #expect(throws: AgentRun.Stale.self) { try plan.next(in: latest) }
    latest.nodes[0].frame.origin.y += 30
    #expect(checked.visible(in: latest).isEmpty)
}

@Test func capabilitiesConstrainDispatchAndInvalidateAPreparedPlan() throws {
    var restricted = orderForm()
    let original = restricted
    restricted.inputs = [.type, .click]
    #expect(!original.sameEvidence(as: restricted) && original.signature != restricted.signature)
    for blocked in [
        Intent(.focus, "#1"), Intent(.click, "#1"), Intent(.key, "tab"), Intent(.type, "abc"), Intent(.scroll, "down"),
    ] {
        #expect(!restricted.supports(blocked))
        #expect(original.supports(blocked))
    }
    #expect(restricted.supports(Intent(.click, "#4")))
    #expect(restricted.supports(Intent(.type, "abc", replacing: "#2")))
    #expect(restricted.supports(Intent(.done)))
}

@Test func insufficientEvidenceDoesNotBehaveLikeAnUnrelatedTask() throws {
    let scene = orderForm()
    let missing = try #require(try FormReview(#"{"kind":"missing"}"#, scene: scene))
    #expect(missing.needsEvidence)
    #expect(throws: AgentRun.Revision.self) { try missing.check(ControlPlan(draftFields, scene: scene)) }
    let partial = try ControlPlan(##"{"op":"fill","fields":[{"id":"#1","name":"Count","value":"23"}]}"##, scene: scene)
    let complete = try #require(try FormReview(sourceValues, scene: scene))
    #expect(throws: AgentRun.Revision.self) { try complete.check(partial) }
    #expect(throws: DiveError.self) { try FormReview(#"{"kind":"missing","values":{"Count":"2"}}"#, scene: scene) }
}

@Test func literalReferencesDoNotMergeUnrelatedQuestionsOrGuessPrefixes() throws {
    let pages: [[String: Any]] = [
        ["pastText": ["How much for Oslo?", "Compare route 18 and route 75.", "[selected] Berlin"]],
        [
            "sameTextByColumn": [
                ["Port": "Oslo", "Route": "180"], ["Port": "Berlin", "Route": "18"], ["Port": "Seoul", "Route": "75"],
            ]
        ],
    ]
    let links = CaptionGrid.links(pages, other: ["password for Berlin", "Choose any route"])
    #expect(links.count == 2)
    let first = try #require(links.first?["possibleRecords"] as? [[String: String]])
    let second = try #require(links.last?["possibleRecords"] as? [[String: String]])
    #expect(first.map { $0["Port"] } == ["Oslo"])
    #expect(second.map { $0["Port"] } == ["Berlin", "Seoul"])
    #expect(CaptionGrid.links([], other: ["Oslo"]).isEmpty)
}

@Test func blindReadingCanSupportOnlyOneWholeOriginalCandidate() throws {
    let scene = orderForm()
    let good = try #require(try FormReview(sourceValues, scene: scene))
    let bad = try #require(try FormReview(sourceValues.replacingOccurrences(of: "23", with: "32"), scene: scene))
    let plan = try ControlPlan(draftFields, scene: scene)
    #expect(bad.disputes(plan))
    #expect(!good.disputes(plan))
    #expect(bad.independentlySupported == nil)
    let fixed = try bad.reviewed(good, against: plan)
    try fixed.check(plan)
    #expect(fixed.independentlySupported == ["Plant": "Alder", "Count": "23"])
    let rejected = try bad.reviewed(bad, against: plan)
    #expect(!rejected.disputes(plan))
    #expect(throws: AgentRun.Revision.self) { try rejected.check(plan) }
    #expect(throws: DiveError.self) { try rejected.reviewed(good, against: plan) }
    let partial = try FormReview(#"{"kind":"values","values":{"Plant":"Alder"}}"#, scene: scene)
    let missing = try FormReview(#"{"kind":"missing"}"#, scene: scene)
    for invalid in [partial, missing, nil] {
        #expect(throws: DiveError.self) { try bad.reviewed(invalid, against: plan) }
    }
    let third = try FormReview(sourceValues.replacingOccurrences(of: "23", with: "24"), scene: scene)
    #expect(throws: DiveError.self) { try bad.reviewed(third, against: plan) }
}

@Test func valueReviewPreservesFixedModelAndEndpoint() {
    var options = ModelOptions(model: "ali/qwen4-max")
    #expect(options.model(for: .reread) == options.model)
    #expect(options.model(for: .derive) == options.model)
    options.disputeModel = "google/gemini-3.5-flash-lite"
    #expect(options.model(for: .reread) == "ali/qwen3.7-plus")
    #expect(options.model(for: .derive) == options.disputeModel)
    #expect(options.model(for: .plan) == options.model)
    options.endpoint = "https://example.org/v1/chat/completions"
    #expect(options.model(for: .reread) == options.model)
    #expect(options.model(for: .derive) == options.model)
}

@Test func supportingReadingCannotSubmitBlankOrUnknownValues() throws {
    let scene = orderForm()
    let primary = try #require(try FormReview(sourceValues.replacingOccurrences(of: "23", with: "24"), scene: scene))
    let plan = try ControlPlan(draftFields, scene: scene)
    let row = #"{"kind":"values","values":{"Plant":"Alder","Count":"23","Note":""}}"#
    let third = try FormReview(row, scene: scene, allowEmptyNonEdits: true)
    let vote = try primary.reviewed(third, against: plan)
    #expect(vote.independentlySupported == ["Plant": "Alder", "Count": "23"])
    for invalid in [
        row.replacingOccurrences(of: "Note", with: "Unlisted"), row.replacingOccurrences(of: "\"\"", with: "\" \""),
        #"{"kind":"values","values":{"Plant":""}}"#,
    ] {
        #expect(throws: DiveError.self) { try FormReview(invalid, scene: scene, allowEmptyNonEdits: true) }
    }
}

@Test func boundedReasoningOnlyForTextDisputesOnTheAutomaticRoute() throws {
    func request(_ selected: ModelOptions, _ review: Bool, _ image: Data? = nil) throws -> [String: Any] {
        let request = try HTTPPlanner(options: selected).makeRequest(
            instruction: "read only", context: "{}",
            image: image, maxTokens: 1050, reviewConflict: review)
        let body = try #require(request.httpBody)
        return try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    }
    var options = ModelOptions(model: "ali/qwen3.7-plus", disputeModel: "google/gemini-3.5-flash-lite")
    #expect(try request(options, true)["enable_thinking"] as? Bool == false)
    options.deepReview = true
    let disputed = try request(options, true)
    #expect(disputed["enable_thinking"] as? Bool == true)
    #expect(disputed["thinking_budget"] as? Int == 384)
    #expect(try request(options, false)["enable_thinking"] as? Bool == false)
    #expect(try request(options, true, Data([5]))["enable_thinking"] as? Bool == false)
    options.disputeModel = nil
    #expect(try request(options, true)["thinking_budget"] == nil)
    options.model = "ali/qwen4-max"
    #expect(try request(options, true)["enable_thinking"] as? Bool == false)
    options.endpoint = "https://example.org/v1/chat/completions"
    #expect(try request(options, true)["enable_thinking"] == nil)
}

@Test func auxiliaryPacketsNeverBecomeAUsableRecordOrAVisibleDelta() throws {
    var stream = EventStream(collectText: true)
    _ = try stream.accept(#"data: {"choices":[{"delta":{"reasoning_content":"discard this field"}}]}"#)
    let candidates = try stream.accept("")
    #expect(candidates.isEmpty && stream.fragment.isEmpty && !stream.complete)
    _ = try stream.accept(#"data: {"choices":[{"delta":{"content":"ok"},"finish_reason":"stop"}]}"#)
    #expect(try stream.accept("") == ["ok"])
    #expect(stream.fragment == "ok")
}

@Test func theOptionalDeepModePreservesTheFastPlannerAndFixedModelChoice() throws {
    var config = CloudSettings()
    config.token = "offline"
    let subject = "Transfer the matching records from the other views"
    let standard = try config.chatOptions(studio: false, goal: subject)
    #expect(!standard.deepReview && standard.disputeModel != nil)
    config.model = CloudSettings.deliberate
    let expanded = try config.chatOptions(studio: false, goal: subject)
    #expect(expanded.deepReview && expanded.model == standard.model && expanded.disputeModel == standard.disputeModel)
    #expect(expanded.model(for: .reconcile, switchCorrection: true) == "ali/qwen3.7-plus")
    #expect(expanded.model(for: .criteria, switchCorrection: true) == expanded.disputeModel)
    config.model = "ali/qwen3.7-plus"
    let fixed = try config.chatOptions(studio: false, goal: subject)
    #expect(!fixed.deepReview && fixed.disputeModel == nil)
    #expect(fixed.model(for: .criteria, switchCorrection: true) == fixed.model)
}
