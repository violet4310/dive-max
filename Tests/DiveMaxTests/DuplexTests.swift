import AVFoundation
import Foundation
import Testing
@testable import DiveMax

private let audioPacket = [Int16](repeating: 2400, count: 320).withUnsafeBytes { Data($0) }

@Test func commandPriorityAndLatestFrameOnly() throws {
    var outbox = MediaOutbox()
    try outbox.push(.image(Data([1])), ready: false)
    try outbox.push(.audio(audioPacket), ready: false)
    try outbox.push(.image(Data([2])), ready: false)
    try outbox.push(.control("cancel"), ready: true)
    #expect(outbox.pop(videoAllowed: true) == .control("cancel"))
    #expect(outbox.pop(videoAllowed: false) == .audio(audioPacket))
    #expect(outbox.pop(videoAllowed: false) == nil)
    #expect(outbox.pop(videoAllowed: true) == .image(Data([2])))
    #expect(outbox.pop(videoAllowed: true) == nil && outbox.audioBytes == 0)
    for _ in 0..<50 { try outbox.push(.audio(audioPacket), ready: true) }
    #expect(throws: DiveError.self) { try outbox.push(.audio(audioPacket), ready: true) }
    #expect(throws: DiveError.self) { try outbox.push(.image(Data(count: 101_000)), ready: false) }
}

@Test func speechOnsetRearmsOnlyAfterSilence() {
    var gate = SpeechOnset()
    for _ in 0..<3 { #expect((!gate.receive(audioPacket)) == true) }
    #expect((gate.receive(audioPacket)) == true)
    for _ in 0..<22 { #expect((!gate.receive(audioPacket)) == true) }
    for _ in 0..<18 { #expect((!gate.receive(Data(count: 640))) == true) }
    for _ in 0..<3 { #expect((!gate.receive(audioPacket)) == true) }
    #expect((gate.receive(audioPacket)) == true)
}

@Test func aFinalRequiresRecentPCMAndCannotBeReplayed() {
    var turn = Utterance()
    #expect((turn.start("silent") && !turn.complete("silent")) == true)
    #expect((turn.onset()) == true)
    #expect((!turn.start("spoken")) == true)
    #expect((turn.update("half", id: "spoken")) == true)
    #expect((!turn.complete("stale")) == true)
    #expect((turn.complete("spoken")) == true)
    #expect((!turn.complete("spoken") && !turn.start("spoken")) == true)
    #expect((turn.onset()) == true)
    #expect((!turn.complete("spoken")) == true)
    #expect((turn.complete("")) == true)
    #expect((!turn.complete("")) == true)
    #expect((turn.onset()) == true)
    #expect((!turn.start("pending")) == true)
    turn.invalidate()
    #expect((!turn.complete("pending")) == true)
}

@Test func noDesktopToolsOrImplicitVideo() throws {
    let packet = DuplexWire.setup(video: false)
    #expect(packet["extension"] == nil)
    let session = try #require(packet["session"] as? [String: Any])
    let tools = try #require(session["tools"] as? [[String: Any]])
    #expect(tools.count == 1 && tools[0]["name"] as? String == "task_status")
    #expect(DuplexWire.setup(video: true)["extension"] != nil)
    let attack = #"{"type":"response.function_call_arguments.done","items":[{"name":"click","call_id":"1"}]}"#
    #expect(throws: DiveError.self) { try DuplexWire.decode(Data(attack.utf8)) }
    #expect(try DuplexWire.decode(Data(#"{"type":"response.done","response":{"usage":{}}}"#.utf8)) == .ignore)
    #expect(try DuplexWire.decode(Data(#"{"type":"response.canceled"}"#.utf8)) == .interrupted(""))
    #expect(throws: DiveError.self) {
        try DuplexWire.decode(Data(#"{"type":"response.output_audio.delta","delta":"AA=="}"#.utf8))
    }
}

@MainActor @Test func streamingOutputSamplesHaveCorrectAmplitude() throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1))
    let pcm = Data([0, 128, 0, 0, 255, 127])
    let buffer = try #require(StreamPlayer.samples(pcm, format: format))
    let samples = try #require(buffer.floatChannelData?[0])
    #expect(buffer.frameLength == 3 && samples[0] == -1 && samples[1] == 0 && samples[2] > 0.99)
    #expect(StreamPlayer.samples(Data([0]), format: format) == nil)
}

@MainActor @Test func changeOfScopeAndSharingInterruptsLiveSession() throws {
    let desk = Workbench()
    desk.mode = .cloud
    desk.cloud.token = "fixture"
    desk.cloud.shareAudio = true
    let connection = try desk.makeDuplex()
    #expect(connection.open && !connection.connected)
    desk.cloud.shareWindow = true
    #expect(desk.duplex == nil && !connection.open && !desk.voice.listening)
    let other = try desk.makeDuplex()
    desk.cloud.shareAudio = false
    #expect(!other.open && desk.duplex == nil)
}

@Test func interruptionRemovesOnlyOldControlPackets() throws {
    var packets = MediaOutbox()
    try packets.push(.audio(audioPacket), ready: true)
    try packets.push(.image(Data([5])), ready: true)
    try packets.push(.control("previous-TTS"), ready: true)
    packets.interrupt()
    try packets.push(.control("cancel"), ready: true)
    #expect(packets.pop(videoAllowed: true) == .control("cancel"))
    #expect(packets.pop(videoAllowed: true) == .audio(audioPacket))
    #expect(packets.pop(videoAllowed: true) == .image(Data([5])))
    #expect(packets.pop(videoAllowed: true) == nil)
}

@MainActor @Test func keyboardOwnsInputBeforeReturnAndLateApprovalIsInert() async throws {
    let desk = Workbench(), window = Studio(sandbox: false)
    desk.mode = .cloud
    desk.cloud.token = "fixture"
    desk.cloud.shareAudio = true
    let conversation = try desk.makeDuplex()
    defer { desk.stop() }
    // No microphone, socket or API is opened. A pending native confirmation
    // must be invalidated by the binding, even before a new goal is parsed.
    desk.pilot.submit("点击海岸", to: window, options: .init(pace: .fast, requireEveryStep: true))
    try await waitUntil { desk.pilot.approval != nil }
    let old = try #require(desk.pilot.approval?.id)
    var interruptions = 0
    let stop = conversation.onInterrupt
    conversation.onInterrupt = {
        interruptions += 1
        stop()
    }
    desk.editDraft("修")
    #expect(!desk.pilot.active && desk.pilot.approval == nil && conversation.composing)
    desk.pilot.accept(old)
    desk.editDraft("修改")
    for _ in 0..<6 { conversation.push(audioPacket) }
    #expect(conversation.generation == 0 && interruptions == 1)
    desk.editDraft("")
    // The end of a sentence spoken over an edit cannot grab control.
    for _ in 0..<20 { conversation.push(audioPacket) }
    #expect(conversation.generation == 0 && !conversation.composing)
    for _ in 0..<19 { conversation.push(Data(count: 640)) }
    for _ in 0..<4 { conversation.push(audioPacket) }
    #expect(conversation.generation == 1 && interruptions == 2)
    await Task.yield()
    #expect(window.undoStack.isEmpty && window.poster == Poster())
}

@Test func speechCannotBeReattachedAfterTyping() {
    var turn = Utterance()
    _ = turn.onset()
    _ = turn.start("first")
    turn.invalidate()
    turn.retire("interrupted")
    _ = turn.onset()
    #expect((!turn.complete("first")) == true)
    #expect((!turn.update("late", id: "interrupted")) == true)
    #expect((!turn.complete("interrupted")) == true)
    #expect((turn.complete("next")) == true)
}

@MainActor @Test func windowPreviewLivesOnlyInsideItsOwnSharingSession() throws {
    let desk = Workbench(tab: .desktop)
    desk.mode = .cloud
    desk.cloud.shareAudio = true
    desk.cloud.shareWindow = true
    desk.cloud.token = "fixture"
    let config = try desk.cloud.voiceOptions(studio: false)
    let jpeg = try Frame.transmissionJPEG(desk.studio.image())
    let feed = LivePicture(testSource: { jpeg })
    let session = try DuplexSession(options: config, scope: "simulator", picture: feed, validate: {})
    desk.bind(session)
    #expect(desk.sentFrame == nil)
    session.onFrame(jpeg, 2)
    #expect(desk.sentFrame?.number == 2)
    desk.stop()
    session.onFrame(jpeg, 4)
    #expect(desk.sentFrame == nil && !session.open)
    let another = try DuplexSession(options: config, scope: "simulator", picture: feed, validate: {})
    desk.bind(another)
    session.onFrame(jpeg, 5)
    #expect(desk.sentFrame == nil)
    another.onFrame(jpeg, 1)
    #expect(desk.sentFrame?.number == 1)
    desk.cloud.shareWindow = false
    #expect(desk.sentFrame == nil && desk.duplex == nil && !another.open)
}

@Test func informationalImperativesAreReadOnlyEvenWithoutAQuestionMark() throws {
    for goal in [
        "总结当前窗口的内容", "请帮我解释一下这里的删除按钮", "快速分析这个表格", "Please summarize the visible choices",
        "Describe all options", "Tell me where the lights are", "帮我读一下「点击确认」",
    ] {
        #expect(ModelIntent.classify(goal) == .answer)
        #expect(throws: DiveError.self) { try ModelIntent.guardReadOnly(goal, Intent(.click, "#1")) }
    }
    #expect(ModelIntent.classify("请先总结页面，然后输入一行备注") == .click)
    #expect(ModelIntent.classify("点击总结按钮") == .click)
}

@MainActor @Test func changingWorkspaceClearsPriorResultsAndPermission() async throws {
    let desk = Workbench()
    desk.mode = .off
    desk.send("点击海岸")
    try await Bench.waitFor(desk.pilot)
    #expect(!desk.lastCommand.isEmpty && !desk.pilot.receipts.isEmpty)
    desk.switchTo(.desktop)
    #expect(desk.lastCommand.isEmpty && desk.draft.isEmpty)
    #expect(desk.pilot.receipts.isEmpty && desk.pilot.answer.isEmpty && desk.pilot.remaining.isEmpty)
    #expect(desk.pilot.firstActionMS == nil && desk.pilot.elapsed == 0 && desk.pilot.steps == 0)
    #expect(!desk.pilot.goalVerified && desk.pilot.approval == nil)
}

@Test func aServerFinalInsideSpeechWaitsForQuietOrRetiresWhenMoreVoicedPCMArrives() {
    var gate = SpeechOnset(), item = Utterance()
    let silence = Data(count: 640)
    for _ in 0..<4 { _ = gate.receive(audioPacket) }
    _ = item.onset()
    _ = item.start("first")
    #expect(item.finish("first", text: "An unfinished request", gate: gate) == .waiting)
    #expect(item.finish("first", text: "injected duplicate", gate: gate) == .waiting)
    #expect(item.start("second") == false)
    for _ in 0..<3 {
        _ = gate.receive(audioPacket)
        #expect(item.advance(gate) == .waiting)
    }
    _ = gate.receive(audioPacket)
    #expect(item.advance(gate) == .restart)
    #expect(item.generation == 2 && item.hearing)
    #expect(item.finish("first", text: "old", gate: gate) == .waiting)
    #expect(item.finish("second", text: "new", gate: gate) == .waiting)
    for _ in 0..<17 {
        _ = gate.receive(silence)
        #expect(item.advance(gate) == .waiting)
    }
    _ = gate.receive(silence)
    #expect(item.advance(gate) == .deliver("new"))
    #expect(item.advance(gate) == .waiting && !item.hearing)
    #expect(item.finish("second", text: "old again", gate: gate) == .waiting)
}

@Test func cancelledOrAmbiguousEndpointsCannotUseAQuietGapAsAuthorization() {
    for cancel in [true, false] {
        var gate = SpeechOnset(), item = Utterance()
        for _ in 0..<4 { _ = gate.receive(audioPacket) }
        _ = item.onset()
        #expect(item.finish("id", text: "change", gate: gate) == .waiting)
        #expect(item.start("other") == false)
        if cancel { item.invalidate() }
        for _ in 0..<24 {
            _ = gate.receive(Data(count: 640))
            #expect(item.advance(gate) == .waiting)
        }
        #expect(!item.hearing && !item.start("other"))
        #expect(item.finish("id", text: "change", gate: gate) == .waiting)
    }
}

@Test func aFinalMayRevokeButCannotCompressAnEntireRequestIntoAssent() {
    var checker = SpeechIntegrity()
    var gate = SpeechOnset()
    checker.begin(gate)
    checker.observe("please change the third field and the subject")
    checker.observe("ok")
    #expect(checker.check("OK!", gate: gate) == .incomplete)
    #expect(checker.check("Stop.", gate: gate) == .clear)
    #expect(checker.check("Please change the third field and its heading.", gate: gate) == .clear)
    checker.split()
    #expect(checker.check("Please change the third field and its heading.", gate: gate) == .incomplete)
    #expect(checker.check("停！", gate: gate) == .clear)
    checker = SpeechIntegrity()
    #expect(checker.check("采纳。", gate: gate) == .assent)
    #expect(checker.check("点击确认。", gate: gate) == .clear)
    #expect(checker.check("继续刚才的任务", gate: gate) == .clear)
    checker.begin(gate)
    for _ in 0..<125 { _ = gate.receive(audioPacket) }
    #expect(checker.check("点击。", gate: gate) == .incomplete)
}

@Test @MainActor func cancelledRequestsAreAbsentFromOrdinaryTurnHistory() {
    let memory = TaskMemory()
    _ = memory.recall("A")
    memory.save(scope: "A", goal: "Previous command", result: "Stopped", effects: [], interruptedViews: ViewNotes())
    memory.save(scope: "A", goal: "Action in flight", result: "Unknown", effects: [], interruptedGoal: true)
    memory.save(scope: "A", goal: "New goal", result: "OK", effects: [])
    #expect(memory.snapshot("A").compactMap { $0["request"] } == ["New goal"])
}

@Test func silentServerStartsDoNotOwnOrInterruptTheNextTurn() {
    var gate = SpeechOnset(), item = Utterance()
    for _ in 0..<4 { _ = gate.receive(audioPacket) }
    _ = item.onset()
    _ = item.startRemote("A", gate: gate)
    for _ in 0..<18 { _ = gate.receive(Data(count: 640)) }
    #expect(item.finish("A", text: "first", gate: gate) == .deliver("first"))
    let pendingReview = item.generation
    #expect((!item.startRemote("B", gate: gate)) == true)
    #expect((!item.update("reply", id: "B")) == true)
    #expect(item.generation == pendingReview && !item.hearing)
    for _ in 0..<4 { _ = gate.receive(audioPacket) }
    #expect((item.onset()) == true)
    #expect((!item.startRemote("B", gate: gate)) == true)
    #expect((item.update("new goal", id: "B")) == true)
    #expect(item.generation == pendingReview + 1)
}

@Test func manualEndWaitsForAudioAndNeverReleasesAPartialOrStaleFinal() {
    var gate = SpeechOnset(), turn = Utterance()
    let silence = Data(count: 640)
    #expect((!turn.requestEnd(gate)) == true)
    for _ in 0..<4 { _ = gate.receive(audioPacket) }
    #expect((turn.onset()) == true)
    #expect((!turn.requestEnd(gate)) == true)
    #expect((turn.update("still partial", id: "a")) == true)
    #expect((turn.requestEnd(gate)) == true)
    #expect((!turn.requestEnd(gate)) == true)
    #expect((!turn.takeEnd(gate, queuedAudio: 0)) == true)
    for _ in 0..<18 { _ = gate.receive(silence) }
    #expect((!turn.takeEnd(gate, queuedAudio: 640)) == true)
    #expect((turn.takeEnd(gate, queuedAudio: 0)) == true)
    #expect((!turn.takeEnd(gate, queuedAudio: 0)) == true)
    #expect(turn.hearing && !turn.requestEnd(gate))
    for _ in 0..<4 { _ = gate.receive(audioPacket) }
    #expect((turn.onset()) == true)
    #expect(turn.partial.isEmpty)
    for _ in 0..<18 { _ = gate.receive(silence) }
    #expect(turn.finish("a", text: "old", gate: gate) == .waiting)
    #expect(turn.finish("", text: "ambiguous", gate: gate) == .waiting)
    #expect(turn.finish("b", text: "correction", gate: gate) == .deliver("correction"))
}

@Test func continuedSpeechAndKeyboardWithdrawTheManualEndMarker() {
    var gate = SpeechOnset(), turn = Utterance()
    for _ in 0..<4 { _ = gate.receive(audioPacket) }
    _ = turn.onset()
    _ = turn.update("go", id: "item")
    #expect((turn.requestEnd(gate)) == true)
    for _ in 0..<5 { _ = gate.receive(audioPacket) }
    for _ in 0..<18 { _ = gate.receive(Data(count: 640)) }
    #expect((!turn.takeEnd(gate, queuedAudio: 0)) == true)
    #expect((turn.requestEnd(gate)) == true)
    turn.invalidate()
    #expect((!turn.takeEnd(gate, queuedAudio: 0)) == true)
    #expect(turn.finish("item", text: "late", gate: gate) == .waiting)
}
