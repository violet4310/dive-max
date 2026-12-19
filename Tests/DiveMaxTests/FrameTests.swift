import ApplicationServices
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
    // Drive the actual producer with a fixed interval. A 15 ms Task.sleep
    // can resume after the 166 ms safety deadline on a busy test host.
    // The separate suspended-reader test covers waiting and cancellation.
    let start = ContinuousClock.now
    feed.receive(.suspended, buffer: nil, at: start)
    #expect(feed.latest == nil && feed.error == nil)
    feed.receive(.idle, buffer: nil, at: start.advanced(by: .milliseconds(8)))
    #expect(feed.latest == nil)
    feed.receive(.complete, buffer: pixels, at: start.advanced(by: .milliseconds(15)))
    let restored = try await feed.observation()
    #expect(!feed.canShareLive)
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

@Test func onlyTinyWidespreadBorderDriftCanReuseAPlanningImage() throws {
    let pixel = try buffer(width: 480, height: 320)
    let rect = CGRect(x: 0, y: 0, width: 480, height: 320)
    func frame(change: Int = 0, x: Int = 230, y: Int = 200, bit: UInt8 = 0, alpha: UInt8 = 0, resumed: Bool = false)
        throws -> Frame
    {
        try #require(CVPixelBufferLockBaseAddress(pixel, []) == kCVReturnSuccess)
        let row = CVPixelBufferGetBytesPerRow(pixel)
        let p = try #require(CVPixelBufferGetBaseAddress(pixel)).assumingMemoryBound(to: UInt8.self)
        memset(p, 155, row * 320)
        if change != 0 { memset(p, 155 + Int32(change), row * 22) }
        p[y * row + x * 4] &+= bit
        p[y * row + x * 4 + 3] &+= alpha
        CVPixelBufferUnlockBaseAddress(pixel, [])
        return try #require(Frame.snapshot(pixel, number: 1, resumed: resumed))
    }
    let a = try frame(), b = try frame(change: 2)
    #expect(a.digest != b.digest && b.onlyDecorationNoise(since: a, in: rect))
    let corner = try frame(change: 1, x: 6, y: 313, alpha: 32)
    #expect(corner.onlyDecorationNoise(since: a, in: rect))
    for altered in [
        try frame(bit: 1), try frame(change: 2, bit: 1), try frame(change: 3),
        try frame(change: 1, x: 6, y: 313, alpha: 65), try frame(change: 2, alpha: 1),
        try frame(x: 1, y: 1, bit: 1), try frame(change: 2, resumed: true),
    ] {
        #expect(!altered.onlyDecorationNoise(since: a, in: rect))
    }
    let accumulating = try frame(change: 4)
    #expect(accumulating.onlyDecorationNoise(since: b, in: rect))
    #expect(!accumulating.onlyDecorationNoise(since: a, in: rect))
}

@Test func sharedVideoIsRevokedOnWindowOrPermissionChanges() async throws {
    // AX handles are opaque identity tokens in this test. No UI is read.
    let window = AXUIElementCreateApplication(getpid())
    let frame = CGRect(x: 100, y: 30, width: 640, height: 410)
    let page = AXPage(pid: getpid(), window: window, bounds: frame, focused: nil)
    let surface = try buffer()
    try paint(surface)
    let feed = WindowFeed()
    #expect(WindowCaptureLease(feed, for: page) == nil)
    feed.receive(.complete, buffer: surface)
    let lease = try #require(WindowCaptureLease(feed, for: page))
    let handle = try lease.borrow(for: page)
    #expect(handle === feed && lease.owns(handle))
    let first = try #require(handle.latest)
    try paint(surface, change: true)
    feed.receive(.complete, buffer: surface)
    #expect(handle.latest?.number == first.number + 1 && handle.latest?.digest != first.digest)
    let moved = AXPage(pid: getpid(), window: window, bounds: frame.offsetBy(dx: 1, dy: 0), focused: nil)
    let foreign = AXPage(pid: getpid() + 1, window: window, bounds: frame, focused: nil)
    let other = AXPage(pid: getpid(), window: AXUIElementCreateSystemWide(), bounds: frame, focused: nil)
    var sensitive = page, truncated = page
    sensitive.privateFields = true
    truncated.truncated = true
    for invalid in [moved, foreign, other, sensitive, truncated] {
        #expect(throws: DiveError.self) { try lease.borrow(for: invalid) }
    }
    let still = WindowFeed(allowOnePause: true)
    still.receive(.complete, buffer: surface)
    #expect(WindowCaptureLease(still, for: page) == nil && !lease.owns(still))
    feed.receive(.suspended, buffer: nil)
    #expect(throws: DiveError.self) { try lease.borrow(for: page) }
    #expect(handle.latest == nil)
    still.stop()
    feed.stop()
    feed.receive(.complete, buffer: surface)
    #expect(throws: DiveError.self) { try lease.borrow(for: page) }
}

@Test func redrawBudgetBacksOffOnLongAnimationsAndStops() {
    let delays = (0..<20).compactMap { Desktop.Redraw.delay(attempt: $0, image: true, elapsedMS: 0) }
    #expect(delays.count >= 2 && delays == delays.sorted())
    #expect(delays.reduce(0, +) > 900 && delays.reduce(0, +) < 1400)
    #expect(Desktop.Redraw.delay(attempt: 0, image: true, elapsedMS: 1399) == nil)
    #expect(Desktop.Redraw.delay(attempt: 1, image: false, elapsedMS: 10) == nil)
    #expect(Desktop.Redraw.delay(attempt: -1, image: true, elapsedMS: 0) == nil)
}

@Test func smallFourCornerPulseCannotHideAnyInteriorChange() throws {
    let pixel = try buffer(width: 480, height: 320)
    let rect = CGRect(x: 0, y: 0, width: 480, height: 320)
    func snapshot(corners: Int, inside: Bool = false) throws -> Frame {
        try #require(CVPixelBufferLockBaseAddress(pixel, []) == kCVReturnSuccess)
        let row = CVPixelBufferGetBytesPerRow(pixel)
        let p = try #require(CVPixelBufferGetBaseAddress(pixel)).assumingMemoryBound(to: UInt8.self)
        memset(p, 120, row * 320)
        for (x, y) in [(0, 0), (468, 0), (0, 308), (468, 308)].prefix(corners) {
            for i in 0..<8 {
                for j in 0..<8 { p[(y + i) * row + (x + j) * 4 + 3] += 30 }
            }
        }
        if inside { p[160 * row + 230 * 4] += 1 }
        CVPixelBufferUnlockBaseAddress(pixel, [])
        return try #require(Frame.snapshot(pixel, number: 1))
    }
    let first = try snapshot(corners: 0)
    #expect(try snapshot(corners: 4).onlyDecorationNoise(since: first, in: rect))
    #expect(try !snapshot(corners: 3).onlyDecorationNoise(since: first, in: rect))
    #expect(try !snapshot(corners: 4, inside: true).onlyDecorationNoise(since: first, in: rect))
}

@MainActor @Test func scrollImagesAreBoundedAndDoNotRenewOlderDepartures() throws {
    let surface = try buffer()
    try paint(surface)
    let image = try #require(Frame.snapshot(surface, number: 1)?.jpeg())
    let group = try #require(ScrollOverview.make([image, image, image]))
    #expect(group.count <= 100_000)
    #expect(ScrollOverview.make([image, Data()]) == nil)
    #expect(ScrollOverview.make([image, image, image, image]) == nil)
    let history = PictureHistory(scope: "room")
    let start = ContinuousClock.now.advanced(by: .seconds(-31))
    history.append(group, number: 3, at: start)
    history.append(image, number: 5)
    var scene = Scene(scope: "room", nodes: [], image: Data([1]))
    #expect(history.departures(in: scene).map(\.step) == [5])
    #expect(history.earlierPages(in: scene) == [image])
    scene.captureResumed = true
    #expect(history.departures(in: scene).isEmpty)
    #expect(history.departures(in: Scene(scope: "other", nodes: [], image: image)).isEmpty)
}

@Test func idleStreamOnlyWakesForDifferentPixelsOrLossOfCapture() async throws {
    let surface = try buffer()
    try paint(surface)
    let feed = WindowFeed()
    feed.receive(.complete, buffer: surface)
    let before = feed.pictures.revision
    feed.receive(.idle, buffer: nil)
    feed.receive(.complete, buffer: surface)
    #expect(feed.pictures.revision == before)
    try paint(surface, change: true)
    feed.receive(.complete, buffer: surface)
    #expect(feed.pictures.revision != before)
    // Changes during encoding must be seen even before wait is registered.
    try await feed.pictures.wait(after: before, until: .now.advanced(by: .seconds(1)))
    let stamp = feed.pictures.revision
    feed.receive(.suspended, buffer: nil)
    #expect(feed.pictures.revision != stamp && feed.latest == nil)
}

@Test func cancelledAndTimedOutWatchesDoNotConsumeTheNextWake() async throws {
    let signal = RevisionSignal()
    let deadline = ContinuousClock.now.advanced(by: .milliseconds(12))
    try await signal.wait(after: signal.revision, until: deadline)
    #expect(ContinuousClock.now >= deadline)
    let stamp = signal.revision
    let first = Task { try await signal.wait(after: stamp, until: .now.advanced(by: .seconds(2))) }
    let second = Task { try await signal.wait(after: stamp, until: .now.advanced(by: .seconds(2))) }
    try await Task.sleep(for: .milliseconds(8))
    first.cancel()
    await #expect(throws: CancellationError.self) { try await first.value }
    signal.notify()
    try await second.value
    #expect(signal.revision == stamp + 1)
}

@MainActor @Test func waitingForPictureRefreshReadsTheLatestSceneOnly() async throws {
    let studio = Studio()
    let picture = LivePicture(studio: studio)
    let signal = try #require(picture.signal)
    let original = try #require(try await picture.changed())
    let stamp = signal.revision
    #expect(try await picture.changed() == nil)
    let change = Task { @MainActor in
        studio.poster.place = .dune
        studio.poster.place = .sea
    }
    try await signal.wait(after: stamp, until: .now.advanced(by: .seconds(1)))
    await change.value
    #expect(signal.revision == stamp + 2)
    let latest = try #require(try await picture.changed())
    #expect(original != latest)
    #expect(try await picture.changed() == nil)
    #expect(picture.selectedNames.contains(Poster.Place.sea.rawValue))
}
