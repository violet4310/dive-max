import SwiftUI

/// A normalized, read-only rectangle in the submitted image. This is never
/// converted to a Node, a pointer location, or an executable command.
struct Spot: Equatable {
    private let box: CGRect
    init(_ value: String) throws {
        let invalid = DiveError("画面位置无效，请重新描述要圈出的物体")
        var text = value.trimmed
        guard text.utf8.count <= 48 else { throw invalid }
        if text.hasPrefix("["), text.hasSuffix("]") { text = String(text.dropFirst().dropLast()) }
        let parts = text.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 4 else { throw invalid }
        let v: [CGFloat] = try parts.map {
            let word = String($0).trimmed
            guard (1...4).contains(word.utf8.count), word.utf8.allSatisfy({ (48...57).contains($0) }),
                let n = Int(word), n <= 1000
            else { throw invalid }
            return CGFloat(n)
        }
        guard v[0] < v[2], v[1] < v[3] else { throw invalid }
        box = CGRect(x: v[0], y: v[1], width: v[2] - v[0], height: v[3] - v[1])
    }

    func frame(in size: CGSize) -> CGRect {
        box.applying(CGAffineTransform(scaleX: size.width / 1000, y: size.height / 1000))
    }
}

struct SpotLayer: View {
    let spot: Spot

    var body: some View {
        Canvas { context, size in
            let area = spot.frame(in: size)
            let mint = Color(red: 0.20, green: 1.0, blue: 0.81)
            let ink = Color(red: 0.015, green: 0.14, blue: 0.17)
            let w = min(size.width - 12, max(32, area.width + 18))
            let h = min(size.height - 12, max(32, area.height + 18))
            guard w > 0 && h > 0 else { return }
            let x = min(size.width - w - 6, max(6, area.midX - w / 2))
            let y = min(size.height - h - 6, max(6, area.midY - h / 2))
            let bounds = CGRect(x: x, y: y, width: w, height: h)
            let ring =
                max(w, h) > 1.5 * min(w, h)
                ? Path(roundedRect: bounds, cornerRadius: 10) : Path(ellipseIn: bounds)
            let dot = Path(ellipseIn: CGRect(x: x + w - 4.5, y: y + h / 2 - 4.5, width: 9, height: 9))
            context.stroke(ring, with: .color(ink), lineWidth: 5)
            context.stroke(ring, with: .color(mint), lineWidth: 3)
            context.fill(dot, with: .color(mint))
            context.stroke(dot, with: .color(ink), lineWidth: 1.5)
        }.shadow(color: .black.opacity(0.4), radius: 4, y: 1)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Start at most one tentative, image-only lookup during ASR finalization.
/// Reuse it only when the final words and the source frame still agree.
@MainActor
final class SpotLookup {
    let goal: String
    let frame: Data
    private let planner: Planner
    private let task: Task<Intent, Error>

    init(goal: String, frame: Data, planner: Planner) throws {
        try ModelIntent.checkSpotRequest(goal)
        guard !frame.isEmpty, planner.needsImage else { throw DiveError("画面标注需要图像") }
        self.goal = goal
        self.frame = frame
        self.planner = planner
        task = Task {
            try Task.checkCancellation()
            let scene = Scene(scope: "image", nodes: [], image: frame)
            let result = try await planner.next(goal: goal, scene: scene, history: [])
            try Task.checkCancellation()
            try ModelIntent.guardReadOnly(goal, result)
            return result
        }
    }
    func matches(_ final: String, frame: Data) -> Bool {
        frame == self.frame && LiveTurn.sameUtterance(goal, final)
    }
    func result() async throws -> Intent {
        let result = try await task.value
        try Task.checkCancellation()
        return result
    }
    func close() {
        task.cancel()
        planner.close()
    }
}
