import Foundation
import Testing
@testable import DiveMax

@MainActor @Test func photoReferencesRespectScopeTimeoutAndCurrentConsent() async throws {
    let history = PictureHistory(scope: "room", ttl: .milliseconds(210))
    let values = (1...4).map { Data([UInt8($0)]) }
    for value in values {
        history.append(value)
        history.append(value)
    }
    history.append(Data(count: 100001))
    #expect(history.snapshot(for: "列出所有事项") == nil)
    let snapshot = try #require(history.snapshot(for: "恢复刚才的颜色"))
    #expect(snapshot.changes == Array(values.suffix(3)))
    let page = Scene(scope: "room", nodes: [], image: values.last)
    #expect(snapshot.past(in: page, allowImages: true) == [values[1], values[2]])
    var afterEdit = page
    afterEdit.image = Data([7])
    #expect(snapshot.past(in: afterEdit, allowImages: true) == [values[1], values[2]])
    #expect(snapshot.past(in: page, allowImages: false).isEmpty)
    let other = Scene(scope: "window", nodes: [], image: values.last)
    #expect(snapshot.past(in: other, allowImages: true).isEmpty)
    var partial = page
    partial.truncated = true
    #expect(snapshot.past(in: partial, allowImages: true).isEmpty)
    history.clear()
    #expect(history.snapshot(for: "恢复刚才的颜色") == nil)
    try await sleepMS(240)
    #expect(snapshot.past(in: page, allowImages: true).isEmpty)
}

@Test func referencePicturesPrecedeAnExplicitCurrentImage() throws {
    let images = [Data([1]), Data([2]), Data([3])]
    for share in [false, true] {
        let options = ModelOptions(
            endpoint: CloudSettings.chat, model: "test", token: "", shareImage: share, stream: true)
        let planner = HTTPPlanner(options: options)
        let request = try planner.makeRequest(
            instruction: "inspect", context: "hi", image: images.last, previous: Array(images.prefix(2)), maxTokens: 120
        )
        let bytes = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let messages = try #require(body["messages"] as? [[String: Any]])
        if share {
            let items = try #require(messages.last?["content"] as? [[String: Any]])
            let urls = items.compactMap { ($0["image_url"] as? [String: String])?["url"] }
            #expect(urls == images.map { "data:image/jpeg;base64," + $0.base64EncodedString() })
            #expect(throws: DiveError.self) {
                try planner.makeRequest(
                    instruction: "inspect", context: "hi", image: images.last, previous: images, maxTokens: 120)
            }
        } else {
            #expect(messages.last?["content"] as? String == "hi")
        }
    }
}

@MainActor @Test func previousPagesExcludeCurrentAndRequireAnAttachedImage() async throws {
    let history = PictureHistory(scope: "tab", ttl: .milliseconds(160))
    for n in 1...4 { history.append(Data([UInt8(n)])) }
    var current = Scene(scope: "tab", nodes: [])
    #expect(history.earlierPages(in: current).isEmpty)
    current.image = Data([5])
    #expect(history.earlierPages(in: current) == [Data([3]), Data([4])])
    current.image = Data([4])
    #expect(history.earlierPages(in: current) == [Data([3])])
    current.truncated = true
    #expect(history.earlierPages(in: current).isEmpty)
    current.truncated = false
    #expect(history.earlierPages(in: Scene(scope: "other", nodes: [], image: current.image)).isEmpty)
    try await sleepMS(190)
    #expect(history.earlierPages(in: current).isEmpty)
}

@MainActor @Test func speechAnchorSurvivesChurnWithinTheSameBudget() throws {
    let history = PictureHistory(scope: "room")
    let values = (0...8).map { Data([UInt8($0)]) }
    let goal = "换回我开始说话时的背景"
    history.append(values[0])
    history.append(values[1], selected: ["Start", "password"])
    history.beganSpeaking(turn: 1)
    history.append(values[2])
    let short = try #require(history.snapshot(for: goal))
    #expect(short.speechStartFrame == 2)
    #expect(short.referenceIndices == [0, 1])
    history.beganSpeaking(turn: 1)
    for i in 3...6 { history.append(values[i]) }
    let long = try #require(history.snapshot(for: "Use the chart from when I started speaking"))
    #expect(long.changes == [values[1], values[5], values[6]])
    #expect(long.speechStartFrame == 1)
    #expect(long.selected.first == ["Start"])
    let scene = Scene(scope: "room", nodes: [], image: values[6])
    #expect(long.past(in: scene, allowImages: true) == [values[1], values[5]])
    #expect(long.past(in: scene, allowImages: false).isEmpty)
    history.releaseSpeech()
    history.append(values[7])
    #expect(history.snapshot(for: goal)?.changes == [values[5], values[6], values[7]])
    #expect(history.snapshot(for: goal)?.speechStartFrame == nil)
    #expect(long.speechStartFrame == 1)
    history.beganSpeaking(turn: 2)
    let frozen = try #require(history.snapshot(for: goal))
    #expect(frozen.speechStartFrame == 2)
    #expect(frozen.referenceIndices == [1, 2])
    #expect(frozen.past(in: scene, allowImages: true) == [values[6], values[7]])
    history.append(values[8])
    history.beganSpeaking(turn: 3)
    #expect(history.snapshot(for: goal)?.onset == 2)
    history.clear()
    #expect(history.snapshot(for: goal) == nil)
}

@MainActor @Test func missingOrExpiredOnsetIsNeverReassignedToALaterPicture() async throws {
    let history = PictureHistory(scope: "ticket", ttl: .milliseconds(80))
    let goal = "开口时那一页"
    history.beganSpeaking(turn: 1)
    history.append(Data([1]))
    #expect(history.snapshot(for: goal)?.speechStartFrame == nil)
    history.beganSpeaking(turn: 2)
    #expect(history.snapshot(for: goal)?.speechStartFrame == 1)
    try await sleepMS(110)
    history.append(Data([2]))
    #expect(history.snapshot(for: goal)?.speechStartFrame == nil)
}

@Test func restoreReferenceRequiresOneCurrentlyAvailableUnambiguousChoice() throws {
    let desk = Scene(
        scope: "editor",
        nodes: [
            Node(id: 1, label: "Teal", kind: .button),
            Node(id: 2, label: "Rose", kind: .button, state: "selected"),
            Node(id: 3, label: "Caption", kind: .field, state: "live"),
            Node(id: 4, label: "Lights", kind: .toggle, state: "off"),
        ])
    let raw = #"{"kind":"restore","name":"Teal"}"#
    let guardrail = try #require(try SpeechSelection(raw, names: ["Teal"], scene: desk))
    #expect(try SpeechSelection(#"{"kind":"other"}"#, names: ["Teal"], scene: desk) == nil)
    for names in [[], ["Rose"], ["Teal", "teal"]] {
        #expect(throws: DiveError.self) { try SpeechSelection(raw, names: names, scene: desk) }
    }
    #expect(throws: DiveError.self) {
        try SpeechSelection(#"{"kind":"restore","name":"Teal","op":"click"}"#, names: ["Teal"], scene: desk)
    }
    for step in [Intent(.click, "#2"), Intent(.click, "#4"), Intent(.type, "past")] {
        #expect(throws: AgentRun.Revision.self) { try guardrail.check(step, in: desk) }
    }
    try guardrail.check(Intent(.click, "#1"), in: desk)
    #expect(throws: DiveError.self) { try guardrail.confirm(in: desk, proof: ["V2-selected"]) }
    var current = desk
    current.nodes[0].state = "selected"
    current.nodes[1].state = ""
    try guardrail.confirm(in: current, proof: ["V1-selected"])
    #expect(throws: DiveError.self) { try guardrail.confirm(in: current, proof: ["R1"]) }
    #expect(throws: AgentRun.Revision.self) { try guardrail.check(Intent(.click, "#1"), in: current) }
    current.nodes[2].state = "changed"
    #expect(throws: DiveError.self) { try guardrail.confirm(in: current, proof: ["V1-selected"]) }
    current.nodes.append(Node(id: 7, label: "teal", kind: .button))
    #expect(SpeechSelection.matched(["Teal"], in: current).isEmpty)
}

@Test func timeReferencesAreScopedAndExplicit() {
    for text in ["我开口前五秒的背景", "回看五秒前的画面。", "5秒钟前的屏幕有什么？", "the screen from 5 seconds ago"] {
        #expect(FrameReference.parse(text) == .seconds(5))
        #expect(ModelIntent.dependsOnContext(text))
    }
    for text in ["回看共享的第二十一帧", "刚才发过的第 21 帧里是什么？", "What was visible in shared frame #21?"] {
        #expect(FrameReference.parse(text) == .sent(21))
    }
    for text in ["把视频剪到第 21 帧", "我还需要几秒", "wait for three seconds", "输入 回看第 3 帧", "1.5秒前的画面"] {
        #expect(FrameReference.parse(text) == nil)
    }
    #expect(FrameReference.parse("比较共享的第7帧和第9帧") == .ambiguous)
    #expect(FrameReference.parse("共享的第0帧") == .ambiguous)
    #expect(ModelIntent.classify("回看共享的第 7 帧，") == .answer)
    #expect(ModelIntent.classify("回看共享的第 7 帧，描述一下选中的位置") == .answer)
    #expect(ModelIntent.classify("回看共享的第 7 帧，把背景换成当时的风景") == .click)
}

@MainActor @Test func indexedPicturesBindSendTimeAndStayWithinOriginalRequestBudget() throws {
    let base = ContinuousClock.now
    let history = PictureHistory(scope: "room", indexed: true)
    let plain = PictureHistory(scope: "room")
    for i in 1...6 {
        let date = base.advanced(by: .seconds(i * 2 - 14))
        for timeline in [plain, history] {
            timeline.append(Data([UInt8(i)]), selected: ["label \(i)"], number: i, at: date)
        }
    }
    let request = "回看五秒前的画面，当时选了什么？"
    history.beganSpeaking(turn: 1, at: base.advanced(by: .seconds(-1)))
    history.append(Data([7]), number: 7, at: base)
    history.beganSpeaking(turn: 1)  // a breath does not move the reference
    #expect(plain.snapshot(for: request) == nil)
    let chosen = try #require(history.snapshot(for: request))
    #expect(chosen.timed?.sent == 4 && chosen.timed?.beforeMS == 5000)
    #expect(chosen.selected == [["label 4"]] && chosen.speechStartFrame == nil)
    #expect(chosen.referenceIndices == [0])
    let live = Scene(scope: "room", nodes: [], image: Data([8]))
    #expect(chosen.past(in: live, allowImages: true) == [Data([4])])
    #expect(chosen.past(in: live, allowImages: false).isEmpty)
    let outside = Scene(scope: "another", nodes: [], image: Data([9]))
    #expect(chosen.past(in: outside, allowImages: true).isEmpty)
    var restarted = live
    restarted.captureResumed = true
    #expect(chosen.past(in: restarted, allowImages: true).isEmpty)
    #expect(history.snapshot(for: "回看共享的第二帧")?.changes == [Data([2])])
    #expect(history.snapshot(for: "回看第77帧") == nil)
    #expect(history.snapshot(for: "31秒前的画面") == nil)
    #expect(history.snapshot(for: "回看第2帧和第3帧") == nil)
    #expect(history.snapshot(for: "刚才的风景")?.changes == [Data([5]), Data([6]), Data([7])])
    history.clear()
    #expect(history.snapshot(for: request) == nil)
}

@MainActor @Test func frameNumbersAreNeverArrayOffsets() throws {
    let history = PictureHistory(scope: "room", indexed: true)
    for i in 1...62 { history.append(Data([UInt8(i)]), number: i * 2) }
    #expect(history.availableFrames == Array(stride(from: 6, through: 124, by: 2)))
    #expect(history.picture(4) == nil)
    #expect(history.picture(8)?.jpeg == Data([4]))
    #expect(history.snapshot(for: "回看第4帧") == nil)
    #expect(history.snapshot(for: "回看第5帧") == nil)
    #expect(history.snapshot(for: "回看第6帧")?.changes == [Data([3])])
    let latest = try #require(history.snapshot(for: "回看第124帧"))
    #expect(latest.changes == [Data([62])])
    #expect(latest.referenceIndices == [0])
    #expect(latest.speechStartFrame == nil)
}

@MainActor @Test func referenceExpiresWhileUserIsConsideringApproval() async throws {
    let history = PictureHistory(scope: "studio", ttl: .milliseconds(70), indexed: true)
    let request = "回看共享的第一帧，把背景调成当时的样子"
    history.append(Data([1]), selected: ["海岸"])
    let frozen = try #require(history.snapshot(for: request))
    let agent = AgentRun(model: HTTPPlanner(options: ModelOptions()))
    agent.history = frozen
    try await sleepMS(110)
    #expect(history.snapshot(for: request) == nil)
    #expect(throws: DiveError.self) { try agent.checkTimeBeforeDispatch() }
}
