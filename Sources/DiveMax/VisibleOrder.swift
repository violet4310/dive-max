import Foundation

/// Accessibility traversal order is often unrelated to visual order.
/// Only derive a sequence when every control is on the same horizontal
/// or vertical track and adjacent frames don't overlap along that track.
struct VisibleOrder {
    let axis: String
    let items: [Node]

    init?(_ scene: Scene) {
        guard !scene.captureResumed, let nodes = StateGoals.candidates(in: scene),
            let bounds = scene.bounds, !bounds.isEmpty,
            nodes.allSatisfy({ !$0.frame.isEmpty && bounds.contains($0.frame) })
        else { return nil }
        if let column = Self.sequence(nodes, horizontal: false) {
            items = column
            axis = "top to bottom"
        } else if let row = Self.sequence(nodes, horizontal: true) {
            items = row
            axis = "left to right"
        } else {
            return nil
        }
    }

    private static func sequence(_ nodes: [Node], horizontal: Bool) -> [Node]? {
        let start = horizontal ? \CGRect.minX : \CGRect.minY
        let end = horizontal ? \CGRect.maxX : \CGRect.maxY
        let crossStart = horizontal ? \CGRect.minY : \CGRect.minX
        let crossEnd = horizontal ? \CGRect.maxY : \CGRect.maxX
        guard let lo = nodes.map({ $0.frame[keyPath: crossStart] }).max(),
            let hi = nodes.map({ $0.frame[keyPath: crossEnd] }).min(), lo < hi
        else { return nil }
        let sorted = nodes.sorted { $0.frame[keyPath: start] < $1.frame[keyPath: start] }
        guard
            zip(sorted, sorted.dropFirst()).allSatisfy({ previous, next in
                let gap = next.frame[keyPath: start] - previous.frame[keyPath: end]
                let extent = min(
                    next.frame[keyPath: end] - next.frame[keyPath: start],
                    previous.frame[keyPath: end] - previous.frame[keyPath: start])
                // Don't join widely separated groups in a settings window.
                return gap >= 0 && gap <= 2.5 * extent
            })
        else { return nil }
        return sorted
    }

    // A refresh can renumber or move controls without changing their
    // relationship. Rotating a list changes how a displacement is read.
    func stillApplies(in scene: Scene) -> Bool {
        guard let current = VisibleOrder(scene) else { return false }
        return current.axis == axis && current.items.map(\.label) == items.map(\.label)
    }

    /// Names and positions survive a filter for fact checking only.
    /// Never reuse an id from a different observation for input.
    var report: [String: Any] {
        ["axis": axis, "visibleNames": items.map(\.label)]
    }
}
