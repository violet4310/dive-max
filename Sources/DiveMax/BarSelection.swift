#if DEBUG
// Geometry oracle for capture regression tests. Never linked into the product.
import CoreGraphics
import Foundation
import ImageIO

/// Accept only a single row of real buttons with a bar centred above every
/// button. Geometry is evidence for a proposal, never an input coordinate.
enum BarSelection {
    /// Before showing a proposal, a resumed capture must independently
    /// produce the same control from identical visual and native inputs.
    /// This check never authorizes an action or a post-confirmation retry.
    static func remeasured(
        _ id: String, tallest: Bool, before: Scene, current: Scene
    ) throws -> Bool {
        guard !before.captureResumed, current.captureResumed, before.revision != current.revision,
            !before.truncated, !current.truncated, before.scope == current.scope,
            before.bounds == current.bounds, before.nodes == current.nodes,
            before.image != nil, before.image == current.image,
            let target = try find(in: current, tallest: tallest)
        else { return false }
        return id == "#\(target.id)"
    }

    static func find(in scene: Scene, tallest: Bool) throws -> Node? {
        let buttons = scene.nodes.filter { $0.kind == .button || $0.kind == .toggle }.sorted {
            $0.frame.midX < $1.frame.midX
        }
        guard !scene.truncated, (3...16).contains(buttons.count), let first = buttons.first,
            let bounds = scene.bounds, bounds.width > 0, bounds.height > 0,
            buttons.allSatisfy({
                bounds.contains($0.frame) && $0.frame.width > 12 && $0.frame.height > 8
                    && abs($0.frame.midY - first.frame.midY) < 3
            }),
            zip(buttons, buttons.dropFirst()).allSatisfy({ $0.frame.maxX <= $1.frame.minX }),
            let data = scene.image, let pixels = Raster(data, buttons: buttons, bounds: bounds),
            abs(CGFloat(pixels.w) / CGFloat(pixels.h) * bounds.height - bounds.width) < max(5, bounds.width * 0.01)
        else { return nil }
        let sx = CGFloat(pixels.w) / bounds.width, sy = CGFloat(pixels.h) / bounds.height
        var bars: [Bar] = []
        for button in buttons {
            try Task.checkCancellation()
            let f = button.frame
            guard
                let bar = pixels.measure(
                    center: Int((f.midX - bounds.minX) * sx), top: Int((f.minY - bounds.minY) * sy),
                    width: Int(f.width * sx), height: Int(f.height * sy))
            else { return nil }
            if let prior = bars.first {
                guard abs(bar.bottom - prior.bottom) <= max(3, pixels.h / 240),
                    abs(bar.width - prior.width) <= max(4, prior.width / 5)
                else { return nil }
            }
            bars.append(bar)
        }
        let ordered = bars.indices.sorted {
            tallest ? bars[$0].height > bars[$1].height : bars[$0].height < bars[$1].height
        }
        let best = bars[ordered[0]].height, runnerUp = bars[ordered[1]].height
        guard abs(best - runnerUp) > max(4, best / 25) else {
            throw DiveError("柱高太接近，无法可靠区分，请直接指定按钮")
        }
        return buttons[ordered[0]]
    }

    private struct Bar {
        let bottom: Int
        let height: Int
        let width: Int
    }

    private struct Raster {
        let w: Int
        let h: Int
        let bytes: [UInt8]

        init?(_ data: Data, buttons: [Node], bounds: CGRect) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                let sw = info[kCGImagePropertyPixelWidth] as? Int,
                let sh = info[kCGImagePropertyPixelHeight] as? Int, sw > 0, sh > 0
            else { return nil }
            let image: CGImage?
            if max(sw, sh) <= Frame.maxEdge {
                // Ask the JPEG decoder itself to subsample dense images. Keep
                // native resolution for small controls and tightly spaced bars.
                let half =
                    max(sw, sh) > 1200
                    && buttons.allSatisfy {
                        $0.frame.width * CGFloat(sw) / bounds.width >= 80
                            && $0.frame.height * CGFloat(sh) / bounds.height >= 32
                    }
                let options: [CFString: Any] = half ? [kCGImageSourceSubsampleFactor: 2] : [:]
                image = CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
            } else {
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1200,
                ]
                image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            }
            guard let image else { return nil }
            let width = image.width, height = image.height
            guard width > 0, height > 0, max(width, height) <= Frame.maxEdge else { return nil }
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let ok = pixels.withUnsafeMutableBytes { memory -> Bool in
                guard
                    let context = CGContext(
                        data: memory.baseAddress, width: width, height: height, bitsPerComponent: 8,
                        bytesPerRow: width * 4,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue
                            | CGImageAlphaInfo.premultipliedFirst.rawValue
                    )
                else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            guard ok else { return nil }
            w = width
            h = height
            bytes = pixels
        }

        private func difference(_ a: Int, _ b: Int) -> Int {
            let x = 4 * a, y = 4 * b
            return max(
                abs(Int(bytes[x]) - Int(bytes[y])),
                abs(Int(bytes[x + 1]) - Int(bytes[y + 1])),
                abs(Int(bytes[x + 2]) - Int(bytes[y + 2])))
        }

        /// Walk up from the control. Require contrast against a matching
        /// background on both sides, a solid interior and parallel edges.
        func measure(center x: Int, top: Int, width: Int, height: Int) -> Bar? {
            let outer = width * 47 / 100, inner = max(2, width / 16)
            guard outer > inner, x - outer >= 0, x + outer < w, top >= 12, top <= h else { return nil }
            func interior(_ p: Int, limit: Int = 58) -> Bool {
                difference(p - outer, p + outer) < 36 && difference(p, p - outer) > limit
                    && difference(p, p + outer) > limit && difference(p, p - inner) < 28
                    && difference(p, p + inner) < 28
            }
            var base: Int?
            var softRows = 0
            for y in stride(from: top - 1, through: 0, by: -1) {
                let p = y * w + x
                let solid = interior(p)
                if solid, base == nil, top - y <= height {
                    base = y
                    continue
                }
                guard let b = base else {
                    if top - y > height { break }
                    continue
                }
                let length = b - y
                // A compressed edge can blend several rows. Sample color
                // inside the bar, away from the transition at its base.
                if solid && (length <= 3 || difference(p, (b - 3) * w + x) < 44) { continue }
                // A few JPEG rows may have slightly lower contrast. They
                // cannot start a bar or account for more than 1/8 of it.
                if !solid && interior(p, limit: 54) && (length <= 3 || difference(p, (b - 3) * w + x) < 8) {
                    softRows += 1
                    continue
                }
                // A color break inside a stacked bar is not its top.
                guard y >= 4, length >= max(12, height / 5), softRows * 8 <= length,
                    !(interior(p - 3 * w) && interior(p - 4 * w))
                else { return nil }
                var widths = [Int]()
                for fraction in 1...3 {
                    let middle = (b - length * fraction / 4) * w + x
                    var l = inner, r = inner
                    while l < outer && difference(middle - l, middle) < 44 { l += 1 }
                    while r < outer && difference(middle + r, middle) < 44 { r += 1 }
                    guard l < outer, r < outer, abs(l - r) <= max(3, width / 14),
                        l + r >= max(7, width / 7)
                    else { return nil }
                    widths.append(l + r)
                }
                guard widths.allSatisfy({ abs($0 - widths[1]) <= max(3, widths[1] / 12) }) else { return nil }
                return Bar(bottom: b, height: length, width: widths[1])
            }
            return nil
        }
    }
}

#endif
