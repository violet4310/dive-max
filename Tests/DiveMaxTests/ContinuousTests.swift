import Foundation
import AVFoundation
import Testing
@testable import DiveMax

private func pcm(_ level: Int16, frames: Int = 320) -> Data {
    [Int16](repeating: level, count: frames).withUnsafeBytes { Data($0) }
}

@Test func ambientSoundAndTransientDoNotWake() {
    var gate = SpeechGate()
    for _ in 0..<130 {
        #expect(gate.append(pcm(155)) == nil)
        #expect(gate.bytes <= SpeechGate.capacity)
    }
    for _ in 0..<4 { #expect(gate.append(pcm(-2200)) == nil) }
    for _ in 0..<3 { #expect(gate.append(pcm(3)) == nil) }
    #expect(gate.append(pcm(500)) == nil)
    #expect(gate.append(Data([11])) == nil)
    #expect(gate.append(pcm(1300, frames: 321)) == nil)
}

@Test func speechGateRetainsOnsetAndResets() throws {
    var gate = SpeechGate()
    for _ in 0..<80 { _ = gate.append(pcm(0)) }
    for _ in 0..<4 { #expect(gate.append(pcm(-3000)) == nil) }
    let trigger = gate.append(pcm(4000))
    let samples = try #require(trigger)
    #expect(samples.count == 16 && samples[11] == pcm(-3000))
    #expect(samples.last == pcm(4000))
    #expect(gate.bytes == 0)
    #expect(gate.append(pcm(3000)) == nil)
}

@MainActor @Test func noUploadIfFollowUpWindowChanged() async throws {
    let options = LiveOptions(
        vendor: .seed, model: LiveVendor.seed.model, gateway: "ws://127.0.0.1:9/unused", shareImage: true,
        shareAudio: true)
    let turn = try LiveTurn(options: options, picture: LivePicture(studio: Studio()))
    defer { turn.close() }
    turn.observeStart = { Scene(scope: "window-two", nodes: []) }
    turn.requiredScope = "window-one"
    await #expect(throws: DiveError.self) { try await turn.prepareContext() }
    #expect(turn.speechScope == nil && turn.audioBytes == 0 && turn.frameCount == 0)
}

@MainActor @Test func typedTaskCannotEnableCloudListening() async throws {
    let desk = Workbench()
    desk.mode = .cloud
    desk.cloud.shareAudio = true
    desk.handsFree = true
    desk.voice.simulateFollowUp = true
    desk.send("点击海岸")
    try await waitUntil { !desk.pilot.active }
    #expect(desk.studio.poster.place == .sea && desk.live == nil)
    #expect(!desk.voice.listening && !desk.voice.starting && !desk.voice.waiting)
    desk.cloud.shareAudio = false
    #expect(!desk.handsFree)
}

@MainActor @Test func queuedSoundCannotReopenStoppedConversation() async throws {
    let voice = Voice()
    voice.simulateFollowUp = true
    var attempts = 0
    voice.begin(
        language: "zh-CN", continuous: false,
        wake: {
            attempts += 1
            throw DiveError("Must not connect")
        })
    #expect(voice.waiting && voice.listening)
    let audio = try #require(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
    let block = try #require(AVAudioPCMBuffer(pcmFormat: audio, frameCapacity: 320))
    block.frameLength = 320
    block.floatChannelData?[0].update(repeating: 0.5, count: 320)
    for _ in 0..<12 { voice.feedTest(block) }
    voice.stop()
    try await sleepMS(85)
    #expect(attempts == 0 && !voice.waiting && !voice.listening && voice.problem == nil)
}

@MainActor @Test func waitingMicrophoneClosesAfterIdlePeriod() async throws {
    let voice = Voice()
    voice.simulateFollowUp = true
    var opened = false, closed = false
    voice.onIdle = { closed = true }
    let clock = Stopwatch()
    voice.begin(
        language: "zh-CN", continuous: false,
        wake: {
            opened = true
            throw DiveError("Must remain offline")
        })
    try await sleepMS(200)
    #expect(voice.waiting && voice.listening)
    while voice.waiting && clock.ms < 17000 { try await sleepMS(50) }
    #expect(clock.ms >= 14900 && !opened && closed && !voice.waiting && !voice.listening)
}

@Test func voiceHeaderKeepsControlsAndLimitsStaticText() throws {
    var nodes = (1...80).map { Node(id: $0, label: String(repeating: "这是一段文字", count: 10), kind: .label) }
    nodes.append(Node(id: 81, label: "保存", kind: .button))
    nodes.append(Node(id: 82, label: "密码", kind: .field))
    let scene = Scene(scope: "test", nodes: nodes)
    let compact = try LiveTurn.voiceContext(goal: "", scene: scene, history: [], includeStatic: true)
    let serialized = try HTTPPlanner.json(compact)
    #expect(serialized.utf8.count < 1950 && !serialized.contains("密码"))
    #expect(compact["limited"] as? Bool == true)
    let offered = try #require(compact["observations"] as? [[String: Any]])
    #expect(offered.first?["id"] as? String == "#81" && offered.count > 1)
    let shared = try LiveTurn.voiceContext(goal: "", scene: scene, history: [])
    #expect((shared["observations"] as? [[String: Any]])?.count == 1)
}

@Test func pauseNeedsSpeechAndAReadOnlyRequest() {
    let command = "在窗口中心显示标签，写出天空的颜色"
    var gate = OverlayPause()
    for _ in 0..<100 { #expect(gate.receive(pcm(0), words: command) == .none) }
    #expect(gate.committed == nil)
    for _ in 0..<24 { #expect(gate.receive(pcm(-900), words: command) == .none) }
    // The end of a clause and a short pause must not terminate this utterance.
    for _ in 0..<15 { #expect(gate.receive(pcm(8), words: command) == .none) }
    for _ in 0..<8 { #expect(gate.receive(pcm(145), words: command) == .none) }
    for _ in 0..<35 { #expect(gate.receive(pcm(23, frames: 160), words: command) == .none) }
    #expect(gate.receive(pcm(5, frames: 160), words: command) == .finish)
    #expect(gate.committed == .label && gate.accepts(command + "。"))
    #expect(!gate.accepts("点击提交") && !gate.accepts("不要显示标签") && !gate.accepts("圈出图中的红点"))
    #expect(gate.receive(pcm(1800), words: command) == .none)
    #expect(gate.receive(pcm(1800), words: command) == .interrupted)
}

@Test func shortEndpointCannotCommitChangingTasks() {
    for goal in ["", "click search", "开始写入", "请在图片中圈出密码", "不要显示标签", "打开计算器", "输入「你好」", "切到海岸"] {
        var gate = OverlayPause()
        for _ in 0..<20 { _ = gate.receive(pcm(1050), words: goal) }
        for _ in 0..<23 { _ = gate.receive(pcm(0), words: goal) }
        #expect(gate.committed == nil)
    }
    #expect(OverlayPause.request("请圈出图中的发光圆盘") == .point)
    #expect(OverlayPause.request("Display a label at the center of my screen") == .label)
}
