import AppKit
import Combine

struct Poster: Equatable {
    enum Place: String, CaseIterable { case peaks = "雪山", sea = "海岸", dune = "沙丘" }
    var place: Place = .peaks
    var title = "向山而行"
    var stars = true
    var moon = true
    var grid = false
}

@MainActor
final class Studio: ObservableObject, Surface {
    static let examples = [
        "切换到海岸，然后把标题改成「去看海」",
        "选择沙丘，然后点击星光，然后把标题改为「风的形状」",
        "选择雪山，然后点击月亮，然后把标题改成「雪线之上」",
    ]
    static let cloudExamples = [
        "我想看看金黄色的沙漠，同时隐藏月亮",
        "标题上方的英文单词是什么？",
        "请圈出海报天空中的发光圆盘",
    ]
    static let controlHelp = [
        "山峰、积雪和天空的风景", "大海、浪花和夕阳的海滨风景", "由起伏沙丘组成的暖色沙漠风景",
        "显示或隐藏天空中的星星", "显示或隐藏月盘", "显示或隐藏辅助构图参考线", "编辑海报的名称和文字", "重置画布并恢复默认样式",
    ]
    let sandbox: Bool
    init(sandbox: Bool = true) { self.sandbox = sandbox }
    let pictures = RevisionSignal()
    @Published var poster = Poster() {
        didSet {
            if poster != oldValue {
                spot = nil
                pictures.notify()
            }
        }
    }
    @Published private(set) var spot: Spot?
    @Published private(set) var caption = ""
    @Published private(set) var draftCaption = false
    @Published private(set) var marks = Set<Int>()
    @Published private(set) var numbers = false
    @Published var focused = false
    @Published private(set) var selected = false
    @Published private(set) var undoStack = [Poster]()
    private var hide: Task<Void, Never>?

    var nodes: [Node] {
        var result = Poster.Place.allCases.enumerated().map { index, place in
            Node(id: index + 1, label: place.rawValue, kind: .button, state: poster.place == place ? "selected" : "")
        }
        result += [
            Node(id: 4, label: "星光", kind: .toggle, state: poster.stars ? "on" : "off"),
            Node(id: 5, label: "月亮", kind: .toggle, state: poster.moon ? "on" : "off"),
            Node(id: 6, label: "网格", kind: .toggle, state: poster.grid ? "on" : "off"),
            Node(id: 7, label: "标题", kind: .field, focused: focused, state: poster.title),
            Node(id: 8, label: "还原", kind: .button),
        ]
        for i in result.indices { result[i].help = Self.controlHelp[i] }
        return result
    }

    // SwiftUI may resolve a font differently on its first render.
    // Materialize one JPEG per unchanged poster for every input path.
    private var render: (Poster, Data)?
    func image() throws -> Data {
        if let render, render.0 == poster { return render.1 }
        let value = try PosterArtwork.jpeg(poster)
        render = (poster, value)
        return value
    }
    func start() async throws {}
    func planIsStale(_ evidence: Scene) async throws -> Bool {
        nodes != evidence.nodes || (selected ? "selected" : "") != evidence.revision
    }
    func observe(vision: TextScan, image: Bool) async throws -> Scene {
        var scene = Scene(
            scope: "studio", nodes: nodes, revision: selected ? "selected" : "",
            inputs: [.click, .type, .key, .focus])
        if image { scene.image = try self.image() }
        return scene
    }
    func showDraft(_ text: String) {
        finish(keepMarks: false)
        draftCaption = true
        caption = text
        finish(keepMarks: true)
    }
    func label(_ text: String) throws {
        finish(keepMarks: false)
        caption = text
    }
    func point(_ spot: Spot) throws {
        finish(keepMarks: false)
        self.spot = spot
    }
    func mark(_ items: [Node], numbered: Bool) {
        finish(keepMarks: false)
        marks = Set(items.map(\.id))
        numbers = numbered
    }
    func finish(keepMarks: Bool) {
        hide?.cancel()
        if keepMarks {
            hide = Task { [weak self] in
                do { try await sleepMS(self?.numbers == true ? 12_000 : 3500) } catch { return }
                self?.finish(keepMarks: false)
            }
        } else {
            numbers = false
            spot = nil
            caption = ""
            draftCaption = false
            marks.removeAll()
        }
    }

    func remember() {
        if undoStack.last != poster { undoStack.append(poster) }
        if undoStack.count > 40 { undoStack.removeFirst() }
    }
    func undo() {
        if let prior = undoStack.popLast() { poster = prior }
        focused = false
        selected = false
    }
    func edit(_ id: Int) {
        if id != 7 { remember() }
        focused = id == 7
        selected = false
        switch id {
        case 1...3: poster.place = Poster.Place.allCases[id - 1]
        case 4: poster.stars.toggle()
        case 5: poster.moon.toggle()
        case 6: poster.grid.toggle()
        case 8: poster = Poster()
        default: break
        }
    }

    func apply(_ step: Intent, to target: Node?, in scene: Scene) async throws {
        guard scene.nodes == nodes else { throw DiveError("画布已改变，请重试") }
        switch step.op {
        case .click, .focus:
            guard let id = target?.id else { throw DiveError("未找到目标") }
            edit(id)
        case .type:
            guard focused else { throw DiveError("先说「聚焦标题」或「把标题改为…」") }
            let value = selected ? step.value : poster.title + step.value
            guard value.count <= 32 else { throw DiveError("海报标题最长 32 个字符") }
            remember()
            poster.title = value
            selected = false
        case .key where step.value == "cmd+a" && focused: selected = true
        case .key where step.value == "cmd+z" && !undoStack.isEmpty: undo()
        case .key where step.value == "backspace" && focused:
            remember()
            poster.title = selected ? "" : String(poster.title.dropLast())
            selected = false
        case .key where ["escape", "return"].contains(step.value):
            focused = false
            selected = false
        default: throw DiveError("画布只支持编辑海报。控制其他应用请切到「桌面」。")
        }
        finish(keepMarks: false)
    }

    func verify(_ step: Intent, target: Node?, before: Scene) async throws -> ResultCheck {
        if let target, let after = nodes.first(where: { $0.id == target.id }) {
            if step.op == .type {
                return poster.title.hasSuffix(step.value) ? .verified("标题已更新") : .unknown
            }
            if after.confirmsToggle(from: target) {
                return .verified(after.state == "on" ? "已开启" : "已关闭")
            }
            if after.state == "selected" { return .verified("已选中") }
            if after.focused { return .verified("已聚焦") }
            if after.id == 8 && poster == Poster() { return .verified("已还原") }
        }
        if step.op == .key {
            switch step.value {
            case "cmd+a" where selected: return .verified("已选中标题")
            case "return", "escape": if !focused { return .verified("已结束编辑") }
            case "cmd+z", "backspace": if before.nodes != nodes { return .verified("画布已更新") }
            default: break
            }
        }
        return .unknown
    }
}
