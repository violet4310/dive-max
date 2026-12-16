import Foundation
import Testing
@testable import DiveMax

private let spotGoal = "请在图片中圈出发光的圆盘"
private let goodBox = "200,250,400,750"

@Test func relativeBoxRejectsAmbiguity() throws {
    let spot = try Spot(" [200, 250,400,750] \n")
    #expect(spot.frame(in: CGSize(width: 2000, height: 800)) == CGRect(x: 400, y: 200, width: 400, height: 400))
    #expect(try Spot("0,0,1000,1000").frame(in: CGSize(width: 1000, height: 800)).maxY == 800)
    for value in [
        "", "0,1,2", "1,,3,4", "1,2,3,4,", "2 3 4 5", "-1,2,3,4", "1,2,1,4", "2,3,7,3", "2,3,7,1",
        "1,2,1001,3", "3,3,1,7", "NaN,1,3,4", "1,2,3,1e3", "+1,2,3,4", "1,2,3.1,4", "1,2,3,4\nclick #1",
        "[[1,2,3,4]]", "[1,2,3,4", "1,2,3,4]", "0,0,１,２", String(repeating: "0", count: 2000) + ",0,2,4",
    ] {
        #expect(throws: DiveError.self) { try Spot(value) }
    }
}

@Test func separateLocationsFromWordsAndControls() throws {
    let request = Intent(.point, goodBox)
    for text in [
        spotGoal, "请圈出图中的帆船", "在屏幕上指出最高的点", "把海报里的太阳圈起来", "circle the blue dog in the image",
        "Point to the highest peak in this chart",
    ] {
        #expect(Commands.parse(text) == nil)
        #expect(ReplyFormat(goal: text, history: []) == .point)
        try ModelIntent.guardReadOnly(text, request)
        for op in Op.allCases where ![.answer, .done, .point].contains(op) {
            #expect(throws: DiveError.self) { try ModelIntent.guardReadOnly(text, Intent(op, "#2")) }
        }
    }
    #expect(ReplyFormat(goal: "What color is the circle in the image?", history: []) == .answer)
    #expect(!request.targeted && !request.changesUI)
    #expect(Commands.parse("圈出搜索") == [Intent(.mark, "搜索")])
    #expect(Commands.parse("输入「圈出画面里的太阳」") == [Intent(.type, "圈出画面里的太阳")])
    #expect(Commands.parse("显示标签「圈出图片里的花」") == [Intent(.label, "圈出图片里的花")])
    let scene = Scene(scope: "test", nodes: [])
    #expect(try ReplyFormat.point.decode(goodBox, scene: scene) == request)
    #expect(try ReplyFormat.point.decode("?", scene: scene).op == .answer)
    #expect(throws: DiveError.self) { try ReplyFormat.point.decode(##"{"op":"click","value":"#1"}"##, scene: scene) }
    for phrase in ["不要圈出图片里的太阳", "输入「圈出图片里的小船」", "点击月亮", "圈出搜索", "圈出图片中的密码"] {
        #expect(throws: DiveError.self) { try ModelIntent.guardReadOnly(phrase, request) }
    }
}

@Test func noScreenConsentNoImageLookup() throws {
    let scene = Scene(
        scope: "test", nodes: [Node(id: 1, label: "UnrelatedTitle", kind: .field)], image: Data([1, 2, 3]))
    let disabled = HTTPPlanner(options: .init())
    let planner = HTTPPlanner(options: .init(shareImage: true))
    #expect(throws: DiveError.self) { try disabled.request(goal: spotGoal, scene: scene, history: []) }
    #expect(throws: DiveError.self) { try planner.request(goal: "不要圈出图中的目标", scene: scene, history: []) }
    #expect(throws: DiveError.self) {
        try planner.request(goal: spotGoal, scene: Scene(scope: "w", nodes: []), history: [])
    }
    let request = try planner.request(goal: spotGoal, scene: scene, history: [])
    let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
    #expect(body.contains(spotGoal) && body.contains("base64") && !body.contains("UnrelatedTitle"))
}

private struct SpotPlanner: Planner {
    var needsImage = true
    var referenceFrame: Data?
    var move: (@MainActor () -> Void)?
    var op = Op.point
    func next(goal: String, scene: Scene, history: [String]) async throws -> Intent {
        await move?()
        return Intent(op, goodBox)
    }
}

@MainActor @Test func imageMustBeCurrentAtDisplayTime() async throws {
    let pilot = Pilot(), studio = Studio()
    for planner in [
        SpotPlanner(needsImage: false), SpotPlanner(needsImage: false, referenceFrame: Data([5])),
        SpotPlanner(op: .click), SpotPlanner(move: { studio.edit(2) }),
    ] {
        pilot.submit(spotGoal, to: studio, options: .init(planner: planner))
        try await waitUntil { !pilot.active }
        #expect(studio.spot == nil && pilot.steps == 0 && pilot.approval == nil)
        #expect(pilot.receipts.last?.level == .failed)
    }
    studio.poster = Poster()
    let image = try studio.image()
    let producer = LivePicture(studio: studio)
    #expect(try await producer.changed() == image)
    #expect(try await producer.changed() == nil)
    #expect(try await studio.observe(vision: .none, image: true).image == image)
    for planner in [SpotPlanner(), SpotPlanner(needsImage: false, referenceFrame: image)] {
        pilot.submit(spotGoal, to: studio, options: .init(planner: planner))
        try await waitUntil { !pilot.active }
        #expect(try studio.spot == Spot(goodBox))
        #expect(pilot.firstActionMS != nil && pilot.steps == 0 && studio.marks.isEmpty)
        pilot.cancel()
        #expect(studio.spot == nil)
    }
    try studio.point(Spot(goodBox))
    studio.poster.title = "new"
    #expect(studio.spot == nil)
}

@MainActor @Test func readOnlySpeechLookupCannotSurviveRevision() async throws {
    let frame = Data([4, 9])
    let lookup = try SpotLookup(goal: spotGoal, frame: frame, planner: SpotPlanner())
    defer { lookup.close() }
    #expect(lookup.matches(spotGoal + "。", frame: frame))
    #expect(!lookup.matches(spotGoal, frame: Data([6, 4])))
    #expect(!lookup.matches(spotGoal + "左边的树", frame: frame))
    #expect(!lookup.matches("不要" + spotGoal, frame: frame))
    #expect(try await lookup.result() == Intent(.point, goodBox))
    let unsafe = try SpotLookup(goal: spotGoal, frame: frame, planner: SpotPlanner(op: .click))
    defer { unsafe.close() }
    await #expect(throws: DiveError.self) { try await unsafe.result() }
    #expect(throws: DiveError.self) { try SpotLookup(goal: "请点击搜索", frame: frame, planner: SpotPlanner()) }
    let config = LiveOptions(
        vendor: .seed, model: LiveVendor.seed.model, gateway: "ws://127.0.0.1:9/unused", shareImage: true,
        shareAudio: true)
    let chat = ModelOptions(endpoint: CloudSettings.chat, model: CloudSettings.available[0], shareImage: true)
    #expect(throws: DiveError.self) {
        try LiveTurn(options: config, picture: LivePicture(studio: Studio()), spotOptions: chat)
    }
}

@MainActor @Test func delayedVisualLabelMustMatchItsSourceImage() async throws {
    let pilot = Pilot(), studio = Studio()
    let viewer = SpotPlanner(move: { studio.edit(3) }, op: .label)
    pilot.submit("根据海报显示一个标签", to: studio, options: .init(planner: viewer))
    try await waitUntil { !pilot.active }
    #expect(pilot.receipts.last?.level == .failed && pilot.status.contains("画面已经变化"))
    #expect(studio.caption.isEmpty && pilot.firstActionMS == nil)
    let current = try studio.image()
    let live = SpotPlanner(needsImage: false, referenceFrame: current, op: .label)
    pilot.submit("根据海报显示一个标签", to: studio, options: .init(planner: live))
    try await waitUntil { !pilot.active }
    #expect(studio.caption == goodBox && pilot.steps == 0)
    pilot.cancel()
}
