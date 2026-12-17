import CoreGraphics
import Foundation

struct DiveError: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var folded: String {
        folding(
            options: [.widthInsensitive, .caseInsensitive, .diacriticInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
        .filter { !$0.isWhitespace }
    }
    func brief(_ cap: Int = 48) -> String {
        let flat = replacingOccurrences(of: "\n", with: " ")
        return flat.count > cap ? String(flat.prefix(cap)) + "…" : flat
    }
}

enum Op: String, Codable, CaseIterable {
    case click, mark, label, point, focus, type, key, scroll, launch, show, wait, awaitTarget, answer, done
}

struct Intent: Equatable, Codable {
    let op: Op
    let value: String
    // Set only by the host grammar for an explicit, named replacement.
    // The model wire format is restricted to op and value.
    let replacing: String?
    init(_ op: Op, _ value: String = "", replacing: String? = nil) {
        self.op = op
        self.value = value
        self.replacing = replacing
    }
    var title: String {
        switch op {
        case .click: return "点击 " + value
        case .mark: return "标注 " + value
        case .point: return "画面标注"
        case .label: return "标签 · " + value.brief()
        case .focus: return "聚焦 " + value
        case .type: return "输入「\(value.brief(30))」"
        case .key: return "按下 " + value
        case .scroll: return "向" + (value == "up" ? "上" : "下") + "滚动"
        case .launch: return "打开 " + value
        case .show: return "显示编号"
        case .awaitTarget: return "等待「" + value + "」出现"
        case .wait: return "等待界面更新"
        case .answer, .done: return value
        }
    }
    var targeted: Bool { [.click, .focus, .mark].contains(op) }
    var changesUI: Bool { [.click, .focus, .type, .key, .scroll, .launch].contains(op) }
}

struct Node: Hashable, Identifiable {
    enum Kind: String { case button, field, label, toggle, vision }
    let id: Int
    let label: String
    let kind: Kind
    var frame: CGRect = .zero  // Global, top-left origin, in display points.
    var focused = false
    var state: String = ""
    var help = ""
    var hint: String { "#\(id) \(label)" }

    func overlapsLabel(of other: Node) -> Bool {
        // Skip Unicode normalization for unrelated controls.
        frame.intersects(other.frame) && label.folded == other.label.folded
    }

    func confirmsToggle(from prior: Node) -> Bool {
        guard kind == .toggle, prior.kind == .toggle, id == prior.id, label == prior.label else { return false }
        return (prior.state == "off" && state == "on") || (prior.state == "on" && state == "off")
    }

    func supports(_ operation: Op) -> Bool {
        switch operation {
        case .focus: return kind == .field
        case .click: return kind != .label
        default: return true
        }
    }
}

struct Scene {
    let scope: String
    var nodes: [Node]
    var revision: String = ""
    var captureResumed = false
    var image: Data?
    var truncated = false
    var bounds: CGRect?
    var focused: Node? { nodes.first { $0.focused && $0.kind == .field } }
    var signature: Int {
        var h = Hasher()
        h.combine(scope)
        h.combine(revision)
        h.combine(nodes)
        return h.finalize()
    }

    func resolve(_ query: String, for operation: Op = .mark) throws -> Node {
        let pool = nodes.filter { $0.supports(operation) }
        let term = query.trimmed.folded
        guard !term.isEmpty else { throw DiveError("请指定控件的名字或编号") }
        if term.hasPrefix("#"), let id = Int(term.dropFirst()) {
            guard let node = pool.first(where: { $0.id == id }) else { throw DiveError("编号已失效，请重新显示编号") }
            return node
        }
        let exact = pool.filter { $0.label.folded == term }
        let hits =
            !exact.isEmpty
            ? exact
            : pool.filter {
                term.count > 1 && $0.label.folded.contains(term) && !(operation == .awaitTarget && $0.kind == .label)
            }
        guard let hit = hits.first else { throw DiveError("当前窗口未找到「\(query.brief())」") }
        guard hits.count == 1 else {
            let choices = hits.prefix(4).map { $0.hint.brief(22) }.joined(separator: "、")
            throw DiveError("有多个匹配项，请按编号指定目标。\(choices)")
        }
        return hit
    }
}

enum Pace: String, CaseIterable {
    case fast = "极速", normal = "标准", guided = "教学"
    var delay: Int {
        switch self {
        case .fast: 0
        case .normal: 160
        case .guided: 520
        }
    }
}

struct Receipt: Identifiable {
    enum Level: String { case verified, observed, pending, stopped, failed, info }
    let id = UUID()
    let text: String
    let level: Level
    let ms: Int
}

enum ResultCheck: Equatable {
    case verified(String), observed(String), unknown
}

@MainActor
protocol Surface: AnyObject {
    var sandbox: Bool { get }
    func start() async throws
    func observe(vision: TextScan, image: Bool) async throws -> Scene
    func mark(_ items: [Node], numbered: Bool) throws
    func label(_ text: String) throws
    func point(_ spot: Spot) throws
    var supportsNamedEdits: Bool { get }
    func prepareWrite(to field: Node, whole: Bool) throws
    func apply(_ step: Intent, to target: Node?, in scene: Scene) async throws
    func verify(_ step: Intent, target: Node?, before: Scene) async throws -> ResultCheck
    func finish(keepMarks: Bool)
}

extension Surface {
    func point(_ spot: Spot) throws { throw DiveError("该界面不支持画面标注") }
    func label(_ text: String) throws { throw DiveError("该界面不支持显示标签") }
    var supportsNamedEdits: Bool { false }
    func prepareWrite(to field: Node, whole: Bool) throws {}
}

func sleepMS(_ ms: Int) async throws {
    try await Task.sleep(nanoseconds: UInt64(max(0, ms)) * 1_000_000)
}

struct Stopwatch {
    private let initial = DispatchTime.now().uptimeNanoseconds
    var ms: Int { Int((DispatchTime.now().uptimeNanoseconds - initial) / 1_000_000) }
}

struct TextEditProof: Equatable {
    private let selection: NSRange
    private let fingerprint: Int

    // Save a process-local fingerprint and selection only. Never expose field
    // contents in the planner observation or the confirmation log.
    init(selection: NSRange?, text: String?) throws {
        guard let selection, let text else { throw DiveError("无法核实选区，未写入文本") }
        _ = try Self.range(selection, in: text)
        self.selection = selection
        var hash = Hasher()
        var copy = text
        copy.withUTF8 { hash.combine(bytes: UnsafeRawBufferPointer($0)) }
        self.fingerprint = hash.finalize()
    }

    static func all(_ value: String?) -> NSRange? {
        value.map { NSRange(location: 0, length: $0.utf16.count) }
    }

    func validatedReplacement(_ selection: NSRange?, in text: String?, with value: String) throws -> String {
        guard try Self(selection: selection, text: text) == self else {
            throw DiveError("确认期间文本或选区已变化，未写入")
        }
        return try Self.replacing(selection, in: text, with: value)
    }

    static func replacing(_ selection: NSRange?, in text: String?, with replacement: String) throws -> String {
        guard let selection, let text else { throw DiveError("无法核实选区，未写入文本") }
        return text.replacingCharacters(in: try range(selection, in: text), with: replacement)
    }
    private static func range(_ selection: NSRange, in text: String) throws -> Range<String.Index> {
        guard selection.location >= 0, selection.length >= 0,
            selection.location <= text.utf16.count, selection.length <= text.utf16.count - selection.location,
            let start = text.utf16.index(text.utf16.startIndex, offsetBy: selection.location).samePosition(in: text),
            let end = text.utf16.index(text.utf16.startIndex, offsetBy: selection.location + selection.length)
                .samePosition(in: text)
        else { throw DiveError("无法核实选区，未写入文本") }
        return start..<end
    }
}
