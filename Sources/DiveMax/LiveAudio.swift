import AVFoundation
import Foundation

typealias SpeechUpdate = @MainActor (String, Bool, Bool) -> Void

protocol AudioSink: AnyObject {
    func feed(_ buffer: AVAudioPCMBuffer)
    func feed(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime)
    func finishInput() async throws
    func close()
}

extension AudioSink {
    func feed(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime) { feed(buffer) }
}

/// One converter per input tap. The buffer is copied before leaving the audio
/// callback. The writer receives mono 16-bit PCM in packets of at most 20 ms.
final class LivePCM: @unchecked Sendable {
    private let sampleRate: Int
    private var converter: AVAudioConverter?
    // On the serial tap thread only. Rate conversion can retain tens
    // of milliseconds of PCM across callbacks, even with no priming.
    private var buffered: Duration = .zero
    private(set) var emittedThrough: ContinuousClock.Instant?
    private let emit: @Sendable (Data, ContinuousClock.Instant) -> Void

    init(rate: Int, emit: @Sendable @escaping (Data) -> Void) {
        sampleRate = rate
        self.emit = { block, _ in emit(block) }
    }

    init(rate: Int, timed: @Sendable @escaping (Data, ContinuousClock.Instant) -> Void) {
        sampleRate = rate
        self.emit = timed
    }

    func feed(_ source: AVAudioPCMBuffer, through end: ContinuousClock.Instant? = nil) {
        emittedThrough = nil
        guard source.frameLength > 0, source.format.sampleRate > 0 else { return }
        if converter?.inputFormat != source.format {
            guard
                let target = AVAudioFormat(
                    commonFormat: .pcmFormatInt16, sampleRate: Double(sampleRate),
                    channels: 1, interleaved: false)
            else { return }
            converter = AVAudioConverter(from: source.format, to: target)
            converter?.primeMethod = .none
            buffered = .zero
        }
        guard let converter else { return }
        let capacity =
            AVAudioFrameCount(ceil(Double(source.frameLength) * Double(sampleRate) / source.format.sampleRate)) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else { return }
        var supplied = false
        var error: NSError?
        let result = converter.convert(to: output, error: &error) { _, state in
            guard !supplied else {
                state.pointee = .noDataNow
                return nil
            }
            supplied = true
            state.pointee = .haveData
            return source
        }
        guard result != .error, let samples = output.int16ChannelData?[0] else { return }
        let block = sampleRate / 50
        let length = Int(output.frameLength)
        let inputTime = Double(source.frameLength) / source.format.sampleRate
        if supplied { buffered += .seconds(inputTime) }
        buffered = max(.zero, buffered - .seconds(Double(length) / Double(sampleRate)))
        guard length > 0 else { return }
        // Only grant a decision through PCM that actually reached the
        // detector. The unconverted tail must not count as quiet audio.
        let measured = end?.advanced(by: .zero - buffered)
        for offset in stride(from: 0, to: length, by: block) {
            // One delayed device callback can contain several 20 ms
            // packets. Keep their actual order on the picture timeline.
            let stamp = measured?.advanced(by: .seconds(-Double(length - offset) / Double(sampleRate))) ?? .now
            emit(Data(bytes: samples.advanced(by: offset), count: min(length - offset, block) * 2), stamp)
        }
        emittedThrough = measured
    }
}

/// Seed supplies incremental and final transcripts. On release the server
/// receives an explicit commit and mute, with no further recording.
final class RemoteDictation: AudioSink {
    private let input: LivePCM
    private weak var turn: LiveTurn?
    @MainActor init(_ turn: LiveTurn, update: @escaping SpeechUpdate) throws {
        guard turn.cloudSpeech, let mic = turn.microphone() else { throw DiveError("未开启实时音频") }
        self.turn = turn
        input = mic
        turn.onTranscript = update
    }
    func feed(_ buffer: AVAudioPCMBuffer) { input.feed(buffer) }
    func finishInput() async throws { await turn?.endAudio() }
    func close() {}
}

/// Keep a short pre-roll only in memory. Sustained energy is a cue to stop
/// the active task, never proof of who spoke or authorization to act.
struct SpeechGate {
    private var recent = [Data]()
    private(set) var bytes = 0
    private var strong = 0
    private var quiet = 0
    static let capacity = 320 * 32  // 320 ms at 16 kHz mono Int16.

    mutating func append(_ packet: Data) -> [Data]? {
        guard !packet.isEmpty, packet.count <= 640, packet.count.isMultiple(of: 2) else { return nil }
        recent.append(packet)
        bytes += packet.count
        while bytes > Self.capacity { bytes -= recent.removeFirst().count }
        let voiced = packet.withUnsafeBytes { raw -> Bool in
            let levels = raw.bindMemory(to: Int16.self)
            let power = levels.reduce(0.0) { $0 + Double($1) * Double($1) }
            return power >= Double(levels.count) * 460 * 460
        }
        if voiced {
            strong += packet.count
            quiet = 0
        } else {
            quiet += packet.count
            if quiet >= 60 * 32 { strong = 0 }
        }
        guard strong >= 100 * 32 else { return nil }
        let samples = recent
        self = SpeechGate()
        return samples
    }
}

/// Send only owned PCM buffers off the system audio callback. Reuse the
/// same converter after speech is detected, including the first consonant.
final class WaitingInput: AudioSink {
    private let input: LivePCM
    private let finish: @MainActor () -> Void
    init(receive: @escaping @MainActor (Data) -> Void, finish: @escaping @MainActor () -> Void) {
        self.finish = finish
        input = LivePCM(rate: 16000) { packet in DispatchQueue.main.async { receive(packet) } }
    }
    func feed(_ buffer: AVAudioPCMBuffer) { input.feed(buffer) }
    func finishInput() async throws { await finish() }
    func close() {}
}

/// Optional local endpoint for read-only overlays. Measure actual PCM
/// duration, not callback count or the age of the last cloud transcript.
/// No audio samples are retained here. Server endpointing remains available
/// in noisy conditions and is always required for desktop actions.
struct OverlayPause {
    private var voiced = 0
    private var quiet = 0
    private var resumed = 0
    private(set) var committed: Op?
    enum Event { case none, finish, interrupted }

    static func request(_ words: String) -> Op? {
        if ModelIntent.requestsSpot(words), (try? ModelIntent.checkSpotRequest(words)) != nil {
            return .point
        }
        if ModelIntent.canLabel(words) { return .label }
        return nil
    }

    mutating func receive(_ pcm: Data, words: String) -> Event {
        guard !pcm.isEmpty, pcm.count <= 640, pcm.count.isMultiple(of: 2) else { return .none }
        let power = pcm.withUnsafeBytes { raw -> Double in
            let values = raw.bindMemory(to: Int16.self)
            return values.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(values.count)
        }
        if committed != nil {
            // Mute stopped the uplink. If the speaker resumes before ASR
            // finalizes, cancel the overlay instead of accepting a prefix.
            resumed = power > 250 * 250 ? resumed + pcm.count : 0
            return resumed >= 40 * 32 ? .interrupted : .none
        }
        if power >= 220 * 220 { voiced += pcm.count }
        quiet = power < 80 * 80 ? quiet + pcm.count : 0
        guard voiced >= 320 * 32, quiet >= 360 * 32, let intent = Self.request(words) else {
            return .none
        }
        committed = intent
        return .finish
    }

    func accepts(_ final: String) -> Bool {
        guard let committed else { return true }
        return Self.request(final) == committed
    }
}
