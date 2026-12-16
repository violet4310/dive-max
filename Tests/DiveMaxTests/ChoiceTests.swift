import Foundation
import Testing
@testable import DiveMax

private let singlePick = "请帮我选中风景在水边的按钮"
private let revisePick = "我想选山峰，不对，改成海岸。只点最后说的地点"

@Test func correctedChoicesAreNeverInferredFieldEdits() {
    for goal in [revisePick, "点击咖啡，不对，改成茶", "选择周末，然后点返回，错了，改选明天"] {
        #expect(Commands.parse(goal) == nil)
        #expect(Commands.agenda(goal, semantic: false, namedEdits: true) == nil)
    }
    #expect(Commands.parse("输入「请选下午，不对，改成明天」") == [Intent(.type, "请选下午，不对，改成明天")])
    #expect(
        Commands.agenda("把地址改成「湖畔」", semantic: false, namedEdits: true) == [
            .action(Intent(.type, "湖畔", replacing: "地址"))
        ])
}

@Test func onlyOneChoiceWhenTheUserWantsOneButton() {
    for goal in [singlePick, revisePick, "帮我挑包装最小的那个", "Please pick a daytime slot", "我想坐火车，请选对应的方式"] {
        #expect(ReplyFormat(goal: goal, history: []) == .choice)
        #expect(ReplyFormat(goal: goal, history: ["clicked"]) == .steps)
    }
    for goal in [
        "请选哪一个？", "选中通知然后关闭声音", "不要选中任何项", "请选中两个按钮", "帮我选中所有条目", "我想选订单并提交",
        "帮我选择后填写名字", "请选中照片的位置", "显示标签「我想选时间」", "请选我的密码", "please pick both",
    ] {
        #expect(ReplyFormat(goal: goal, history: []) != .choice, "Invalid restriction for \(goal)")
    }
}

@Test @MainActor func aChoiceResponseCannotSmuggleAnotherAction() throws {
    var scene = Scene(scope: "test", nodes: Studio().nodes)
    scene.nodes.append(Node(id: 9, label: "密码", kind: .button))
    scene.nodes.append(Node(id: 10, label: "图中文字", kind: .vision))
    for answer in ["2", "#2", " #2\n"] {
        #expect(try ReplyFormat.choice.decode(answer, scene: scene) == Intent(.click, "#2"))
    }
    #expect(try ReplyFormat.choice.decode("?", scene: scene).op == .answer)
    for answer in [
        "0", "-2", "+2", "07", "#7", "#9", "#10", "#99", "#1\n#3", "2.", "海岸",
        ##"{"op":"click","value":"#2"}"##,
    ] {
        #expect(throws: DiveError.self) { try ReplyFormat.choice.decode(answer, scene: scene) }
    }
    let request = try HTTPPlanner(options: .init(endpoint: CloudSettings.chat)).request(
        goal: singlePick, scene: scene, history: [])
    let data = try #require(request.httpBody)
    let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(body["max_tokens"] as? Int == 16)
    #expect(body["stream"] as? Bool == true)
}

private struct SelectionPlanner: Planner {
    var needsImage = false
    var step = Intent(.click, "#2")
    func next(goal: String, scene: Scene, history: [String]) async throws -> Intent {
        guard history.isEmpty else { throw DiveError("Unexpected second request") }
        return step
    }
}

@MainActor @Test func oneSelectionHonorsReviewAndCannotClickAgain() async throws {
    let p = Pilot(), board = Studio(sandbox: false)
    p.submit(revisePick, to: board, options: .init(pace: .fast, planner: SelectionPlanner()))
    try await waitUntil { p.approval != nil }
    let pending = try #require(p.approval)
    #expect(board.poster.place == .peaks && pending.details.contains("海岸"))
    p.accept(pending.id)
    try await waitUntil { !p.active }
    #expect(p.steps == 1 && board.poster.place == .sea && p.receipts.last?.level == .verified)
    for step in [Intent(.type, "a"), Intent(.click, "#7"), Intent(.key, "return")] {
        p.submit(singlePick, to: board, options: .init(pace: .fast, planner: SelectionPlanner(step: step)))
        try await waitUntil { !p.active }
        #expect(p.steps == 0 && p.receipts.last?.level == .failed)
    }
}

@MainActor @Test func tamperingDuringReviewInvalidatesTheOption() async throws {
    let p = Pilot(), board = Studio(sandbox: false)
    p.submit(singlePick, to: board, options: .init(pace: .fast, planner: SelectionPlanner()))
    try await waitUntil { p.approval != nil }
    let pending = try #require(p.approval)
    board.poster.stars = false
    p.accept(pending.id)
    try await waitUntil { !p.active }
    #expect(p.steps == 0 && board.poster.place == .peaks && p.receipts.last?.level == .failed)
}
