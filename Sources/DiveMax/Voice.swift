import AppKit
import Speech
import AVFoundation
import Combine

/// Partial transcripts can be revised. Only final transcripts authorize actions.
/// Audio forwarding exists solely for an explicitly enabled live turn.
@MainActor
final class Voice: ObservableObject {
    typealias Wake = @MainActor () throws -> LiveTurn
    @Published private(set) var listening = false
    @Published private(set) var waiting = false
    private var gate = SpeechGate()
    private weak var resumed: LiveTurn?
    var onIdle: () -> Void = {}
    @Published private(set) var starting = false
    @Published private(set) var partial = ""
    @Published private(set) var meter: Float = 0
    @Published var problem: String? { didSet { if problem != nil { onProblem() } } }
    var onProblem: () -> Void = {}
    private var forwarding: LivePCM?
    var onPartial: (String) -> Void = { _ in }
    var onFinal: (String) -> Void = { _ in }
    var onStop: () -> Void = {}
    private var sink: AudioSink?
    private var audio: AVAudioEngine?
    private var silence: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var epoch = 0
    @Published private(set) var finishing = false
    private var locale = "zh-CN"
    private var continuous = false
    private var lastUpdate = DispatchTime.now().uptimeNanoseconds

    func begin(
        language: String, continuous: Bool, forwarding: LivePCM? = nil, remote: LiveTurn? = nil,
        wake: Wake? = nil, onReady: (() -> Void)? = nil
    ) {
        stop()
        self.forwarding = forwarding
        problem = nil
        starting = true
        self.locale = language
        self.continuous = continuous
        let current = epoch
        #if DEBUG
        if let wake, simulateFollowUp {
            let input = waitingStream(current, wake: wake)
            attachTestStream(input)
            starting = false
            setTimeout(current)
            return
        }
        #endif
        Task {
            do {
                guard await AVCaptureDevice.requestAccess(for: .audio) else { throw DiveError("请在系统设置中允许麦克风访问") }
                guard current == self.epoch else { return }
                try await self.listen(current, remote: remote, wake: wake)
                if self.epoch == current && self.listening { onReady?() }
            } catch {
                guard current == self.epoch else { return }
                self.problem = error.localizedDescription
                self.stop()
            }
        }
    }

    private func listen(_ current: Int, remote: LiveTurn?, wake: Wake?) async throws {
        let engine = AVAudioEngine()
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.channelCount > 0 && format.sampleRate > 0 else { throw DiveError("找不到可用的麦克风") }
        let update = inputCallback()
        var session: AudioSink?
        if let wake {
            session = waitingStream(current, wake: wake)
        } else if let remote {
            session = try RemoteDictation(remote, update: update)
        } else if #available(macOS 26.0, *) {
            session = try await SpeechStream.prepare(language: locale, source: format, update: update)
        }
        guard epoch == current else {
            session?.close()
            return
        }
        if session == nil {
            let status = await withCheckedContinuation { reply in
                SFSpeechRecognizer.requestAuthorization { reply.resume(returning: $0) }
            }
            guard epoch == current else { return }
            guard status == .authorized else { throw DiveError("请在系统设置中允许语音识别") }
            session = try DictationSink(language: locale, update: update)
        }
        guard let stream = session else { throw DiveError("语音识别未就绪") }
        self.sink = stream
        audio = engine
        let uplink = forwarding
        node.installTap(onBus: 0, bufferSize: 1536, format: format) { [weak self] buffer, _ in
            uplink?.feed(buffer)
            stream.feed(buffer)
            guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
            var peak: Float = 0
            for i in stride(from: 0, to: Int(buffer.frameLength), by: 12) { peak = max(peak, abs(channel[i])) }
            let level = min(1, peak * 5)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.epoch == current else { return }
                let now = DispatchTime.now().uptimeNanoseconds
                if now - self.lastUpdate > 60_000_000 {
                    self.meter = max(level, self.meter * 0.58)
                    self.lastUpdate = now
                }
            }
        }
        engine.prepare()
        try engine.start()
        listening = true
        starting = false
        setTimeout(current)
    }

    private func waitingStream(_ current: Int, wake: @escaping Wake) -> WaitingInput {
        waiting = true
        return WaitingInput(
            receive: { [weak self] packet in
                guard let self, self.epoch == current, self.listening, !self.finishing else { return }
                if let turn = self.resumed {
                    turn.push(packet)
                    return
                }
                guard self.waiting, let initial = self.gate.append(packet) else { return }
                do {
                    let turn = try wake()
                    guard self.epoch == current else {
                        turn.close()
                        return
                    }
                    self.waiting = false
                    self.resumed = turn
                    self.setTimeout(current)
                    turn.onTranscript = self.inputCallback()
                    turn.start()
                    for chunk in initial { turn.push(chunk) }
                } catch {
                    guard self.epoch == current else { return }
                    self.stop()
                    self.problem = error.localizedDescription
                }
            },
            finish: { [weak self] in
                guard self?.epoch == current else { return }
                self?.resumed?.endAudio()
            })
    }

    private func setTimeout(_ current: Int) {
        timeout?.cancel()
        let limit = waiting ? 15000 : 48000
        timeout = Task { [weak self] in
            do { try await sleepMS(limit) } catch { return }
            guard let self, self.epoch == current else { return }
            if self.waiting {
                self.stop()
                self.onIdle()
            } else if self.partial.isEmpty {
                self.stop()
                self.problem = "长时间没有语音，麦克风已关闭"
            } else {
                self.finishTurn()
            }
        }
    }

    // Bind updates to one session. A cancelled transcriber can finish late.
    func inputCallback() -> SpeechUpdate {
        let current = epoch
        return { [weak self] text, final, error in
            self?.receive(text, final: final, error: error, current: current)
        }
    }

    private func receive(_ text: String, final: Bool, error: Bool, current: Int) {
        guard epoch == current else { return }
        if error {
            problem = "听写已中断，请检查本机语音包、麦克风或输入设备"
            stop()
            return
        }
        if !text.isEmpty {
            if Commands.stop(text) {
                stop()
                onStop()
                return
            }
            if partial != text {
                partial = text
                onPartial(text)
                silence?.cancel()
                guard epoch == current else { return }
                // Remote ASR may leave the partial text unchanged while
                // the user is speaking. Let its VAD or explicit release
                // finalize the turn instead of treating network lag as silence.
                if !finishing && !final && !(sink is RemoteDictation || sink is WaitingInput) {
                    silence = Task { [weak self] in
                        do { try await sleepMS(1050) } catch { return }
                        if self?.epoch == current { self?.finishTurn() }
                    }
                }
            }
            if final { commitFinal(text) }
        }
    }

    #if DEBUG
    var simulateFollowUp = false
    func feedTest(_ buffer: AVAudioPCMBuffer) { sink?.feed(buffer) }
    func attachTestStream(_ stream: AudioSink) {
        sink = stream
        listening = true
    }

    @available(macOS 26.0, *)
    func replay(_ file: AVAudioFile, forwarding: LivePCM? = nil, remote: LiveTurn? = nil, onBegin: (() -> Void)? = nil)
        async throws
    {
        stop()
        problem = nil
        let current = epoch
        let stream: AudioSink
        if let remote {
            stream = try RemoteDictation(remote, update: inputCallback())
        } else if let local = try await SpeechStream.prepare(
            language: "zh-CN", source: file.processingFormat, update: inputCallback())
        {
            stream = local
        } else {
            throw DiveError("未安装本机中文语音资源")
        }
        guard epoch == current else {
            stream.close()
            throw CancellationError()
        }
        attachTestStream(stream)
        let clock = Stopwatch()
        onBegin?()
        while file.framePosition < file.length && epoch == current && !finishing {
            let frames: AVAudioFrameCount =
                remote == nil ? 1536 : AVAudioFrameCount(file.processingFormat.sampleRate / 50)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else {
                throw DiveError("音频读取失败")
            }
            try file.read(into: buffer)
            if buffer.frameLength == 0 { break }
            let end = Int(ceil(1000 * Double(file.framePosition) / file.processingFormat.sampleRate))
            // Pace synthetic voice like a microphone. Do not deliver
            // bytes from the future at the beginning of a block.
            if onBegin != nil { try await sleepMS(max(0, end - clock.ms)) }
            guard epoch == current, !finishing else { break }
            if let samples = buffer.floatChannelData?[0] {
                let peak = (0..<Int(buffer.frameLength)).reduce(Float.zero) { max($0, abs(samples[$1])) }
                meter = max(meter * 0.65, min(1, peak * 5))
            }
            forwarding?.feed(buffer)
            stream.feed(buffer)
            if onBegin == nil { try await sleepMS(12) } else { await Task.yield() }
        }
        if current == epoch { finishTurn() }
        while current == epoch { try await sleepMS(10) }
        if let problem { throw DiveError(problem) }
    }
    #endif

    // User release and silence both end the input, never promote tentative
    // words to an action. Only the recognizer's final callback commits a turn.
    func finishTurn() {
        if waiting {
            stop()
            onIdle()
            return
        }
        guard let sink, !finishing else { return }
        finishing = true
        endRecording()
        silence?.cancel()
        timeout?.cancel()
        let current = epoch
        timeout = Task { [weak self] in
            do { try await sleepMS(4500) } catch { return }
            guard let self, self.epoch == current else { return }
            self.problem = "未收到最终听写结果，未执行。请重试或编辑后按回车。"
            self.stop()
        }
        Task { [weak self] in
            guard self?.epoch == current else { return }
            do { try await sink.finishInput() } catch {
                guard let self, self.epoch == current else { return }
                self.problem = "无法完成听写，未执行"
                self.stop()
            }
        }
    }

    private func commitFinal(_ text: String) {
        let more = continuous
        stop()
        onFinal(text)
        if more { begin(language: locale, continuous: true) }
    }

    private func endRecording() {
        audio?.stop()
        audio?.inputNode.removeTap(onBus: 0)
        audio = nil
        meter = 0
    }

    func stop() {
        epoch += 1
        gate = SpeechGate()
        resumed = nil
        waiting = false
        continuous = false
        forwarding = nil
        silence?.cancel()
        timeout?.cancel()
        silence = nil
        timeout = nil
        starting = false
        endRecording()
        sink?.close()
        sink = nil
        listening = false
        finishing = false
        partial = ""
    }
}
