import Foundation

/// Local observations for drawings, galleries and expandable regions. If a
/// visible caption and a native graphic trade places, remember the caption
/// only while the surrounding layout is stable. Never return an old control
/// id, never copy field contents, never use this as a completion receipt.
struct SpatialNotes {
    private var layout = Set<Anchor>()
    private var notes = [Anchor: String]()
    private var changedAt = 0
    private var scope: String?
    private var bounds: CGRect?

    private struct Anchor: Hashable {
        let kind: Node.Kind
        let box: [CGFloat]
        let title: String
        let state: String
        init(_ node: Node) {
            kind = node.kind
            box = [node.frame.minX, node.frame.minY, node.frame.width, node.frame.height]
            title = node.label
            state = node.state
        }
    }

    private static func visible(_ nodes: [Node]) -> Set<Anchor> {
        Set(nodes.filter { $0.kind != .field && !$0.frame.isEmpty && !Policy.sensitive($0.label) }.map(Anchor.init))
    }

    private static func text(in area: CGRect, rows: [Node]) -> String? {
        let inside = rows.filter {
            $0.frame.width > 1 && $0.frame.height > 1 && area.insetBy(dx: -2, dy: -2).contains($0.frame)
        }
        guard inside.count == 1, let row = inside.first, !row.anonymous,
            row.kind == .label || row.kind == .button, !row.label.isEmpty,
            AgentRecord.valid(row.label, limit: 72), TaskMemory.safe(row.label) == row.label
        else { return nil }
        return row.label
    }

    mutating func update(after step: Int, click: Node?, before: [Node], now scene: Scene) {
        guard (1...32).contains(step), !scene.truncated, scene.nodes.count <= 90, let bounds = scene.bounds,
            !bounds.isEmpty, scene.image?.isEmpty == false, let click, click.graphic,
            before.contains(click), bounds.contains(click.frame)
        else {
            self = SpatialNotes()
            return
        }
        let live = Self.visible(scene.nodes)
        if changedAt == step {
            if live != layout || scope != scene.scope || self.bounds != bounds { self = SpatialNotes() }
            return
        }
        let old = Self.visible(before)
        if self.scope != scene.scope || self.bounds != bounds || layout != old { notes.removeAll() }
        let covered = scene.nodes.filter { $0.graphic && !old.contains(Anchor($0)) }
        let removed = before.filter { $0.graphic && !live.contains(Anchor($0)) }
        // Match only an unambiguous switch: the old graphic now displays
        // text, and exactly one other caption is replaced by a graphic.
        guard removed == [click], covered.count == 1, let new = covered.first,
            new.label == click.label, bounds.contains(new.frame), !new.frame.intersects(click.frame),
            old.subtracting(live).count == 2, live.subtracting(old).count == 2,
            !old.intersection(live).isEmpty,
            let seen = Self.text(in: new.frame, rows: before),
            let current = Self.text(in: click.frame, rows: scene.nodes),
            notes[Anchor(click)] == nil || notes[Anchor(click)] == current
        else {
            self = SpatialNotes()
            return
        }
        notes[Anchor(click)] = nil
        if notes.count >= 12 { notes.removeAll() }
        notes[Anchor(new)] = seen
        scope = scene.scope
        self.bounds = bounds
        layout = live
        changedAt = step
    }

    func previouslyDisplayed(on node: Node) -> String? {
        node.graphic ? notes[Anchor(node)] : nil
    }
}
