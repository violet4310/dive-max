import Foundation

/// A read-only excerpt. No source coordinates, accessibility
/// identifiers, editable field values or input permissions cross windows.
struct ReferenceText: Equatable, Sendable {
    let lines: [String]
    let grid: ReferenceGrid?
    let ledger: ReferenceLedger?
    let numericTable: Bool
    static let limit = 32
    static let characters = 2400

    static func candidates(_ nodes: [Node]) -> [String] {
        var available = [String]()
        // AX traversal often lists interactive rows ahead of static text.
        // Give the user a stable visual order before they select a subset.
        let ordered = nodes.sorted { a, b in
            if a.frame.minY != b.frame.minY { return a.frame.minY < b.frame.minY }
            if a.frame.minX != b.frame.minX { return a.frame.minX < b.frame.minX }
            return a.id < b.id
        }
        for node in ordered where !node.anonymous {
            let label = node.label.trimmed
            guard valid(label) else { continue }
            switch node.kind {
            case .label: available.append(label)
            case .toggle where ["on", "off"].contains(node.state):
                let row = "[" + node.state + "] " + label
                if valid(row) { available.append(row) }
            default: continue
            }
        }
        return available
    }

    /// Re-index only static rows already in this observation. Ambiguous,
    /// clipped or disjoint tables fall back to the ordinary view. Never look
    /// up another window, read field values or infer rows behind a scroll.
    static func visible(in scene: Scene) -> ReferenceText? {
        guard !scene.truncated, !scene.captureResumed, scene.nodes.count <= 90,
            let bounds = scene.bounds, !bounds.isEmpty
        else { return nil }
        let labels = scene.nodes.filter { $0.kind == .label }
        // A window title or breadcrumb may use a different separator once.
        let possible = ReferenceGrid.separators.filter { token in
            labels.lazy.filter { $0.label.contains(token) }.prefix(3).count == 3
        }
        guard possible.count == 1, let separator = possible.first else { return nil }
        let rows = labels.filter { $0.label.contains(separator) }.sorted { $0.frame.minY < $1.frame.minY }
        guard (3...25).contains(rows.count), let first = rows.first,
            rows.allSatisfy({
                !$0.anonymous && !$0.frame.isEmpty && bounds.contains($0.frame)
                    && abs($0.frame.minX - first.frame.minX) <= max(8, first.frame.height)
            }),
            zip(rows, rows.dropFirst()).allSatisfy({ a, b in
                let gap = b.frame.minY - a.frame.maxY
                return gap >= -1 && gap <= 1.35 * max(a.frame.height, b.frame.height)
            })
        else { return nil }
        let lines = rows.map { $0.label.trimmed }
        guard let text = try? Self(lines, selected: Set(lines.indices)),
            let grid = text.grid, grid.rows.count + 1 == rows.count
        else { return nil }
        return text
    }

    private static func valid(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 240 && !text.hasSuffix("…")
            && !Policy.sensitive(text) && !text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    init(_ choices: [String], selected: Set<Int>) throws {
        guard (1...Self.limit).contains(selected.count),
            selected.allSatisfy({ choices.indices.contains($0) })
        else {
            throw DiveError("请勾选 1 至 \(Self.limit) 条需要引用的文字")
        }
        let lines = selected.sorted().map { choices[$0] }
        guard lines.allSatisfy(Self.valid), !Policy.sensitive(lines.joined()),
            lines.reduce(0, { $0 + $1.count }) <= Self.characters
        else { throw DiveError("资料过长或包含敏感内容，请减少选择") }
        self.lines = lines
        self.numericTable = ReferenceGrid.hasNumericRows(lines)
        self.grid = ReferenceGrid(lines)
        self.ledger = grid.flatMap(ReferenceLedger.init)
    }
}

struct ReferenceRequest {
    let goal: String
    let text: ReferenceText
    let scope: String
}
