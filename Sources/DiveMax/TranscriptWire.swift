import Foundation
import zlib

/// Binary Seed ASR is a separate, opt-in channel. Never reuse a custom
/// planner's or an arbitrary realtime gateway's credentials for this socket.
enum TranscriptWire {
    static let chunk = 6400  // 200 ms at 16 kHz, mono, signed PCM16.
    static let limit = 256 * 1024
    static var invalid: DiveError { DiveError("语音复核数据无效") }

    static func request(_ live: LiveOptions) throws -> URLRequest {
        guard live.vendor == .seed, live.shareAudio, live.gateway == CloudSettings.realtime else {
            throw DiveError("语音复核仅支持胜算云实时会话")
        }
        var options = live
        options.model = "bytedance/doubao-seed-asr-2.0"
        var request = try options.request()
        guard var parts = request.url.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) })
        else { throw invalid }
        parts.percentEncodedQuery = "model=bytedance%2Fdoubao-seed-asr-2.0"
        guard let url = parts.url else { throw invalid }
        request.url = url
        return request
    }

    static func start() throws -> Data {
        let setup: [String: Any] = [
            "user": ["uid": UUID().uuidString],
            "audio": ["format": "pcm", "codec": "raw", "rate": 16000, "bits": 16, "channel": 1],
            "request": [
                "model_name": "bigmodel", "enable_itn": true, "enable_punc": true,
                "show_utterances": true, "result_type": "full", "enable_nonstream": true,
            ],
        ]
        return try encode(JSONSerialization.data(withJSONObject: setup), sequence: 1, last: false)
    }

    static func encode(_ bytes: Data, sequence: Int, last: Bool) throws -> Data {
        guard !bytes.isEmpty, bytes.count <= chunk, (1...256).contains(sequence),
            sequence == 1 ? !last : bytes.count.isMultiple(of: 2)
        else { throw invalid }
        let payload = try gzip(bytes, encoding: true)
        let header: UInt8 = sequence == 1 ? 0x11 : (last ? 0x23 : 0x21)
        var packet = Data([0x11, header, sequence == 1 ? 0x11 : 0x01, 0])
        withUnsafeBytes(of: Int32(last ? -sequence : sequence).bigEndian) { packet.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(payload.count).bigEndian) { packet.append(contentsOf: $0) }
        packet.append(payload)
        return packet
    }

    // One independent gzip member per packet. Cap both the compressed
    // frame and its expansion to bound work even for an invalid response.
    static func gzip(_ input: Data, encoding: Bool) throws -> Data {
        guard !input.isEmpty, input.count <= limit else { throw invalid }
        var stream = z_stream()
        let size = Int32(MemoryLayout<z_stream>.size)
        let status =
            encoding
            ? deflateInit2_(
                &stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, MAX_WBITS + 16, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, size)
            : inflateInit2_(&stream, MAX_WBITS + 16, ZLIB_VERSION, size)
        guard status == Z_OK else { throw invalid }
        defer {
            if encoding { deflateEnd(&stream) } else { inflateEnd(&stream) }
        }
        var output = Data(count: encoding ? input.count + 128 : limit)
        let result = input.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            output.withUnsafeMutableBytes { (destination: UnsafeMutableRawBufferPointer) -> Int32 in
                stream.next_in = UnsafeMutablePointer(mutating: bytes.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(bytes.count)
                stream.next_out = destination.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(destination.count)
                return encoding ? deflate(&stream, Z_FINISH) : inflate(&stream, Z_FINISH)
            }
        }
        guard result == Z_STREAM_END, stream.avail_in == 0, stream.total_out > 0 else { throw invalid }
        output.count = Int(stream.total_out)
        return output
    }

    struct Result: Equatable {
        let final: Bool
        let text: String
        let durationMS: Int?
    }

    static func decode(_ message: URLSessionWebSocketTask.Message) throws -> Result? {
        switch message {
        case .string(let text):
            guard text.utf8.count <= 4096,
                let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                object["event"] as? String == "ws_first_event", object["payload"] as? String == "ready"
            else { throw DiveError("语音复核网关拒绝请求") }
            return nil
        case .data(let data):
            guard (8...limit).contains(data.count) else { throw invalid }
            let bytes = [UInt8](data)
            let header = Int(bytes[0] & 15) * 4, flags = bytes[1] & 15
            guard bytes[0] >> 4 == 1, header >= 4, bytes[1] >> 4 == 9, flags <= 3,
                bytes[2] == 0x11 || bytes[2] == 0x10
            else { throw invalid }
            let sizeAt = header + (flags & 1 == 1 ? 4 : 0)
            guard bytes.count > sizeAt + 4 else { throw invalid }
            let length = bytes[sizeAt..<(sizeAt + 4)].reduce(0) { $0 * 256 + Int($1) }
            guard length == bytes.count - sizeAt - 4 else { throw invalid }
            let payload = Data(bytes.suffix(length))
            let raw = bytes[2] == 0x11 ? try gzip(payload, encoding: false) : payload
            guard let body = try JSONSerialization.jsonObject(with: raw) as? [String: Any],
                body["code"] == nil || [0, 20_000_000].contains(body["code"] as? Int ?? -1)
            else { throw invalid }
            let final = flags & 2 != 0
            let text = ((body["result"] as? [String: Any])?["text"] as? String ?? "").trimmed
            let duration = (body["audio_info"] as? [String: Any])?["duration"] as? Int
            guard text.count <= 3000, !final || !text.isEmpty else { throw invalid }
            // In full mode every frame replaces earlier text. A partial is
            // never an instruction, even if the connection closes right now.
            return Result(final: final, text: text, durationMS: duration)
        @unknown default: throw invalid
        }
    }
}
