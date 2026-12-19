import Foundation

/// Resolve one explicit reference on the local send clock. A model should
/// not have to estimate time by counting frames on a change-only stream.
enum FrameReference: Equatable {
    case sent(Int)
    case seconds(Int)
    case ambiguous

    private static func number(_ token: String) -> Int? {
        if let n = Int(token) { return n }
        let digits = ["零", "一", "二", "三", "四", "五", "六", "七", "八", "九"]
        let clean = token.replacingOccurrences(of: "两", with: "二")
        if let n = digits.firstIndex(of: clean) { return n }
        let parts = clean.components(separatedBy: "十")
        guard parts.count == 2,
            let tens = parts[0].isEmpty ? 1 : digits.firstIndex(of: parts[0]),
            let ones = parts[1].isEmpty ? 0 : digits.firstIndex(of: parts[1]), tens > 0
        else { return nil }
        return tens * 10 + ones
    }

    /// Deliberately distinguish shared frames from frames in a video
    /// editor and from ordinary durations, deadlines and waiting requests.
    static func parse(_ goal: String) -> Self? {
        let text = goal.folding(
            options: [.widthInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        guard text.contains("帧") || text.contains("秒") || text.contains("frame") || text.contains("second") else {
            return nil
        }
        if text.range(of: #"^(?:请|帮我)?(?:输入|键入|写入|type |enter )"#, options: .regularExpression) != nil { return nil }
        let n = #"([0-9零一二两三四五六七八九十]+)"#
        var hits = [Self]()
        func read(_ pattern: String, as make: (Int) -> Self) {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let range = Range(match.range(at: 1), in: text),
                    let value = number(String(text[range])), value > 0, value <= 1_000_000
                else {
                    hits.append(.ambiguous)
                    continue
                }
                hits.append(make(value))
            }
        }
        if ["回看", "共享", "发出", "发过", "发送", "传过", "传的"].contains(where: text.contains) {
            read(#"第\s*"# + n + #"\s*帧"#, as: Self.sent)
        }
        read(#"\b(?:shared|sent|streamed)\s+frame\s*#?\s*([0-9]+)\b"#, as: Self.sent)
        read(
            #"(?<![.点0-9零一二两三四五六七八九十])"# + n + #"\s*秒(?:钟)?前(?:的|那张|那一张|的那张|那幅|的那幅|的那个)?(?:画面|屏幕|窗口|共享画面|图像|截图|海报)"#,
            as: Self.seconds)
        read(#"(?:开口|开始说话|开始讲话)前\s*"# + n + #"\s*秒"#, as: Self.seconds)
        read(
            #"\b(?:screen|picture|window|shared view|image)\s+(?:from\s+)?(?<!\.)"# + n + #"\s+seconds?\s+ago\b"#,
            as: Self.seconds)
        guard let first = hits.first else { return nil }
        return hits.count == 1 ? first : .ambiguous
    }

    /// A reference prefix by itself only asks to inspect a picture.
    /// Dropping that prefix when classifying a question preserves a
    /// read-only request such as "describe the selected view".
    static func requestBody(_ goal: String) -> String? {
        guard parse(goal) != nil else { return nil }
        guard
            let range = goal.range(
                of:
                    #"^(?:请)?回看(?:共享的)?(?:第\s*[0-9０-９零一二两三四五六七八九十]+\s*帧|[0-9０-９零一二两三四五六七八九十]+\s*秒前的画面)(?:\s*[,，。！!]?\s*)"#,
                options: .regularExpression)
        else { return nil }
        return String(goal[range.upperBound...]).trimmed
    }

    var hint: String {
        switch self {
        case .sent(let n): return "共享的第 \(n) 帧"
        case .seconds(let n): return "\(n) 秒前最近发出的画面"
        case .ambiguous: return "一次请只引用一张共享画面。"
        }
    }
}
