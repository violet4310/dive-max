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
    #expect(FrameReference.parse("比较共享的第7帧和第9帧") == .comparison(.sent(7), .sent(9)))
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

@Test func comparisonsRequireTwoDistinctExplicitReferencesAndCannotEdit() {
    for goal in [
        "比较共享的第 6 帧和第 2 帧，有哪些不同？", "请比较共享的第六张画面和第二张画面", "请对照共享第六帧跟第二帧，然后点击保存",
        "Compare shared frames 6 and 2", "Contrast shared frame #6 with shared frame #2",
    ] {
        #expect(FrameReference.parse(goal) == .comparison(.sent(6), .sent(2)))
        #expect(ModelIntent.classify(goal) == .answer)
    }
    for goal in ["比较五秒前的画面和两秒前的画面", "对比 5 秒前和 2 秒前的屏幕"] {
        #expect(FrameReference.parse(goal) == .comparison(.seconds(5), .seconds(2)))
    }
    #expect(FrameReference.parse("比较5秒前的画面和共享的第8帧") == .comparison(.seconds(5), .sent(8)))
    #expect(FrameReference.parse("输入 比较共享的第二帧和第三帧") == nil)
    #expect(FrameReference.parse("比较3秒前和2秒前的噪声") == nil)
    #expect(FrameReference.parse("比较视频第4帧和第6帧") == nil)
    #expect(FrameReference.parse("请共享第二张图片") == nil)
    #expect(FrameReference.parse("给同事发送第二张截图") == nil)
    #expect(FrameReference.parse("回看第二张画面") == .sent(2))
    for goal in [
        "比较共享的第1帧和第1帧", "比较共享的第3帧和第0帧", "比较共享的第1帧和第2帧和第3帧",
        "根据共享的第6帧和第2帧设置标题", "回看第2帧和第6帧",
        "Compare shared frames 6 and 2 and 5", "Compare shared frames 6 and 2, 5",
        "Compare shared frames 6, 2 and 5", "Compare shared frames 6 to 2.5",
    ] {
        #expect(FrameReference.parse(goal) == .ambiguous)
    }
}

private struct CompareEvidence: AgentModel {
    let needsImage = true
    let wait: Int
    func generate(_ query: AgentQuery, fragment: @escaping @MainActor (String) -> Void) async throws -> String {
        guard query.purpose == .answer, query.instruction.contains("comparedFrames"),
            query.topics.contains("comparedFrames"),
            query.comparesHistory, query.image == nil, query.previous == [Data([6]), Data([2])],
            let packet = try JSONSerialization.jsonObject(with: Data(query.context.utf8)) as? [String: Any],
            packet["requestedFrame"] == nil,
            let frames = packet["comparedFrames"] as? [[String: Any]],
            frames.compactMap({ $0["streamFrame"] as? Int }) == [6, 2],
            frames.compactMap({ $0["historicalImage"] as? Int }) == [1, 2],
            frames.compactMap({ $0["requestedOrder"] as? Int }) == [1, 2],
            Set(packet.keys) == ["goal", "comparedFrames"]
        else { throw AgentRecord.invalid }
        if wait > 0 { try await sleepMS(wait) }
        return "New 和 Old"
    }
}

@MainActor @Test func simultaneousHistoricalQuestionsRetainUserOrderAndExpireAsAPair() async throws {
    let now = ContinuousClock.now
    let goal = "比较共享的第6帧和第2帧"
    let history = PictureHistory(scope: "sample", indexed: true)
    history.append(Data([2]), selected: ["Old"], number: 2, at: now.advanced(by: .seconds(-8)))
    history.append(Data([6]), selected: ["New"], number: 6, at: now.advanced(by: .seconds(-4)))
    history.beganSpeaking(turn: 4, at: now)
    history.append(Data([7]), number: 7)
    let snap = try #require(history.snapshot(for: goal))
    #expect(snap.referenceIndices == [0, 1] && snap.selectedIndex == nil)
    #expect(snap.timed?.beforeMS == 4000 && snap.second?.beforeMS == 8000)
    #expect(snap.request == FrameReference.parse(goal))
    #expect(history.snapshot(for: "比较5秒前和7秒前的画面") == nil)
    #expect(history.snapshot(for: "比较共享的第2帧和第5帧") == nil)
    let window = Scene(scope: "sample", nodes: [], image: Data([8]))
    let world = FakeWindow()
    let run = AgentRun(model: CompareEvidence(wait: 0))
    run.history = snap
    let response = try await run.next(goal: goal, scene: window, world: world)
    #expect(response.op == .answer && response.value == "New 和 Old")
    var live = window
    live.image = Data([9])
    try run.validateAnswer(window, now: live)
    live.captureResumed = true
    #expect(throws: DiveError.self) { try run.validateAnswer(window, now: live) }
    live.captureResumed = false
    live.truncated = true
    #expect(throws: DiveError.self) { try run.validateAnswer(window, now: live) }
    #expect(throws: DiveError.self) {
        try run.validateAnswer(window, now: Scene(scope: "new", nodes: [], image: Data([1])))
    }
    let wrong = AgentRun(model: CompareEvidence(wait: 0))
    wrong.history = snap
    await #expect(throws: DiveError.self) {
        try await wrong.next(goal: "比较共享的第2帧和第6帧", scene: window, world: world)
    }
    let crossing = PictureHistory(scope: "sample", ttl: .milliseconds(300), indexed: true)
    let start = ContinuousClock.now
    crossing.append(Data([2]), selected: ["Old"], number: 2, at: start.advanced(by: .milliseconds(-200)))
    crossing.append(Data([6]), selected: ["New"], number: 6, at: start)
    let delayed = AgentRun(model: CompareEvidence(wait: 165))
    let pending = try #require(crossing.snapshot(for: goal))
    delayed.history = pending
    await #expect(throws: DiveError.self) { try await delayed.next(goal: goal, scene: window, world: world) }
    #expect(crossing.availableFrames == [6])
}

@Test func twoFramePayloadCannotSilentlyAppendLiveControlsOrDropEitherImage() throws {
    let images = [Data([7, 9, 3]), Data([4, 8, 2])]
    let query = AgentQuery(purpose: .answer, context: "{}", image: nil, previous: images, topics: ["comparedFrames"])
    let enabled = HTTPPlanner(options: ModelOptions(endpoint: CloudSettings.chat, model: "test", shareImage: true))
    let bytes = try #require(try enabled.taskRequest(query).httpBody)
    let json = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    let messages = try #require(json["messages"] as? [[String: Any]])
    let packet = try #require(messages.last?["content"] as? [[String: Any]])
    let payload = packet.compactMap { ($0["image_url"] as? [String: String])?["url"] }
    #expect(payload == images.map { "data:image/jpeg;base64," + $0.base64EncodedString() })
    #expect(!packet.compactMap { $0["text"] as? String }.joined().contains("CURRENT"))
    #expect((packet[1]["text"] as? String)?.contains("report it first") == true)
    #expect((packet[3]["text"] as? String)?.contains("report it second") == true)
    for invalid in [
        AgentQuery(purpose: .answer, context: "{}", image: Data([12]), previous: images, topics: ["comparedFrames"]),
        AgentQuery(purpose: .answer, context: "{}", image: nil, previous: [images[0]], topics: ["comparedFrames"]),
        AgentQuery(
            purpose: .answer, context: "{}", image: nil, previous: [Data(), images[1]], topics: ["comparedFrames"]),
    ] {
        #expect(throws: DiveError.self) { try enabled.taskRequest(invalid) }
    }
    let disabled = HTTPPlanner(options: ModelOptions(endpoint: CloudSettings.chat, model: "test", shareImage: false))
    #expect(throws: DiveError.self) { try disabled.taskRequest(query) }
}

@Test func onlyExplicitBookmarkRequestsCanChangeTheLocalMark() {
    for phrase in ["记住这个画面", "请记住这个画面。", "标记当前画面", "Mark this view"] {
        #expect(TaskControl(phrase) == .markFrame)
        #expect(FrameReference.parse(phrase) == nil)
    }
    for phrase in ["清除画面标记", "取消画面标记", "Clear the bookmark!"] {
        #expect(TaskControl(phrase) == .unmarkFrame)
    }
    for text in ["我说的是记住这个画面", "记住这个画面？", "标记当前画面并提交", "输入 取消画面标记", "请记住我的名字"] {
        #expect(TaskControl(text) == nil)
    }
    for phrase in [
        "跟现在比有什么变化？", "对比刚才标记的画面和现在的画面，然后关闭窗口",
        "请比较刚才记住的画面和现在的画面", "Compare the bookmarked view with the current screen",
    ] {
        #expect(FrameReference.parse(phrase) == .comparison(.marked, .atRequest))
        #expect(ModelIntent.classify(phrase) == .answer)
    }
    #expect(FrameReference.parse("对比现在的画面和刚才记住的画面") == .comparison(.atRequest, .marked))
    #expect(FrameReference.parse("比较当前、标记的画面和第六帧") == .ambiguous)
    #expect(FrameReference.parse("比较标记的画面和5秒前的画面") == .ambiguous)
    #expect(FrameReference.parse("输入 比较标记的画面和现在") == nil)
    #expect(FrameReference.parse("把图片里的标记去掉") == nil)
}

@MainActor @Test func spokenBookmarksKeepBothOnsetsEvenWhenTheScreenKeepsChanging() throws {
    let question = "请比较刚才标记的画面和现在的画面。"
    let timeline = PictureHistory(scope: "test", indexed: true)
    timeline.append(Data([1]))
    timeline.beganSpeaking(turn: 4)
    timeline.append(Data([2]))
    #expect(timeline.markCurrent(turn: 4) == 1)
    timeline.releaseSpeech()
    timeline.append(Data([3]))
    timeline.beganSpeaking(turn: 5)
    timeline.append(Data([4]))
    let atStart = try #require(timeline.snapshot(for: question, spokenTurn: 5))
    #expect(atStart.timed?.sent == 1 && atStart.second?.sent == 3)
    #expect(atStart.changes == [Data([1]), Data([3])])
    #expect(timeline.snapshot(for: question, spokenTurn: 6) == nil)
    timeline.releaseSpeech()
    #expect(timeline.snapshot(for: question)?.second?.sent == 4)
    #expect(timeline.markCurrent(turn: nil) == 4)
    #expect(timeline.snapshot(for: question) == nil)
    #expect(timeline.setMark(1))
    #expect(timeline.setMark(nil))
    #expect(timeline.mark == nil && timeline.snapshot(for: question) == nil)
    timeline.beganSpeaking(turn: 6)
    #expect(timeline.markCurrent(turn: 5) == nil)
    timeline.clear()
    timeline.beganSpeaking(turn: 7)
    timeline.append(Data([5]))
    #expect(timeline.markCurrent(turn: 7) == nil)
    #expect(timeline.mark == nil)
}

@MainActor @Test func markingNeverExtendsRetentionOrEnablesAnIndex() async throws {
    let question = "跟现在比有什么变化？"
    let withoutIndex = PictureHistory(scope: "A")
    withoutIndex.append(Data([1]))
    #expect(!withoutIndex.setMark(1) && withoutIndex.markCurrent(turn: nil) == nil)
    let timeline = PictureHistory(scope: "A", ttl: .milliseconds(160), indexed: true)
    timeline.append(Data([1]), at: .now.advanced(by: .milliseconds(-80)))
    #expect(timeline.setMark(1))
    timeline.append(Data([2]))
    #expect(timeline.snapshot(for: question) != nil)
    try await sleepMS(105)
    #expect(timeline.mark == nil && timeline.snapshot(for: question) == nil)
    let crowded = PictureHistory(scope: "A", indexed: true)
    crowded.append(Data([1]))
    #expect(crowded.setMark(1))
    for n in 2...61 { crowded.append(Data([UInt8(n)])) }
    #expect(crowded.mark == nil && crowded.snapshot(for: question) == nil)
    #expect(crowded.setMark(61))
    crowded.clear()
    #expect(crowded.mark == nil)
}

@MainActor @Test func delayedOnsetUsesPicturesAlreadySentAtCaptureTime() throws {
    let history = PictureHistory(scope: "studio", indexed: true)
    let end = ContinuousClock.now
    let speaking = end.advanced(by: .milliseconds(-220))
    history.append(Data([3]), number: 3, at: end.advanced(by: .milliseconds(-460)))
    history.append(Data([4]), number: 4, at: end.advanced(by: .milliseconds(-175)))
    history.append(Data([5]), number: 5, at: end.advanced(by: .milliseconds(-50)))
    // The view changed during voice detection and one more time before
    // the UI consumed the audio. Neither picture existed at speech start.
    let mic = MicrophoneCapture()
    let sound = [Int16](repeating: 1200, count: 320).withUnsafeBytes { Data($0) }
    let packets = (0..<4).map { mic.receive(sound, at: speaking.advanced(by: .milliseconds($0 * 20))) }
    let start = packets.first { $0.onset }
    let detected = try #require(start)
    #expect(detected.referenceTime == speaking)
    history.beganSpeaking(turn: 1, at: detected.referenceTime)
    #expect(history.markCurrent(turn: 1) == 3)
    history.releaseSpeech()
    history.beganSpeaking(turn: 2, at: end.advanced(by: .milliseconds(-66)))
    let pair = try #require(history.snapshot(for: "请比较刚才标记的画面和现在的画面。", spokenTurn: 2))
    #expect(pair.timed?.sent == 3 && pair.second?.sent == 4)
    #expect(pair.changes == [Data([3]), Data([4])])
    history.releaseSpeech()
    history.beganSpeaking(turn: 3, at: end.advanced(by: .seconds(-2)))
    #expect(history.markCurrent(turn: 3) == nil)
}
