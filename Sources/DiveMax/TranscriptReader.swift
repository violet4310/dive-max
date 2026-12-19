import Foundation

/// A single utterance owns a socket. A slow or missing supplemental
/// transcript cannot stall the main audio, camera or cancellation path.
@MainActor final class TranscriptReader {
    private struct Frame {
        let bytes: Data
        let last: Bool
    }

    private let transport: URLSession
    private let socket: URLSessionWebSocketTask
    private let sink: AsyncStream<Frame>.Continuation
    private let replies = Inbox<TranscriptWire.Result>(1)
    private var active: Task<Void, Never>?
    private var buffer = Data()
    private var finishing = false
    private(set) var sentBytes = 0

    // Supplemental speech may suggest punctuation for a draft but never
    // advance the primary turn or supply an input event.
    typealias Preview = @MainActor @Sendable (String) -> Void
    init(request: URLRequest, preview: Preview? = nil) {
        let transport = Transport.session()
        let socket = transport.webSocketTask(with: request)
        socket.maximumMessageSize = TranscriptWire.limit
        self.transport = transport
        self.socket = socket
        let (stream, sink) = AsyncStream<Frame>.makeStream(bufferingPolicy: .bufferingOldest(10))
        self.sink = sink
        socket.resume()
        let replies = self.replies
        active = Task {
            defer {
                socket.cancel(with: .normalClosure, reason: nil)
                transport.invalidateAndCancel()
                sink.finish()
            }
            do {
                replies.put(try await Self.run(socket, stream: stream, preview: preview))
                replies.finish()
            } catch {
                replies.finish(error)
            }
        }
    }

    private nonisolated static func run(
        _ socket: URLSessionWebSocketTask, stream: AsyncStream<Frame>, preview: Preview?
    ) async throws
        -> TranscriptWire.Result
    {
        let sender = Task {
            do {
                try await socket.send(.data(TranscriptWire.start()))
                var sequence = 2
                for await frame in stream {
                    try Task.checkCancellation()
                    let packet = try TranscriptWire.encode(frame.bytes, sequence: sequence, last: frame.last)
                    try await socket.send(.data(packet))
                    if frame.last { return }
                    sequence += 1
                }
                throw CancellationError()
            } catch {
                socket.cancel(with: .goingAway, reason: nil)
                throw error
            }
        }
        defer { sender.cancel() }
        while !Task.isCancelled {
            let message = try await socket.receive()
            guard let result = try TranscriptWire.decode(message) else { continue }
            if !result.final {
                try Task.checkCancellation()
                await preview?(result.text)
                continue
            }
            try await sender.value
            return result
        }
        throw CancellationError()
    }

    private func emit(_ bytes: Data, last: Bool) {
        guard case .enqueued = sink.yield(Frame(bytes: bytes, last: last)) else {
            cancel()
            return
        }
    }

    func push(_ pcm: Data) {
        guard active != nil, !finishing else { return }
        guard !pcm.isEmpty, pcm.count <= 640, pcm.count.isMultiple(of: 2),
            sentBytes + pcm.count <= 30 * 32_000
        else {
            cancel()
            return
        }
        buffer.append(pcm)
        sentBytes += pcm.count
        // Keep one packet so the terminal sequence number always carries
        // actual audio, even if the stream ends at an exact 200 ms boundary.
        if buffer.count > TranscriptWire.chunk {
            emit(buffer.prefix(TranscriptWire.chunk), last: false)
            buffer = Data(buffer.dropFirst(TranscriptWire.chunk))
        }
    }

    func finish(timeoutMS: Int = 2000) async throws -> TranscriptWire.Result {
        guard active != nil, !finishing, !buffer.isEmpty else { throw TranscriptWire.invalid }
        finishing = true
        emit(buffer, last: true)
        sink.finish()
        defer { cancel() }
        // Network stacks do not guarantee an immediate completion callback
        // on cancel. Bound the local wait even if the socket fails to finish.
        guard let result = try await replies.take(timeout: timeoutMS) else { throw TranscriptWire.invalid }
        try Task.checkCancellation()
        guard active != nil, let duration = result.durationMS, (1...31_000).contains(duration),
            abs(duration - sentBytes / 32) <= 300
        else { throw DiveError("语音复核时长不符") }
        return result
    }

    func cancel() {
        replies.finish(CancellationError())
        sink.finish()
        socket.cancel(with: .goingAway, reason: nil)
        transport.invalidateAndCancel()
        active?.cancel()
        active = nil
        buffer.removeAll()
    }

    deinit {
        sink.finish()
        socket.cancel(with: .goingAway, reason: nil)
        transport.invalidateAndCancel()
        active?.cancel()
    }
}
