import Foundation
import AppKit
import os
import Testing
@testable import DiveMax

@Test func onlyOppositeKnownValuesConfirmAToggle() {
    #expect(AXReader.toggleState(nil).isEmpty)
    #expect(AXReader.toggleState(-1).isEmpty)
    #expect(AXReader.toggleState(2).isEmpty)
    #expect(AXReader.toggleState(0.5).isEmpty)
    #expect(AXReader.toggleState(0) == "off")
    #expect(AXReader.toggleState(1) == "on")
    func item(_ state: String, _ id: Int = 5, _ title: String = "控件", _ kind: Node.Kind = .toggle) -> Node {
        Node(id: id, label: title, kind: kind, state: state)
    }
    let on = item("on"), off = item("off")
    #expect(on.confirmsToggle(from: off) && off.confirmsToggle(from: on))
    for other in [on, item(""), item("mixed"), item("off", 6), item("off", 5, "其他"), item("off", 5, "控件", .button)] {
        #expect(!on.confirmsToggle(from: other) && !other.confirmsToggle(from: on))
    }
}

@Test func mergingLabelsRequiresTextAndGeometry() {
    let r = CGRect(x: -460, y: 12, width: 55, height: 21)
    let a = Node(id: 1, label: "Ａ B", kind: .label, frame: r)
    let inside = Node(id: 2, label: "ab", kind: .vision, frame: r.insetBy(dx: 1, dy: 1))
    let other = Node(id: 3, label: "cx", kind: .vision, frame: r)
    let far = Node(id: 4, label: "ab", kind: .vision, frame: r.offsetBy(dx: 100, dy: 0))
    #expect(a.overlapsLabel(of: inside))
    #expect(!a.overlapsLabel(of: far) && !a.overlapsLabel(of: other))
    let merged = combineNodes([a], [inside, other, far])
    #expect(merged.count == 3)
    #expect(merged.first?.id == a.id && merged.first?.kind == .vision && merged.first?.frame == inside.frame)
}

@Test func exactScopeAndNumbering() throws {
    let bounds = CGRect(x: -1400, y: 350, width: 1200, height: 850)
    let result = Frame.rect(CGRect(x: 0.2, y: 0.25, width: 0.3, height: 0.5), in: bounds)
    #expect(result == CGRect(x: -1160, y: 562.5, width: 360, height: 425))
    let a = Node(id: 1, label: "设置", kind: .button, frame: result)
    let v = Node(id: 0, label: "设置", kind: .vision, frame: result.insetBy(dx: 10, dy: 10))
    let second = Node(id: 0, label: "设置", kind: .vision, frame: CGRect(x: 30, y: 60, width: 43, height: 14))
    let scene = Scene(scope: "w", nodes: combineNodes([a], [v, second]))
    #expect(scene.nodes.count == 2)
    #expect(try scene.resolve("#1").kind == .button)
    #expect(try scene.resolve("#2").kind == .vision)
    #expect(throws: DiveError.self) { try scene.resolve("设置") }
}

@Test func policyDeniesOrConfirmsAtDispatch() {
    let run = { (intent: Intent, node: Node?, model: Bool) -> Review in
        Policy.review(intent, target: node, viaModel: model, sandbox: false)
    }
    let destructive = Node(id: 1, label: "永久删除", kind: .button)
    let innocent = Node(id: 1, label: "更改颜色", kind: .button)
    let faint = Node(id: 2, label: "更改颜色", kind: .vision, state: "需核对")
    #expect(run(Intent(.click, "#1"), innocent, false) == .allow)
    #expect(run(Intent(.click, "#1"), destructive, false) != .allow)
    #expect(run(Intent(.click, "#1"), innocent, true) != .allow)
    #expect(run(Intent(.click, "#2"), faint, true) == .deny("文字识别把握不足，请手动点击高亮位置"))
    #expect(run(Intent(.launch, "terminal"), nil, false) != .allow)
    #expect(run(Intent(.key, "cmd+q"), nil, false) != .allow)
    #expect(run(Intent(.type, "x\n"), Node(id: 1, label: "name", kind: .field, focused: true), false) != .allow)
    #expect(Policy.blocked("com.apple.Terminal"))
    #expect(Policy.blocked("Keychain Access"))
    #expect(Policy.sensitive("chrome://settings/payments"))
}

@Test func plannerEnvelopes() throws {
    let secret = Node(id: 1, label: "密码", kind: .field)
    let scene = Scene(
        scope: "private", nodes: [secret, Node(id: 2, label: "选择", kind: .button)], image: Data("notshared".utf8))
    let model = HTTPPlanner(options: ModelOptions(token: "local-test-only"))
    let req = try model.request(goal: "选一下", scene: scene, history: [])
    let body = String(decoding: try #require(req.httpBody), as: UTF8.self)
    #expect(!body.contains("密码") && !body.contains("local-test-only") && !body.contains("base64"))
    #expect(body.contains("选择"))
    #expect(throws: DiveError.self) { try model.request(goal: "输入密码", scene: scene, history: []) }
    #expect(throws: DiveError.self) { try ModelOptions(endpoint: "http://test.example").url() }
    #expect(throws: DiveError.self) { try ModelOptions(endpoint: "https://abc:x@test.example").url() }
    #expect(throws: DiveError.self) { try ModelOptions(endpoint: "https://test.example/?token=x").url() }
    func decoded(_ reply: String) throws -> Intent {
        let message = ["choices": [["message": ["content": reply]]]]
        return try HTTPPlanner.parse(JSONSerialization.data(withJSONObject: message), scene: scene)
    }
    #expect(try decoded(##"{"op":"click","value":"#2"}"##) == Intent(.click, "#2"))
    for invalid in [
        ##"{"op":"click","value":"#1"}"##, ##"{"op":"click","value":"#3"}"##,
        ##"{"op":"click","value":"#2","cmd":"invalid"}"##, ##"{"op":"launch","value":"计算器"}"##,
        ##"{"op":"exec","value":"bad"}"##, ##"{"op":"click","value":"选择"}"##, "[]", "no",
    ] {
        #expect(throws: DiveError.self) { try decoded(invalid) }
    }
}

@MainActor
final class FakeWindow: Surface {
    var sandbox = false
    var nodes = [Node(id: 1, label: "发布", kind: .button)]
    var scope = "a"
    var actions = [Intent]()
    var evidence = ResultCheck.verified("ok")
    var scenes = 0
    var samples = [Scene]()
    var finished = false
    var marks = [Int]()
    var onMark: (() -> Void)?
    var background = false
    func start() async throws {}
    func planIsStale(_ evidence: Scene) async throws -> Bool {
        evidence.scope != scope || evidence.nodes != nodes
    }
    func observe(vision: TextScan, image: Bool) async throws -> Scene {
        scenes += 1
        if !samples.isEmpty { return samples.removeFirst() }
        return Scene(scope: scope, nodes: nodes)
    }
    func mark(_ items: [Node], numbered: Bool) throws {
        if background { throw DiveError("目标不在前台") }
        marks = items.map(\.id)
        onMark?()
    }
    func apply(_ step: Intent, to target: Node?, in scene: Scene) async throws {
        guard scene.nodes == nodes else { throw DiveError("stale") }
        actions.append(step)
    }
    func verify(_ step: Intent, target: Node?, before: Scene) async throws -> ResultCheck { evidence }
    func finish(keepMarks: Bool) {
        finished = true
        if !keepMarks { marks = [] }
    }
}

@MainActor @Test func staleApprovalCannotMove() async throws {
    let p = Pilot(), w = FakeWindow()
    p.submit("点击发布", to: w, options: .init(pace: .fast))
    try await waitUntil { p.approval != nil }
    let old = try #require(p.approval?.id)
    p.cancel()
    p.submit("点击发布", to: w, options: .init(pace: .fast))
    try await waitUntil { p.approval != nil }
    p.accept(old)
    #expect(w.actions.isEmpty && p.approval != nil)
    let now = try #require(p.approval?.id)
    w.nodes[0] = Node(id: 1, label: "替换", kind: .button)
    p.accept(now)
    try await waitUntil { !p.active }
    #expect(p.status == "stale" && p.firstActionMS == nil)
    #expect(w.actions.isEmpty && w.finished)
}

@MainActor @Test func previewAndUnknownEffect() async throws {
    let p = Pilot(), w = FakeWindow()
    w.nodes[0] = Node(id: 1, label: "调整", kind: .button)
    p.submit("点击调整；向下滚动", to: w, options: .init(pace: .fast, preview: true))
    try await waitUntil { !p.active }
    #expect(w.actions.isEmpty && w.marks == [1] && w.scenes == 1)
    w.evidence = .unknown
    p.submit("点击调整；向下滚动", to: w, options: .init(pace: .fast))
    try await waitUntil { !p.active }
    #expect(w.actions.count == 1 && p.receipts.last?.level == .pending)
}

@MainActor @Test func oldNumberDoesNotAuthorizeDifferentWindow() async throws {
    let p = Pilot(), w = FakeWindow()
    p.submit("显示编号", to: w, options: .init(pace: .fast))
    try await waitUntil { !p.active }
    w.scope = "b"
    p.submit("点击第一个", to: w, options: .init(pace: .fast))
    try await waitUntil { !p.active }
    #expect(p.receipts.last?.level == .failed && w.actions.isEmpty)
}

private struct RepeatPlanner: Planner {
    let needsImage = false
    func next(goal: String, scene: Scene, history: [String]) async throws -> Intent { Intent(.click, "#1") }
}

@MainActor @Test func repeatProtection() async throws {
    let p = Pilot(), w = FakeWindow()
    w.sandbox = true
    p.submit("做个测试", to: w, options: .init(pace: .fast, planner: RepeatPlanner()))
    try await waitUntil { !p.active }
    #expect(p.status.contains("重复") && w.actions.count == 1)
}

private struct ChooseFirst: Planner {
    let needsImage = false
    let selectsOne = true
    func next(goal: String, scene: Scene, history: [String]) async throws -> Intent {
        #expect(goal == "换成临海的景色")
        return Intent(.click, "#2")
    }
}

@MainActor @Test func acceptsMixedPlan() async throws {
    let pilot = Pilot(), studio = Studio()
    pilot.submit("换成临海的景色，然后把标题改为「新海岸」", to: studio, options: .init(pace: .fast, planner: ChooseFirst()))
    try await waitUntil { !pilot.active }
    #expect(studio.poster.place == .sea && studio.poster.title == "新海岸")
    #expect(pilot.steps == 4)
    #expect(pilot.receipts.allSatisfy { $0.level == .verified })
}

@MainActor @Test func waitForAppearanceAndCancel() async throws {
    let p = Pilot(), w = FakeWindow()
    w.nodes = []
    p.submit("等到微风出现；点击微风", to: w, options: .init(pace: .fast))
    try await waitUntil { w.scenes == 1 }
    w.nodes = [Node(id: 1, label: "微风", kind: .button)]
    try await waitUntil { !p.active }
    #expect(w.scenes >= 3 && w.actions.count == 1)
    w.nodes = []
    p.submit("等到微风出现；点击微风", to: w, options: .init(pace: .fast))
    try await sleepMS(25)
    p.cancel()
    w.nodes = [Node(id: 1, label: "微风", kind: .button)]
    try await sleepMS(150)
    #expect(w.actions.count == 1 && p.receipts.last?.level == .stopped)
}

@Test func compoundFieldNames() {
    #expect(Commands.parse("在收件框里输入「夜空」") == [Intent(.focus, "收件框"), Intent(.type, "夜空")])
    #expect(
        Commands.parse("把文稿名改成「你好，然后再见」") == [Intent(.focus, "文稿名"), Intent(.key, "cmd+a"), Intent(.type, "你好，然后再见")])
    #expect(Commands.parse("输入「把颜色改为蓝色」") == [Intent(.type, "把颜色改为蓝色")])
    #expect(Commands.agenda("点击海岸；停止", semantic: true) == nil)
    #expect(Commands.agenda("点击海岸；不认识", semantic: false) == nil)
    #expect(Commands.agenda("输入「引号未闭合", semantic: true) == nil)
}

@Test func scansOnlyWhenNeeded() {
    func scan(_ op: Op, _ target: String = "") -> TextScan {
        TextScan.needed(for: .action(Intent(op, target)), enabled: true)
    }
    #expect(scan(.type, "山川") == .none)
    #expect(scan(.key, "cmd+a") == .none)
    #expect(scan(.focus, "标题") == .none)
    #expect(scan(.mark, "Amber Lake") == .match("Amber Lake"))
    #expect(scan(.click, "#2") == .full)
    #expect(scan(.mark, "山中小屋") == .match("山中小屋"))
    #expect(scan(.show) == .full)
    #expect(TextScan.needed(for: .choose("看一看"), enabled: false) == .none)
    #expect(TextScan.needed(for: .choose("看一看"), enabled: true) == .full)
}

@Test func nativeControlsTakePrecedenceOverOCR() {
    let press = TextScan.needed(for: .action(Intent(.click, "海岸")), enabled: true)
    let mark = TextScan.needed(for: .action(Intent(.mark, "海岸")), enabled: true)
    let control = Node(id: 1, label: "海岸", kind: .button)
    let label = Node(id: 2, label: "海 岸", kind: .label)
    #expect(press.afterControls([control]) == .none)
    #expect(press.afterControls([control, label]) == .none)
    #expect(press.afterControls([label]) == press)
    #expect(mark.afterControls([label]) == .none)
    #expect(press.afterControls([]) == .match("海岸", needsPress: true))
    #expect(TextScan.full.afterControls([control]) == .full)
    #expect(TextScan.match("海").afterControls([control]) == .match("海"))
}

private struct SlowMarkPlanner: Planner {
    let needsImage = false
    func next(goal: String, scene: Scene, history: [String]) async throws -> Intent {
        try await sleepMS(90)
        return Intent(.mark, "#1")
    }
}

@MainActor @Test func changedSceneDoesNotShowStaleProposal() async throws {
    for changeScope in [false, true] {
        let pilot = Pilot(), world = FakeWindow()
        pilot.submit("指出目标位置", to: world, options: .init(pace: .fast, planner: SlowMarkPlanner()))
        try await waitUntil { world.scenes == 1 }
        if changeScope { world.scope = "new-window" } else { world.nodes[0] = Node(id: 1, label: "新目标", kind: .button) }
        try await waitUntil { !pilot.active }
        #expect(world.marks.isEmpty && world.actions.isEmpty && pilot.approval == nil)
        #expect(pilot.receipts.last?.level == .failed)
    }
}

@Test func switchingEndpointsForgetsMediaAndCredentials() {
    var live = LiveOptions(token: "fixture", shareImage: true, shareAudio: true)
    live.gateway = "wss://example.test/live"
    #expect(live.token.isEmpty && !live.shareAudio && !live.shareImage)
    live.token = "fixture"
    live.shareImage = true
    live.vendor = .gemini
    #expect(live.token.isEmpty && live.gateway.isEmpty && !live.shareImage && live.model == LiveVendor.gemini.model)
    var model = ModelOptions(token: "fixture", shareImage: true)
    model.endpoint = "https://example.test/chat"
    #expect(model.token.isEmpty && !model.shareImage)
    #expect(throws: DiveError.self) { try ModelOptions(token: "fixt\nure").url() }
}

@Test func explicitNamedFieldOnly() throws {
    let field = Node(id: 3, label: "备注", kind: .field)
    let exact = Intent(.type, "潮汐 27", replacing: "备注")
    #expect(Commands.agenda("把备注改成「潮汐 27」", semantic: false, namedEdits: true) == [.action(exact)])
    #expect(Commands.agenda("聚焦备注，然后全选，然后输入潮汐 27", semantic: false, namedEdits: true)?.count == 3)
    #expect(Commands.agenda("把备注改成「潮汐 27」", semantic: false)?.count == 3)
    let many = Array(repeating: "把备注改成「潮汐 27」", count: 6).joined(separator: "；")
    #expect(Commands.agenda(many, semantic: false, namedEdits: true) == nil)
    #expect(Policy.review(exact, target: field, viaModel: false, sandbox: false) == .ask("整段替换「备注」的原有文字"))
    for (node, model) in [
        (field, true), (Node(id: 1, label: "备注", kind: .button), false),
        (Node(id: 1, label: "备注信息", kind: .field), false),
    ] {
        guard case .deny = Policy.review(exact, target: node, viaModel: model, sandbox: false) else {
            Issue.record("named edit accepted a different target")
            return
        }
    }
    let scene = Scene(scope: "sample", nodes: [field])
    #expect(throws: DiveError.self) {
        try HTTPPlanner.parseAction(#"{"op":"type","value":"new","replacing":"备注"}"#, scene: scene)
    }
}

@Test func wholeFieldSnapshotBindsBeforeApproval() throws {
    let original = "🍋新鲜"
    let proof = try TextEditProof(selection: TextEditProof.all(original), text: original)
    #expect(try proof.validatedReplacement(TextEditProof.all(original), in: original, with: "潮汐") == "潮汐")
    #expect(throws: DiveError.self) {
        try proof.validatedReplacement(TextEditProof.all("🍎新鲜"), in: "🍎新鲜", with: "潮汐")
    }
    #expect(throws: DiveError.self) {
        try proof.validatedReplacement(NSRange(location: 0, length: 2), in: original, with: "潮汐")
    }
}

@MainActor @Test func approvalClockExpiresAndResetsOnNewWork() async throws {
    let p = Pilot(), w = FakeWindow()
    p.testReviewLimit = .milliseconds(110)
    p.submit("点击发布", to: w, options: .init(pace: .fast))
    try await waitUntil { p.approval != nil }
    let expired = try #require(p.approval?.id)
    try await waitUntil { !p.active }
    #expect(p.approval == nil && p.reviewMS >= 110 && p.elapsed >= p.reviewMS - 1)
    #expect(w.actions.isEmpty && p.firstActionMS == nil && p.status.contains("已超时"))
    p.testReviewLimit = nil
    p.submit("点击发布", to: w, options: .init(pace: .fast))
    try await waitUntil { p.approval != nil }
    #expect(p.reviewMS == 0)
    p.accept(expired)
    let next = try #require(p.approval?.id)
    try await sleepMS(60)
    p.accept(next)
    p.accept(next)
    try await waitUntil { !p.active }
    #expect(w.actions.count == 1 && p.reviewMS >= 55 && p.reviewMS <= p.elapsed + 1)
    #expect((p.firstActionMS ?? 0) >= p.reviewMS - 1)
}

@MainActor @Test func acceptanceAndTakeoverInSameEventLoopNeverDispatch() async throws {
    let p = Pilot(), w = FakeWindow()
    p.submit("点击发布", to: w, options: .init(pace: .fast))
    try await waitUntil { p.approval != nil }
    let id = try #require(p.approval?.id)
    p.accept(id)
    p.cancel()
    p.accept(id)
    try await sleepMS(70)
    #expect(!p.active && w.actions.isEmpty && p.firstActionMS == nil && p.receipts.last?.level == .stopped)
}

@MainActor @Test func marksFollowOnlyTheirApplicationAndSpace() async throws {
    let changes = NotificationCenter(), displays = NotificationCenter(), marks = Marks()
    // Local test centers only. No real screen overlays or window changes.
    // A test runner without an application record can report -1.
    // Use a registered PID for the owner and a guaranteed distinct PID for the switch.
    let current = try #require(NSWorkspace.shared.frontmostApplication)
    let owner = current.processIdentifier
    try #require(owner > 0)
    func activate() {
        changes.post(
            name: NSWorkspace.didActivateApplicationNotification, object: nil,
            userInfo: [NSWorkspace.applicationUserInfoKey: current])
    }
    marks.bind(owner, workspace: changes, displays: displays)
    activate()
    try await sleepMS(50)
    #expect(marks.watching)
    changes.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    try await waitUntil { !marks.watching }
    marks.bind(owner == 1 ? 2 : 1, workspace: changes, displays: displays)
    activate()
    try await waitUntil { !marks.watching }
    marks.bind(owner, workspace: changes, displays: displays)
    displays.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
    try await waitUntil { !marks.watching }
    marks.bind(owner, workspace: changes, displays: displays)
    changes.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
    try await waitUntil { !marks.watching }
}

@MainActor @Test func backgroundWindowHasTextPreviewButNeverClaimsToBeMarked() async throws {
    let pilot = Pilot(), window = FakeWindow()
    window.background = true
    for phrase in ["显示编号", "圈出发布", "点击发布"] {
        pilot.submit(phrase, to: window, options: .init(pace: .fast, preview: true))
        try await waitUntil { !pilot.active }
        #expect(pilot.receipts.first?.text == "目标不在前台")
        #expect(pilot.receipts.last?.level == (phrase == "点击发布" ? .pending : .failed))
        #expect(window.marks.isEmpty && window.actions.isEmpty)
    }
}

@MainActor @Test func interruptedChartInvalidatesACloudSelectionBeforeAndAfterApproval() async throws {
    var initial = try plot([70, 185, 110])
    initial.revision = "first"
    var resumed = initial
    resumed.captureResumed = true
    resumed.revision = "new"
    struct ChartReply: Planner {
        let needsImage = true
        func next(goal: String, scene: Scene, history: [String]) async throws -> Intent {
            guard scene.image != nil && history.isEmpty else { throw DiveError("Missing frame") }
            return Intent(.click, "#12")
        }
    }
    let planner = ChartReply()
    let goal = "请帮我选中最高的柱子下方的按钮"

    for pauseBeforeReview in [false, true] {
        let p = Pilot(), w = FakeWindow()
        w.nodes = initial.nodes
        w.samples = [initial, pauseBeforeReview ? resumed : initial, resumed]
        p.submit(goal, to: w, options: .init(pace: .fast, planner: planner))
        try await waitUntil { p.approval != nil || !p.active }
        if pauseBeforeReview {
            #expect(p.approval == nil)
        } else {
            let review = try #require(p.approval)
            #expect(w.actions.isEmpty && review.details.hasPrefix("#12"))
            p.accept(review.id)
            try await waitUntil { !p.active }
        }
        #expect(w.actions.isEmpty && p.steps == 0)
    }

    #expect(try !BarSelection.remeasured("#11", tallest: true, before: initial, current: resumed))
    for i in 0..<5 {
        var changed = resumed
        switch i {
        case 0:
            changed = Scene(
                scope: "another", nodes: resumed.nodes, revision: resumed.revision, captureResumed: true,
                image: resumed.image, bounds: resumed.bounds)
        case 1: changed.nodes[0].frame.origin.x += 1
        case 2: changed.image = try plot([180, 85, 110]).image
        case 3: changed.truncated = true
        default: changed.captureResumed = false
        }
        let p = Pilot(), w = FakeWindow()
        w.nodes = initial.nodes
        w.samples = [initial, changed]
        p.submit(goal, to: w, options: .init(pace: .fast, planner: planner))
        try await waitUntil { p.approval != nil || !p.active }
        #expect(p.approval == nil && p.steps == 0 && w.actions.isEmpty)
        p.cancel()
    }
}

@MainActor @Test func unconfirmedSubmissionCannotRepeatEvenIfVerifierWantsMore() async throws {
    struct RetryModel: AgentModel {
        var needsImage = false
        func generate(_ query: AgentQuery, fragment: @escaping @MainActor (String) -> Void) async throws -> String {
            if query.purpose == .preflight { return #"{"status":"ready","summary":"requested"}"# }
            if query.purpose == .verify {
                #expect(query.context.contains("submissionAwaitingConfirmation"))
                return #"{"status":"more","summary":"please try the same press again"}"#
            }
            return ##"{"op":"click","value":"#1","name":"发布","expect":"confirmation appears"}"##
        }
    }
    let window = FakeWindow(), pilot = Pilot()
    window.evidence = .observed("控件已更新")
    pilot.submit("准备好的内容可以发布了", to: window, options: RunOptions(pace: .fast, agent: AgentRun(model: RetryModel())))
    try await waitUntil { pilot.approval != nil }
    let first = try #require(pilot.approval)
    pilot.accept(first.id)
    try await waitUntil { !pilot.active || pilot.approval != nil }
    #expect(window.actions.count == 1 && !pilot.active && !pilot.goalVerified)
    #expect(pilot.receipts.last?.level == .pending)
    pilot.cancel()
}

@MainActor @Test func disputedSubmissionCannotBeRetriedUntilItPasses() async throws {
    final class Disagreement: AgentModel, @unchecked Sendable {
        var needsImage = false
        let reviews = OSAllocatedUnfairLock(initialState: 0)
        func generate(_ query: AgentQuery, fragment: @escaping @MainActor (String) -> Void) async throws -> String {
            if query.purpose == .preflight {
                reviews.withLock { $0 += 1 }
                return #"{"status":"revise","summary":"The selected destination is unclear."}"#
            }
            return ##"{"op":"click","value":"#1","name":"发布","expect":"confirmation appears"}"##
        }
    }
    let window = FakeWindow(), pilot = Pilot(), model = Disagreement()
    pilot.submit("请把已经排好版的文章发布", to: window, options: .init(pace: .fast, agent: AgentRun(model: model)))
    try await waitUntil { !pilot.active || pilot.approval != nil }
    #expect(model.reviews.withLock { $0 } == 1)
    #expect(window.actions.isEmpty && pilot.approval == nil && pilot.status.contains("分歧"))
}

@Test func onlyWholeLiteralArgumentsUseTheFastPath() {
    #expect(Commands.cloudAgenda("Type the title into the box. Press submit.") == nil)
    #expect(Commands.cloudAgenda("Type the value in the field called \"Size\"") == nil)
    #expect(Commands.cloudAgenda("Type \"Light and dark\"") == [.action(Intent(.type, "Light and dark"))])
    #expect(Commands.cloudAgenda("请输入「花，叶，枝」") == [.action(Intent(.type, "花，叶，枝"))])
}

@Test func descriptiveTargetsNeedObservationAndPlanning() {
    for request in [
        "Click on an enabled option", "select a suitable tab", "click either icon",
        "Click the small symbol", "Focus first name under the address", "Click tile beside Home",
    ] {
        #expect(Commands.cloudAgenda(request) == nil)
    }
    #expect(Commands.cloudAgenda("Click Atlas") == [.action(Intent(.click, "Atlas"))])
    #expect(Commands.cloudAgenda("Click \"The Blue Room\"") == [.action(Intent(.click, "The Blue Room"))])
    #expect(Commands.cloudAgenda("输入「点击中间的按钮」") == [.action(Intent(.type, "点击中间的按钮"))])
}
