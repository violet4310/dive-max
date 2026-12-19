import Foundation
import Testing
@testable import DiveMax

private func event(_ content: String) throws -> String {
    let message = ["choices": [["delta": ["content": content]]]]
    return "data: " + String(decoding: try JSONSerialization.data(withJSONObject: message), as: UTF8.self)
}

@Test func streamFraming() throws {
    var s = EventStream()
    let first = ##"{"op":"click","value":"#2"}"##
    let next = ##"{"op":"mark","value":"#5"}"##
    #expect(try s.accept(": comment").isEmpty)
    #expect(try s.accept(event(first)).isEmpty)
    #expect(try s.accept("").isEmpty)
    #expect(try s.accept(event("\n" + next)).isEmpty)
    #expect(try s.accept("") == [first])
    #expect(try s.accept("data: [DONE]").isEmpty)
    #expect(try s.accept("") == [next])
    #expect(s.complete && s.records == 2)
}
@Test func noTruncatedOrOversizedAction() throws {
    var s = EventStream()
    _ = try s.accept("data: {\"choices\":[{\"finish_reason\":\"length\",\"delta\":{\"content\":\"abc\"}}]}")
    #expect(throws: DiveError.self) { try s.accept("") }
    var oversize = EventStream()
    _ = try oversize.accept(event("1\n2\n3\n4\n"))
    #expect(throws: DiveError.self) { try oversize.accept("") }
}
@Test func streamRevalidatesAgainstCurrentControls() {
    let node = Node(id: 3, label: "网格", kind: .toggle, state: "on")
    let other = Node(id: 3, label: "网格", kind: .toggle, state: "off")
    let original = Scene(scope: "window", nodes: [node])
    let press = Intent(.click, "#3")
    #expect(ProposalStream.reusable(press, from: original, in: original))
    #expect(!ProposalStream.reusable(press, from: original, in: Scene(scope: "window", nodes: [other])))
    #expect(!ProposalStream.reusable(press, from: original, in: Scene(scope: "elsewhere", nodes: [node])))
    #expect(!ProposalStream.reusable(Intent(.type, "ok"), from: original, in: original))
    #expect(!ProposalStream.reusable(Intent(.done, "done"), from: original, in: original))
}

@Test func privateGatewaysAndCredentials() throws {
    var config = LiveOptions(token: "session-only")
    let req = try config.request()
    #expect(req.url?.scheme == "wss" && req.url?.absoluteString.contains("session-only") == false)
    #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer session-only")
    config.vendor = .gemini
    #expect(config.token.isEmpty)
    #expect(throws: DiveError.self) { try config.request(environment: [:]) }
    config.token = "second-session"
    #expect(try config.request().value(forHTTPHeaderField: "x-goog-api-key") == "second-session")
    for address in ["ws://example.test/", "wss://key:password@example.test", "wss://example.test/?key=untrusted"] {
        config.gateway = address
        config.token = "fixture"
        #expect(throws: DiveError.self) { try config.request() }
    }
    config.gateway = "ws://127.0.0.1:1234/test"
    config.token = ""
    #expect(try config.request().url?.port == 1234)
}
@Test func onlyCompleteBoundTools() throws {
    let wire = LiveWire(LiveOptions())
    func message(_ object: [String: Any]) throws -> LiveEvent {
        try wire.receive(JSONSerialization.data(withJSONObject: object))
    }
    #expect(try message(["type": "response.function_call_arguments.delta", "delta": "{}"]) == .ignore)
    let action = ##"{"ticket":"abc","op":"click","value":"#1"}"##
    let packet = [
        "type": "response.function_call_arguments.done", "name": "propose", "call_id": "ok", "arguments": action,
    ]
    guard case .call(let call) = try message(packet) else {
        Issue.record("missing live tool")
        return
    }
    #expect(call.id == "ok" && call.ticket == "abc")
    let wrong = packet.merging(["name": "exec"]) { _, new in new }
    #expect(throws: DiveError.self) { try message(wrong) }
    #expect(try message(["type": "response.done", "response": ["status": "cancelled"]]) == .cancel)
}

@Test func relayBoundaries() throws {
    var settings = CloudSettings(token: "only-fixture")
    #expect(throws: DiveError.self) { try settings.voiceOptions(studio: true) }
    #expect(try settings.chatOptions(studio: true).shareImage)
    #expect(try !settings.chatOptions(studio: false).shareImage)
    settings.shareAudio = true
    var config = try settings.voiceOptions(studio: false)
    #expect(config.vendor == .seed && !config.shareImage && config.shareAudio)
    let req = try config.request()
    #expect(req.url?.host == "router.shengsuanyun.com")
    #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer only-fixture")
    #expect(req.url?.absoluteString.contains("only-fixture") == false)
    for route in ["wss://example.test/path", "ws://127.0.0.1:1234", "wss://router.shengsuanyun.com/other"] {
        config.gateway = route
        #expect(config.token.isEmpty && !config.shareAudio && !config.shareImage)
        config.token = "fixture"
        #expect(throws: DiveError.self) { try config.request() }
    }
}
@Test func seedEvents() throws {
    let wire = LiveWire(LiveOptions(vendor: .seed, model: LiveVendor.seed.model))
    func receive(_ message: [String: Any]) throws -> LiveEvent {
        try wire.receive(JSONSerialization.data(withJSONObject: message))
    }
    let intro = wire.setup(seedContext: "user-test")
    #expect(intro["type"] as? String == "session.create")
    #expect(try receive(["type": "session.created"]) == .ready)
    #expect(
        try receive(["type": "conversation.item.input_audio_transcription.delta", "delta": "小"])
            == .words("小", final: false))
    #expect(
        try receive(["type": "conversation.item.input_audio_transcription.completed", "text": "小船。"])
            == .words("小船。", final: true))
    let event = "response.function_call_arguments.done"
    let call = ["name": "propose", "call_id": "action", "arguments": ##"{"ticket":"test","op":"click","value":"#4"}"##]
    guard case .call(let command) = try receive(["type": event, "items": [call]]) else {
        Issue.record("no live tool")
        return
    }
    #expect(command.ticket == "test" && command.id == "action")
    #expect(throws: DiveError.self) { try receive(["type": event, "items": [call, call]]) }
    #expect(throws: DiveError.self) {
        try receive(["type": "conversation.item.input_audio_transcription.completed", "text": ""])
    }
    #expect(wire.prompt("test", prior: nil, audioBytes: 32000).isEmpty)
    #expect(wire.prompt("test", prior: "action", audioBytes: 32000).count == 1)
}
@MainActor @Test func correctedSpeechRejectsPriorTool() {
    #expect(LiveTurn.sameUtterance("请换成沙漠", "请换成沙漠。"))
    #expect(!LiveTurn.sameUtterance("请换成沙漠", "别换成沙漠。"))
    #expect(!LiveTurn.sameUtterance("点击沙丘", "点击沙丘，再选海岸。"))
    #expect(!LiveTurn.sameUtterance("输入 AB", "输入 A B。"))
}

@Test func readOnlyResponsesStayReadOnly() throws {
    let scene = Scene(scope: "board", nodes: [Node(id: 1, label: "选择", kind: .button)])
    let overlay = ReplyFormat(goal: "在窗口显示标签，写出你看到的标志", history: [])
    let question = ReplyFormat(goal: "上面的字是什么？", history: [])
    #expect(overlay == .label && question == .answer)
    #expect(ReplyFormat(goal: "点击标签页", history: []) == .steps)
    #expect(try overlay.decode(" 山海 ", scene: scene) == Intent(.label, "山海"))
    #expect(try question.decode("第一行\n第二行", scene: scene) == Intent(.answer, "第一行\n第二行"))
    #expect(try overlay.decode("?", scene: scene).op == .answer)
    let press = ##"{"op":"click","value":"#1"}"##
    for format in [overlay, question] {
        #expect(throws: DiveError.self) { try format.decode(press, scene: scene) }
        #expect(try format.decode("click #1", scene: scene).changesUI == false)
        let envelope = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": press]]]])
        #expect(throws: DiveError.self) { try HTTPPlanner.parse(envelope, scene: scene, format: format) }
    }
    #expect(throws: DiveError.self) { try overlay.decode("not\none line", scene: scene) }
    #expect(throws: DiveError.self) { try overlay.decode("密码", scene: scene) }
    #expect(throws: DiveError.self) { try ReplyFormat.steps.decode("click #1", scene: scene) }
    #expect(try ReplyFormat.steps.decode(press, scene: scene).op == .click)
}

@Test func writtenResponseWaitsForCompleteFrame() throws {
    var s = EventStream(collectText: true)
    for value in ["接收中\n", "第二行\n", "结束"] {
        _ = try s.accept(event(value))
        #expect(try s.accept("").isEmpty)
    }
    _ = try s.accept("data: [DONE]")
    #expect(try s.accept("") == ["接收中\n第二行\n结束"])
    #expect(s.complete && s.records == 1)
}

@Test func environmentKeysCannotFollowCustomGateways() throws {
    let vars = ["OPENAI_API_KEY": "fixture-a", "GEMINI_API_KEY": "fixture-b"]
    var options = LiveOptions()
    let a = try options.request(environment: vars)
    #expect(a.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-a")
    #expect(a.value(forHTTPHeaderField: "x-goog-api-key") == nil)
    options.vendor = .gemini
    let b = try options.request(environment: vars)
    #expect(b.value(forHTTPHeaderField: "x-goog-api-key") == "fixture-b")
    #expect(b.value(forHTTPHeaderField: "Authorization") == nil)
    options.gateway = "ws://127.0.0.1:8080/"
    #expect(try options.request(environment: vars).allHTTPHeaderFields?.isEmpty != false)
    options.gateway = "wss://example.test/route"
    #expect(throws: DiveError.self) { try options.request(environment: vars) }
    options.token = "explicit"
    #expect(try options.request(environment: vars).value(forHTTPHeaderField: "x-goog-api-key") == "explicit")
    options.gateway = ""
    #expect(throws: DiveError.self) { try options.request(environment: ["GEMINI_API_KEY": "bad\nvalue"]) }
    options.vendor = .seed
    #expect(throws: DiveError.self) { try options.request(environment: vars) }
}

@Test func plannerStreamingOnlyDisplaysACompleteChecklistItem() {
    var preview = PlanExcerpt()
    for data in [" {", "\"pla", "n\":[\"A ", "\\\"quote", "\\\" ]", " ok\""] {
        #expect(preview.receive(data) == nil)
    }
    #expect(preview.receive(",") == "A \"quote\" ] ok")
    #expect(preview.receive(#""other"],"op":"click"}"#) == nil)
    var entire = PlanExcerpt()
    #expect(entire.receive(#"{"plan":["查看图片"],"op":"click"}"#) == "查看图片")
    for text in [
        #"{"value":{"plan":["nested"]}}"#, #"{"plan":["password"]}"#,
        #"{"plan":["head\nbody"]}"#, #"{"plan":["claimed"more"]}"#, #"{"plan":[""]}"#,
        ##"{"plan":["click #12"]}"##, #"{"plan":["truncated""#, String(repeating: " ", count: 1600),
    ] {
        var parser = PlanExcerpt()
        #expect(parser.receive(text) == nil)
    }
}

@MainActor @Test func preparedStreamShowsOnlyOneWholeItemAndCannotReviveAfterCancel() {
    for buffered in [true, false] {
        let stream = PlanPreview()
        var items = [String]()
        stream.receive(#"{"plan":["核对"#)
        if buffered { stream.receive(#"范围","#) }
        #expect(items.isEmpty)
        stream.connect { items.append($0) }
        #expect(items.count == (buffered ? 1 : 0))
        if !buffered { stream.receive(#"范围","#) }
        stream.receive(#""执行"],"op":"click"}"#)
        stream.connect { items.append($0) }
        #expect(items == ["核对范围"])
    }
    for prefix in [#"{"plan":["过期"]"#, #"{"plan":["过"#, ""] {
        let abandoned = PlanPreview()
        abandoned.receive(prefix)
        abandoned.discard()
        abandoned.connect { _ in Issue.record("An obsolete step became visible") }
        abandoned.receive(#"期"]}"#)
        abandoned.receive(#"{"plan":["过期"]}"#)
    }
}
