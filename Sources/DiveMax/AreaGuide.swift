import CoreGraphics
import CoreText
import Foundation
import ImageIO

/// A small key to the *current* image. This reuses only bytes already
/// approved for that request, never another capture or an earlier frame.
struct AreaGuide: Equatable, Sendable {
    let bounds: CGRect
    let areas: [Node]

    init?(in scene: Scene) {
        guard let bounds = scene.bounds, !bounds.isEmpty, !bounds.isInfinite,
            !scene.revision.isEmpty, bounds.width.isFinite, bounds.height.isFinite,
            Set(scene.nodes.map(\.id)).count == scene.nodes.count,
            !scene.truncated, !scene.captureResumed, scene.image?.isEmpty == false
        else { return nil }
        let regions = scene.nodes.filter(\.visualArea)
        guard (1...VisualAreas.capacity).contains(regions.count),
            Set(regions.map(\.id)).count == regions.count,
            regions.allSatisfy({ (1...90).contains($0.id) && bounds.contains($0.frame) && !$0.frame.isEmpty })
        else { return nil }
        self.bounds = bounds
        areas = regions
    }

    func jpeg(from current: Data) throws -> Data {
        let failure = DiveError("当前画面无法生成图形索引，未发出操作")
        guard let source = CGImageSourceCreateWithData(current as CFData, nil),
            let page = CGImageSourceCreateImageAtIndex(source, 0, nil),
            max(page.width, page.height) <= Frame.maxEdge
        else { throw failure }
        let columns = min(5, areas.count), rows = (areas.count + columns - 1) / columns
        let width = columns * 112, height = rows * 126
        guard
            let ctx = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw failure }
        let size = CGRect(x: 0, y: 0, width: width, height: height)
        ctx.setFillColor(CGColor(gray: 0.91, alpha: 1))
        ctx.fill(size)
        ctx.interpolationQuality = .high
        let attributes = [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName(
                "Menlo-Bold" as CFString, 17, nil)
        ]
        let sx = CGFloat(page.width) / bounds.width, sy = CGFloat(page.height) / bounds.height
        for (i, area) in areas.enumerated() {
            try Task.checkCancellation()
            let r = area.frame.insetBy(dx: -3, dy: -3)
            let rect = CGRect(
                x: (r.minX - bounds.minX) * sx, y: (r.minY - bounds.minY) * sy,
                width: r.width * sx, height: r.height * sy
            ).integral
            guard let crop = page.cropping(to: rect) else { throw failure }
            let x = CGFloat((i % columns) * 112), y = CGFloat(height - ((i / columns) + 1) * 126)
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(CGRect(x: x + 2, y: y + 2, width: 108, height: 122))
            let ratio = min(98 / rect.width, 88 / rect.height)
            let w = rect.width * ratio, h = rect.height * ratio
            ctx.draw(crop, in: CGRect(x: x + 56 - w / 2, y: y + 50 - h / 2, width: w, height: h))
            let line = CTLineCreateWithAttributedString(
                NSAttributedString(string: "#\(area.id)", attributes: attributes))
            ctx.textPosition = CGPoint(
                x: x + 56 - CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) / 2, y: y + 101)
            CTLineDraw(line, ctx)
        }
        guard let image = ctx.makeImage(), let bytes = Frame(image: image, number: 0, stamp: 0, digest: 0).jpeg(),
            (1...100_000).contains(bytes.count)
        else { throw failure }
        return bytes
    }
}
