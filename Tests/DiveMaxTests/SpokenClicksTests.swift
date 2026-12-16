import Foundation
import Testing
@testable import DiveMax

private let clickGoal = "请点击海岸，然后点击月亮。"

@MainActor private func capture(_ studio: Studio) -> Scene {
    Scene(scope: "studio", nodes: studio.nodes)
}

@MainActor private func spoken(_ scene: Scene, _ phrase: String = clickGoal) throws -> RunOptions {
    let sequence = try #require(SpokenClicks(phrase, in: scene))
    let speech = SpeechContext(from: Stopwatch(), firstProposalMS: 999, detected: true, clicks: sequence)
    return RunOptions(pace: .fast, speech: speech)
}

@MainActor @Test func onlyLiteralVisibleDistinctButtonsMaySkipFurtherPlanning() throws {
    let canvas = Studio(), page = capture(canvas)
    let clicks = try #require(SpokenClicks(clickGoal, in: page))
    #expect(clicks.targets.map(\.id) == [2, 5])
    #expect(SpokenClicks("点击「海岸」，点击月亮，然后点击星光。", in: page)?.targets.map(\.id) == [2, 5, 4])
    #expect(SpokenClicks("click 海岸 then click 月亮", in: page)?.targets.map(\.id) == [2, 5])
    for phrase in [
        "不要点击海岸", "点击海岸？", "点击海岸，然后别点月亮", "点击海岸，然后点击海岸", "点击海岸然后点击第二个",
        "点击海岸，然后打开计算器", "聚焦标题", "点击标题", "输入月亮", "点击海岸，然后输入月亮", "点击#2",
        "点击第二个", "点击海岸，然后点击月亮，然后点击星光，然后点击网格", "点击海", "点", "点击海岸然后",
        "点击海岸，然后点击还没出现的按钮", "这个按钮在哪里", "点击海岸然后按回车", "请在画面中圈出月亮",
    ] {
        #expect(SpokenClicks(phrase, in: page) == nil, "Unexpected fast path: \(phrase)")
    }
    var changed = page
    changed.truncated = true
    #expect(SpokenClicks(clickGoal, in: changed) == nil)
    changed = page
    changed.nodes.append(Node(id: 50, label: "海岸", kind: .button))
    #expect(SpokenClicks(clickGoal, in: changed) == nil)
    #expect(throws: DiveError.self) { try clicks.validate(changed, from: 0) }
    for button in [Node(id: 1, label: "海岸", kind: .vision), Node(id: 2, label: "海岸线", kind: .button)] {
        #expect(SpokenClicks("点击海岸", in: Scene(scope: "w", nodes: [button])) == nil)
    }
}

@MainActor @Test func exactSpeechRebindsRemainingControlsAfterEveryAction() async throws {
    let pilot = Pilot(), studio = Studio()
    let options = try spoken(capture(studio))
    pilot.submit(clickGoal, to: studio, options: options)
    try await waitUntil { !pilot.active }
    #expect(pilot.steps == 2 && pilot.engine == "云端听写" && pilot.receipts.allSatisfy { $0.level == .verified })
    #expect(pilot.firstReadyMS != 999 && studio.poster.place == .sea && !studio.poster.moon)
    let changed = Studio()
    // Selecting the sea changes the state of a previously selected button.
    let goal = "点击海岸然后点击雪山"
    pilot.submit(goal, to: changed, options: try spoken(capture(changed), goal))
    try await waitUntil { !pilot.active }
    #expect(pilot.steps == 1 && changed.poster.place == .sea && pilot.receipts.last?.level == .failed)
}

@MainActor @Test func exactSpeechDoesNotBypassPreviewConfirmationOrStop() async throws {
    let pilot = Pilot(), studio = Studio(sandbox: false)
    var options = try spoken(capture(studio))
    options.preview = true
    pilot.submit(clickGoal, to: studio, options: options)
    try await waitUntil { !pilot.active }
    #expect(studio.poster == Poster() && pilot.steps == 0 && pilot.receipts.last?.level == .pending)
    options.preview = false
    pilot.submit(clickGoal, to: studio, options: options)
    try await waitUntil { pilot.approval != nil }
    let first = try #require(pilot.approval)
    #expect(first.details.contains("海岸") && pilot.steps == 0)
    pilot.accept(first.id)
    try await waitUntil { pilot.approval != nil }
    let second = try #require(pilot.approval)
    #expect(first.id != second.id && second.details.contains("月亮"))
    #expect(studio.poster.place == .sea && studio.poster.moon)
    pilot.accept(first.id)
    #expect(pilot.approval?.id == second.id)
    pilot.cancel()
    pilot.accept(second.id)
    try await sleepMS(65)
    #expect(!pilot.active && pilot.steps == 1 && studio.poster.moon)
}

@MainActor @Test func exactSpeechFailsClosedOnChangedGoalWindowOrApproval() async throws {
    let pilot = Pilot(), studio = Studio(sandbox: false)
    let initial = capture(studio)
    let options = try spoken(initial)
    pilot.submit("点击月亮", to: studio, options: options)
    try await waitUntil { !pilot.active }
    #expect(pilot.receipts.last?.level == .failed && pilot.steps == 0)
    pilot.submit(clickGoal, to: studio, options: try spoken(Scene(scope: "other", nodes: initial.nodes)))
    try await waitUntil { !pilot.active }
    #expect(pilot.receipts.last?.level == .failed && pilot.steps == 0)
    pilot.submit(clickGoal, to: studio, options: options)
    try await waitUntil { pilot.approval != nil }
    let old = try #require(pilot.approval?.id)
    studio.edit(5)
    pilot.accept(old)
    try await waitUntil { !pilot.active }
    #expect(pilot.steps == 0 && studio.poster.place == .peaks && pilot.receipts.last?.level == .failed)
}
