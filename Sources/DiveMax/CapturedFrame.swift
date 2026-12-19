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

extension Frame {
    /// macOS can pulse the window frame after a capture or focus change.
    /// Coalesce only widespread two-level color drift in the title/border.
    /// Only the outer outline and rounded corners can vary in opacity.
    /// Any interior pixel, stronger change, or new surface invalidates it.
    /// The raw frame is still checked once more at the moment of input.
    func onlyDecorationNoise(since old: Frame, in bounds: CGRect) -> Bool {
        let a = old.image, b = image
        guard !resumed, !old.resumed, a.width == b.width, a.height == b.height,
            a.bitsPerPixel == 32, b.bitsPerPixel == 32, a.bitmapInfo == b.bitmapInfo,
            a.colorSpace?.name as String? == b.colorSpace?.name as String?,
            bounds.width >= 240, bounds.height >= 150,
            let left = a.dataProvider?.data, let right = b.dataProvider?.data,
            let u = CFDataGetBytePtr(left), let v = CFDataGetBytePtr(right),
            CFDataGetLength(left) >= a.height * a.bytesPerRow, CFDataGetLength(right) >= b.height * b.bytesPerRow
        else { return false }
        let scale = CGFloat(b.width) / bounds.width
        let edge = Int(ceil(2 * scale)), title = Int(ceil(32 * scale)), corner = Int(ceil(12 * scale))
        guard edge > 0, edge * 2 < b.width, title < b.height / 4 else { return false }
        var changed = 0
        var pulsingCorners = [Int](repeating: 0, count: 4)
        for y in 0..<b.height {
            let l = u.advanced(by: y * a.bytesPerRow), r = v.advanced(by: y * b.bytesPerRow)
            if memcmp(l, r, a.width * 4) == 0 { continue }
            let inside = y >= title && y < b.height - edge
            let band = y >= b.height - corner ? corner : edge
            if inside && memcmp(l + band * 4, r + band * 4, (b.width - band * 2) * 4) != 0 { return false }
            let count = inside ? 2 * band : a.width
            for i in 0..<count {
                let x = inside && i >= band ? b.width - count + i : i
                guard memcmp(l + x * 4, r + x * 4, 4) != 0 else { continue }
                for c in x * 4..<x * 4 + 3 where abs(Int(l[c]) - Int(r[c])) > 2 { return false }
                let dx = min(x, b.width - 1 - x), dy = min(y, b.height - 1 - y)
                let rim = min(dx, dy) < edge || max(dx, dy) < corner
                let alpha = abs(Int(l[x * 4 + 3]) - Int(r[x * 4 + 3]))
                guard alpha <= (rim ? 64 : 2) else { return false }
                if alpha > 2 && max(dx, dy) < corner {
                    pulsingCorners[(y < b.height / 2 ? 0 : 2) + (x < b.width / 2 ? 0 : 1)] += 1
                }
                changed += 1
            }
        }
        // A wide window can have fewer changing pixels than its width.
        // Pulses all the way around its four rounded corners are a second
        // signature. The strict per-pixel interior check above still wins.
        return changed >= b.width || (changed >= b.width / 4 && pulsingCorners.allSatisfy { $0 >= edge })
    }
}
