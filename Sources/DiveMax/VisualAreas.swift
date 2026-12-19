import CoreGraphics
import Foundation

/// A custom canvas can draw objects without exporting any AX press action.
/// Only the window produces target rectangles. The model can reason about
/// their content, but cannot invent a coordinate, resize or move an area.
enum VisualAreas {
    static let capacity = 24
    static let titleInset: CGFloat = 36
    static let margin: CGFloat = 6

    /// Sample a bounded raster away from the main actor. Connected edges
    /// retain outlines as well as filled objects. There is no classifier,
    /// language model, OCR, color name or interpretation of the task here.
    static func detect(_ frame: Frame, in bounds: CGRect) -> [CGRect] {
        guard !frame.resumed, bounds.width.isFinite, bounds.height.isFinite, bounds.width >= 150, bounds.height >= 120,
            !bounds.isInfinite, !bounds.isNull, !Task.isCancelled
        else { return [] }
        let scale = min(1, 800 / max(bounds.width, bounds.height))
        let w = Int((bounds.width * scale).rounded()), h = Int((bounds.height * scale).rounded())
        guard w >= 50, h >= 50, w <= 800, h <= 800 else { return [] }
        let row = 4 * w
        guard
            let buffer = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: row,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
            let pixels = buffer.data?.assumingMemoryBound(to: UInt8.self)
        else { return [] }
        defer { withExtendedLifetime(buffer) {} }
        buffer.interpolationQuality = .medium
        buffer.draw(frame.image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var edges = [UInt8](repeating: 0, count: w * h)
        @inline(__always) func differs(_ a: Int, _ b: Int) -> Bool {
            abs(Int(pixels[a]) - Int(pixels[b])) >= 16 || abs(Int(pixels[a + 1]) - Int(pixels[b + 1])) >= 16
                || abs(Int(pixels[a + 2]) - Int(pixels[b + 2])) >= 16
        }
        for y in 1..<(h - 1) {
            if y.isMultiple(of: 32) && Task.isCancelled { return [] }
            for cell in (y * w + 1)..<(y * w + w - 1) {
                let i = cell * 4
                if differs(i, i - 4) || differs(i, i - row) { edges[cell] = 1 }
            }
        }
        let dx = bounds.width / CGFloat(w), dy = bounds.height / CGFloat(h)
        let neighbors = [-w - 1, -w, -w + 1, -1, 1, w - 1, w, w + 1]
        var pending = [Int](), areas = [CGRect]()
        for seed in 0..<edges.count where edges[seed] == 1 {
            if Task.isCancelled || areas.count > 256 { return [] }
            pending.append(seed)
            edges[seed] = 0
            var x0 = w, x1 = 0, y0 = h, y1 = 0, outline = 0
            while let cell = pending.popLast() {
                let x = cell % w, y = cell / w
                x0 = min(x0, x)
                x1 = max(x1, x)
                y0 = min(y0, y)
                y1 = max(y1, y)
                outline += 1
                // The one-cell margin stays zero. No queued point can
                // be on that margin, so all eight neighbors are valid.
                for offset in neighbors where edges[cell + offset] == 1 {
                    edges[cell + offset] = 0
                    pending.append(cell + offset)
                }
            }
            guard x1 - x0 >= 7, y1 - y0 >= 7, outline >= x1 - x0 + y1 - y0 else { continue }
            areas.append(
                CGRect(
                    x: bounds.minX + CGFloat(x0) * dx, y: bounds.minY + CGFloat(y0) * dy,
                    width: CGFloat(x1 - x0 + 1) * dx, height: CGFloat(y1 - y0 + 1) * dy))
        }
        return areas
    }

    static func targets(_ areas: [CGRect], in scene: Scene) -> [Node] {
        guard let bounds = scene.bounds, !scene.truncated, !scene.captureResumed,
            scene.image?.isEmpty == false, !scene.revision.isEmpty, !scene.nodes.contains(where: \.visualArea),
            scene.nodes.count < 90, areas.count <= 256,
            !bounds.isEmpty, !bounds.isInfinite, bounds.width.isFinite, bounds.height.isFinite,
            Set(scene.nodes.map(\.id)).count == scene.nodes.count,
            scene.nodes.allSatisfy({ (1...90).contains($0.id) })
        else { return [] }
        let safe = bounds.insetBy(dx: margin, dy: margin)
        let candidates = areas.filter { a in
            let short = min(a.width, a.height), long = max(a.width, a.height)
            guard short >= 12, long <= min(320, short * 5), a.width * a.height < bounds.width * bounds.height * 0.10,
                safe.contains(a), a.minY >= bounds.minY + titleInset
            else { return false }
            // An unknown box cannot replace a named action or cover a field.
            // Exclude even read-only text to avoid treating a link as artwork.
            return !scene.nodes.contains(where: { !$0.frame.isEmpty && $0.frame.insetBy(dx: -3, dy: -3).intersects(a) })
        }
        var chosen = [CGRect]()
        for rect in candidates {
            // A border and the icon inside it often give two contours.
            // Keep the outer box only when their centers coincide.
            let others = candidates.filter { $0 != rect && $0.intersects(rect) }
            guard
                others.allSatisfy({ inner in
                    rect.contains(inner) && abs(rect.midX - inner.midX) < rect.width / 5
                        && abs(rect.midY - inner.midY) < rect.height / 5
                })
            else { continue }
            if !chosen.contains(rect) { chosen.append(rect) }
        }
        guard !chosen.isEmpty, chosen.count <= capacity, chosen.count + scene.nodes.count <= 90 else { return [] }
        chosen.sort { $0.minY == $1.minY ? $0.minX < $1.minX : $0.minY < $1.minY }
        let start = (scene.nodes.map(\.id).max() ?? 0) + 1
        guard start + chosen.count - 1 <= 90 else { return [] }
        return chosen.enumerated().map { i, rect in
            Node(id: start + i, label: "画面区域", kind: .button, frame: rect, help: "imageRegion", anonymous: true)
        }
    }
}

extension Node {
    var visualArea: Bool { graphic && help == "imageRegion" }
}

/// A second opinion sees only the objective and visible evidence. It may
/// veto the planner's chosen area. Its list is never a queue of actions.
struct AreaReview {
    private let permitted: Set<Int>
    init(_ raw: String, in scene: Scene) throws {
        let reply = try AgentRecord.object(raw, required: ["selectable"])
        guard AreaGuide(in: scene) != nil,
            let ids = reply["selectable"] as? [String], ids.count <= VisualAreas.capacity,
            Set(ids).count == ids.count
        else { throw AgentRecord.invalid }
        permitted = try Set(
            ids.map { id in
                guard let n = try? scene.resolve(id, for: .click), n.visualArea, id == "#\(n.id)" else {
                    throw AgentRecord.invalid
                }
                return n.id
            })
    }
    func confirms(_ target: Node) -> Bool { target.visualArea && permitted.contains(target.id) }
}

/// Retain window-relative locations for one run. A redraw can renumber
/// every shape, and a new window origin can move them all on screen.
struct AreaHistory {
    private var locations: [(local: CGRect, relative: CGRect)] = []

    private static func position(_ node: Node, in bounds: CGRect?) -> (local: CGRect, relative: CGRect)? {
        guard node.visualArea, let bounds, !bounds.isInfinite, !bounds.isEmpty,
            !node.frame.isEmpty, bounds.contains(node.frame)
        else { return nil }
        let local = node.frame.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
        return (
            local,
            CGRect(
                x: local.minX / bounds.width, y: local.minY / bounds.height,
                width: local.width / bounds.width, height: local.height / bounds.height)
        )
    }

    mutating func record(_ node: Node, in bounds: CGRect?) {
        if let location = Self.position(node, in: bounds) { locations.append(location) }
    }

    func permits(_ node: Node, in bounds: CGRect?) -> Bool {
        guard let location = Self.position(node, in: bounds) else { return false }
        return !locations.contains { $0.local.intersects(location.local) || $0.relative.intersects(location.relative) }
    }
}
