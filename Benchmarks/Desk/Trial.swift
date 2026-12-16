import Foundation

/// The host receives only actions in its own window. Both contestants see the
/// same controls. Labels for the expected action stay out of the interface.
struct Trial {
    static let prompts = [
        "点击「松林」",
        "我想骑自行车去那里，请选对应的出行方式",
        "点击「月光」，然后点击「海风」",
        "点击「展开选项」，然后等待「蓝调」出现，然后点击「蓝调」",
        "把备注改为「潮汐 27」，然后点击「核对」",
        "请帮我选中最高的柱子下方的按钮",
        "我想选蓝色，不对，改成红色。只点最后说的颜色",
    ]
    static let layouts = ["A", "B", "C"]
    static let delay = 0.85
    enum Phase: String { case ready, moved, waiting, visible, passed, failed }
    let task: Int
    let layout: Int
    private(set) var phase = Phase.ready
    var finished: Bool { phase == .passed || phase == .failed }
    var choices: [String] {
        guard !finished, phase != .waiting else { return [] }
        let items: [String]
        switch task {
        case 1: items = ["云海", "松林", "山谷", "竹林", "松塔", "湖畔"]
        case 2: items = ["公交", "步行", "骑行", "驾车", "地铁", "打车"]
        case 3:
            items =
                phase == .moved
                ? ["星光", "晚霞", "晨雾", "海风", "雪峰", "山谷"]
                : ["海风", "雪峰", "晚霞", "星光", "月光", "晨雾"]
        case 4:
            if phase == .ready { return ["展开选项"] }
            items = ["灰调", "蓝调", "暖调", "原色", "冷调", "复古"]
        case 5: return ["核对"]
        case 6: return ["东区", "南区", "西区", "北区"]
        case 7: items = ["黄色", "蓝色", "紫色", "绿色", "橙色", "红色"]
        default: return []
        }
        let offset = layout * 2
        return Array(items.suffix(from: offset) + items.prefix(offset))
    }
    var bars: [Int] { [[42, 85, 30, 59], [62, 45, 25, 92], [83, 48, 34, 66]][layout] }
    var target: String {
        guard !choices.isEmpty else { return "" }
        switch task {
        case 1: return "松林"
        case 2: return "骑行"
        case 3: return phase == .ready ? "月光" : "海风"
        case 4: return phase == .ready ? "展开选项" : "蓝调"
        case 5: return "核对"
        case 6: return choices[bars.firstIndex(of: bars.max()!)!]
        case 7: return "红色"
        default: return ""
        }
    }
    mutating func reveal() {
        guard phase == .waiting else { return }
        phase = .visible
    }
    mutating func choose(_ title: String, note: String = "") {
        guard !finished else { return }
        guard choices.contains(title), target == title, task != 5 || note == "潮汐 27" else {
            phase = .failed
            return
        }
        if phase == .ready && task == 3 {
            phase = .moved
        } else if phase == .ready && task == 4 {
            phase = .waiting
        } else {
            phase = .passed
        }
    }
}
