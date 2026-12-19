import CoreGraphics
import Foundation
import ImageIO

/// A few older viewport images, in order. A contact sheet is only for
/// reading. There is no way to turn any of its pixels into a click.
enum ScrollOverview {
    static func make(_ frames: [Data]) -> Data? {
        guard (1...3).contains(frames.count) else { return nil }
        guard frames.count > 1 else { return frames.first }
        let width = 1176, cell = width / frames.count, height = 540
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(gray: 0.16, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        // Limit the decode even though the source has already passed the
        // upload checks. Never stretch a narrow list into a landscape page.
        for (i, bytes) in frames.enumerated() {
            guard !Task.isCancelled, (1...100_000).contains(bytes.count),
                let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                let page = CGImageSourceCreateThumbnailAtIndex(
                    source, 0,
                    [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceThumbnailMaxPixelSize: max(cell, height),
                    ] as CFDictionary)
            else { return nil }
            let scale = min(CGFloat(cell - 8) / CGFloat(page.width), CGFloat(height - 8) / CGFloat(page.height))
            let w = CGFloat(page.width) * scale, h = CGFloat(page.height) * scale
            let rect = CGRect(
                x: CGFloat(i * cell) + (CGFloat(cell) - w) / 2, y: (CGFloat(height) - h) / 2, width: w, height: h)
            context.draw(page, in: rect)
        }
        guard let canvas = context.makeImage(), let jpeg = Frame(image: canvas, number: 0, stamp: 0, digest: 0).jpeg()
        else { return nil }
        return try? Frame.transmissionJPEG(jpeg)
    }
}
