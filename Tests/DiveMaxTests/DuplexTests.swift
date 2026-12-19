import AVFoundation
import os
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

private func microphoneBuffer(milliseconds: Int, voiced: Bool = true) throws -> AVAudioPCMBuffer {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
    let frames = AVAudioFrameCount(milliseconds * 48)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
    buffer.frameLength = frames
    let samples = try #require(buffer.floatChannelData?[0])
    for i in 0..<Int(frames) { samples[i] = voiced ? Float(sin(Double(i) * 0.08)) * 0.42 : 0 }
    return buffer
}

@MainActor @Test func queuedSpeechBeforeDispatchStopsAnOldClick() async throws {
    let desk = Workbench(), window = FakeWindow()
    desk.mode = .cloud
    desk.cloud.token = "fixture"
    desk.cloud.shareAudio = true
    let session = try desk.makeDuplex()
    defer { desk.stop() }
    let input = DuplexInput(session: session) { Issue.record("The bounded input should not overflow") }
    desk.voice.attachTestStream(input)
    let utterance = try microphoneBuffer(milliseconds: 140)
    // Reproduce the capture/dispatch race deterministically. The actor
    // cannot dequeue these packets until the synchronous draw returns.
    window.nodes = [Node(id: 1, label: "展开", kind: .button)]
    window.sandbox = true
    var observed = false
    window.onMark = {
        observed = true
        input.feed(utterance)
    }
    desk.pilot.submit("点击展开", to: window, options: .init(pace: .fast))
    try await waitUntil { !desk.pilot.active }
    #expect(observed)
    #expect(window.actions.isEmpty)
    #expect(desk.pilot.firstActionMS == nil && desk.pilot.steps == 0)
}

@MainActor @Test func consideringShortNoiseResumesOnlyAfterSilence() async throws {
    let mic = MicrophoneCapture()
    _ = mic.receive(audioPacket)
    // The producer runs on the same actor so it cannot clear the
    // tentative onset until the asynchronous gate actually yields.
    let noise = Task { @MainActor in
        for _ in 0..<3 { _ = mic.receive(Data(count: 640)) }
    }
    try await MicrophoneCapture.$current.withValue(mic.turn) {
        try await MicrophoneCapture.waitForOnset()
        // One more packet reveals whether the quiet reset has happened.
        #expect(!mic.receive(Data(count: 640)).gate.considering)
    }
    await noise.value
}

@MainActor @Test func consideringConfirmedSpeechNeverResumesAnOldAction() async throws {
    let mic = MicrophoneCapture()
    _ = mic.receive(audioPacket)
    let speech = Task { @MainActor in
        for _ in 0..<3 { _ = mic.receive(audioPacket) }
    }
    await MicrophoneCapture.$current.withValue(mic.turn) {
        await #expect(throws: MicrophoneCapture.Interrupted.self) {
            try await MicrophoneCapture.waitForOnset()
        }
    }
    await speech.value
}

@MainActor @Test func consideringStalledCaptureFailsClosed() async throws {
    let mic = MicrophoneCapture()
    _ = mic.receive(audioPacket)
    await MicrophoneCapture.$current.withValue(mic.turn) {
        await #expect(throws: MicrophoneCapture.Interrupted.self) {
            try await MicrophoneCapture.waitForOnset()
        }
    }
    #expect(mic.turn.valid)
}

@Test func pendingOnsetCannotAuthorizeAnOldOrNewTurn() throws {
    let capture = MicrophoneCapture()
    let initial = capture.turn
    let sound = [Int16](repeating: 1024, count: 320).withUnsafeBytes { Data($0) }
    let quiet = Data(count: 640)
    let packets = (0..<4).map { _ in capture.receive(sound) }
    #expect(packets.map(\.onset) == [false, false, false, true])
    #expect(!initial.valid && !capture.turn.valid)
    for packet in packets.dropLast() {
        #expect(capture.consume(packet) == .forward)
        #expect(!capture.turn.valid)
    }
    #expect(capture.consume(packets[3]) == .forward)
    let new = capture.turn
    #expect(!initial.valid && new.valid)
    for _ in 0..<20 { #expect(capture.consume(capture.receive(quiet)) == .forward) }
    // A second speaker may start while the first correction is still queued.
    let pending = (0..<4).map { _ in capture.receive(sound) }
    for _ in 0..<20 { _ = capture.receive(quiet) }
    let next = (0..<4).map { _ in capture.receive(sound) }
    for packet in pending { _ = capture.consume(packet) }
    #expect(!capture.turn.valid && !new.valid)
    for packet in next { _ = capture.consume(packet) }
    #expect(capture.turn.valid && !new.valid)
    capture.close()
    #expect(!capture.turn.valid)
    #expect(capture.consume(capture.receive(quiet)) == .closed)
}

@Test func keyboardRetiresQueuedAudioAndAnOldTaskNeverRegainsItsTurn() async throws {
    let capture = MicrophoneCapture()
    let older = capture.turn
    let queued = (0..<6).map { _ in capture.receive(audioPacket) }
    capture.muteCapturedAudio()
    #expect(capture.turn.valid && !older.valid)
    for packet in queued { #expect(capture.consume(packet) == .mute) }
    let next = capture.receive(Data(count: 640))
    #expect(capture.consume(next) == .forward)
    try await MicrophoneCapture.$current.withValue(capture.turn) {
        try MicrophoneCapture.check()
        for _ in 0..<20 { _ = capture.consume(capture.receive(Data(count: 640))) }
        for _ in 0..<4 { _ = capture.consume(capture.receive(audioPacket)) }
        await Task.yield()
        #expect(throws: MicrophoneCapture.Interrupted.self) { try MicrophoneCapture.check() }
        #expect(capture.turn.valid)
    }
    // Local typing outside the voice task must still work normally.
    try MicrophoneCapture.check()
}

@MainActor @Test func queuedShortSoundAndSilenceDoNotBlockAnOrdinaryInput() async throws {
    let desk = Workbench(), window = FakeWindow()
    desk.mode = .cloud
    desk.cloud.token = "fixture"
    desk.cloud.shareAudio = true
    let session = try desk.makeDuplex()
    defer { desk.stop() }
    let input = DuplexInput(session: session) { Issue.record("unexpected overflow") }
    desk.voice.attachTestStream(input)
    let short = try microphoneBuffer(milliseconds: 40)
    let quiet = try microphoneBuffer(milliseconds: 240, voiced: false)
    window.nodes = [Node(id: 1, label: "展开", kind: .button)]
    window.sandbox = true
    window.onMark = {
        input.feed(short)
        input.feed(quiet)
    }
    desk.pilot.submit("点击展开", to: window, options: .init(pace: .fast))
    try await waitUntil { !desk.pilot.active }
    #expect(window.actions.count == 1)
    #expect(session.microphone.turn.valid)
}

@MainActor @Test func microphoneOverflowStopsBeforeBufferedSpeechCanRun() async throws {
    let desk = Workbench()
    desk.mode = .cloud
    desk.cloud.token = "fixture"
    desk.cloud.shareAudio = true
    let session = try desk.makeDuplex()
    defer { desk.stop() }
    var failures = 0
    var interruptions = 0
    session.onInterrupt = { interruptions += 1 }
    let input = DuplexInput(session: session) { failures += 1 }
    desk.voice.attachTestStream(input)
    let pending = session.microphone.turn
    // Exceed 96 packets before the actor can drain. Receipt of any
    // queued packet would ordinarily interrupt or close this mock session.
    input.feed(try microphoneBuffer(milliseconds: 2200))
    #expect(!pending.valid && !session.microphone.turn.valid)
    try await waitUntil { failures > 0 }
    #expect(failures == 1 && interruptions == 0 && session.open)
}

@MainActor @Test func captureBetweenApprovalAndDispatchPreventsTheClick() async throws {
    let desk = Workbench(), window = FakeWindow()
    desk.mode = .cloud
    desk.cloud.token = "fixture"
    desk.cloud.shareAudio = true
    let session = try desk.makeDuplex()
    defer { desk.stop() }
    let input = DuplexInput(session: session) { Issue.record("unexpected overflow") }
    desk.voice.attachTestStream(input)
    desk.pilot.submit("点击发布", to: window, options: .init(pace: .fast))
    try await waitUntil { desk.pilot.approval != nil }
    let id = try #require(desk.pilot.approval?.id)
    desk.pilot.accept(id)
    input.feed(try microphoneBuffer(milliseconds: 125))
    try await waitUntil { !desk.pilot.active }
    #expect(desk.pilot.approval == nil && window.actions.isEmpty)
}

@Test func typingMutesUnsentAudioWithoutChangingTheWireClock() throws {
    var outbox = MediaOutbox()
    try outbox.push(.audio(audioPacket), ready: true)
    try outbox.push(.audio(Data([4, 6])), ready: true)
    try outbox.push(.image(Data([8])), ready: true)
    outbox.mutePendingAudio()
    try outbox.push(.audio(audioPacket), ready: true)
    #expect(outbox.audioBytes == 1282)
    #expect(outbox.pop(videoAllowed: false) == .audio(Data(count: 640)))
    #expect(outbox.pop(videoAllowed: false) == .audio(Data(count: 2)))
    #expect(outbox.pop(videoAllowed: false) == .audio(audioPacket))
    #expect(outbox.audioBytes == 0)
    #expect(outbox.pop(videoAllowed: true) == .image(Data([8])))
}

@Test func realMicDecisionUsesCaptureTimeInsteadOfArrival() {
    let now = ContinuousClock.now
    let start = AVAudioTime.hostTime(forSeconds: 0.1), host = AVAudioTime.hostTime(forSeconds: 0.2)
    let end = DuplexInput.capturedThrough(start: start, duration: 0.02, host: host, now: now)
    #expect(end.duration(to: now) > .milliseconds(79))
    #expect(end.duration(to: now) < .milliseconds(81))
    #expect(DuplexInput.capturedThrough(start: host, duration: 0.2, host: host, now: now) == now)
}

@MainActor @Test func realMicDecisionRejectsStaleQuietAndEmptyBuffers() async throws {
    let mic = MicrophoneCapture()
    mic.startTap()
    let decision = ContinuousClock.now
    _ = mic.receive(Data(count: 640))
    mic.finishBuffer(through: decision.advanced(by: .milliseconds(-8)))
    // A callback with no converted frames cannot refresh the evidence.
    mic.finishBuffer(through: .now)
    await MicrophoneCapture.$current.withValue(mic.turn) {
        await #expect(throws: MicrophoneCapture.Interrupted.self) {
            try await MicrophoneCapture.waitForOnset(since: decision)
        }
    }
}

@MainActor @Test func realMicDecisionWaitsForSpeechCapturedAfterAcceptance() async throws {
    let desk = Workbench(), window = FakeWindow()
    desk.mode = .cloud
    desk.cloud.token = "fixture"
    desk.cloud.shareAudio = true
    let session = try desk.makeDuplex()
    defer { desk.stop() }
    let input = DuplexInput(session: session) { Issue.record("unexpected overflow") }
    desk.voice.attachTestStream(input)
    let quiet = try microphoneBuffer(milliseconds: 80, voiced: false)
    let newInstruction = try microphoneBuffer(milliseconds: 125)
    desk.pilot.submit("点击发布", to: window, options: .init(pace: .fast))
    try await waitUntil { desk.pilot.approval != nil }
    input.feed(quiet)
    desk.pilot.accept(try #require(desk.pilot.approval?.id))
    // Let the main actor dispatch if it erroneously accepts the old PCM.
    try await Task.sleep(for: .milliseconds(25))
    #expect(desk.pilot.active && window.actions.isEmpty)
    input.feed(newInstruction)
    try await waitUntil { !desk.pilot.active }
    #expect(window.actions.isEmpty)
}

@MainActor @Test func realMicDecisionAdvancesWithQuietAndStopsOnAnUnconfirmedBurst() async throws {
    let mic = MicrophoneCapture()
    mic.startTap()
    try await MicrophoneCapture.$current.withValue(mic.turn) {
        // A solitary scheduled packet can go stale while the main actor
        // runs unrelated tests. Check all three states in the same turn.
        // The approval tests separately exercise asynchronous delivery.
        #expect(throws: MicrophoneCapture.Interrupted.self) { try MicrophoneCapture.checkInput() }
        let decision = ContinuousClock.now
        _ = mic.receive(Data(count: 640))
        mic.finishBuffer(through: .now)
        try await MicrophoneCapture.waitForOnset(since: decision)
        try MicrophoneCapture.checkInput()
        _ = mic.receive(audioPacket)
        #expect(throws: MicrophoneCapture.Interrupted.self) { try MicrophoneCapture.checkInput() }
    }
}

@Test func delayedDeviceBatchPreservesCaptureOrderAcrossMultiplePackets() throws {
    let stamps = OSAllocatedUnfairLock(initialState: [(Int, ContinuousClock.Instant)]())
    let converter = LivePCM(rate: 16_000) { packet, stamp in stamps.withLock { $0.append((packet.count, stamp)) } }
    let end = ContinuousClock.now.advanced(by: .milliseconds(-150))
    let buffer = try microphoneBuffer(milliseconds: 120)
    converter.feed(buffer, through: end)
    let firstEnd = try #require(converter.emittedThrough)
    let received = stamps.withLock { $0 }
    #expect((5...7).contains(received.count))
    let first = try #require(received.first).1
    #expect(abs(120 - Int(first.duration(to: end).components.attoseconds / 1_000_000_000_000_000)) <= 1)
    let span = Duration.seconds(Double(received.reduce(0) { $0 + $1.0 }) / 32000)
    let tolerance = Duration.microseconds(-1)...Duration.microseconds(1)
    #expect(tolerance.contains(first.duration(to: firstEnd) - span))
    for (a, b) in zip(received, received.dropFirst()) {
        #expect(a.1.duration(to: b.1) >= .milliseconds(19) && a.1.duration(to: b.1) <= .milliseconds(21))
    }
    #expect(firstEnd <= end)
    converter.feed(buffer, through: end.advanced(by: .milliseconds(120)))
    let secondStart = try #require(stamps.withLock { $0.dropFirst(received.count).first }).1
    #expect(tolerance.contains(firstEnd.duration(to: secondStart)))
}

@MainActor @Test func followUpReviewWaitsForTheMicrophoneAfterThePreviousEffect() async throws {
    for correction in [true, false] {
        let pilot = Pilot(), window = FakeWindow()
        let tap = MicrophoneCapture()
        tap.startTap()
        pilot.microphone = tap
        var vetoes = 0
        pilot.onCaptureVeto = { vetoes += 1 }
        // Use already converted 20 ms packets. Device conversion and its
        // sample delay have separate tests with actual AVAudioPCMBuffer.
        func feed(_ packet: Data) {
            _ = tap.receive(packet)
            tap.finishBuffer(through: .now)
        }
        let quiet = Data(count: 640)
        window.nodes = [
            Node(id: 1, label: "展开", kind: .button),
            Node(id: 2, label: "收藏", kind: .button),
        ]
        pilot.submit("点击展开，然后点击收藏", to: window, options: .init(pace: .fast, requireEveryStep: true))
        try await waitUntil { pilot.approval != nil }
        let first = try #require(pilot.approval?.id)
        pilot.accept(first)
        feed(quiet)
        try await waitUntil { pilot.steps == 1 }
        // A single quiet packet after the effect does not rule out a
        // correction. The second prompt needs the whole onset window.
        try await Task.sleep(for: .milliseconds(20))
        feed(quiet)
        try await Task.sleep(for: .milliseconds(15))
        #expect(pilot.active && pilot.approval == nil)
        #expect(window.actions.count == 1)
        if correction {
            for _ in 0..<6 { feed(audioPacket) }
            try await waitUntil { !pilot.active }
            #expect(vetoes == 1 && pilot.approval == nil && window.actions.count == 1)
        } else {
            for _ in 0..<5 {
                try await Task.sleep(for: .milliseconds(20))
                feed(quiet)
                if pilot.approval != nil { break }
            }
            try await waitUntil { pilot.approval != nil }
            let next = try #require(pilot.approval?.id)
            #expect(next != first)
            pilot.accept(next)
            try await Task.sleep(for: .milliseconds(25))
            #expect(pilot.active && window.actions.count == 1)
            feed(quiet)
            try await waitUntil { !pilot.active }
            #expect(vetoes == 0 && window.actions.count == 2)
        }
    }
}

// An unusually long callback followed by a short one can satisfy a
// converter request entirely from its old tail. Test the waveform, not
// just the duration: losing the middle and repeating the end is also wrong.
@Test func unequalDeviceBlocksPreserveSamplesAcrossTheConverterBoundary() throws {
    func render(_ sizes: [Int], interleaved: Bool, rate: Double) throws -> [Int16] {
        let format = try #require(
            AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2,
                interleaved: interleaved))
        let received = OSAllocatedUnfairLock(initialState: [Int16]())
        let converter = LivePCM(rate: 16_000) { packet in
            received.withLock { result in
                packet.withUnsafeBytes { bytes in
                    for offset in stride(from: 0, to: bytes.count, by: 2) {
                        result.append(bytes.loadUnaligned(fromByteOffset: offset, as: Int16.self))
                    }
                }
            }
        }
        var total = 0
        let start = ContinuousClock.now
        for size in sizes {
            let input = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(size)))
            input.frameLength = input.frameCapacity
            let channels = try #require(input.floatChannelData)
            for i in 0..<size {
                let t = Double(total + i)
                let left = Float(0.27 * sin(t * 0.031) + 0.07 * sin(t * 0.087))
                let right = Float(0.34 * cos(t * 0.061))
                channels[0][i * input.stride] = left
                channels[1][i * input.stride] = right
            }
            total += size
            #expect(converter.feed(input, through: start.advanced(by: .seconds(Double(total) / rate))))
        }
        let samples = received.withLock { $0 }
        #expect(abs(Double(samples.count) - Double(total) * 16000 / rate) <= 1)
        #expect(samples.contains { abs(Int($0)) > 500 })
        return samples
    }
    for rate in [48000.0, 44100.0] {
        for interleaved in [true, false] {
            let mixed = try render([3840, 6000, 6000, 960, 960], interleaved: interleaved, rate: rate)
            let regular = try render([Int](repeating: 480, count: 37), interleaved: interleaved, rate: rate)
            #expect(abs(mixed.count - regular.count) <= 1)
            let error = zip(mixed, regular).map { abs(Int($0.0) - Int($0.1)) }.max()
            let peak = try #require(error)
            #expect(peak <= 2)
        }
    }
}
