import AVFoundation
import Foundation
import os

/// A hardware callback can produce less than 20 ms of PCM. Size the
/// recognition prefix by media duration so a rapid correction does not
/// lose its initial consonants on devices with short callbacks.
struct AudioPreroll {
    private var pcm = Data()
    private static let limit = 260 * 32

    mutating func append(_ packet: Data) {
        pcm.append(packet)
        if pcm.count > Self.limit { pcm = Data(pcm.suffix(Self.limit)) }
    }

    mutating func drain(_ send: (Data) -> Void) {
        for start in stride(from: pcm.startIndex, to: pcm.endIndex, by: 640) {
            send(pcm.subdata(in: start..<min(start + 640, pcm.endIndex)))
        }
        clear()
    }

    mutating func clear() { pcm.removeAll() }
}

/// Capture and UI processing run on different threads. A speech onset
/// must invalidate outstanding actions even if the UI is still drawing a
/// target. The shared state contains only counters and energy history.
final class MicrophoneCapture: Sendable {
    struct Packet: Sendable {
        let data: Data
        let number: Int
        let gate: SpeechOnset
        let onset: Bool
        let referenceTime: ContinuousClock.Instant
    }

    private struct State: Sendable {
        var gate = SpeechOnset()
        var number = 0
        var detected = 0
        var processed = 0
        var mutedThrough = 0
        var tapping = false
        var through: ContinuousClock.Instant?
        var processedThrough = 0
        var closed = false
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let progress = RevisionSignal()

    func receive(_ data: Data, at now: ContinuousClock.Instant = .now) -> Packet {
        let packet = state.withLock { value in
            value.number += 1
            let onset = value.gate.receive(data, at: now)
            if onset { value.detected = value.number }
            let reference = onset ? value.gate.voicedSince ?? now : now
            return Packet(data: data, number: value.number, gate: value.gate, onset: onset, referenceTime: reference)
        }
        if packet.onset || !state.withLock({ $0.tapping }) { progress.notify() }
        return packet
    }

    // A keypress supersedes speech already captured, including audio
    // waiting to cross the actor boundary. Never upload it after typing.
    func muteCapturedAudio() {
        state.withLock {
            $0.mutedThrough = $0.number
            $0.processed = $0.detected
        }
    }

    enum Delivery { case forward, mute, closed }
    func consume(_ packet: Packet) -> Delivery {
        state.withLock { value in
            guard !value.closed else { return .closed }
            if packet.number <= value.mutedThrough { return .mute }
            if packet.onset { value.processed = packet.number }
            return .forward
        }
    }

    // A UI confirmation can run between the audio callback and the
    // next captured sample. A quiet old packet cannot clear that gap.
    func startTap() {
        state.withLock { $0.tapping = true }
    }

    func finishBuffer(through end: ContinuousClock.Instant) {
        state.withLock {
            // Conversion may produce no PCM. A silent, valid PCM buffer
            // and a dropped/empty one must have different effects.
            guard $0.number > $0.processedThrough else { return }
            $0.processedThrough = $0.number
            if let prior = $0.through, end < prior { $0.closed = true }
            $0.through = end
        }
        progress.notify()
    }

    func close() {
        state.withLock { $0.closed = true }
        progress.notify()
    }

    struct Turn: Sendable {
        fileprivate let source: MicrophoneCapture
        fileprivate let onset: Int
        var valid: Bool { source.state.withLock { !$0.closed && $0.detected == onset } }
        fileprivate func pending(since decision: ContinuousClock.Instant? = nil) throws -> Bool {
            try source.state.withLock {
                guard !$0.closed, $0.detected == onset else { throw Interrupted() }
                if $0.tapping, let decision {
                    guard let through = $0.through, through >= decision,
                        through.duration(to: .now) <= .milliseconds(400)
                    else { return true }
                }
                return $0.gate.considering
            }
        }
    }
    var turn: Turn { Turn(source: self, onset: state.withLock { $0.processed }) }

    struct Interrupted: Error {}
    // Bind the same turn across re-observation, approval and the native
    // input calls. A new utterance can never refresh an old action.
    @TaskLocal static var current: Turn?
    // During the detection window, yield without holding the microphone
    // lock. A click can resume after a short noise. A stalled tap must
    // never authorize input based on an unresolved burst of sound.
    @MainActor static func waitForOnset(since decision: ContinuousClock.Instant? = nil) async throws {
        try Task.checkCancellation()
        guard let current else { return }
        let progress = current.source.progress
        let limit = ContinuousClock.now.advanced(by: .milliseconds(400))
        while true {
            let seen = progress.revision
            guard try current.pending(since: decision) else { return }
            guard ContinuousClock.now < limit else { throw Interrupted() }
            try await progress.wait(after: seen, until: limit)
        }
    }
    // After waiting, AX and scene validation may themselves take time.
    // Do a last synchronous check before starting an indivisible gesture.
    static func checkInput() throws {
        try Task.checkCancellation()
        if let current, try current.pending(since: ContinuousClock.now.advanced(by: .milliseconds(-400))) {
            throw Interrupted()
        }
    }

    static func check() throws {
        try Task.checkCancellation()
        if let current, !current.valid { throw Interrupted() }
    }
}

/// Bound the hop off the audio thread as well as the socket writer. An
/// overflow invalidates the permit immediately. AsyncStream alone would
/// still deliver all its old buffered packets before surfacing the error.
final class DuplexInput: AudioSink {
    private let input: LivePCM
    private let frames: AsyncStream<MicrophoneCapture.Packet>.Continuation
    private let capture: MicrophoneCapture
    private let consumer: Task<Void, Never>

    @MainActor init(session: DuplexSession, failure: @escaping @MainActor () -> Void) {
        let (packets, frames) = AsyncStream<MicrophoneCapture.Packet>.makeStream(bufferingPolicy: .bufferingOldest(96))
        let capture = session.microphone
        self.frames = frames
        self.capture = capture
        capture.startTap()
        input = LivePCM(rate: 16_000) { packet, at in
            if case .dropped = frames.yield(capture.receive(packet, at: at)) {
                capture.close()
                frames.finish()
            }
        }
        consumer = Task { @MainActor [weak session] in
            for await packet in packets {
                guard !Task.isCancelled, let session, session.open else { return }
                guard session.consume(packet) else {
                    failure()
                    return
                }
            }
            // A conversion failure can close an empty queue before the
            // consumer has seen any packet. Normal close cancels this task.
            if !Task.isCancelled, session?.open == true { failure() }
        }
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        feed(buffer, through: .now)
    }

    private func feed(_ buffer: AVAudioPCMBuffer, through end: ContinuousClock.Instant) {
        guard input.feed(buffer, through: end) else {
            capture.close()
            frames.finish()
            return
        }
        if let through = input.emittedThrough { capture.finishBuffer(through: through) }
    }

    // The hardware timestamp locates the *start* of the captured buffer.
    // Account for the buffer length and any time spent waiting on a busy
    // thread. A device clock ahead of the host cannot clear a future gate.
    static func capturedThrough(start: UInt64, duration: Double, host: UInt64, now: ContinuousClock.Instant)
        -> ContinuousClock.Instant
    {
        guard start <= host, duration.isFinite, duration >= 0 else { return now }
        let lag = AVAudioTime.seconds(forHostTime: host - start) - duration
        return now.advanced(by: .seconds(-max(0, lag)))
    }

    func feed(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime) {
        guard time.isHostTimeValid else { return feed(buffer) }
        let end = Self.capturedThrough(
            start: time.hostTime,
            duration: Double(buffer.frameLength) / buffer.format.sampleRate, host: mach_absolute_time(), now: .now)
        feed(buffer, through: end)
    }
    func finishInput() async throws { close() }
    func close() {
        consumer.cancel()
        capture.close()
        frames.finish()
    }
    deinit { close() }
}

/// AEC needs the microphone and speaker in the same graph. Never fall back
/// to an unprocessed loudspeaker which could dictate the next instruction.
@MainActor
final class StreamPlayer {
    private let node = AVAudioPlayerNode()
    private let format: AVAudioFormat
    private var queued = 0
    private var epoch = 0
    private var discarded = false

    init(_ engine: AVAudioEngine) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1) else {
            throw DiveError("无法配置语音输出")
        }
        self.format = format
        try engine.inputNode.setVoiceProcessingEnabled(true)
        guard engine.inputNode.isVoiceProcessingEnabled else { throw DiveError("此设备不支持回声消除，请关闭语音播报") }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
    }

    static func samples(_ pcm: Data, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard pcm.count > 0, pcm.count <= 480_000, pcm.count.isMultiple(of: 2), format.channelCount == 1,
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(pcm.count / 2)),
            let channel = buffer.floatChannelData?[0]
        else { return nil }
        buffer.frameLength = buffer.frameCapacity
        pcm.withUnsafeBytes { source in
            for index in 0..<(pcm.count / 2) {
                let sample = source.loadUnaligned(fromByteOffset: index * 2, as: Int16.self)
                channel[index] = Float(Int16(littleEndian: sample)) / 32768
            }
        }
        return buffer
    }

    func play(_ data: Data) {
        guard !discarded, let buffer = Self.samples(data, format: format) else { return }
        let count = Int(buffer.frameLength)
        guard queued + count <= 24_000 * 8 else {
            flush()
            discarded = true
            return
        }
        let current = epoch
        queued += count
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, current == self.epoch else { return }
                self.queued -= count
            }
        }
        if !node.isPlaying { node.play() }
    }

    func flush() {
        epoch += 1
        queued = 0
        discarded = false
        node.stop()
    }
}
