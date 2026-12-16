import AVFoundation
import Speech

typealias SpeechUpdate = @MainActor (String, Bool, Bool) -> Void

protocol AudioSink: AnyObject {
    func feed(_ buffer: AVAudioPCMBuffer)
    func finishInput() async throws
    func close()
}

/// Real-time and test audio both enter via feed(), including sample-rate conversion.
/// An owned buffer is yielded because the audio tap can reuse its memory immediately.
@available(macOS 26.0, *)
final class SpeechStream: AudioSink, @unchecked Sendable {
    private let analyzer: SpeechAnalyzer
    private let converter: AVAudioConverter
    private let continuation: AsyncStream<AnalyzerInput>.Continuation
    private var results: Task<Void, Never>?

    private init(
        analyzer: SpeechAnalyzer, converter: AVAudioConverter,
        continuation: AsyncStream<AnalyzerInput>.Continuation
    ) {
        self.analyzer = analyzer
        self.converter = converter
        self.continuation = continuation
    }

    static func prepare(language: String, source: AVAudioFormat, update: @escaping SpeechUpdate) async throws
        -> SpeechStream?
    {
        let locale = Locale(identifier: language.replacingOccurrences(of: "-", with: "_"))
        let available = await SpeechTranscriber.installedLocales
        let module: any SpeechModule
        if available.contains(where: { $0.identifier == locale.identifier }) && SpeechTranscriber.isAvailable {
            module = SpeechTranscriber(
                locale: locale, transcriptionOptions: [],
                reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        } else if await DictationTranscriber.installedLocales.contains(where: { $0.identifier == locale.identifier }) {
            module = DictationTranscriber(locale: locale, preset: .progressiveShortDictation)
        } else {
            return nil
        }

        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module], considering: source),
            let converter = AVAudioConverter(from: source, to: format)
        else { return nil }
        converter.primeMethod = .none
        let analyzer = SpeechAnalyzer(modules: [module])
        let (stream, pipe) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(64))
        let session = SpeechStream(analyzer: analyzer, converter: converter, continuation: pipe)
        try await analyzer.prepareToAnalyze(in: format)
        session.results = Task {
            do {
                if let live = module as? SpeechTranscriber {
                    for try await result in live.results {
                        try Task.checkCancellation()
                        await update(String(result.text.characters).trimmed, result.isFinal, false)
                    }
                } else if let dictation = module as? DictationTranscriber {
                    for try await result in dictation.results {
                        try Task.checkCancellation()
                        await update(String(result.text.characters).trimmed, result.isFinal, false)
                    }
                }
            } catch {
                if !Task.isCancelled { await update("", false, true) }
            }
        }
        do { try await analyzer.start(inputSequence: stream) } catch {
            session.close()
            throw error
        }
        return session
    }
    func feed(_ buffer: AVAudioPCMBuffer) {
        let ratio = converter.outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 64
        guard let pcm = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else { return }
        var supplied = false
        var problem: NSError?
        let status = converter.convert(to: pcm, error: &problem) { _, state in
            if supplied {
                state.pointee = .noDataNow
                return nil
            }
            supplied = true
            state.pointee = .haveData
            return buffer
        }
        if status != .error && pcm.frameLength > 0 {
            continuation.yield(AnalyzerInput(buffer: pcm))
        }
    }
    func finishInput() async throws {
        continuation.finish()
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        await results?.value
    }
    func close() {
        continuation.finish()
        results?.cancel()
        results = nil
        let active = analyzer
        Task { await active.cancelAndFinishNow() }
    }
}

final class DictationSink: AudioSink {
    private let request = SFSpeechAudioBufferRecognitionRequest()
    private let recognizer: SFSpeechRecognizer
    private var recognition: SFSpeechRecognitionTask?

    init(language: String, update: @escaping SpeechUpdate) throws {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language)),
            recognizer.supportsOnDeviceRecognition, recognizer.isAvailable
        else {
            throw DiveError("此语言的本机识别暂不可用，请检查系统听写语言包或改用打字")
        }
        self.recognizer = recognizer
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.contextualStrings = ["点击", "圈出", "切换到", "向下滚动", "显示编号", "聚焦", "海岸", "沙丘", "星光", "雪山", "标题", "停止"]
        recognition = recognizer.recognitionTask(with: request) { result, error in
            let text = result?.bestTranscription.formattedString.trimmed ?? ""
            let final = result?.isFinal == true
            Task { @MainActor in update(text, final, error != nil) }
        }
    }
    func feed(_ buffer: AVAudioPCMBuffer) { request.append(buffer) }
    func finishInput() async throws { request.endAudio() }
    func close() {
        recognition?.cancel()
        recognition = nil
    }
}
