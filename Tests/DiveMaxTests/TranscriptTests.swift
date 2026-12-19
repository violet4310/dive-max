import Foundation
import Testing
@testable import DiveMax

@Test func separateSpeechReaderStaysOptInOnTheConfiguredOrigin() throws {
    #expect(!CloudSettings().checkTranscript)
    var local = LiveOptions(
        vendor: .seed, model: "voice", token: "sample", gateway: CloudSettings.realtime, shareAudio: true)
    let request = try TranscriptWire.request(local)
    #expect(request.url?.scheme == "wss")
    #expect(request.url?.host == "router.shengsuanyun.com")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sample")
    #expect(request.url?.absoluteString.contains("sample") == false)
    local.shareAudio = false
    #expect(throws: DiveError.self) { try TranscriptWire.request(local) }
    local.gateway = "ws://localhost:8000"
    local.shareAudio = true
    #expect(throws: DiveError.self) { try TranscriptWire.request(local) }
}

@Test func transcriptPacketUsesSignedLastSequenceAndOneGzipMember() throws {
    let start = try TranscriptWire.start()
    #expect(Array(start.prefix(8)) == [17, 17, 17, 0, 0, 0, 0, 1])
    let audio = Data(repeating: 65, count: 6400)
    let encoded = try TranscriptWire.encode(audio, sequence: 34, last: true)
    #expect(Array(encoded.prefix(8)) == [17, 35, 1, 0, 255, 255, 255, 222])
    let member = Data(encoded.dropFirst(12))
    #expect(try TranscriptWire.gzip(member, encoding: false) == audio)
    #expect(throws: DiveError.self) { try TranscriptWire.gzip(member + member, encoding: false) }
    #expect(throws: DiveError.self) { try TranscriptWire.gzip(Data(member.dropLast()), encoding: false) }
    #expect(throws: DiveError.self) { try TranscriptWire.encode(Data(), sequence: 3, last: true) }
    #expect(throws: DiveError.self) { try TranscriptWire.encode(Data(count: 641), sequence: 3, last: true) }
}

@Test func transcriptResponsesDistinguishReadinessPartialAndFinal() throws {
    let ready = #"{"event":"ws_first_event","payload":"ready"}"#
    #expect(try TranscriptWire.decode(.string(ready)) == nil)
    let json = Data(#"{"result":{"text":"turn it off"},"audio_info":{"duration":1840}}"#.utf8)
    var data = Data([17, 144, 16, 0, 0, 0, 0, UInt8(json.count)]) + json
    #expect(try TranscriptWire.decode(.data(data))?.final == false)
    data[1] = 146
    let final = try TranscriptWire.decode(.data(data))
    #expect(final == TranscriptWire.Result(final: true, text: "turn it off", durationMS: 1840))
    data[7] -= 1
    #expect(throws: DiveError.self) { try TranscriptWire.decode(.data(data)) }
    #expect(throws: DiveError.self) { try TranscriptWire.decode(.string(#"{"error":"unexpected"}"#)) }
    #expect(throws: DiveError.self) { try TranscriptWire.decode(.data(Data(repeating: 0, count: 8))) }
}

@Test func independentRecoveryMayOnlySupplyACompleteGoal() {
    var gate = SpeechOnset()
    var signal = SpeechIntegrity()
    #expect(!signal.recover("Click on the selected checkbox", gate: gate))
    let pcm = [Int16](repeating: 4000, count: 320).withUnsafeBytes { Data($0) }
    for _ in 0..<4 { _ = gate.receive(pcm) }
    signal.begin(gate)
    signal.observe("Put away the blue folders and sort the rest by date")
    signal.split()
    #expect(!signal.recover("继续刚才的任务", gate: gate))
    #expect(!signal.recover("confirm", gate: gate))
    #expect(!signal.recover("sort by date", gate: gate))
    #expect(signal.recover("Put away the blue folders and sort the others by date", gate: gate))
    #expect(signal.recover("Cancel!", gate: gate))
}
