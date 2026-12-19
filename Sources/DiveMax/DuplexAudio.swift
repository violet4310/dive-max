import AVFoundation
import Foundation

/// Bound the hop off the audio thread as well as the socket writer. If the
/// main queue stalls, a single overflow closes the session, with no silent
/// gap in a later instruction.
final class DuplexInput: AudioSink {
    private let input: LivePCM
    private let frames: AsyncThrowingStream<Data, Error>.Continuation
    private let consumer: Task<Void, Never>

    @MainActor init(session: DuplexSession, failure: @escaping @MainActor () -> Void) {
        let (packets, frames) = AsyncThrowingStream<Data, Error>.makeStream(bufferingPolicy: .bufferingOldest(96))
        self.frames = frames
        input = LivePCM(rate: 16_000) { packet in
            if case .dropped = frames.yield(packet) {
                frames.finish(throwing: DiveError("音频输入处理不及时"))
            }
        }
        consumer = Task { @MainActor [weak session] in
            do {
                for try await packet in packets {
                    guard !Task.isCancelled, let session, session.open else { return }
                    session.push(packet)
                }
            } catch {
                if !Task.isCancelled { failure() }
            }
        }
    }

    func feed(_ buffer: AVAudioPCMBuffer) { input.feed(buffer) }
    func finishInput() async throws { close() }
    func close() {
        frames.finish()
        consumer.cancel()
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
