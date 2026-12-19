import Foundation
import Testing
@testable import DiveMax

// Exercise the real PCM gate in exactly the order used by DuplexSession.
// The test driver supplies only energy, item ids and recognition events.
private struct TurnReplay {
    private static let voice = Data(repeating: 12, count: 640)
    private static let quiet = Data(count: 640)
    var gate = SpeechOnset()
    var turn = Utterance()
    var accepted = [String]()
    var starts = 0

    mutating func play(_ count: Int, voiced: Bool) {
        for _ in 0..<count {
            let onset = gate.receive(voiced ? Self.voice : Self.quiet)
            switch turn.advance(gate) {
            case .restart: break
            case .deliver(let text): accepted.append(text)
            case .waiting:
                if onset && turn.onset() { starts += 1 }
            }
        }
    }
    mutating func start(_ id: String) {
        _ = turn.startRemote(id, gate: gate)
    }
    mutating func finish(_ id: String, _ text: String) {
        if case .deliver(let delivered) = turn.finish(id, text: text, gate: gate) {
            accepted.append(delivered)
        }
    }

    init(identified: Bool = true, pause: Int = 18) {
        play(12, voiced: true)
        if identified { start("a") }
        play(pause, voiced: false)
    }
}

@Test func anOvertakingEndpointCannotBecomeTheNewInstruction() {
    // Sweep 20 ms packets from the first sound through the second silence,
    // including the pre-trigger interval, on both sides of the new item.
    for arrival in 1...35 {
        for first in [true, false] {
            var replay = TurnReplay()
            for index in 1...35 {
                replay.play(1, voiced: index <= 12)
                if index == arrival {
                    if first { replay.start("b") }
                    replay.finish("a", "old")
                    if !first { replay.start("b") }
                }
            }
            replay.finish("", "unattributed")
            replay.finish("a", "duplicate")
            replay.finish("b", "correction")
            replay.finish("b", "duplicate")
            #expect(replay.starts == 2 && replay.accepted == ["correction"])
        }
    }
}

@Test func aBreathDoesNotSplitAnUtteranceOrResetThePlan() {
    for pause in 1..<18 {
        var replay = TurnReplay(pause: pause)
        replay.play(8, voiced: true)
        replay.play(20, voiced: false)
        replay.finish("a", "whole instruction")
        #expect(replay.starts == 1 && replay.accepted == ["whole instruction"])
    }
}

@Test func anUnidentifiedPriorItemCannotBindTheCorrectionByAccident() {
    for early in [true, false] {
        var replay = TurnReplay(identified: false)
        replay.play(1, voiced: true)
        if early { replay.start("b") }
        replay.play(8, voiced: true)
        replay.play(19, voiced: false)
        replay.finish("a", "old")
        replay.finish("", "unknown")
        replay.finish("b", "ambiguous")
        #expect(replay.turn.unresolved && replay.accepted.isEmpty)
        replay.play(181, voiced: false)
        #expect(!replay.turn.hearing && replay.accepted.isEmpty)
        replay.play(9, voiced: true)
        replay.start("c")
        replay.play(18, voiced: false)
        replay.finish("a", "late")
        replay.finish("c", "restated")
        #expect(replay.accepted == ["restated"])
    }
}

@Test func aMergedItemExpiresWithoutDispatchAndStopStillWorks() {
    for stop in [true, false] {
        var replay = TurnReplay()
        replay.play(6, voiced: true)
        replay.play(18, voiced: false)
        replay.finish("a", "merged")
        replay.finish("", "merged")
        replay.play(181, voiced: false)
        #expect(replay.turn.hearing && replay.accepted.isEmpty)
        if stop { replay.finish("", "停下") }
        replay.play(1, voiced: false)
        replay.finish("b", "too late")
        #expect(!replay.turn.hearing && replay.accepted == (stop ? ["停下"] : []))
    }
}

@Test func aThirdCorrectionCanSupersedeTwoOutstandingItems() {
    var replay = TurnReplay()
    replay.play(8, voiced: true)
    replay.start("b")
    replay.play(18, voiced: false)
    replay.play(10, voiced: true)
    replay.play(18, voiced: false)
    replay.finish("b", "second")
    replay.finish("a", "first")
    replay.finish("c", "third")
    #expect(replay.starts == 3 && replay.accepted == ["third"])
}

@Test func reviewPrefixUsesAudioTimeAcrossShortAndUnevenBuffers() {
    for size in [64, 246, 640] {
        var roll = AudioPreroll()
        var all = Data()
        for index in 0..<165 {
            let packet = Data(repeating: UInt8(index), count: size)
            all.append(packet)
            roll.append(packet)
        }
        var prefix = Data()
        roll.drain { packet in
            #expect(packet.count <= 640 && packet.count.isMultiple(of: 2))
            prefix.append(packet)
        }
        #expect(prefix == Data(all.suffix(260 * 32)))
        roll.drain { _ in Issue.record("Old prefix replayed") }
        roll.append(Data(repeating: 16, count: size))
        roll.clear()
        roll.drain { _ in Issue.record("Muted prefix replayed") }
        roll.append(Data(repeating: 20, count: size))
        roll.drain { #expect($0 == Data(repeating: 20, count: size)) }
    }
}
