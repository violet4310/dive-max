import Foundation
import CoreVideo
import CoreImage
import ImageIO

// The 0.11.0 path. Reuse one context per batch, keeping its startup
// cost separate from warm conversion, copying and change detection.
private enum Reference {
    static func convert(_ b: CVPixelBuffer, using ci: CIContext) -> Frame {
        let orig = CIImage(cvPixelBuffer: b)
        let image = ci.createCGImage(orig, from: orig.extent)!
        return Frame(image: image, number: 1, stamp: DispatchTime.now().uptimeNanoseconds, digest: fingerprint(image))
    }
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
            preconditionFailure("Missing reference pixels")
        }
        for y in 0..<image.height {
            hash.combine(bytes: UnsafeRawBufferPointer(start: base.advanced(by: y * image.bytesPerRow), count: used))
        }
        return hash.finalize()
    }

}

private struct Surface {
    let name: String
    let gamut: CFString
    let width: Int
    let height: Int
    // IOSurface-backed gradient. No screen enumeration, capture or network.
    func render() -> CVPixelBuffer {
        let opts: [CFString: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as NSDictionary, kCVPixelBufferBytesPerRowAlignmentKey: 256,
        ]
        var buf: CVPixelBuffer?
        precondition(
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, opts as CFDictionary, &buf)
                == kCVReturnSuccess)
        let surface = buf!
        let color = CGColorSpace(name: gamut)!
        CVBufferSetAttachment(surface, kCVImageBufferCGColorSpaceKey, color, .shouldPropagate)
        precondition(CVPixelBufferLockBaseAddress(surface, []) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(surface, []) }
        let stride = CVPixelBufferGetBytesPerRow(surface)
        precondition(CVPixelBufferGetDataSize(surface) >= stride * height)
        let p = CVPixelBufferGetBaseAddress(surface)!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                let offset = y * stride + 4 * x
                p[offset] = UInt8((x / 32 + y / 5) % 256)
                p[offset + 1] = UInt8(x * 255 / width)
                p[offset + 2] = UInt8(y * 255 / height)
                p[offset + 3] = 255
            }
        }
        return surface
    }
    func normalized(_ image: CGImage) -> [UInt8] {
        precondition(image.width == width && image.height == height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes {
            let ctx = CGContext(
                data: $0.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return pixels
    }
    // Mean and maximum absolute difference across normalized RGBA bytes.
    func check(_ a: CGImage, _ b: CGImage) -> (Double, Int) {
        let left = normalized(a), right = normalized(b)
        var sum = 0, peak = 0
        for i in left.indices {
            let n = abs(Int(left[i]) - Int(right[i]))
            sum += n
            peak = max(peak, n)
        }
        return (Double(sum) / Double(left.count), peak)
    }
    func run(reverse: Bool) {
        let storage = render()
        let clock = { DispatchTime.now().uptimeNanoseconds }
        let start = clock()
        let ci = CIContext(options: [.cacheIntermediates: false])
        let initTime = (clock() - start) / 1000
        let ref = Reference.convert(storage, using: ci)
        guard let copy = Frame.snapshot(storage, number: 1) else { fatalError("snapshot failed") }
        let delta = check(ref.image, copy.image)
        guard let jpg1 = ref.jpeg(), let jpg2 = copy.jpeg() else { fatalError("jpeg failed") }
        func decode(_ data: Data) -> CGImage {
            let img = CGImageSourceCreateWithData(data as CFData, nil)!
            return CGImageSourceCreateImageAtIndex(img, 0, nil)!
        }
        let encoded = check(decode(jpg1), decode(jpg2))
        var times = [[UInt64](), [UInt64]()]
        for index in 0..<9 {
            let order = (index % 2 == 0) != reverse ? [0, 1] : [1, 0]
            for orderIndex in order {
                autoreleasepool {
                    let begin = clock()
                    let frame =
                        orderIndex == 0
                        ? Reference.convert(storage, using: ci) : Frame.snapshot(storage, number: index)!
                    let duration = (clock() - begin) / 1000
                    times[orderIndex].append(duration)
                    precondition(frame.digest == (orderIndex == 0 ? ref.digest : copy.digest))
                }
            }
        }
        precondition(delta.0 < 1.0 && encoded.0 < 3.0, "Unexpected color change after sRGB conversion")
        print(
            "name", name, "sRGB delta", delta, "jpeg delta", encoded, "CI init us", initTime, "median us",
            times[0].sorted()[4], times[1].sorted()[4])
        print("ci", times[0], "direct", times[1])
        fflush(stdout)
    }
}
@main struct FrameReplay {
    static func main() {
        let samples = [
            Surface(name: "sRGB", gamut: CGColorSpace.sRGB, width: 1600, height: 900),
            Surface(name: "DisplayP3", gamut: CGColorSpace.displayP3, width: 1600, height: 900),
            Surface(name: "paddedRows", gamut: CGColorSpace.sRGB, width: 1378, height: 858),
        ]
        for (i, p) in samples.enumerated() { p.run(reverse: i == 1) }
        print("PASS · three synthetic surfaces, visible colors, JPEG and repeatable fingerprints")
    }
}
