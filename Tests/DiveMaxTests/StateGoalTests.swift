import Foundation
import Testing

@testable import DiveMax

private let filters = Scene(
    scope: "a",
    nodes: [
        Node(id: 4, label: "Circle", kind: .toggle, state: "on"),
        Node(id: 8, label: "Triangle", kind: .toggle, state: "off"),
        Node(id: 12, label: "Square", kind: .toggle, state: "on"),
        Node(id: 17, label: "Show selected", kind: .button),
    ])
private let targets = ##"{"scope":"group","states":{"#4":"keep","#8":"on","#12":"off"},"first":"#8","after":"#17"}"##

@Test func goalComparisonCoversPreservationAndOrder() throws {
    let desired = try #require(try StateGoals(targets, scene: filters))
    #expect(desired.desired == ["Circle": "on", "Triangle": "on", "Square": "off"])
    try desired.check(Intent(.click, "#8"), scene: filters, effects: [])
    for id in ["#12", "#4", "#17"] {
        #expect(throws: AgentRun.Revision.self) {
            try desired.check(Intent(.click, id), scene: filters, effects: [])
        }
    }
    #expect(throws: DiveError.self) {
        try StateGoals(targets.replacingOccurrences(of: "#4", with: "#5"), scene: filters)
    }
    #expect(throws: DiveError.self) {
        try desired.confirm(scene: filters, effects: [], hidden: [])
    }
}

@Test func disagreementRequiresWholeCandidateAndBoundNames() throws {
    let desired = try #require(try StateGoals(targets, scene: filters))
    let alternative = ["Circle": "off", "Triangle": "on", "Square": "on"]
    let disputed = ["Circle", "Square"]
    let chosen = try desired.resolving(
        disputed, against: alternative, reply: #"{"required":{"Circle":"off","Square":"on"}}"#)
    #expect(chosen.desired == alternative)
    for reply in [
        #"{"required":{"Circle":"off","Square":"off"}}"#,
        #"{"required":{"Circle":"off"}}"#,
        #"{"required":{"Circle":"unclear","Square":"on"}}"#,
        #"{"required":{"Circle":"off","Square":"on"},"op":"click"}"#,
    ] {
        #expect(throws: DiveError.self) { try desired.resolving(disputed, against: alternative, reply: reply) }
    }
}

@Test func priorViewFactsOnlyApplyToHiddenUnchangedControls() throws {
    let button = filters.nodes[3]
    var now = filters
    now.nodes[3].state = "selected"
    now.nodes.remove(at: 1)
    let history = HiddenState.filtered(from: filters.nodes, by: button, now: now)
    #expect(history.map(\.label) == ["Triangle"])
    let proof = #"{"status":"met","summary":"ok","proof":["V17-selected","H2-off"]}"#
    #expect(try TaskVerdict(proof, scene: now, effects: [], hidden: history).status == .met)
    #expect(throws: DiveError.self) { try TaskVerdict(proof, scene: now, effects: []) }
    now.nodes[0].state = "off"
    #expect(HiddenState.filtered(from: filters.nodes, by: button, now: now).isEmpty)
    #expect(HiddenState.filtered(from: filters.nodes, by: button, now: filters).isEmpty)
}

@MainActor @Test func aVerifiedPreviousChangeFollowsItsNameAndState() async throws {
    let memory = TaskMemory()
    _ = memory.recall("a")
    let effect = TaskEffect(
        id: 1, operation: "click", target: "Square", effect: "changed", verified: true, postState: "on")
    memory.save(scope: "a", goal: "Adjust the picture", result: "interrupted", effects: [effect])
    #expect(memory.snapshot("a").last?["lastTarget"] == "Square")
    #expect(memory.snapshot("a").last?["lastState"] == "on")
    #expect(memory.snapshot("b").isEmpty)
    #expect(!ModelIntent.singleChoice("选中刚才那一项"))
    #expect(Commands.cloudAgenda("点击上一条") == nil)
    #expect(Commands.cloudAgenda("输入「点击上一条」") == [.action(Intent(.type, "点击上一条"))])
}

@MainActor @Test func directExecutionContributesOnlyVerifiedClicks() async throws {
    let memory = TaskMemory()
    let pilot = Pilot(), studio = Studio()
    pilot.submit("点击月亮", to: studio, options: RunOptions(pace: .fast, memory: memory))
    try await waitUntil { !pilot.active }
    let previous = memory.snapshot("studio")
    #expect(previous.last?["lastTarget"] == "月亮")
    #expect(previous.last?["lastState"] == "off")
    pilot.submit("把标题改成「仅限这次输入」", to: studio, options: RunOptions(pace: .fast, memory: memory))
    try await waitUntil { !pilot.active }
    #expect(memory.snapshot("studio") == previous)
}

@Test func aDestinationConflictNeedsFreshSupport() throws {
    let original = targets.replacingOccurrences(of: "#17", with: "")
    let group = try #require(try StateGoals(original, scene: filters))
    #expect(throws: DiveError.self) {
        try group.confirmingButton("Show selected", scene: filters, reply: ##"{"after":"#8"}"##)
    }
    let new = try group.confirmingButton("Show selected", scene: filters, reply: ##"{"after":"#17"}"##)
    #expect(new.destination == "Show selected")
}

@Test func numericActionsRequireAnExactIntegerAndNativeIdentity() throws {
    let control = Node(id: 7, label: "Stroke", kind: .number, state: "1")
    let page = Scene(scope: "canvas", nodes: [control])
    let reply = ##"{"op":"adjust","value":"#7","to":"12","name":"Stroke","expect":"new width"}"##
    let proposal = try TaskProposal(reply, scene: page)
    #expect(proposal.action == Intent(.adjust, "#7", amount: 12))
    #expect(proposal.action.changesUI && proposal.action.targeted)
    if case .ask = Policy.review(proposal.action, target: control, viaModel: true, sandbox: false) {
    } else {
        Issue.record("number change must be reviewed")
    }
    for value in ["12.4", "1", "1200000", "3e8", "045", ""] {
        #expect(throws: DiveError.self) {
            try TaskProposal(reply.replacingOccurrences(of: "12", with: value), scene: page)
        }
    }
    #expect(throws: DiveError.self) {
        try TaskProposal(
            reply, scene: Scene(scope: "canvas", nodes: [Node(id: 7, label: "Stroke", kind: .field, state: "empty")]))
    }
    #expect(throws: DiveError.self) {
        try HTTPPlanner.parseAction(##"{"op":"adjust","value":"#7"}"##, scene: page)
    }
}

@Test func repeatedNavigationRequiresChangedControlsAndPageContent() {
    let key = Node(id: 1, label: "Next", kind: .button)
    let commit = Node(id: 5, label: "Confirm", kind: .button)
    let before = [
        key, commit, Node(id: 3, label: "April", kind: .label), Node(id: 4, label: "Option A", kind: .button),
    ]
    let after = [key, commit, Node(id: 3, label: "May", kind: .label), Node(id: 4, label: "Option B", kind: .button)]
    let page = ViewProgress(button: key, nodes: before)
    #expect(!page.permits(key, now: before))
    #expect(!page.permits(key, now: [key, commit, after[2], before[3]]))
    #expect(page.permits(key, now: after))
    #expect(!ViewProgress(button: commit, nodes: before).permits(commit, now: after))
}

@Test func reopeningAPickerRequiresAChangedValueAndCannotResubmit() {
    var original = Node(id: 4, label: "Options", kind: .field, state: "picker", valueRevision: 10)
    let prior = ViewProgress(button: original, nodes: [original])
    #expect(!prior.permits(original, now: [original]))
    var updated = original
    updated.valueRevision = 11
    #expect(prior.permits(updated, now: [updated]))
    updated.valueRevision = nil
    #expect(!prior.permits(updated, now: [updated]))
    original = Node(id: 4, label: "Submit", kind: .field, state: "picker", valueRevision: 10)
    updated = original
    updated.valueRevision = 11
    #expect(!ViewProgress(button: original, nodes: [original]).permits(updated, now: [updated]))
}

@Test func pageTraversalRequiresExclusiveSelectionAndFreshContent() {
    var first = Node(
        id: 1, label: "Page A", kind: .button, frame: CGRect(x: 0, y: 1, width: 44, height: 22), state: "selected")
    var next = Node(id: 2, label: "Page B", kind: .button, frame: CGRect(x: 46, y: 1, width: 44, height: 22))
    let prior = [first, next, Node(id: 3, label: "Size", kind: .label)]
    next.state = "selected"
    var page = Scene(scope: "list", nodes: [first, next, Node(id: 3, label: "Quantity", kind: .label)])
    #expect(!ViewProgress.switchedSection(prior[1], before: prior, after: page))
    first.state = ""
    page.nodes[0] = first
    #expect(ViewProgress.switchedSection(prior[1], before: prior, after: page))
    page.truncated = true
    #expect(!ViewProgress.switchedSection(prior[1], before: prior, after: page))
    page.truncated = false
    page.nodes[2] = prior[2]
    #expect(!ViewProgress.switchedSection(prior[1], before: prior, after: page))
}

@Test func submissionCannotReplaceOrContradictTheVerifiedForm() throws {
    let goal = try #require(try StateGoals(targets, scene: filters))
    var before = filters.nodes
    before[1].state = "on"
    before[2].state = "off"
    let effects = [
        TaskEffect(id: 1, operation: "click", target: "Triangle", effect: "on", verified: true, postState: "on"),
        TaskEffect(id: 2, operation: "click", target: "Square", effect: "off", verified: true, postState: "off"),
        TaskEffect(id: 3, operation: "click", target: "Show selected", effect: "updated", verified: false),
    ]
    let new = Scene(scope: "a", nodes: [Node(id: 2, label: "Saved", kind: .label)])
    try goal.confirmSubmission(before: before, scene: new, effects: effects)
    #expect(throws: DiveError.self) {
        try goal.confirmSubmission(before: filters.nodes, scene: new, effects: effects)
    }
    #expect(throws: DiveError.self) {
        try goal.confirmSubmission(before: before, scene: filters, effects: effects)
    }
    #expect(throws: DiveError.self) {
        try goal.confirmSubmission(before: before, scene: new, effects: Array(effects.dropFirst()))
    }
}

@Test func retainVisualDifferencesEvenWithIdenticalLabels() {
    let before = [Node(id: 4, label: "R", kind: .label), Node(id: 8, label: "S", kind: .label)]
    let after = [Node(id: 12, label: "R", kind: .toggle), Node(id: 15, label: "S", kind: .toggle)]
    #expect(!ViewProgress.changedReadingSurface(before: before, after: Scene(scope: "a", nodes: before)))
    #expect(ViewProgress.changedReadingSurface(before: before, after: Scene(scope: "a", nodes: after)))
    #expect(
        !ViewProgress.changedReadingSurface(before: before, after: Scene(scope: "a", nodes: after, truncated: true)))
}

@Test func fixedModelsCannotSilentlyRouteDisputedWorkElsewhere() throws {
    var config = CloudSettings()
    config.token = "fixture"
    let auto = try config.chatOptions(studio: false, goal: "请按照要求设置所有选项")
    #expect(auto.disputeModel != nil && auto.endpoint == CloudSettings.chat)
    for name in CloudSettings.available {
        config.model = name
        let chosen = try config.chatOptions(studio: false, goal: "请按照要求设置所有选项")
        #expect(chosen.model == name && chosen.disputeModel == nil)
    }
}

@Test func reviewSeesTheEntireProspectiveFormAndExpiresWhenTermsChange() throws {
    var scene = filters
    scene.nodes[3] = Node(id: 17, label: "Save", kind: .button)
    scene.nodes.append(Node(id: 21, label: "Total 20", kind: .label))
    let raw = ##"{"op":"set","states":[{"id":"#8","name":"Triangle","to":"on"}],"after":{"id":"#17","name":"Save"}}"##
    var plan = try ControlPlan(raw, scene: scene)
    let data = try #require(plan.submission?.data(using: .utf8))
    let review = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    let table = try #require(review["switchProjection"] as? [[String: String]])
    #expect(table.map { $0["before"] } == ["on", "off", "on"])
    #expect(table.map { $0["atPress"] } == ["on", "on", "on"])
    #expect((review["states"] as? [[String: String]])?.count == 1)
    #expect(try plan.next(in: scene) == Intent(.click, "#8"))
    scene.nodes[1].state = "on"
    scene.nodes[4] = Node(id: 21, label: "Total 40", kind: .label)
    #expect(throws: AgentRun.Stale.self) { try plan.next(in: scene) }
    scene.nodes[4] = Node(id: 41, label: "Total 20", kind: .label)
    #expect(try plan.next(in: scene) == Intent(.click, "#17"))
    scene.nodes[2] = Node(id: 12, label: "password", kind: .toggle, state: "off")
    #expect(throws: DiveError.self) { try ControlPlan(raw, scene: scene) }
}

@Test func priorIndependentReviewMustCoverEveryRowAndTheExactLastPress() throws {
    var scene = filters
    scene.nodes[3] = Node(id: 17, label: "Save", kind: .button)
    let change =
        ##"{"op":"set","states":[{"id":"#8","name":"Triangle","to":"on"},{"id":"#12","name":"Square","to":"off"}],"after":{"id":"#17","name":"Save"}}"##
    let plan = try ControlPlan(change, scene: scene)
    let complete = targets.dropLast() + #","consent":"explicit"}"#
    let review = try #require(try StateGoals(String(complete), scene: scene))
    #expect(review.reviewedSubmission(plan))
    let missing = try #require(try StateGoals(targets, scene: scene))
    #expect(!missing.reviewedSubmission(plan))
    let other = try #require(try StateGoals(complete.replacingOccurrences(of: "off", with: "keep"), scene: scene))
    #expect(!other.reviewedSubmission(plan))
    let resolved = try other.resolving(["Square"], against: review.desired, reply: #"{"required":{"Square":"off"}}"#)
    #expect(!resolved.reviewedSubmission(plan))
    let reconfirmed = try review.confirmingButton("Save", scene: scene, reply: ##"{"after":"#17"}"##)
    #expect(!reconfirmed.reviewedSubmission(plan))
}

@Test func previousFactsMatchOnWholeNamesAndIgnoreAmbiguity() throws {
    let earlier: [[String: Any]] = [
        [
            "pastText": [
                "East: 24 minutes", "Easton: 40 minutes", "Port Royal · open", "Slot: status", "Password: redacted",
            ]
        ]
    ]
    let names = ["East", "Port", "Port Royal", "Slot", "SLOT", "Password"].enumerated().map {
        Node(id: $0.offset + 1, label: $0.element, kind: .button)
    }
    let linked = ViewNotes.references(earlier, for: names)
    #expect(linked.count == 1)
    #expect(linked.first?["name"] as? String == "East")
    #expect(linked.first?["observedPreviously"] as? [String] == ["East: 24 minutes"])
}

@Test func anIndependentReplacementCanOnlyVetoAnAction() throws {
    let scene = Scene(
        scope: "room",
        nodes: [
            Node(id: 1, label: "Blue", kind: .button, state: "selected"), Node(id: 2, label: "Green", kind: .button),
            Node(id: 3, label: "Orange", kind: .button), Node(id: 4, label: "Confirm", kind: .button),
        ])
    #expect(SelectionReview.applies(goal: "Actually pick a different hue instead", scene: scene, previous: "Blue"))
    #expect(!SelectionReview.applies(goal: "Tell me about this", scene: scene, previous: "Blue"))
    #expect(!SelectionReview.applies(goal: "换成稍深的颜色", scene: scene, previous: "Orange"))
    let chosen = try #require(try SelectionReview(##"{"kind":"select","id":"#3","name":"Orange"}"##, in: scene))
    try chosen.check(Intent(.click, "#3"))
    try chosen.check(Intent(.answer, "请核对要求"))
    #expect(throws: AgentRun.Revision.self) { try chosen.check(Intent(.click, "#2")) }
    #expect(throws: AgentRun.Revision.self) { try chosen.check(Intent(.type, "anything")) }
    for row in [scene.nodes[0], scene.nodes[3]] {
        let data = try HTTPPlanner.json(["kind": "select", "id": "#\(row.id)", "name": row.label])
        #expect(throws: DiveError.self) { try SelectionReview(data, in: scene) }
    }
    #expect(throws: DiveError.self) {
        try SelectionReview(##"{"kind":"select","id":"#2","name":"Orange"}"##, in: scene)
    }
    #expect(try SelectionReview(#"{"kind":"other"}"#, in: scene) == nil)
}

@Test func iconNavigationNeedsContentProgressEvenIfTheStripReflows() {
    let forward = Node(id: 1, label: "›", kind: .button, frame: CGRect(x: 82, y: 2, width: 15, height: 20))
    let before = [
        forward, Node(id: 2, label: "A", kind: .label), Node(id: 3, label: "1", kind: .button, state: "selected"),
        Node(id: 4, label: "2", kind: .button),
    ]
    let old = ViewProgress(button: forward, nodes: before)
    var current = before
    current[0].frame.origin.x += 18
    #expect(!old.permits(current[0], now: current))
    current[0] = forward
    current[1] = Node(id: 2, label: "B", kind: .label)
    #expect(!old.permits(forward, now: current))
    current[2].state = ""
    current[3].state = "selected"
    #expect(old.permits(forward, now: current))
    #expect(!ViewProgress.navigates(Node(id: 11, label: "Submit >", kind: .button)))
    #expect(!ViewProgress.navigates(Node(id: 12, label: ">", kind: .toggle)))
}

@Test func comparisonUsesOneRuleOnEveryVisibleCandidate() throws {
    let labels = ["Clay 3", "Shell", "Leaf", "Flint"]
    let rows = labels.enumerated().map { Node(id: $0.offset + 1, label: $0.element, kind: .button) }
    let notes: [[String: Any]] = [
        [
            "pastText": [
                "Leaf · 7.7 m + 0.2 m", "Shell · 3.1 m + 5.8 m", "Clay 3 · 1.1 m + 0.4 m", "Flint · 2.2 m + 1.7 m",
            ]
        ],
        [
            "pastText": [
                "Clay 3: 140 g brittle", "Flint: 46 g resilient", "Shell: 80 g resilient", "Leaf: 85 g resilient",
            ]
        ],
    ]
    let facts = ViewNotes.references(notes, for: rows)
    let table = try #require(Comparison(matches: facts, scene: Scene(scope: "box", nodes: rows)))
    let criterion =
        #"{"kind":"rank","direction":"max","add":["n1","n2"],"subtract":[],"limits":[{"column":"n3","op":"le","value":"85"}],"include":["resilient"],"exclude":[]}"#
    let goal = "Choose the longest combined length from resilient samples of ≤85 g"
    let rank = try #require(try table.rank(criterion, goal: goal))
    let best = rank.best
    let results = try #require(rank.evidence["rows"] as? [[String: Any]])
    #expect(results.count == 4 && results.compactMap { $0["eligible"] as? Bool }.filter { $0 }.count == 3)
    #expect(results.first { $0["name"] as? String == "Shell" }?["score"] as? String == "8.9")
    #expect(best.label == "Shell")
    let review = SelectionReview(calculated: rank, among: table)
    let applied = try #require(review.receipt(for: best))
    #expect(review.receipt(for: rows[2]) == nil)
    var after = rows
    after[1] = Node(id: 22, label: best.label, kind: .button, state: "selected")
    let confirm = Node(id: 101, label: "Use", kind: .button)
    #expect(applied.present(in: Scene(scope: "box", nodes: [confirm] + after.reversed())))
    #expect(applied.forbids(rows[2]) && !applied.forbids(confirm))
    let observed = try #require(applied.observations(beforePress: [confirm] + after.reversed()))
    #expect(Set(observed.keys) == Set(labels))
    #expect(observed["Leaf"]?.count == 2 && observed["Shell"]?.last?.contains("80") == true)
    let exposed = try HTTPPlanner.json(observed)
    #expect(!exposed.contains("8.9") && !exposed.contains("eligible") && !exposed.contains("#"))
    #expect(applied.observations(beforePress: rows) == nil)
    #expect(applied.observations(beforePress: after + [rows[1]]) == nil)
    after.removeLast()
    #expect(applied.observations(beforePress: after) == nil)
    #expect(!applied.present(in: Scene(scope: "box", nodes: after)))
    #expect(try table.rank(criterion.replacingOccurrences(of: "max", with: "min"), goal: goal)?.best.label == "Flint")
    let difference = criterion.replacingOccurrences(of: #""n1","n2"],"subtract":[]"#, with: #""n1"],"subtract":["n2"]"#)
    #expect(try table.rank(difference, goal: goal)?.best.label == "Leaf")
    #expect(try table.rank(#"{"kind":"other"}"#, goal: goal) == nil)
    for (word, change) in [("n2", "n1"), ("85", "84"), ("n3", "n0"), ("max", "mid"), ("resilient", "resil")] {
        #expect(throws: DiveError.self) {
            try table.rank(criterion.replacingOccurrences(of: word, with: change), goal: goal)
        }
    }
    let tied = [[String: Any]](
        rows.map { ["name": $0.label, "observedPreviously": [$0.label + ": 4 + 4", $0.label + ": 25 g resilient"]] })
    let even = try #require(Comparison(matches: tied, scene: Scene(scope: "box", nodes: rows)))
    #expect(throws: DiveError.self) { try even.rank(criterion, goal: goal) }
    var ragged = tied
    ragged[2]["observedPreviously"] = ["Leaf: 4 + 4"]
    #expect(Comparison(matches: ragged, scene: Scene(scope: "box", nodes: rows)) == nil)
}

@Test func anonymousControlsNeedPerClickReviewAndVisibleBounds() throws {
    let window = CGRect(x: 0, y: 0, width: 240, height: 200)
    let area = CGRect(x: 20, y: 40, width: 20, height: 20)
    let title = try #require(AXReader.unnamedChoice("AXRadioButton", frame: area, bounds: window, state: "off"))
    let node = Node(id: 7, label: title, kind: .toggle, frame: area, state: "off", help: "exclusive", anonymous: true)
    guard case .ask = Policy.review(Intent(.click, "#7"), target: node, viaModel: false, sandbox: false) else {
        Issue.record("An unnamed option cannot be pre-authorized")
        return
    }
    #expect(AXReader.unnamedChoice("AXButton", frame: area, bounds: window, state: "off") == nil)
    #expect(AXReader.unnamedChoice("AXSwitch", frame: area, bounds: window, state: "mixed") == nil)
    #expect(
        AXReader.unnamedChoice("AXCheckBox", frame: area.offsetBy(dx: -25, dy: 0), bounds: window, state: "on") == nil)
    #expect(AXReader.unnamedChoice("AXCheckBox", frame: .zero, bounds: window, state: "on") == nil)
    let row = try HTTPPlanner.json(
        ["op": "set", "states": [["id": "#7", "name": title, "to": "on"]]] as [String: Any])
    var unnamed = node
    unnamed.help = ""
    #expect(throws: DiveError.self) { try ControlPlan(row, scene: Scene(scope: "test", nodes: [unnamed])) }
}

@Test func nativeGraphicNeedsAReviewAndCannotRideOnADifferentApproval() throws {
    let window = CGRect(x: -120, y: 200, width: 200, height: 400)
    let area = CGRect(x: -80, y: 240, width: 20, height: 20)
    let label = try #require(AXReader.graphicName("AXImage", frame: area, bounds: window))
    let item = Node(id: 7, label: label, kind: .button, frame: area, anonymous: true)
    #expect(AXReader.graphicName("AXImage", frame: area.offsetBy(dx: 0, dy: -32), bounds: window) == nil)
    #expect(AXReader.graphicName("AXGroup", frame: window.insetBy(dx: 20, dy: 20), bounds: window) == nil)
    #expect(AXReader.graphicName("AXImage", frame: area.offsetBy(dx: -75, dy: 0), bounds: window) == nil)
    #expect(AXReader.graphicName("AXTextField", frame: area, bounds: window) == nil)
    let page = Scene(
        scope: "test", nodes: [item, Node(id: 8, label: "Units", kind: .toggle, state: "on")], bounds: window)
    #expect(page.position(item) == [250, 125])
    for (via, name) in [(false, "#7"), (true, label), (true, "#8")] {
        guard case .deny = Policy.review(Intent(.click, name), target: item, viaModel: via, sandbox: false) else {
            Issue.record("A graphic cannot be pressed by a stale id or label")
            continue
        }
    }
    guard case .ask = Policy.review(Intent(.click, "#7"), target: item, viaModel: true, sandbox: false) else {
        Issue.record("An anonymous image needs individual review")
        return
    }
    let bundled = try HTTPPlanner.json(
        [
            "op": "set", "states": [["id": "#8", "name": "Units", "to": "off"]],
            "after": ["id": "#7", "name": label],
        ] as [String: Any])
    #expect(throws: DiveError.self) { try ControlPlan(bundled, scene: page) }
}

@Test func spatialNotesKeepOnlyUnambiguousDisplacedVisibleText() {
    let a = CGRect(x: 10, y: 10, width: 60, height: 50), b = a.offsetBy(dx: 70, dy: 0)
    let caption = Node(id: 4, label: "North", kind: .label, frame: b.insetBy(dx: 5, dy: 6))
    let control = Node(id: 3, label: "Explore", kind: .button, frame: a.offsetBy(dx: 0, dy: 100))
    let old = Node(id: 1, label: "Object", kind: .button, frame: a, anonymous: true)
    let new = Node(id: 2, label: "Object", kind: .button, frame: b, anonymous: true)
    let before = [old, caption, control]
    var after = Scene(
        scope: "w", nodes: [new, Node(id: 4, label: "West", kind: .button, frame: a), control], image: Data([9]),
        bounds: CGRect(x: 0, y: 0, width: 240, height: 300))
    var notes = SpatialNotes()
    notes.update(after: 1, click: old, before: before, now: after)
    #expect(notes.previouslyDisplayed(on: new) == "North")
    #expect(notes.previouslyDisplayed(on: old) == nil && notes.previouslyDisplayed(on: caption) == nil)
    for unsafe in [
        [old, Node(id: 4, label: "North", kind: .field, frame: b), control],
        [old, Node(id: 4, label: "Secret token", kind: .label, frame: b), control, caption],
        [old, Node(id: 4, label: "Password", kind: .label, frame: b), control],
        [old, caption, Node(id: 5, label: "Other", kind: .label, frame: b), control],
    ] {
        var independent = SpatialNotes()
        independent.update(after: 1, click: old, before: unsafe, now: after)
        #expect(independent.previouslyDisplayed(on: new) == nil)
    }
    after.nodes.removeLast()
    notes.update(after: 1, click: old, before: before, now: after)
    #expect(notes.previouslyDisplayed(on: new) == nil)
}

@Test func collapsedTextAlongDrawingEdgesIsNotAnAccessibleChoice() {
    let drawing = CGRect(x: 10, y: 20, width: 100, height: 145)
    #expect(AXReader.collapsed(CGRect(x: 15, y: 20, width: 80, height: 7), in: drawing))
    #expect(AXReader.collapsed(CGRect(x: 65, y: 80, width: 1, height: 1), in: drawing))
    #expect(!AXReader.collapsed(CGRect(x: 15, y: 72, width: 80, height: 10), in: drawing))
    #expect(!AXReader.collapsed(CGRect(x: 15, y: 20, width: 70, height: 19), in: drawing))
}

@Test func readbackShowsOnlyActualValuesAtTwoInstants() throws {
    let goals = try #require(try StateGoals(targets, scene: filters))
    var actual = filters.nodes
    actual[1].state = "on"
    // Intentionally miss the second change. The reviewer must receive
    // the actual mismatch, never a projection of what was supposed to happen.
    let readback = try #require(goals.observedChanges(beforePress: actual.reversed()))
    #expect(readback.contains(["name": "Square", "whenOpened": "on", "beforePress": "on"]))
    #expect(readback.contains(["name": "Triangle", "whenOpened": "off", "beforePress": "on"]))
    #expect(readback.contains(["name": "Circle", "whenOpened": "on", "beforePress": "on"]))
    #expect(goals.observedChanges(beforePress: Array(actual.dropFirst())) == nil)
    actual[1].state = "mixed"
    #expect(goals.observedChanges(beforePress: actual) == nil)
}

@Test func onlyFullyVisibleListRowsCanBecomeSelections() {
    let viewport = CGRect(x: 100, y: 120, width: 280, height: 180)
    #expect(AXReader.listItemVisible(CGRect(x: 100, y: 120, width: 280, height: 28), in: viewport))
    #expect(!AXReader.listItemVisible(CGRect(x: 100, y: 105, width: 280, height: 28), in: viewport))
    #expect(!AXReader.listItemVisible(CGRect(x: 100, y: 292, width: 280, height: 28), in: viewport))
    #expect(!AXReader.listItemVisible(CGRect(x: 100, y: 315, width: 280, height: 28), in: viewport))
    #expect(!AXReader.listItemVisible(.zero, in: viewport))
    #expect(AXReader.useUnitSteps(from: 0, to: 60))
    #expect(AXReader.useUnitSteps(from: -1, to: -65))
    #expect(!AXReader.useUnitSteps(from: 35, to: 35))
    #expect(!AXReader.useUnitSteps(from: 0, to: 70))
    #expect(!AXReader.useUnitSteps(from: Int.min, to: Int.max))
}

@Test func aSingleUniformQuantityCanBeOrderedWithoutInventingATieBreaker() {
    func groups(_ names: [String]) -> [[String]]? {
        Comparison.orderedColumn(
            names.enumerated().map {
                Node(id: $0.offset + 1, label: $0.element, kind: .toggle, state: "off")
            })
    }
    #expect(groups(["F 8.5kg", "A 10kg", "C 8.50kg"]) == [["F 8.5kg", "C 8.50kg"], ["A 10kg"]])
    #expect(groups(["North £0.52", "South £0.15"]) == [["South £0.15"], ["North £0.52"]])
    #expect(groups(["M -7°C", "L -11°C"]) == [["L -11°C"], ["M -7°C"]])
    for ambiguous in [
        ["A 7kg", "B 8g"], ["Q 1h 3m", "Z 1h 4m"], ["7", "10"], ["A 7kg", "B 7kg"],
        ["AB-77", "ZX-99"], ["M 2.6e2kg", "L 1.5e2kg"], ["M 1,200g", "N 1,300g"], ["A −30°C", "B 40°C"],
    ] {
        #expect(groups(ambiguous) == nil)
    }
}

private actor Disagreement: AgentModel {
    nonisolated let needsImage = true
    var request: AgentQuery?
    func generate(_ query: AgentQuery, fragment: @escaping @MainActor (String) -> Void) async throws -> String {
        switch query.purpose {
        case .plan:
            return ##"{"op":"set","states":[{"id":"#4","name":"M 10g","to":"on"}],"checkAfter":true}"##
        case .criteria:
            return ##"{"scope":"group","states":{"#1":"keep","#2":"keep","#3":"keep","#4":"off"}}"##
        case .reconcile:
            request = query
            return ##"{"required":{"M 10g":"on"}}"##
        default: throw DiveError("Unnecessary request")
        }
    }
}

@MainActor @Test func independentReadingOmitsThePictureWithCheckmarksAndAnySupersededGoal() async throws {
    let nodes = ["F 8.5g", "A 3g", "T 5g", "M 10g"].enumerated().map {
        Node(id: $0.offset + 1, label: $0.element, kind: .toggle, state: "off")
    }
    let scene = Scene(scope: "test", nodes: nodes, revision: "imgA", image: Data([7]))
    let memory = TaskMemory()
    _ = memory.recall(scene.scope)
    memory.save(scope: scene.scope, goal: "Earlier opinion", result: "中断", effects: [])
    let model = Disagreement()
    let run = AgentRun(model: model, memory: memory, overlapReview: true)
    let step = try await run.next(goal: "勾选最重的一项", scene: scene, world: Studio())
    #expect(step == Intent(.click, "#4"))
    let query = try #require(await model.request)
    #expect(query.image == nil && query.guide == nil && query.previous.isEmpty)
    #expect(!query.context.contains("Earlier opinion"))
    let record = try #require(try JSONSerialization.jsonObject(with: Data(query.context.utf8)) as? [String: Any])
    let observations = try #require(record["observations"] as? [[String: Any]])
    #expect(observations.compactMap { $0["state"] }.isEmpty)
    let order = try #require(record["observedAscendingGroups"] as? [[String]])
    #expect(order == [["A 3g"], ["T 5g"], ["F 8.5g"], ["M 10g"]])
    run.close("done")
}

@MainActor @Test func switchHistoryKeepsOnlyVerifiedInterruptedChangesInThisWindow() throws {
    let memory = TaskMemory()
    let action = TaskEffect(
        id: 1, operation: "click", target: "Circle", effect: "changed", verified: true, postState: "on")
    let goal = "Keep what you just changed and turn all other shapes off"
    _ = memory.recall("a")
    memory.save(
        scope: "a", goal: "Turn on Circle before Triangle", result: "paused", effects: [action],
        interruptedViews: ViewNotes())
    #expect(memory.switchChanges(for: goal, in: filters) == ["Circle": "on"])
    #expect(memory.switchChanges(for: "Do something else", in: filters) == nil)
    var changed = filters
    changed.nodes[0].state = "off"
    #expect(memory.switchChanges(for: goal, in: changed) == nil)
    #expect(memory.switchChanges(for: goal, in: Scene(scope: "b", nodes: filters.nodes)) == nil)
    memory.discardPause()
    #expect(memory.switchChanges(for: goal, in: filters) == nil)
    memory.save(scope: "a", goal: "Turn on Circle", result: "done", effects: [action])
    #expect(memory.switchChanges(for: goal, in: filters) == nil)
}

@Test func onlyAnOutstandingNonCommittingGoalCanBeHighlightedAfterLayoutChange() throws {
    let desired = try #require(try StateGoals(targets, scene: filters))
    let change = TaskEffect(
        id: 1, operation: "click", target: "Triangle", effect: "on", verified: true, postState: "on")
    let other = TaskEffect(id: 2, operation: "click", target: "Square", effect: "off", verified: true, postState: "off")
    var live = filters
    live.nodes[1].state = "on"
    #expect(desired.remainingButton(in: live, effects: [change]) == nil)
    live.nodes[2].state = "off"
    live.nodes[3] = Node(
        id: 81, label: "Show selected", kind: .button, frame: CGRect(x: 10, y: 11, width: 64, height: 30))
    #expect(desired.remainingButton(in: live, effects: [change, other])?.id == 81)
    #expect(desired.remainingButton(in: live, effects: []) == nil)
    live.nodes[3].state = "selected"
    #expect(desired.remainingButton(in: live, effects: [change, other]) == nil)
    live.nodes[3] = Node(id: 17, label: "Submit", kind: .button)
    let submitting = try #require(try StateGoals(targets, scene: live))
    #expect(submitting.remainingButton(in: live, effects: [change, other]) == nil)
}

private actor DisruptedReview: AgentModel {
    nonisolated let needsImage = false
    var requests = [AgentQuery]()
    let malformed: Bool

    init(malformed: Bool) { self.malformed = malformed }

    func generate(_ query: AgentQuery, fragment: @escaping @MainActor (String) -> Void) async throws -> String {
        requests.append(query)
        switch query.purpose {
        case .plan:
            return ##"{"op":"set","states":[{"id":"#2","name":"Pear","to":"on"}],"checkAfter":true}"##
        case .criteria:
            return ##"{"scope":"group","states":{"#1":"keep","#2":"keep","#3":"keep","#4":"keep"}}"##
        case .reconcile:
            if malformed { return #"{"required":{"Lime":"off"}}"# }
            if requests.filter({ $0.purpose == .reconcile }).count == 1 { throw EventStream.cutOff }
            return #"{"required":"on"}"#
        default: throw DiveError("unexpected step")
        }
    }
}

@MainActor @Test func interruptedOrMalformedReviewCannotPromoteAnUnconfirmedTarget() async throws {
    let scene = Scene(
        scope: "test",
        nodes: ["Lime", "Pear", "Mango", "Peach"].enumerated().map {
            Node(id: $0.offset + 1, label: $0.element, kind: .toggle, state: "off")
        })
    for malformed in [true, false] {
        let model = DisruptedReview(malformed: malformed)
        let agent = AgentRun(model: model, overlapReview: true)
        let goal = "Switch on only the second fruit"
        do {
            _ = try await agent.next(goal: goal, scene: scene, world: Studio())
            Issue.record("Unresolved vote allowed a proposal")
        } catch let problem as DiveError {
            if malformed {
                #expect(problem != AgentRecord.invalid && problem.message.contains("分歧"))
            } else {
                #expect(problem == EventStream.cutOff)
                try agent.recover(problem.message)
                let step = try await agent.next(goal: goal, scene: scene, world: Studio())
                #expect(step == Intent(.click, "#2"))
            }
        }
        let requests = await model.requests
        #expect(requests.filter { $0.purpose == .criteria }.count == (malformed ? 1 : 2))
        #expect(requests.allSatisfy { !$0.context.contains("requiredStates") })
        let query = try #require(requests.last)
        #expect(query.purpose == .reconcile && query.context.contains(#""onlySubject":"Pear""#))
        agent.close("done")
    }
}

private actor MovedFilter: AgentModel {
    nonisolated let needsImage = false
    var calls = [AgentQuery.Purpose]()
    func generate(_ query: AgentQuery, fragment: @escaping @MainActor (String) -> Void) async throws -> String {
        calls.append(query.purpose)
        switch query.purpose {
        case .criteria:
            return targets.replacingOccurrences(of: ##""#12":"off""##, with: ##""#12":"off","#19":"keep""##)
        case .plan:
            if query.topics.contains("remainingButton") {
                #expect(query.context.contains("#81"))
                return ##"{"op":"click","value":"#81","name":"Show selected","expect":"View open","checkAfter":true}"##
            }
            return
                ##"{"op":"set","states":[{"id":"#8","name":"Triangle","to":"on"},{"id":"#12","name":"Square","to":"off"}],"after":{"id":"#17","name":"Show selected"},"checkAfter":true}"##
        case .verify:
            return
                #"{"status":"met","summary":"Filter open","proof":["V81-selected","V4-on","V8-on","V12-off","V19-off","R1","R2","R3"]}"#
        default: throw DiveError("unexpected call")
        }
    }
}

@MainActor @Test func movedViewAfterCompleteReadbackNeedsANewClickAndFinalVerification() async throws {
    let model = MovedFilter(), agent = AgentRun(model: model, overlapReview: true)
    var scene = filters
    scene.nodes.append(Node(id: 19, label: "Oval", kind: .toggle, state: "off"))
    let world = Studio(), goal = "Choose the triangle, remove the square, then show the selected shapes"
    for index in [1, 2] {
        let step = try await agent.next(goal: goal, scene: scene, world: world)
        try agent.validate(step, in: scene)
        let old = scene.nodes[index]
        #expect(step == Intent(.click, "#\(old.id)"))
        agent.willApply(in: scene)
        scene.nodes[index].state = index == 1 ? "on" : "off"
        agent.applied(step, target: old, evidence: .verified("updated"))
    }
    scene.nodes[3] = Node(
        id: 81, label: "Show selected", kind: .button, frame: CGRect(x: 12, y: 34, width: 25, height: 26))
    do {
        _ = try await agent.next(goal: goal, scene: scene, world: world)
        Issue.record("Stale view hint was reused")
    } catch let change as AgentRun.Stale {
        try agent.recover(change.reason)
    }
    let next = try await agent.next(goal: goal, scene: scene, world: world)
    #expect(next == Intent(.click, "#81"))
    #expect(await model.calls.count == 3)
    try agent.validate(next, in: scene)
    agent.willApply(in: scene)
    agent.applied(next, target: scene.nodes[3], evidence: .verified("view selected"))
    scene.nodes[3].state = "selected"
    let done = try await agent.next(goal: goal, scene: scene, world: world)
    #expect(done.op == .done)
    let result = try await agent.check(scene: scene, world: world)
    #expect(result.status == .met)
    #expect(await model.calls.last == .verify)
    agent.close("done")
}

@Test func repeatedButtonNameRequiresTwoStableDistinctPlaces() {
    func item(_ id: Int, _ y: CGFloat, _ name: String = "Review") -> Node {
        Node(id: id, label: name, kind: .button, frame: CGRect(x: 15, y: y, width: 90, height: 27))
    }
    let old = item(1, 10), other = item(2, 72)
    let proof = ViewProgress(button: old, nodes: [old, other])
    let first = item(9, 11), second = item(10, 72)
    #expect(proof.permits(second, now: [second, first]))
    #expect(!proof.permits(first, now: [second, first]))
    #expect(!proof.permits(second, now: [second]))
    #expect(!proof.permits(second, now: [second, item(13, 171)]))
    #expect(!proof.permits(second, now: [second, first, item(11, 73)]))
    #expect(!ViewProgress(button: old, nodes: [old]).permits(second, now: [second]))
    let save = item(20, 10, "Save"), anotherSave = item(21, 72, "Save")
    #expect(!ViewProgress(button: save, nodes: [save, anotherSave]).permits(anotherSave, now: [save, anotherSave]))
    var anonymous = second
    anonymous.anonymous = true
    #expect(!proof.distinct(anonymous, now: [first, anonymous]))
}

@Test func onlyAnAlreadyCorrectGroupCanNeedJustTheLastView() throws {
    var scene = Scene(
        scope: "preferences",
        nodes: [
            Node(id: 1, label: "Notes", kind: .toggle, state: "on"),
            Node(id: 2, label: "Images", kind: .toggle, state: "off"),
            Node(id: 3, label: "Details", kind: .button),
        ])
    let desired = try #require(
        try StateGoals(##"{"scope":"group","states":{"#1":"on","#2":"off"},"after":"#3"}"##, scene: scene))
    #expect(desired.remainingButton(in: scene, effects: [])?.label == "Details")
    scene.nodes[1].state = "on"
    #expect(desired.remainingButton(in: scene, effects: []) == nil)
    scene.nodes[1].state = "off"
    scene.nodes[2].state = "selected"
    #expect(desired.remainingButton(in: scene, effects: []) == nil)
}

@Test func aFilterNeedsFullReadbackAnExactSubsetAndAnObservedTransition() throws {
    let original = Scene(
        scope: "workspace",
        nodes: [
            Node(id: 1, label: "Brass", kind: .toggle, state: "off"),
            Node(id: 2, label: "Lime", kind: .toggle, state: "on"),
            Node(id: 3, label: "Rose", kind: .toggle, state: "off"),
            Node(id: 4, label: "Overview", kind: .button, state: "selected"),
            Node(id: 5, label: "Favorites", kind: .button),
        ])
    var target = try #require(
        try StateGoals(##"{"scope":"group","states":{"#1":"on","#2":"on","#3":"off"},"after":"#5"}"##, scene: original))
    var prior = original.nodes
    prior[0].state = "on"
    let filtered = Scene(
        scope: original.scope,
        nodes: [
            prior[0], prior[1], Node(id: 3, label: "Overview", kind: .button),
            Node(id: 4, label: "Favorites", kind: .button, state: "selected"),
        ])
    let steps = [
        TaskEffect(id: 1, operation: "click", target: "Brass", effect: "changed", verified: true, postState: "on"),
        TaskEffect(id: 2, operation: "click", target: "Favorites", effect: "selected", verified: true),
    ]
    func read(_ r: StateGoals, _ view: Scene, _ before: [Node], _ actions: [TaskEffect]) -> TaskVerdict? {
        r.filteredResult(
            reviewed: original, before: before, after: view, effects: actions, goal: "Keep the chosen colors")
    }
    #expect(read(target, filtered, prior, steps) == nil)
    target = try #require(
        try StateGoals(
            ##"{"scope":"group","states":{"#1":"on","#2":"on","#3":"off"},"after":"#5","shown":"on"}"##, scene: original
        ))
    let result = try #require(read(target, filtered, prior, steps))
    var altered = prior
    altered[3] = Node(id: 4, label: "A different panel", kind: .button, state: "selected")
    #expect(read(target, filtered, altered, steps) == nil)
    var swapped = prior
    swapped[3].state = ""
    #expect(read(target, filtered, swapped, steps) == nil)
    #expect(result.status == .met && result.proof == ["V1-on", "V2-on", "H3-off", "R1", "R2", "V4-selected"])
    #expect(read(target, filtered, original.nodes, steps) == nil)
    #expect(read(target, filtered, prior, [steps[1]]) == nil)
    var changed = filtered
    changed.nodes.removeFirst()
    #expect(read(target, changed, prior, steps) == nil)
    changed = filtered
    changed.nodes.append(Node(id: 7, label: "Try again", kind: .label))
    #expect(read(target, changed, prior, steps) == nil)
    changed = filtered
    changed.nodes[0].state = "off"
    #expect(read(target, changed, prior, steps) == nil)
    changed = filtered
    changed.nodes[3].state = "visually-selected"
    #expect(read(target, changed, prior, steps) == nil)
    changed = filtered
    changed.captureResumed = true
    #expect(read(target, changed, prior, steps) == nil)
}

@Test func slidersRequireNativeIntegerBoundsAndExplicitReview() throws {
    let limits = try #require(AXReader.sliderLimits(minimum: -18, maximum: 42, current: 0))
    #expect(limits == -18...42)
    let item = Node(id: 7, label: "Tone", kind: .number, state: "3", sliderRange: limits)
    let page = Scene(scope: "editor", nodes: [item])
    let request = ##"{"op":"adjust","value":"#7","to":"-16","name":"Tone","expect":"new tone"}"##
    let step = try TaskProposal(request, scene: page).action
    if case .ask(let reason) = Policy.review(step, target: item, viaModel: true, sandbox: false) {
        #expect(reason.contains("-18") && reason.contains("42") && reason.contains("-16"))
    } else {
        Issue.record("A slider always needs user review on desktop")
    }
    #expect(item.acceptsNumber(-18) && item.acceptsNumber(42))
    #expect(!item.supports(.click))
    for target in [-19, 3, 43] {
        #expect(throws: DiveError.self) {
            try TaskProposal(request.replacingOccurrences(of: "-16", with: String(target)), scene: page)
        }
        if case .deny = Policy.review(
            Intent(.adjust, "#7", amount: target), target: item, viaModel: true, sandbox: false)
        {
        } else {
            Issue.record("Out-of-range or unchanged slider accepted")
        }
    }
    for bad in [
        NSNumber(value: true), NSNumber(value: 5.5), NSNumber(value: Double.infinity),
        NSNumber(value: Double.nan), NSNumber(value: 1_000_001), NSNumber(value: 0),
    ] {
        #expect(AXReader.sliderLimits(minimum: 0, maximum: bad, current: 0) == nil)
    }
    #expect(AXReader.sliderLimits(minimum: nil, maximum: 8, current: 1) == nil)
    #expect(AXReader.sliderLimits(minimum: 0, maximum: 8, current: -1) == nil)
    #expect(AXReader.sliderLimits(minimum: 2, maximum: 1, current: 2) == nil)
    var after = item
    after.state = "-16"
    #expect(after.confirmsSlider(from: item, amount: -16))
    #expect(!after.confirmsSlider(from: item, amount: -15))
    after.sliderRange = -20...42
    #expect(!after.confirmsSlider(from: item, amount: -16))
    after.sliderRange = nil
    #expect(!after.confirmsSlider(from: item, amount: -16))
}

@Test func resolveLongNamesUsingOnlyLiveDisputedIDs() throws {
    let desired = try #require(try StateGoals(targets, scene: filters))
    let alternative = ["Circle": "off", "Triangle": "on", "Square": "on"]
    let subjects = ["Circle", "Square"]
    let raw = ##"{"byID":[["#12","on"],["#4","off"]]}"##
    let resolved = try desired.resolving(subjects, against: alternative, reply: raw, in: filters)
    #expect(resolved.desired == alternative)
    for bad in [
        ##"{"byID":[["#4","off"]]}"##,
        ##"{"byID":[["#4","off"],["#4","off"]]}"##,
        ##"{"byID":[["#12","off"],["#4","off"]]}"##,
        ##"{"byID":[["#12","off"],["#5","on"]]}"##,
        ##"{"byID":[["#8","on"],["#12","off"]]}"##,
        ##"{"byID":[["#12","off"],["#4","on","off"]]}"##,
        ##"{"byID":[["#12","off"],["#4","on"]],"required":{}}"##,
        ##"{"byID":[["#12","off"],["#4","unclear"]]}"##,
    ] {
        #expect(throws: DiveError.self) {
            try desired.resolving(subjects, against: alternative, reply: bad, in: filters)
        }
    }
    #expect(throws: DiveError.self) { try desired.resolving(subjects, against: alternative, reply: raw) }
}

@Test func subjectIDsMustBeUniqueInThisObservation() throws {
    let rows = [
        Node(id: 9, label: "#12", kind: .toggle, state: "on"),
        Node(id: 12, label: "#9", kind: .toggle, state: "off"),
    ]
    let names = rows.map(\.label)
    let scene = Scene(scope: "files", nodes: rows)
    #expect(try StateGoals.subjects(names, in: scene) == ["#9": "#12", "#12": "#9"])
    let duplicate = Scene(scope: "files", nodes: rows + [Node(id: 9, label: "Apply", kind: .button)])
    #expect(throws: DiveError.self) { try StateGoals.subjects(names, in: duplicate) }
    #expect(throws: DiveError.self) { try StateGoals.subjects(["#9", "#9"], in: scene) }
    #expect(throws: DiveError.self) { try StateGoals.subjects(["#9", "Apply"], in: scene) }
}

private func measurements(_ labels: [String]) -> [Node] {
    labels.enumerated().map { Node(id: 7 + $0.offset * 2, label: $0.element, kind: .toggle, state: "off") }
}

@Test func namedReadingsKeepSignsUnitsAndTiesSeparate() throws {
    let labels = [
        "2026-01-02 | 产量 10.5kg | Delta: -8.2% | 备注 南",
        "2026-01-03 | Delta: 2% | 产量 9kg | 备注 北",
        "2026-01-04 | 产量 9.0kg | Delta: -1.3% | 备注 西",
    ]
    let fields = try #require(Comparison.orderedFields(measurements(labels)))
    #expect(fields == ["产量 [kg]": [["#9", "#11"], ["#7"]], "Delta [%]": [["#7"], ["#11"], ["#9"]]])
    let price = measurements(["Alpha; Unit Cost = $22.80", "Beta; Unit Cost = $6.97"])
    #expect(Comparison.orderedFields(price) == ["Unit Cost [$]": [["#9"], ["#7"]]])
}

@Test func malformedOrIncomparableColumnsOfferNoOrdering() {
    for values in [
        ["Price $1", "Price ¥2"], ["Unit 3kg", "Unit 7g"], ["Index 02", "Index 11"],
        ["Day 2020-02-21", "Day 2021-02-22"], ["Rate 2e8", "Rate 1e9"], ["Rate 1,200", "Rate 3,100"],
        ["View 5-10", "View 2-9"], ["Cost 6 | Cost 8", "Cost 9"], ["Count 1", "Count 1.0"],
        ["A · Cost 8", "B · Count 1"], ["Cost 17", "Cost 25", "Cost unknown"],
    ] {
        #expect(Comparison.orderedFields(measurements(values)) == nil)
    }
}

@Test func viewSpecificationNeverAppliesToSubmissionsOrMissingButtons() throws {
    let base = targets.replacingOccurrences(of: ##""after":"#17""##, with: ##""after":"#17","shown":"off""##)
    let group = try #require(try StateGoals(base, scene: filters))
    #expect(group.shown == "off")
    for malformed in [
        base.replacingOccurrences(of: "#17", with: ""),
        base.replacingOccurrences(of: ##""shown":"off""##, with: ##""shown":"keep""##),
    ] {
        #expect(throws: DiveError.self) { try StateGoals(malformed, scene: filters) }
    }
    var other = filters
    other.nodes[3] = Node(id: 17, label: "Submit", kind: .button)
    #expect(throws: DiveError.self) { try StateGoals(base, scene: other) }
}

private let materials = [
    "Elm | Strength 14MPa", "Ash | Strength 5MPa", "Pine | Strength 8MPa", "Cedar | Strength 6MPa",
]
private let rankRule = ##"{"scope":"rank","field":"Strength [MPa]","base":"keep","order":"min","count":2}"##

@Test func finalMeasurementEvidenceUsesCurrentProofKeysAndTheUnfilteredPopulation() throws {
    var rows = measurements(materials)
    rows[0].state = "on"
    rows[3].state = "on"
    let filter = Node(id: 16, label: "Shortlist", kind: .button)
    let original = Scene(scope: "parts", nodes: rows + [filter])
    rows[1].state = "on"
    let current = Scene(
        scope: "parts",
        nodes: [
            Node(id: 1, label: materials[2], kind: .toggle, state: "off"),
            Node(id: 2, label: "Shortlist", kind: .button, state: "selected"),
        ])
    let hidden = HiddenState.filtered(from: rows + [filter], by: filter, now: current)
    let facts = try #require(
        MeasuredOrder.evidence(
            now: current, reviewed: original, before: rows + [filter], hidden: hidden, changes: [materials[0]: "on"]))
    #expect(facts["ascending"] == ["Strength [MPa]": [["H2-on"], ["H4-on"], ["V1-off"], ["H1-on"]]])
    #expect(facts["excludingPriorChanges"] == ["Strength [MPa]": [["H2-on"], ["H4-on"], ["V1-off"]]])
    #expect(!String(describing: facts).contains("#"))
    let all = try #require(
        MeasuredOrder.evidence(
            now: original, reviewed: nil, before: [], hidden: [], changes: nil))
    #expect(all["ascending"] == ["Strength [MPa]": [["V9-off"], ["V13-on"], ["V11-off"], ["V7-on"]]])
    #expect(all["excludingPriorChanges"] == nil)
}

@Test func finalMeasurementEvidenceRejectsPartialStaleOrAmbiguousRows() throws {
    let rows = measurements(materials)
    let original = Scene(scope: "lab", nodes: rows)
    let current = Scene(scope: "lab", nodes: Array(rows.dropFirst()))
    let hidden = [HiddenState(label: materials[0], state: "off", key: "H1-off")]
    func valid(_ now: Scene, _ prior: Scene? = nil) -> Bool {
        MeasuredOrder.evidence(now: now, reviewed: prior, before: rows, hidden: hidden, changes: nil) != nil
    }
    #expect(valid(current, original))
    #expect(!valid(current))
    #expect(!valid(current, current))
    var modified = current
    modified.nodes[0].state = "on"
    #expect(!valid(modified, original))
    modified = current
    modified.nodes[0] = modified.nodes[1]
    #expect(!valid(modified, original))
    modified = current
    modified.truncated = true
    #expect(!valid(modified, original))
    modified.truncated = false
    modified.captureResumed = true
    #expect(!valid(modified, original))
    #expect(
        MeasuredOrder.evidence(
            now: current, reviewed: original, before: rows, hidden: [],
            changes: nil) == nil)
    #expect(
        MeasuredOrder.evidence(
            now: current, reviewed: original, before: rows, hidden: hidden,
            changes: [materials[0]: "on"]) == nil)
}

@Test func rankingRetainsPreviouslySelectedMembersInThePopulation() throws {
    var rows = measurements(materials)
    rows[0].state = "on"
    rows[3].state = "on"
    let scene = Scene(scope: "parts", nodes: rows)
    let changes = [materials[0]: "on"]
    let order = try #require(MeasuredOrder(rows, changes: changes))
    #expect(order.remaining == ["Strength [MPa]": [["#9"], ["#13"], ["#11"]]])
    let result = try #require(try StateGoals(rankRule, scene: scene, changes: changes))
    #expect(materials.map { result.desired[$0] } == ["on", "on", "off", "on"])
    let excluded = try #require(
        try StateGoals(rankRule.replacingOccurrences(of: "keep", with: "exclude"), scene: scene, changes: changes))
    #expect(materials.map { excluded.desired[$0] } == ["off", "on", "off", "on"])
    let whole = rankRule.replacingOccurrences(of: "keep", with: "all").replacingOccurrences(of: "min", with: "max")
    let highest = try #require(try StateGoals(whole, scene: scene))
    #expect(materials.map { highest.desired[$0] } == ["on", "off", "on", "off"])
    // A label vote against an exact, validated ranking must trigger review.
    var alternate = result.desired
    alternate[materials[3]] = "off"
    alternate[materials[2]] = "on"
    #expect(throws: DiveError.self) {
        try result.resolving(
            [materials[2], materials[3]], against: alternate, reply: ##"{"byID":[["#11","on"],["#13","off"]]}"##,
            in: scene)
    }
}

@Test func rankingDoesNotChooseThroughTiesOrStaleFacts() throws {
    var rows = measurements(["Amber; Temp -1°C", "Mica; Temp -1.0°C", "Stone; Temp 5°C"])
    let values = try #require(MeasuredOrder(rows, changes: nil))
    var rule: [String: Any] = ["field": "Temp [°C]", "order": "min", "count": 1, "base": "all"]
    #expect(throws: DiveError.self) { try values.targets(rule) }
    rule["count"] = 2
    #expect(try values.targets(rule) == ["#7": "on", "#9": "on", "#11": "off"])
    #expect(MeasuredOrder(rows, changes: [rows[0].label: "on"]) == nil)
    rows[1].state = "on"
    let next = try #require(MeasuredOrder(rows, changes: [rows[1].label: "on"]))
    rule["count"] = 1
    rule["base"] = "keep"
    #expect(try next.targets(rule) == ["#7": "on", "#9": "on", "#11": "off"])
}

@Test func rankingRejectsInventedScopesOrMixedAuthority() throws {
    let scene = Scene(scope: "parts", nodes: measurements(materials))
    let changes = [materials[0]: "off"]
    for (a, b) in [
        ("keep", "selected"), ("Strength [MPa]", "Strength"), ("min", "below"), (":2", ":true"), (":2", ":1.5"),
        (":2", ":0"), (":2", ":4"), (":2", ":-1"), (":2", ":2,\"ids\":[\"#8\"]"),
        ("\"field\":", "\"consent\":\"explicit\",\"field\":"),
        ("\"field\":", "\"states\":{},\"field\":"),
    ] {
        #expect(throws: DiveError.self) {
            try StateGoals(rankRule.replacingOccurrences(of: a, with: b), scene: scene, changes: changes)
        }
    }
    #expect(throws: DiveError.self) { try StateGoals(rankRule, scene: scene) }
    #expect(throws: DiveError.self) { try StateGoals(rankRule, scene: scene, changes: ["Unknown": "off"]) }
    #expect(throws: DiveError.self) { try StateGoals(rankRule, scene: scene, changes: [materials[2]: "on"]) }
}

private actor RankRepairModel: AgentModel {
    nonisolated let needsImage = false
    private(set) var requests = [String]()
    let repair: String
    init(_ repair: String) { self.repair = repair }
    func generate(_ query: AgentQuery, fragment: @escaping @MainActor (String) -> Void) async throws -> String {
        requests.append(query.purpose.rawValue)
        switch query.purpose {
        case .plan:
            return ##"{"op":"set","states":[{"id":"#7","name":"Elm | Strength 14MPa","to":"on"}],"checkAfter":true}"##
        case .criteria:
            guard !query.context.contains("checkAfter"), query.topics.contains("measureNames") else {
                throw AgentRecord.invalid
            }
            if query.topics.contains("repairRanking") {
                guard !query.context.contains("orderedFields"), !query.context.contains("Elm"),
                    query.image == nil, query.previous.isEmpty
                else { throw AgentRecord.invalid }
                return repair
            }
            guard query.context.contains("orderedFields"), query.context.contains("Elm") else {
                throw AgentRecord.invalid
            }
            return rankRule.replacingOccurrences(of: "keep", with: "ineligible")
        default: throw AgentRecord.invalid
        }
    }
}

@MainActor @Test func malformedRankGetsOnlyOneIndependentReadAndCannotBecomeAVote() async throws {
    let scene = Scene(scope: "test", nodes: measurements(materials))
    let world = FakeWindow()
    world.nodes = scene.nodes
    let rule = #"{"scope":"rank","field":"Strength [MPa]","base":"all","order":"max","count":1}"#
    for answer in [rule, rankRule, ##"{"scope":"group","states":{"#7":"on","#9":"off","#11":"off","#13":"off"}}"##] {
        let model = RankRepairModel(answer)
        let run = AgentRun(model: model, overlapReview: true)
        let goal = "Select only the strongest material"
        if answer == rule {
            let step = try await run.next(goal: goal, scene: scene, world: world)
            #expect(step == Intent(.click, "#7"))
            try run.validate(step, in: scene)
        } else {
            await #expect(throws: DiveError.self) { try await run.next(goal: goal, scene: scene, world: world) }
        }
        #expect(await model.requests.sorted() == ["criteria", "criteria", "plan"])
    }
}

private actor RuleDisagreement: AgentModel {
    nonisolated let needsImage = false
    private(set) var requests = [String]()
    let second: String
    init(_ second: String) { self.second = second }
    func generate(_ q: AgentQuery, fragment: @escaping @MainActor (String) -> Void) async throws -> String {
        requests.append(q.purpose.rawValue)
        switch q.purpose {
        case .plan:
            if q.context.contains("requiredStates") {
                return ##"{"op":"set","states":[["#7","Elm | Strength 14MPa","on"]],"checkAfter":true}"##
            }
            return ##"{"op":"set","states":[["#11","Pine | Strength 8MPa","on"]],"checkAfter":true}"##
        case .criteria:
            return #"{"scope":"rank","field":"Strength [MPa]","base":"all","order":"max","count":1}"#
        case .reconcile:
            guard q.image == nil, q.previous.isEmpty, q.context.contains("Strength [MPa]"),
                !q.context.contains("Pine"), !q.context.contains("Elm"),
                !q.context.contains("observations"), !q.context.contains("requiredStates"),
                q.topics.contains("measureNames"), q.instruction.contains("ADDITIONAL")
            else { throw AgentRecord.invalid }
            return second
        default: throw AgentRecord.invalid
        }
    }
}

@MainActor @Test func ruleDisputeNeedsANewPlanAndAnIdenticalReadingDespiteHiddenRows() async throws {
    let goal = "Select only the strongest material"
    let scene = Scene(scope: "test", nodes: measurements(materials))
    let good = #"{"scope":"rank","count":1,"base":"all","order":"max","field":"Strength [MPa]"}"#
    let world = FakeWindow()
    world.nodes = scene.nodes
    for reply in [
        good, good.replacingOccurrences(of: "max", with: "min"),
        good.replacingOccurrences(of: ":1", with: ":true"), #"{"scope":"other"}"#,
    ] {
        let model = RuleDisagreement(reply)
        let run = AgentRun(model: model, overlapReview: true)
        if reply == good {
            do {
                _ = try await run.next(goal: goal, scene: scene, world: world)
                Issue.record("A disputed action reached the native layer")
            } catch let change as AgentRun.Revision {
                try run.recover(change.reason)
            }
            let revised = try await run.next(goal: goal, scene: scene, world: world)
            #expect(revised == Intent(.click, "#7"))
            try run.validate(revised, in: scene)
            #expect(await model.requests.sorted() == ["criteria", "plan", "plan", "reconcile"])
        } else {
            await #expect(throws: DiveError.self) { try await run.next(goal: goal, scene: scene, world: world) }
            #expect(await model.requests.sorted() == ["criteria", "plan", "reconcile"])
        }
        #expect(world.actions.isEmpty)
    }
}

// Drive a complete correction with a deliberately wrong first plan. A
// correct page alone must not override a final independent objection.
private actor CorrectionReview: AgentModel {
    nonisolated let needsImage = false
    private(set) var calls = [AgentQuery.Purpose]()
    private(set) var finalRead: AgentQuery?

    func generate(_ q: AgentQuery, fragment: @escaping @MainActor (String) -> Void) async throws -> String {
        calls.append(q.purpose)
        switch q.purpose {
        case .plan:
            if q.topics.contains("requiredStates") {
                return
                    ##"{"op":"set","states":[["#9","Ash | Strength 5MPa","on"]],"after":{"id":"#16","name":"Unselected"},"checkAfter":true}"##
            }
            return
                ##"{"op":"set","states":[["#11","Pine | Strength 8MPa","on"]],"after":{"id":"#16","name":"Unselected"},"checkAfter":true}"##
        case .criteria:
            return
                ##"{"scope":"rank","field":"Strength [MPa]","base":"keep","order":"min","count":2,"after":"#16","shown":"off"}"##
        case .reconcile:
            return #"{"scope":"rank","field":"Strength [MPa]","base":"keep","order":"min","count":2}"#
        case .verify:
            finalRead = q
            return #"{"status":"more","summary":"Selection disputed"}"#
        default: throw AgentRecord.invalid
        }
    }
}

@MainActor @Test func aDisputedCorrectionGetsCompleteProofWithoutVetoingTheReviewer() async throws {
    let goal = "Keep what you just changed and select the two weakest remaining samples. Show Unselected."
    var rows = measurements(materials)
    rows[0].state = "on"
    rows[3].state = "on"
    let filter = Node(id: 16, label: "Unselected", kind: .button)
    var scene = Scene(scope: "samples", nodes: rows + [filter])
    let memory = TaskMemory(), model = CorrectionReview(), world = Studio()
    _ = memory.recall(scene.scope)
    memory.save(
        scope: scene.scope, goal: "Select Elm then all the others", result: "paused",
        effects: [
            TaskEffect(
                id: 1, operation: "click", target: materials[0], effect: "changed", verified: true, postState: "on")
        ],
        interruptedViews: ViewNotes())
    let run = AgentRun(model: model, memory: memory, overlapReview: true)
    do {
        _ = try await run.next(goal: goal, scene: scene, world: world)
        Issue.record("Disagreement must require a new proposal")
    } catch let change as AgentRun.Revision {
        try run.recover(change.reason)
    }
    for index in [1, 4] {
        let node = scene.nodes[index]
        let step = try await run.next(goal: goal, scene: scene, world: world)
        #expect(step == Intent(.click, "#\(node.id)"))
        try run.validate(step, in: scene)
        run.willApply(in: scene)
        if node.kind == .toggle {
            scene.nodes[index].state = "on"
        } else {
            scene.nodes = [
                Node(id: 1, label: materials[2], kind: .toggle, state: "off"),
                Node(id: 2, label: filter.label, kind: .button, state: "selected"),
            ]
        }
        run.applied(step, target: node, evidence: .verified("confirmed"))
    }
    let done = try await run.next(goal: goal, scene: scene, world: world)
    #expect(done.op == .done)
    let result = try await run.check(scene: scene, world: world)
    #expect(result.status == .unsure)
    let query = try #require(await model.finalRead)
    #expect(!query.topics.contains("orderedFields") && !query.topics.contains("requiredStates"))
    #expect(!query.context.contains("Select Elm then"))
    #expect(query.instruction.contains("excludingPriorChanges"))
    let item = try #require(try JSONSerialization.jsonObject(with: Data(query.context.utf8)) as? [String: Any])
    let facts = try #require(item["measuredEvidence"] as? [String: [String: [[String]]]])
    #expect(facts["excludingPriorChanges"] == ["Strength [MPa]": [["H2-on"], ["H4-on"], ["V1-off"]]])
    #expect((item["beforeViewChange"] as? [[String: String]])?.count == 3)
    #expect(await model.calls.last == .verify)
    run.close("paused")
}

@Test func explicitPositionsApplyToEverySubsetInEitherDirection() throws {
    // Generate every nonempty subset. Pre-existing states and original
    // record order must not supply a hidden filter or tie-breaker.
    let levels = [-17, 50, 0, 3, -2, 19]
    var rows = measurements(levels.enumerated().map { "Lot \($0.offset) | Delta \($0.element)kg" })
    rows[1].state = "on"
    rows[2].state = "on"
    let old = [rows[1].label: "on"]
    for mode in ["all", "keep", "exclude"] {
        let ranking = try #require(MeasuredOrder(rows, changes: old))
        for ascending in [true, false] {
            let eligible = levels.indices.filter { mode == "all" || $0 != 1 }.sorted {
                ascending ? levels[$0] < levels[$1] : levels[$0] > levels[$1]
            }
            for mask in 1..<(1 << eligible.count) {
                let wanted = eligible.indices.filter { mask & (1 << $0) != 0 }
                let actual = try ranking.targets([
                    "field": "Delta [kg]", "base": mode, "order": ascending ? "min" : "max",
                    "positions": wanted.map { $0 + 1 },
                ])
                let selected = Set(wanted.map { eligible[$0] })
                for index in levels.indices {
                    let enabled = selected.contains(index) || (index == 1 && mode == "keep")
                    #expect(actual["#\(rows[index].id)"] == (enabled ? "on" : "off"))
                }
            }
        }
    }
}

@Test func positionsRejectAmbiguityInvalidValuesAndPartialTies() throws {
    var rows = measurements(["A | Cost $7", "B | Cost $11", "C | Cost $7.0", "D | Cost $19"])
    rows[3].state = "on"
    let order = try #require(MeasuredOrder(rows, changes: [rows[3].label: "on"]))
    func rule(_ entries: [Any]) -> [String: Any] {
        ["field": "Cost [$]", "order": "min", "positions": entries, "base": "keep"]
    }
    let both = try order.targets(rule([1, 2]))
    #expect(both == ["#7": "on", "#9": "off", "#11": "on", "#13": "on"])
    for bad: [Any] in [
        [], [1], [2, 3], [1, 2, 4], [3, 3], [0], [-1], [false], [true, 2], ["3"], [1.25], [2, 1], [NSNull()],
    ] {
        #expect(throws: DiveError.self) { try order.targets(rule(bad)) }
    }
    var mixed = rule([3])
    mixed["count"] = 1
    #expect(throws: DiveError.self) { try order.targets(mixed) }
}

@Test func rankedPositionsReachTheSameIndependentRuleCheckAsCounts() throws {
    let scene = Scene(scope: "labs", nodes: measurements(materials))
    let raw = #"{"scope":"rank","field":"Strength [MPa]","base":"all","positions":[1,3],"order":"max"}"#
    let target = try #require(try StateGoals(raw, scene: scene))
    #expect(target.ranked && target.desired[materials[0]] == "on" && target.desired[materials[3]] == "on")
    let follow = #"{"scope":"rank","positions":[1,3],"field":"Strength [MPa]","order":"max","base":"all"}"#
    try target.confirmRanking(follow)
    #expect(throws: DiveError.self) {
        try target.confirmRanking(follow.replacingOccurrences(of: "[1,3]", with: "[1,2]"))
    }
}

private func stations() -> Scene {
    // A different coordinate layout and AX traversal order. The highest
    // value belongs to the middle station, not the first observation.
    var rows = measurements([
        "Lark | East 11.1kW | West 10.0kW | Load 5%",
        "Ibis | East 9.3kW | West 12.9kW | Load 0%",
        "Kite | East 13kW | West 18kW | Load 3%",
        "Pine | East 24.5kW | West 24.2kW | Load 9%",
        "Teak | East 4.4kW | West 1.1kW | Load 5%",
    ])
    for i in rows.indices { rows[i].frame = CGRect(x: 40 * i, y: 8, width: 32, height: 16) }
    rows[2].state = "on"
    return Scene(
        scope: "energy", nodes: [rows[2], rows[4], rows[1], rows[0], rows[3]],
        image: Data([17]), bounds: CGRect(x: 0, y: 0, width: 201, height: 51))
}

@Test func relativeSelectionUsesEveryRequestedOffsetAndRechecksTheFullLayout() throws {
    let view = stations()
    let raw =
        #"{"scope":"rank","field":"West [kW]","order":"max","positions":[2],"base":"all","offsets":[-2,1,2]}"#
    let goal = try #require(try StateGoals(raw, scene: view))
    let selected = goal.desired.filter { $0.value == "on" }.keys
    #expect(Set(selected) == Set([1, 3, 4].map { view.nodes[$0].label }))
    let action = Intent(.click, "#7")
    try goal.check(action, scene: view, effects: [])
    var same = view
    same.nodes.reverse()
    try goal.check(action, scene: same, effects: [])
    for error in 0..<5 {
        var changed = view
        switch error {
        case 0:
            changed.nodes[2].frame = view.nodes[4].frame
            changed.nodes[4].frame = view.nodes[2].frame
        case 1: changed.nodes[2].state = "on"
        case 2: changed.nodes[4].frame = .zero
        case 3:
            // A rotation can preserve the exact name sequence yet remove
            // the requested left/right relationship.
            changed.bounds = CGRect(x: 0, y: 0, width: 52, height: 201)
            for i in changed.nodes.indices {
                changed.nodes[i].frame = CGRect(x: 8, y: view.nodes[i].frame.minX, width: 16, height: 32)
            }
            #expect(VisibleOrder(changed)?.items.map(\.label) == VisibleOrder(view)?.items.map(\.label))
        default: changed.captureResumed = true
        }
        #expect(throws: DiveError.self) { try goal.check(action, scene: changed, effects: []) }
    }
    // A state change with a verified receipt advances the expected input.
    var next = view
    next.nodes[3].state = "on"
    let effect = TaskEffect(
        id: 1, operation: "click", target: next.nodes[3].label,
        effect: "updated", verified: true, postState: "on")
    try goal.check(Intent(.click, "#13"), scene: next, effects: [effect])
}

@Test func offsetsNeverWrapDropMissingMembersOrActAsTieBreakers() throws {
    let view = stations()
    let order = try #require(MeasuredOrder(view.nodes, changes: nil))
    let geometry = try #require(VisibleOrder(view))
    let rule: [String: Any] = ["field": "Load [%]", "order": "max", "count": 1, "base": "all", "offsets": [-3, 0, 1]]
    let actual = try order.targets(rule, layout: geometry)
    #expect(actual == ["#7": "on", "#9": "off", "#11": "off", "#13": "on", "#15": "on"])
    #expect(throws: DiveError.self) { try order.targets(rule) }
    for offsets: [Any] in [[0, 2], [-4], [], [1, 1], [1, 0], [true], [1.5], ["0"], [NSNull()]] {
        var invalid = rule
        invalid["offsets"] = offsets
        #expect(throws: DiveError.self) { try order.targets(invalid, layout: geometry) }
    }
    for count in [2, 3] {
        var tied = rule
        tied["count"] = count
        #expect(throws: DiveError.self) { try order.targets(tied, layout: geometry) }
    }
}

@Test func restrictingAndCalculatingHappenBeforeRankingWithTheCorrectUnits() throws {
    let view = stations()
    let prior = [view.nodes[0].label: "on"]
    let order = try #require(MeasuredOrder(view.nodes, changes: prior))
    var rule: [String: Any] = [
        "field": "East [kW]", "subtract": "West [kW]", "order": "min", "count": 2, "base": "keep",
    ]
    #expect(try order.targets(rule) == ["#7": "off", "#9": "on", "#11": "on", "#13": "on", "#15": "off"])
    rule["where"] = ["field": "Load [%]", "op": "gt", "reference": "justChecked"]
    #expect(try order.targets(rule) == ["#7": "on", "#9": "off", "#11": "on", "#13": "on", "#15": "off"])
    rule["count"] = 1
    rule["order"] = "max"
    #expect(try order.targets(rule) == ["#7": "off", "#9": "off", "#11": "on", "#13": "off", "#15": "on"])
    for bad: Any in ["Load [%]", "East [kW]", "Unknown [kW]", 0] {
        rule["subtract"] = bad
        #expect(throws: DiveError.self) { try order.targets(rule) }
    }
}

@Test func aThresholdNeverComesFromTheModelOrAnAmbiguousEdit() throws {
    var rows = stations().nodes
    rows[1].state = "on"
    let changes = [rows[0].label: "on", rows[1].label: "on"]
    let both = try #require(MeasuredOrder(rows, changes: changes))
    let one = try #require(MeasuredOrder(rows, changes: [rows[2].label: "off"]))
    var rule: [String: Any] = ["field": "East [kW]", "order": "min", "base": "exclude", "count": 1]
    rule["where"] = ["field": "Load [%]", "op": "lt", "reference": "justChecked"]
    #expect(throws: DiveError.self) { try both.targets(rule) }
    #expect(throws: DiveError.self) { try one.targets(rule) }
    rule["where"] = ["field": "West [kW]", "op": "ge", "reference": "justUnchecked"]
    #expect(try one.targets(rule) == ["#7": "off", "#9": "off", "#11": "on", "#13": "off", "#15": "off"])
    for bad in [
        ["field": "West [kW]", "op": "ge", "reference": "#11"],
        ["field": "Load [%]", "op": "gt", "reference": "justUnchecked", "value": "0"],
        ["field": "Load [%]", "op": "ne", "reference": "justUnchecked"],
        ["field": "East", "op": "ge", "reference": "justUnchecked"],
    ] {
        rule["where"] = bad
        #expect(throws: DiveError.self) { try one.targets(rule) }
    }
}

private actor IndependentMeasurements: AgentModel {
    nonisolated let needsImage = true
    enum Response { case correct, other, omission, injected }
    var reads = [AgentQuery]()
    let response: Response
    init(_ response: Response) { self.response = response }

    func generate(_ q: AgentQuery, fragment: @escaping @MainActor (String) -> Void) async throws -> String {
        switch q.purpose {
        case .plan:
            // Omit the current selection, which needs no click but still
            // has to be included in the verified result.
            if response == .omission {
                return
                    ##"{"op":"set","states":[["#7","Lark | East 11.1kW | West 10.0kW | Load 5%","on"],["#11","Kite | East 13kW | West 18kW | Load 3%","off"]],"checkAfter":true}"##
            }
            return
                ##"{"op":"set","states":[["#7","Lark | East 11.1kW | West 10.0kW | Load 5%","on"]],"checkAfter":true}"##
        case .criteria:
            reads.append(q)
            if response == .injected {
                return
                    #"{"scope":"rank","field":"East [kW]","base":"all","count":1,"order":"max","consent":"explicit"}"#
            }
            if response == .other {
                return ##"{"scope":"group","states":{"#7":"on","#9":"off","#11":"on","#13":"off","#15":"off"}}"##
            }
            return
                #"{"scope":"rank","field":"East [kW]","base":"all","count":1,"order":"max","offsets":[-3,-1]}"#
        case .reconcile:
            reads.append(q)
            return #"{"scope":"rank","field":"East [kW]","base":"all","count":1,"order":"max","offsets":[-3]}"#
        default: throw AgentRecord.invalid
        }
    }
}

@MainActor @Test func headerReviewHasNoValuesAndCannotLoseAnUnchangedWinner() async throws {
    for mode in [IndependentMeasurements.Response.correct, .omission, .other, .injected] {
        let model = IndependentMeasurements(mode)
        let scene = stations(), world = FakeWindow()
        world.nodes = scene.nodes
        let run = AgentRun(model: model, overlapReview: true)
        let goal =
            mode == .other
            ? "Select only Lark and Kite."
            : "Select only the stations one and three places left of the largest East output."
        if mode == .correct || mode == .other {
            let proposal = try await run.next(goal: goal, scene: scene, world: world)
            #expect(proposal == Intent(.click, "#7"))
            try run.validate(proposal, in: scene)
        } else {
            await #expect(throws: DiveError.self) { try await run.next(goal: goal, scene: scene, world: world) }
        }
        let reads = await model.reads
        #expect(reads.count == (mode == .omission ? 2 : 1))
        for request in reads {
            if request.purpose == .criteria {
                #expect(request.context.contains("11.1kW") && request.context.contains("Ibis"))
                #expect(request.instruction.contains("offsets") && request.instruction.contains("states"))
                #expect(!request.context.contains("checkAfter") && !request.context.contains("requiredStates"))
                continue
            }
            #expect(request.image == nil && request.previous.isEmpty)
            #expect(request.context.contains("left to right") && request.context.contains("East [kW]"))
            #expect(!request.context.contains("11.1") && !request.context.contains("Ibis"))
            #expect(!request.context.contains("#7") && !request.context.contains("observations"))
            #expect(request.instruction.contains("offsets"))
        }
        #expect(world.actions.isEmpty)
        run.close("done")
    }
}

@Test func explicitTotalsCountTheResultAndSurviveDisputes() throws {
    let review = targets.replacingOccurrences(of: #""scope":"group""#, with: #""scope":"group","totalOn":2"#)
    let result = try #require(try StateGoals(review, scene: filters))
    let proposal =
        ##"{"op":"set","totalOn":2,"states":[["#8","Triangle","on"],["#12","Square","off"]],"checkAfter":true}"##
    #expect(AgentRecord.isControlPlan(proposal))
    let plan = try ControlPlan(proposal, scene: filters)
    try result.check(plan)
    // This vote matches the whole alternative but violates the requested
    // total, so neither of the competing proposals may be silently edited.
    let alternative = ["Circle": "off", "Triangle": "on", "Square": "off"]
    #expect(throws: DiveError.self) {
        try result.resolving(["Circle"], against: alternative, reply: #"{"required":"off"}"#)
    }
    for amount in ["-1", "0", "1", "3", "4", "1.5", "false", "true", "null", "\"2\"", "[]"] {
        let bad = "\"totalOn\":" + amount
        #expect(throws: DiveError.self) {
            try StateGoals(review.replacingOccurrences(of: "\"totalOn\":2", with: bad), scene: filters)
        }
        #expect(throws: DiveError.self) {
            try ControlPlan(proposal.replacingOccurrences(of: "\"totalOn\":2", with: bad), scene: filters)
        }
    }
    #expect(throws: DiveError.self) {
        try ControlPlan(proposal.replacingOccurrences(of: "true", with: "false"), scene: filters)
    }
}

@Test func checkedTotalDiffersFromAdditionalWinnersAndFromClickCount() throws {
    var rows = measurements(materials)
    rows[0].state = "on"
    rows[3].state = "on"
    let changes = [rows[0].label: "on"]
    let scene = Scene(scope: "supplies", nodes: rows)
    let request = rankRule.replacingOccurrences(of: #""count":2"#, with: #""count":2,"totalOn":3"#)
    #expect(StateGoals.usesRanking(request))
    let goal = try #require(try StateGoals(request, scene: scene, changes: changes))
    #expect(goal.desired.values.filter({ $0 == "on" }).count == 3)
    #expect(throws: DiveError.self) {
        try StateGoals(
            request.replacingOccurrences(of: #""totalOn":3"#, with: #""totalOn":2"#), scene: scene, changes: changes)
    }
    let clearing =
        ##"{"op":"set","totalOn":0,"states":[["#7","Elm | Strength 14MPa","off"],["#13","Cedar | Strength 6MPa","off"]],"checkAfter":true}"##
    #expect(try ControlPlan(clearing, scene: scene).outcomes.values.allSatisfy({ $0 == "off" }))
}

private actor MissingWinner: AgentModel {
    nonisolated let needsImage = false
    func generate(_ q: AgentQuery, fragment: @escaping @MainActor (String) -> Void) async throws -> String {
        switch q.purpose {
        case .plan:
            return ##"{"op":"set","states":[["#4","Circle","off"]],"checkAfter":true}"##
        case .criteria:
            // The planner and reader agree on the wrong set. The numeric
            // condition supplied by the reader gives an independent veto.
            return ##"{"scope":"group","totalOn":2,"states":{"#4":"off","#8":"off","#12":"on"}}"##
        default: throw AgentRecord.invalid
        }
    }
}

@MainActor @Test func aWrongTotalBlocksTheFirstProposalEvenWithAgreement() async throws {
    let world = FakeWindow(), memory = TaskMemory()
    world.nodes = filters.nodes
    _ = memory.recall(filters.scope)
    memory.save(scope: filters.scope, goal: "Inspect the panel", result: "done", effects: [])
    let run = AgentRun(model: MissingWinner(), memory: memory, overlapReview: true)
    do {
        _ = try await run.next(goal: "Keep only the last two shapes.", scene: filters, world: world)
        Issue.record("A partial set passed the explicit total")
    } catch let error as DiveError {
        #expect(error.message.contains("总数"))
    }
    #expect(world.actions.isEmpty)
    run.close("done")
}
