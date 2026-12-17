import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import ScreenCaptureKit
import Testing
@testable import DiveMax

private func buffer(_ format: OSType = kCVPixelFormatType_32BGRA, width: Int = 5, height: Int = 3) throws
    -> CVPixelBuffer
{
    var storage: CVPixelBuffer?
    let options = [kCVPixelBufferBytesPerRowAlignmentKey: 64] as CFDictionary
    let result = CVPixelBufferCreate(nil, width, height, format, options, &storage)
    try #require(result == kCVReturnSuccess)
    return try #require(storage)
}

private func paint(_ buffer: CVPixelBuffer, padding: UInt8 = 0, change: Bool = false) throws {
    try #require(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let row = CVPixelBufferGetBytesPerRow(buffer)
    let data = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
    for y in 0..<3 {
        for offset in 0..<row { data[y * row + offset] = padding }
        for x in 0..<5 {
            let p = y * row + x * 4
            data[p] = y == 2 ? 255 : 0
            data[p + 1] = y == 1 ? 255 : 0
            data[p + 2] = y == 0 ? 255 : 0
            data[p + 3] = 255
        }
    }
    if change { data[row * 2 + 16] = 254 }
}

@Test func selectedWindowSnapshotHasStableColorsAndDoesNotRetainReusedStorage() throws {
    let surface = try buffer()
    try paint(surface)
    let first = try #require(Frame.snapshot(surface, number: 1))
    #expect(first.image.width == 5 && first.image.height == 3 && first.image.bytesPerRow > 20)
    let firstJPEG = try #require(first.jpeg())
    try paint(surface, padding: 77)
    let padded = try #require(Frame.snapshot(surface, number: 1))
    #expect(padded.digest == first.digest)
    try paint(surface, padding: 77, change: true)
    let changed = try #require(Frame.snapshot(surface, number: 1))
    #expect(changed.digest != first.digest)
    #expect(first.jpeg() == firstJPEG)
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(
        CGContext(
            data: nil, width: 5, height: 3, bitsPerComponent: 8, bytesPerRow: 20, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(first.image, in: CGRect(x: 0, y: 0, width: 5, height: 3))
    let rgba = try #require(context.data).assumingMemoryBound(to: UInt8.self)
    #expect([rgba[0], rgba[1], rgba[2], rgba[3]] == [255, 0, 0, 255])
    #expect([rgba[20], rgba[21], rgba[22], rgba[23]] == [0, 255, 0, 255])
    #expect([rgba[56], rgba[57], rgba[58], rgba[59]] == [0, 0, 255, 255])
}

@Test func unsupportedWindowSurfacesCannotBecomeEvidence() throws {
    let unsupported = try buffer(kCVPixelFormatType_OneComponent8)
    #expect(Frame.snapshot(unsupported, number: 1) == nil)
    #expect(Frame.snapshot(try buffer(width: 1602), number: 1) == nil)
    let valid = try buffer()
    try paint(valid)
    let feed = WindowFeed()
    feed.receive(.complete, buffer: valid)
    #expect(feed.latest != nil)
    feed.receive(.complete, buffer: unsupported)
    #expect(feed.latest == nil && feed.error != nil)
}

@Test func onlyIdleFramesCanReusePriorObservation() throws {
    let surface = try buffer()
    try paint(surface)
    let feed = WindowFeed()
    feed.receive(.started, buffer: nil)
    #expect(feed.latest == nil && feed.error == nil)
    feed.receive(.complete, buffer: surface)
    let before = try #require(feed.latest)
    feed.receive(.idle, buffer: nil)
    #expect(feed.latest?.number == before.number && feed.latest?.digest == before.digest)
    try paint(surface, change: true)
    feed.receive(.complete, buffer: surface)
    #expect(feed.latest?.number == before.number + 1 && feed.latest?.digest != before.digest)
    feed.stop()
    feed.receive(.complete, buffer: surface)
    #expect(feed.latest == nil)
}

@Test func interruptedCaptureCannotAuthorizeOrResurrectPriorFrame() throws {
    let surface = try buffer()
    try paint(surface)
    let gaps: [SCFrameStatus?] = [.blank, .suspended, .stopped, .started, .complete, nil]
    for gap in gaps {
        let feed = WindowFeed()
        feed.receive(.complete, buffer: surface)
        try #require(feed.latest != nil)
        feed.receive(gap, buffer: nil)
        #expect(feed.latest == nil && feed.error != nil)
        feed.receive(.complete, buffer: surface)
        #expect(feed.latest == nil)
    }
}

/// Replay the same native-button geometry through a BGRA surface, JPEG
/// encoding and the bounded upload encoder. No screen or cloud is involved.
@Test func capturedChartsKeepTheirOrderingAfterLiveEncoding() throws {
    let stream = WindowFeed()
    defer { stream.stop() }
    var digests = Set<Int>()
    for i in 0..<5 {
        var heights = [105, 135, 86, 118, 151]
        heights[i] = 225
        heights[(i + 1) % 5] = 32
        var scene = try plot(heights, scale: 3, light: i % 2 == 0)
        let input = try #require(scene.image)
        let source = try #require(CGImageSourceCreateWithData(input as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let surface = try buffer(width: image.width, height: image.height)
        try draw(image, on: surface)
        stream.receive(.complete, buffer: surface)
        let frame = try #require(stream.latest)
        #expect(digests.insert(frame.digest).inserted)
        let screenshot = try #require(frame.jpeg())
        let resized = try Frame.transmissionJPEG(screenshot)
        #expect(resized.count < 100_000)
        for data in [screenshot, resized] {
            scene.image = data
            #expect(try BarSelection.find(in: scene, tallest: true)?.id == i + 11)
            #expect(try BarSelection.find(in: scene, tallest: false)?.id == (i + 1) % 5 + 11)
        }
    }
}

private func draw(_ image: CGImage, on surface: CVPixelBuffer) throws {
    try #require(CVPixelBufferLockBaseAddress(surface, []) == kCVReturnSuccess)
    defer { CVPixelBufferUnlockBaseAddress(surface, []) }
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(
        CGContext(
            data: CVPixelBufferGetBaseAddress(surface), width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(surface), space: space,
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
}

@Test func oneSuspensionRequiresNewPixelsAndANewRevision() async throws {
    let pixels = try buffer()
    try paint(pixels)
    let feed = WindowFeed(allowOnePause: true)
    feed.receive(.complete, buffer: pixels)
    let original = try await feed.observation()
    feed.receive(.suspended, buffer: nil)
    #expect(feed.latest == nil && feed.error == nil)
    feed.receive(.idle, buffer: nil)
    #expect(feed.latest == nil)
    let waiting = Task { try await feed.observation() }
    try await sleepMS(15)
    feed.receive(.complete, buffer: pixels)
    let restored = try await waiting.value
    #expect(original.jpeg() == restored.jpeg() && restored.number > original.number)
    #expect(restored.digest != original.digest && restored.resumed && !original.resumed)
    feed.receive(.suspended, buffer: nil)
    feed.receive(.complete, buffer: pixels)
    #expect(feed.latest == nil && feed.error != nil)
    await #expect(throws: DiveError.self) { try await feed.observation() }
}

@Test func slowConsumersCannotExtendTheCaptureDeadline() async throws {
    let pixels = try buffer()
    try paint(pixels)
    for delay in [165, 166, 750] {
        let feed = WindowFeed(allowOnePause: true)
        let start = ContinuousClock.now
        feed.receive(.complete, buffer: pixels, at: start)
        feed.receive(.suspended, buffer: nil, at: start)
        feed.receive(.complete, buffer: pixels, at: start.advanced(by: .milliseconds(delay)))
        if delay < 166 {
            let frame = try await feed.observation()
            #expect(frame.resumed && frame.number == 2)
        } else {
            #expect(feed.latest == nil && feed.error != nil)
            feed.receive(.complete, buffer: pixels, at: start.advanced(by: .seconds(1)))
            #expect(feed.latest == nil)
            await #expect(throws: DiveError.self) { try await feed.observation() }
        }
    }
}

@Test func aPausedReadHonorsStopTimeoutAndTerminalFrames() async throws {
    let pixels = try buffer()
    try paint(pixels)
    func paused() -> WindowFeed {
        let feed = WindowFeed(allowOnePause: true)
        feed.receive(.complete, buffer: pixels)
        feed.receive(.suspended, buffer: nil)
        return feed
    }
    let feed = paused()
    let waiting = Task { try await feed.observation() }
    waiting.cancel()
    await #expect(throws: CancellationError.self) { try await waiting.value }
    feed.stop()
    feed.receive(.complete, buffer: pixels)
    #expect(feed.latest == nil)
    let held = paused()
    await #expect(throws: DiveError.self) { try await held.observation() }
    for status in [SCFrameStatus.blank, .stopped, .started, .complete] {
        let lost = paused()
        lost.receive(status, buffer: nil)
        lost.receive(.complete, buffer: pixels)
        #expect(lost.latest == nil && lost.error != nil)
    }
}
