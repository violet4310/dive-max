import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct Frame: @unchecked Sendable {
    static let maxEdge = 1600
    let image: CGImage
    let number: Int
    let stamp: UInt64
    let digest: Int
    var resumed = false

    /// Detach the selected window from ScreenCaptureKit's short-lived buffer
    /// pool. A retained observation must not stall or alias a later frame.
    static func snapshot(_ buffer: CVPixelBuffer, number: Int, resumed: Bool = false) -> Frame? {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
            CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess
        else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let row = CVPixelBufferGetBytesPerRow(buffer)
        guard (1...maxEdge).contains(width), (1...maxEdge).contains(height),
            row >= width * 4, row <= CVPixelBufferGetDataSize(buffer) / height,
            let base = CVPixelBufferGetBaseAddress(buffer),
            let space = CVImageBufferGetColorSpace(buffer)?.takeUnretainedValue()
                ?? CGColorSpace(name: CGColorSpace.sRGB),
            space.model == .rgb,
            let copy = CFDataCreate(nil, base.assumingMemoryBound(to: UInt8.self), row * height),
            let provider = CGDataProvider(data: copy)
        else { return nil }
        let layout = CGBitmapInfo.byteOrder32Little.union(
            CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue))
        guard
            let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row,
                space: space, bitmapInfo: layout, provider: provider, decode: nil, shouldInterpolate: true,
                intent: .defaultIntent), let pixels = CFDataGetBytePtr(copy)
        else { return nil }
        // Hash the immutable copy directly. Do not pull a second frame-sized
        // copy from the provider or count padding as a visual change.
        var hash = Hasher()
        hash.combine(width)
        hash.combine(height)
        hash.combine(space.name as String?)
        // A new complete frame after a pause cannot validate a past approval,
        // even when its pixels happen to be identical.
        hash.combine(resumed)
        for y in 0..<height {
            hash.combine(bytes: UnsafeRawBufferPointer(start: pixels.advanced(by: y * row), count: width * 4))
        }
        return Frame(
            image: image, number: number, stamp: DispatchTime.now().uptimeNanoseconds,
            digest: hash.finalize(), resumed: resumed)
    }

    func jpeg() -> Data? {
        let data = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.68] as CFDictionary)
        return CGImageDestinationFinalize(out) ? data as Data : nil
    }
}
