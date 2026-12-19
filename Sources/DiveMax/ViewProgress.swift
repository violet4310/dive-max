import Foundation

/// A changed clock or a repainted cursor cannot by itself justify pressing the
/// same button twice. For view navigation, require both new content and a
/// changed heading or selection. A previously visited page is still a repeat.
struct ViewProgress {
    let button: Node
    private let text: Set<String>
    private let controls: Set<String>
    private let selected: Set<String>
    private let siblings: [CGRect]

    init(button: Node, nodes: [Node]) {
        self.button = button
        siblings = Self.peers(of: button, in: nodes).map(\.frame)
        let visible = nodes.filter { !$0.label.isEmpty && !Policy.sensitive($0.label) }
        text = Set(visible.filter { $0.kind == .label }.map(\.label))
        controls = Set(
            visible.filter { $0.kind == .button || $0.kind == .toggle }.map {
                "\($0.label)|\(Int($0.frame.minX))|\(Int($0.frame.minY))"
            })
        selected = Set(visible.filter { $0.indicatesSelection }.map(\.label))
    }

    static func navigates(_ node: Node) -> Bool {
        let names = [
            "prev", "previous", "next", "back", "forward", "nextpage", "previouspage",
            "上一页", "下一页", "上一月", "下一月", "上个月", "下个月", "前一页", "后一页", "后退", "前进",
            "<", ">", "‹", "›", "«", "»", "←", "→", "❮", "❯", "◀", "▶",
        ]
        return node.kind == .button && names.contains(node.label.folded)
            && !Policy.mayCommit(Intent(.click, node.label), target: node)
    }

    private static func peers(of button: Node, in nodes: [Node]) -> [Node] {
        nodes.filter { $0.kind == .button && $0.label.folded == button.label.folded && !$0.anonymous }
    }

    /// A fresh id may refer to the old button after a redraw. Only treat a
    /// repeated label as a new control if *both* places remain independently
    /// visible and no two old or new hit areas compete for the same centre.
    func distinct(_ target: Node, now nodes: [Node]) -> Bool {
        guard button.kind == .button, target.kind == .button, button.label == target.label,
            !button.anonymous, !target.anonymous, !Self.navigates(target),
            !target.indicatesSelection, !Policy.sensitive(target.label),
            !Policy.mayCommit(Intent(.click, target.label), target: target),
            (2...24).contains(siblings.count), !button.frame.isEmpty, !target.frame.isEmpty,
            !button.frame.intersects(target.frame)
        else { return false }
        let current = Self.peers(of: button, in: nodes)
        guard current.count == siblings.count, current.contains(target) else { return false }
        var used = Set<Int>()
        for old in siblings {
            let candidates = current.filter { new in
                old.contains(CGPoint(x: new.frame.midX, y: new.frame.midY))
                    && new.frame.contains(CGPoint(x: old.midX, y: old.midY))
            }
            guard candidates.count == 1, let match = candidates.first,
                used.insert(match.id).inserted, old != button.frame || match.id != target.id
            else { return false }
        }
        return true
    }

    func permits(_ target: Node, now nodes: [Node]) -> Bool {
        guard target.kind == button.kind, target.label == button.label else { return true }
        // Pagination can grow an extra numbered link, moving the arrow. A
        // mere move is insufficient evidence for repeating the operation.
        if !Self.navigates(target), target.frame != button.frame {
            if target.kind == .button && !target.graphic {
                return distinct(target, now: nodes)
            }
            return true
        }
        if button.kind == .field, button.state == "picker", target.state == "picker",
            let old = button.valueRevision, let current = target.valueRevision, old != current,
            !Policy.mayCommit(Intent(.click, target.label), target: target)
        {
            return true
        }
        guard Self.navigates(target), !target.indicatesSelection else { return false }
        let new = Self(button: target, nodes: nodes)
        let contentChanged = !new.text.subtracting(text).isEmpty && !text.subtracting(new.text).isEmpty
        let controlsChanged = !new.controls.subtracting(controls).isEmpty && !controls.subtracting(new.controls).isEmpty
        let selectionChanged = !new.selected.isEmpty && !new.selected.isSubset(of: selected)
        // Require two signals: a new page commonly has changed links and
        // text, while a fixed page strip may change just its active entry.
        return (controlsChanged && (contentChanged || selectionChanged)) || (contentChanged && selectionChanged)
    }

    /// A bounded, id-free description of the page that was actually clicked.
    /// This provides context for a later independent check of multi-page
    /// ordering. It is never itself a current proof key.
    @MainActor static func context(for button: Node, in nodes: [Node]) -> [String: Any]? {
        guard button.kind == .button, !Policy.sensitive(button.label) else { return nil }
        let items = nodes.filter {
            ($0.kind == .button || $0.kind == .label) && !Policy.sensitive($0.label) && !$0.frame.isEmpty
        }.sorted { lhs, rhs in
            lhs.frame.minY == rhs.frame.minY ? lhs.frame.minX < rhs.frame.minX : lhs.frame.minY < rhs.frame.minY
        }
        guard let index = items.firstIndex(of: button) else { return nil }
        let start = max(0, index - 6)
        let excerpt = items[start..<min(items.count, index + 7)]
        return [
            "positionInExcerpt": index - start + 1,
            "visibleBeforeClick": excerpt.map {
                ["name": TaskMemory.safe($0.label).brief(68), "role": $0.kind.rawValue]
            },
        ]
    }
}

/// Carry factual text across views of one task. Only the host can add facts
/// seen before an applied action. History contains no destinations, control
/// ids, editable values or permissions, and expires with the run.
struct ViewNotes {
    private struct Page {
        let beforeStep: Int
        let lines: [String]
        let selected: Set<String>
        let allCaptions: Bool
        let fixedPage: Bool
        let rows: [[String: String]]
    }
    private var pages = [Page]()

    private static func excerpt(_ nodes: [Node], clipped: Bool = false) -> (lines: [String], all: Bool) {
        let entries = nodes.prefix(90).filter { $0.kind == .label || ($0.kind == .button && $0.indicatesSelection) }
        let sorted = entries.sorted { a, b in
            if a.frame.minY != b.frame.minY { return a.frame.minY < b.frame.minY }
            if a.frame.minX != b.frame.minX { return a.frame.minX < b.frame.minX }
            return a.id < b.id
        }
        var output = [String]()
        var budget = 1000
        var complete = !clipped && nodes.count <= 90
        for node in sorted {
            let label = TaskMemory.safe(node.label).trimmed
            guard !label.isEmpty, label.count <= 160 else {
                complete = false
                continue
            }
            let line = node.kind == .button ? "[selected] " + label : label
            if line.count > budget {
                complete = false
                continue
            }
            if label != node.label.trimmed || label.contains("…") { complete = false }
            output.append(line)
            budget -= line.count
            if output.count >= 30 { break }
        }
        return (output, complete && sorted.count == output.count)
    }

    mutating func record(_ nodes: [Node], beforeStep: Int, clipped: Bool = false, fixedPage: Bool = false) {
        let (lines, all) = Self.excerpt(nodes, clipped: clipped)
        guard !lines.isEmpty else { return }
        if let last = pages.last, last.lines == lines, last.allCaptions == all, last.fixedPage == fixedPage { return }
        pages.removeAll { $0.lines == lines }
        let selected = Set(
            nodes.prefix(90).filter { $0.kind == .button && $0.indicatesSelection }
                .map { TaskMemory.safe($0.label) }.filter { !$0.isEmpty })
        let rows = all ? CaptionGrid.align(lines) : []
        pages.append(
            Page(
                beforeStep: beforeStep, lines: lines, selected: selected, allCaptions: all, fixedPage: fixedPage,
                rows: rows))
        if pages.count > 5 { pages.removeFirst() }
    }

    func sawSelection(_ title: String) -> Bool {
        guard !title.isEmpty, !Policy.sensitive(title) else { return false }
        return pages.contains { $0.selected.contains(title) }
    }

    func prior(to scene: Scene) -> [[String: Any]] {
        guard !pages.isEmpty else { return [] }
        let visible = Set(Self.excerpt(scene.nodes).lines)
        // Send only text that disappeared. The current observations always
        // take precedence. A past statement can never prove a final state.
        return pages.compactMap { page -> [String: Any]? in
            let lines = page.lines.filter { !visible.contains($0) }
            guard !lines.isEmpty else { return nil }
            var result: [String: Any] = [
                "beforeStep": page.beforeStep, "selected": page.selected.sorted(), "pastText": lines,
            ]
            // Completeness concerns *captured captions* only. The OS cannot
            // tell us whether a service has more data outside this window.
            if page.allCaptions {
                result["allVisibleCaptionsRetained"] = true
                if page.fixedPage { result["scrollUnavailable"] = true }
                if !page.rows.isEmpty { result["sameTextByColumn"] = page.rows }
            }
            return result
        }
    }
}

extension ViewProgress {
    // A read-only list can become an editor with identical item names.
    // Matching on text alone drops the only evidence of colour or shape.
    static func changedReadingSurface(before: [Node], after scene: Scene) -> Bool {
        guard !scene.truncated else { return false }
        if scene.nodes.contains(where: \.graphic) || before.contains(where: \.graphic) {
            // A panel can change the illustration without changing a single
            // accessible name. Keep the actual previous observation.
            return true
        }
        let current = Set(scene.nodes.filter { $0.kind == .label }.map(\.label))
        let selected = Set(scene.nodes.filter { $0.kind == .button && $0.indicatesSelection }.map(\.label))
        return before.contains { prior in
            (prior.kind == .label && !current.contains(prior.label))
                || (prior.kind == .button && prior.indicatesSelection && !selected.contains(prior.label))
        }
    }

    /// A confirmed change of section reveals the next working surface. A
    /// highlighted button by itself may instead mean the task just ended.
    /// Require a displaced selection, stable controls, and different content.
    static func switchedSection(_ target: Node?, before: [Node], after scene: Scene) -> Bool {
        guard let target, target.kind == .button, !target.indicatesSelection, !scene.truncated else { return false }
        func switched(_ old: Node, selected: Bool) -> Bool {
            let matches = scene.nodes.filter {
                $0.kind == .button && $0.label == old.label && $0.frame == old.frame && !$0.frame.isEmpty
            }
            return matches.count == 1 && matches.first?.indicatesSelection == selected
        }
        guard switched(target, selected: true),
            before.contains(where: { $0.kind == .button && $0.indicatesSelection && switched($0, selected: false) })
        else { return false }
        func content(_ rows: [Node]) -> Set<String> {
            Set(
                rows.filter { $0.kind != .button && !Policy.sensitive($0.label) }.map {
                    $0.kind.rawValue + "|" + $0.label
                })
        }
        let old = content(before), new = content(scene.nodes)
        return !new.subtracting(old).isEmpty && !old.subtracting(new).isEmpty
    }
}

/// Align a single explicit, rectangular block without splitting prose on
/// spaces or guessing missing cells. Keep the original text for comparison.
/// A repeated heading on another page must not be counted as another row.
enum CaptionGrid {
    static func align(_ lines: [String]) -> [[String: String]] {
        let captions = lines.filter { !$0.hasPrefix("[selected] ") }
        let separators = ["|", "\t"].filter { separator in captions.contains { $0.contains(separator) } }
        guard separators.count == 1, let separator = separators.first,
            let start = captions.firstIndex(where: { $0.contains(separator) }),
            let end = captions.lastIndex(where: { $0.contains(separator) }), start < end
        else { return [] }
        let split = captions[start...end].map { line in
            line.components(separatedBy: separator).map(\.trimmed)
        }
        let names = split[0]
        guard (2...12).contains(names.count), Set(names.map(\.folded)).count == names.count,
            // Symbol and year headings can be real columns. Require a textual
            // anchor and more than one record when the headings are mixed.
            names.allSatisfy({ !$0.isEmpty && $0.count <= 36 }),
            names.contains(where: { $0.contains(where: \.isLetter) }),
            split.count >= 3 || names.allSatisfy({ $0.contains(where: \.isLetter) }),
            split.dropFirst().allSatisfy({
                $0.count == names.count && $0 != names && $0.contains(where: { !$0.isEmpty })
            }),
            names.joined().count * (split.count - 1) < 900,
            !captions[start...end].contains(where: { $0.contains("…") || Policy.sensitive($0) })
        else { return [] }
        return split.dropFirst().map { Dictionary(uniqueKeysWithValues: zip(names, $0)) }
    }
}

/// Recognize loops through verified navigation without confusing two
/// different pages reached with the same Next button. Count only contiguous
/// tab changes, never edits, partial reads, or a visual-only transition.
struct SectionVisits {
    private struct Visit: Equatable {
        let from: ReviewEvidence
        let name: String
        let to: ReviewEvidence
    }
    private var visits = [Visit]()
    private var lastStep = 0
    private var navigation: FormNavigation?

    func enteredForm(_ target: Node, before: [Node], now: Scene, step: Int, goal: String) -> Bool {
        guard step == lastStep + 1, let navigation, let prior = visits.last,
            prior.to == ReviewEvidence(scene: Scene(scope: now.scope, nodes: before), actionCount: 0)
        else { return false }
        return navigation.entered(target, before: before, now: now, goal: goal)
    }

    mutating func switched(_ target: Node, before: [Node], after: Scene, step: Int, clipped: Bool) {
        defer { lastStep = step }
        navigation = nil
        guard !clipped, !after.truncated, before.count <= 90, after.nodes.count <= 90,
            !before.contains(where: { $0.graphic || $0.kind == .vision }),
            !after.nodes.contains(where: { $0.graphic || $0.kind == .vision }),
            !ViewProgress.navigates(target), !Policy.sensitive(target.label),
            before.filter({ $0.kind == .button && $0.label == target.label }).count == 1
        else {
            visits.removeAll()
            return
        }
        // Keep actions out of the evidence. A new receipt from visiting
        // the same section is exactly what would otherwise mask a cycle.
        let entry = Visit(
            from: ReviewEvidence(scene: Scene(scope: after.scope, nodes: before), actionCount: 0),
            name: target.label, to: ReviewEvidence(scene: after, actionCount: 0))
        if lastStep + 1 != step || visits.last?.to != entry.from
            || visits.contains(where: { $0.from == entry.from && $0.name == entry.name && $0.to != entry.to })
        {
            visits.removeAll()
        }
        visits.append(entry)
        navigation = FormNavigation(before: before, after: after, target: target)
    }

    func repeated(in scene: Scene, step: Int) -> Set<String> {
        guard !scene.truncated, lastStep == step, visits.count >= 3 else { return [] }
        let current = ReviewEvidence(scene: scene, actionCount: 0)
        let destinations = visits.filter { $0.from == current }.map(\.name)
        var seen = Set<String>()
        return Set(destinations.filter { !seen.insert($0).inserted })
    }
}

extension CaptionGrid {
    /// Link literal references to a few observed rows without inferring
    /// what the user wants from them. Keep matches for different captions
    /// separate so one request does not silently constrain the next one.
    static func links(_ pages: [[String: Any]], other: [String]) -> [[String: Any]] {
        let tables = pages.compactMap { $0["sameTextByColumn"] as? [[String: String]] }
        guard !tables.isEmpty else { return [] }
        let rows = tables.flatMap { $0 }
        let texts = pages.filter { $0["sameTextByColumn"] == nil }.flatMap { $0["pastText"] as? [String] ?? [] }
        var results = [[String: Any]]()
        var size = 0
        // Exact whitespace-independent token boundaries keep 42 distinct
        // from 142. Repetition within one record is still one connection.
        for phrase in (texts + other).prefix(40) {
            guard !phrase.hasPrefix("[selected] "), !Policy.sensitive(phrase), phrase.count <= 240 else { continue }
            let words: [Substring] = phrase.lowercased().split { !$0.isLetter && !$0.isNumber }
            let terms = Set(
                words.filter { $0.count >= 3 || ($0.count == 2 && $0.allSatisfy(\.isNumber)) }
                    .map { String($0) })
            guard !terms.isEmpty else { continue }
            let related = rows.filter { row in row.values.contains { terms.contains($0.lowercased()) } }
            guard !related.isEmpty, related.count <= 4, related.count < rows.count else { continue }
            size +=
                phrase.count + related.reduce(0) { n, row in n + row.keys.joined().count + row.values.joined().count }
            guard size <= 1250 else { break }
            results.append(["caption": phrase, "possibleRecords": related])
            if results.count == 5 { break }
        }
        return results
    }
}

/// Only repeated navigation can be vetoed here. Equality deliberately ignores
/// the delivery counter: a fresh capture can show the very same list offset.
/// A changed pixel, changed control or intervening edit restarts the check.
struct ScrollTrail {
    private struct Departure {
        let key: Int
        let direction: String
        let step: Int
    }
    private var visits = [Departure]()

    private static func fingerprint(_ scene: Scene) -> Int? {
        guard !scene.truncated, !scene.captureResumed,
            scene.image?.isEmpty == false || scene.nodes.contains(where: { !$0.anonymous && $0.kind == .label })
        else { return nil }
        // Never serialize the fingerprint or retain a new copy of an image.
        // It can only stop a proposal, never bind a target or prove success.
        var hash = Hasher()
        hash.combine(scene.scope)
        if let bounds = scene.bounds {
            hash.combine(bounds.minX)
            hash.combine(bounds.minY)
            hash.combine(bounds.width)
            hash.combine(bounds.height)
        }
        hash.combine(scene.nodes)
        if let image = scene.image { image.withUnsafeBytes { hash.combine(bytes: $0) } }
        return hash.finalize()
    }

    mutating func record(_ action: Intent, before: Scene?, step: Int) {
        guard action.op == .scroll, let before, let key = Self.fingerprint(before) else {
            visits.removeAll()
            return
        }
        if visits.last.map({ $0.step + 1 != step }) == true { visits.removeAll() }
        visits.append(Departure(key: key, direction: action.value, step: step))
        if visits.count > 8 { visits.removeFirst() }
    }

    /// A fresh read after a scroll at a boundary can be identical.
    /// Require a prior movement in that direction, and compare pixels as
    /// well as controls. Silence on a first input is never an observation.
    func stationary(_ action: Intent, from before: Scene, to after: Scene) -> Bool {
        guard action.op == .scroll, let prior = visits.last, action.value == prior.direction,
            before.image?.isEmpty == false, after.image == before.image,
            let current = Self.fingerprint(before), current != prior.key,
            Self.fingerprint(after) == current
        else { return false }
        var copy = before
        copy.revision = after.revision
        return copy.sameEvidence(as: after)
    }

    func noMotion(in scene: Scene) -> String? {
        guard visits.count >= 2, let last = visits.last, last.key == Self.fingerprint(scene) else { return nil }
        let prior = visits[visits.count - 2]
        return prior.direction == last.direction && prior.key != last.key ? last.direction : nil
    }

    func revisits(_ scene: Scene) -> [String: [Int]] {
        guard visits.count >= 2, let key = Self.fingerprint(scene) else { return [:] }
        return Dictionary(grouping: visits.filter { $0.key == key }, by: \.direction).mapValues { $0.map(\.step) }
    }
}
