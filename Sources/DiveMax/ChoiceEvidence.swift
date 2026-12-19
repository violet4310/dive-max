import Foundation

/// A proposal may use less context than the user permitted. Never infer a
/// partial correction, never turn a measured point into a coordinate click.
enum ChoiceEvidence: Equatable {
    case corrected(String)
    case labels
    case window

    static func route(_ text: String) -> Self? {
        guard ModelIntent.singleChoice(text) else { return nil }
        let s = text.folded
        let correction =
            #"^(?:请|请帮我|帮我|我想|我要)?(?:点选|选择|选中|选|点击|点)[\p{L}\p{N}·_-]{1,32}[,。](?:不对|错了|说错了|我是说),?(?:改成|换成|改选|改为|选|点)([\p{L}\p{N}·_-]{1,32})(?:[。,]只(?:点|选)(?:最后|后面)(?:说的|那个|的)(?:选项|按钮|颜色|地点|项目|名称)?)?[。!]?$"#
        if let pattern = try? NSRegularExpression(pattern: correction),
            let match = pattern.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
            let range = Range(match.range(at: 1), in: s)
        {
            let name = String(s[range])
            guard !["不对", "还是", "或者", "除了", "的那个", "不要", "以及", "之后", "如果", "只选", "只点"].contains(where: name.contains)
            else { return .window }
            return .corrected(name)
        }
        // A mapping to a named category can be resolved from labels. Retain
        // the window for spatial, appearance or comparison constraints.
        let categorical = ["对应的", "匹配的", "对应选项", "按名称", "根据名称", "basedonthelabel", "matchingcategory"]
        let visual = [
            "图", "画", "屏", "样子", "颜色", "色的", "外观", "形状", "最大", "最小", "最高", "最短", "高亮", "发光",
            "左边", "右边", "上方", "下方", "旁边", "中间", "照片", "标志", "箭头", "符号", "柱", "线条", "粗体",
            "image", "icon", "picture", "color", "chart", "left", "right", "above", "below",
        ]
        return categorical.contains(where: s.contains) && !visual.contains(where: s.contains) ? .labels : .window
    }

    var needsPixels: Bool {
        switch self {
        case .corrected, .labels: return false
        case .window: return true
        }
    }

    func proposal(in scene: Scene) async throws -> (step: Intent, reason: String)? {
        switch self {
        case .corrected(let term):
            let matches = scene.nodes.filter {
                ($0.kind == .button || $0.kind == .toggle) && $0.label.folded == term
            }
            guard !scene.truncated, matches.count == 1, let target = matches.first else {
                throw DiveError("无法唯一匹配最后指定的选项，请按名称或编号重新选择")
            }
            return (try ReplyFormat.choice.decode(target.hintID, scene: scene), "已忽略先前选择，请核对最后一项")
        case .labels, .window:
            return nil
        }
    }
}

private extension Node {
    var hintID: String { "#\(id)" }
}
