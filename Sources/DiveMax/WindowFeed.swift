import ScreenCaptureKit
import CoreImage
import Vision
import CoreML
import ImageIO
import UniformTypeIdentifiers

struct Frame: @unchecked Sendable {
    let image: CGImage
    let number: Int
    let stamp: UInt64
    let digest: Int

    static func fingerprint(_ image: CGImage) -> Int {
        // Use every visible pixel. A blinking text field or a one-character
        // change must not reuse a recognition result for an older frame.
        var hash = Hasher()
        hash.combine(image.width)
        hash.combine(image.height)
        let used = (image.width * image.bitsPerPixel + 7) / 8
        guard let data = image.dataProvider?.data, let base = CFDataGetBytePtr(data),
            used <= image.bytesPerRow, CFDataGetLength(data) >= image.bytesPerRow * image.height
        else {
            return Int.random(in: Int.min...Int.max)
        }
        for y in 0..<image.height {
            hash.combine(bytes: UnsafeRawBufferPointer(start: base.advanced(by: y * image.bytesPerRow), count: used))
        }
        return hash.finalize()
    }

    func jpeg() -> Data? {
        let data = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.68] as CFDictionary)
        return CGImageDestinationFinalize(out) ? data as Data : nil
    }

    func recognize(in bounds: CGRect, fast: Bool) throws -> [Node] {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = fast ? .fast : .accurate
        req.recognitionLanguages = fast ? ["en-US"] : ["zh-Hans", "en-US"]
        // Avoid blocking on first-run ANE model compilation for a small window.
        for (stage, devices) in try req.supportedComputeStageDevices {
            if let cpu = devices.first(where: {
                if case .cpu = $0 { return true }
                return false
            }) {
                req.setComputeDevice(cpu, for: stage)
            }
        }
        req.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([req])
        #if DEBUG
        if CommandLine.arguments.contains("--ocr-bench") {
            print("candidates", (req.results ?? []).compactMap { $0.topCandidates(1).first?.confidence })
        }
        #endif
        return (req.results ?? []).prefix(120).compactMap { match in
            guard let top = match.topCandidates(1).first, top.confidence >= 0.25,
                !top.string.trimmed.isEmpty, !Policy.sensitive(top.string)
            else { return nil }
            return Node(
                id: 0, label: top.string.trimmed.brief(100), kind: .vision,
                frame: Self.rect(match.boundingBox, in: bounds), state: top.confidence < 0.4 ? "需核对" : "")
        }
    }

    // The first bilingual Vision request may spend tens of seconds loading
    // system resources. Do not queue the fast recognizer behind a cold one.
    func readText(in bounds: CGRect, mode: TextScan) async throws -> [Node] {
        guard mode != .none else { return [] }
        if case .match(let term, _) = mode, term.utf8.allSatisfy({ $0 < 128 }),
            let words = try await runOCR(in: bounds, fast: true, timeout: 1600),
            words.contains(where: { $0.label.folded == term.folded })
        {
            return words
        }
        try Task.checkCancellation()
        guard let words = try await runOCR(in: bounds, fast: false, timeout: 55_000) else {
            throw DiveError("中英文识别未就绪，可先关闭窗口识别使用原生控件")
        }
        return words
    }

    private func runOCR(in bounds: CGRect, fast: Bool, timeout: Int) async throws -> [Node]? {
        let timer = Stopwatch(), job = OCRJob()
        var started = false
        while timer.ms < timeout {
            try Task.checkCancellation()
            if !started { started = job.begin(fast: fast) { try self.recognize(in: bounds, fast: fast) } }
            if let result = job.result { return try? result.get() }
            try await sleepMS(timer.ms < 1000 ? 12 : 50)
        }
        return nil
    }

    static func rect(_ box: CGRect, in bounds: CGRect) -> CGRect {
        CGRect(
            x: bounds.minX + box.minX * bounds.width, y: bounds.minY + (1 - box.maxY) * bounds.height,
            width: box.width * bounds.width, height: box.height * bounds.height)
    }
}

/// A window can be missing from the first ScreenCaptureKit enumeration while
/// the app comes to the front. Only an empty result can be retried. Never guess
/// between overlapping windows or follow a changed AX target.
enum WindowLookup {
    static func unique<T>(
        validate: () async throws -> Void, candidates: () async throws -> [T]
    ) async throws -> T {
        for delay in [0, 55, 125] {
            if delay > 0 {
                try await sleepMS(delay)
                try await validate()
            }
            try Task.checkCancellation()
            let matches = try await candidates()
            try Task.checkCancellation()
            guard matches.count <= 1 else { throw DiveError("同一位置有多个窗口，请分开后重试") }
            if let match = matches.first {
                try await validate()
                try Task.checkCancellation()
                return match
            }
        }
        throw DiveError("所选窗口未出现在可共享列表中，请切到该窗口重试")
    }
}

/// Store one completed frame. The producer runs independently of OCR, planning
/// and input dispatch. The consumer skips directly to the newest frame.
final class WindowFeed: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.divemax.frames", qos: .userInitiated)
    private let ci = CIContext(options: [.cacheIntermediates: false])
    private let lock = NSLock()
    private var frame: Frame?
    private var failure: String?
    private var ended = false
    private var stream: SCStream?
    private var number = 0

    var latest: Frame? { lock.withLock { frame } }
    var error: String? { lock.withLock { failure } }

    func start(pid: pid_t, bounds: CGRect, validate: @escaping @MainActor () throws -> Void) async throws {
        guard CGPreflightScreenCaptureAccess() else { throw DiveError("请在设置中授权屏幕录制，或关闭窗口识别") }
        let worker = Task { [weak self] in
            guard let self else { return }
            do {
                let window = try await WindowLookup.unique(validate: { try await validate() }) {
                    let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                    return content.windows.filter { w in
                        w.owningApplication?.processID == pid && w.windowLayer == 0
                            && abs(w.frame.minX - bounds.minX) < 3
                            && abs(w.frame.minY - bounds.minY) < 3 && abs(w.frame.width - bounds.width) < 3
                            && abs(w.frame.height - bounds.height) < 3
                    }
                }
                let filter = SCContentFilter(desktopIndependentWindow: window)
                let cfg = SCStreamConfiguration()
                let ratio = min(CGFloat(filter.pointPixelScale), 1600 / max(bounds.width, bounds.height))
                cfg.width = max(2, Int(bounds.width * ratio) / 2 * 2)
                cfg.height = max(2, Int(bounds.height * ratio) / 2 * 2)
                cfg.minimumFrameInterval = CMTime(value: 1, timescale: 12)
                cfg.showsCursor = false
                cfg.capturesAudio = false
                cfg.queueDepth = 3
                cfg.pixelFormat = kCVPixelFormatType_32BGRA
                cfg.ignoreShadowsSingleWindow = true
                let stream = SCStream(filter: filter, configuration: cfg, delegate: self)
                try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: self.queue)
                try Task.checkCancellation()
                try await stream.startCapture()
                let discard = self.lock.withLock {
                    if self.ended { return true }
                    self.stream = stream
                    return false
                }
                if discard { try? await stream.stopCapture() }
            } catch { self.lock.withLock { self.failure = error.localizedDescription } }
        }
        let watch = Stopwatch()
        do {
            while latest == nil {
                if let error { throw DiveError(error) }
                if watch.ms > 3500 { throw DiveError("窗口采集超时，已停止") }
                try await sleepMS(12)
            }
        } catch {
            worker.cancel()
            stop()
            throw error
        }
    }

    func stop() {
        let previous = lock.withLock {
            let old = stream
            ended = true
            frame = nil
            stream = nil
            return old
        }
        if let previous { Task { try? await previous.stopCapture() } }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.withLock {
            failure = error.localizedDescription
            frame = nil
        }
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
            let attrs = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
            let status = attrs.first?[.status] as? Int, SCFrameStatus(rawValue: status) == .complete,
            let buffer = sampleBuffer.imageBuffer
        else { return }
        autoreleasepool {
            let ciImage = CIImage(cvPixelBuffer: buffer)
            guard let image = ci.createCGImage(ciImage, from: ciImage.extent) else { return }
            number += 1
            let new = Frame(
                image: image, number: number, stamp: DispatchTime.now().uptimeNanoseconds,
                digest: Frame.fingerprint(image))
            lock.withLock { if !ended { frame = new } }
        }
    }
}

func combineNodes(_ controls: [Node], _ words: [Node]) -> [Node] {
    var result = controls
    for word in words where result.count < 140 {
        if let index = result.firstIndex(where: { $0.overlapsLabel(of: word) }) {
            // OCR can make a static label locatable, but never overrides an AX action.
            if result[index].kind == .label {
                result[index] = Node(
                    id: result[index].id, label: word.label, kind: .vision, frame: word.frame, state: word.state)
            }
            continue
        }
        result.append(
            Node(id: result.count + 1, label: word.label, kind: .vision, frame: word.frame, state: word.state))
    }
    return result
}

// Limit outstanding Vision calls even if a system service is not responding.
// Dropping the reader cancels delivery without waiting on a blocking framework call.
private final class OCRJob: @unchecked Sendable {
    private static let slots = [DispatchSemaphore(value: 1), DispatchSemaphore(value: 1)]
    private let lock = NSLock()
    private var output: Result<[Node], Error>?
    var result: Result<[Node], Error>? { lock.withLock { output } }
    func begin(fast: Bool, work: @escaping () throws -> [Node]) -> Bool {
        let slot = Self.slots[fast ? 1 : 0]
        guard slot.wait(timeout: .now()) == .success else { return false }
        DispatchQueue.global(qos: .userInitiated).async {
            defer { slot.signal() }
            let result = Result { try work() }
            self.lock.withLock { self.output = result }
        }
        return true
    }
}

extension Frame {
    static func transmissionJPEG(_ bytes: Data) throws -> Data {
        let problem = DiveError("无法将共享画面压缩到实时服务的单帧限制")
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { throw problem }
        if bytes.count < 100000, CGImageSourceGetType(source) as String? == UTType.jpeg.identifier,
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            max(width, height) <= 1200
        {
            return bytes
        }
        for edge in [1200, 900, 640, 400] {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: edge,
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else {
                throw problem
            }
            let data = NSMutableData()
            guard let out = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
                throw problem
            }
            CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.64] as CFDictionary)
            if CGImageDestinationFinalize(out) && data.length < 100000 { return data as Data }
        }
        throw problem
    }
}
