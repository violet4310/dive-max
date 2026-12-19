import Foundation

/// Resolve explicit references on the local send clock. A model should
/// not have to estimate time by counting frames on a change-only stream.
enum FrameReference: Equatable {
    case sent(Int)
    case seconds(Int)
    // These two tokens are meaningful only as a read-only pair.
    case marked, atRequest
    // Only an explicit comparison can request two distinct points.
    // Its presence forces the read-only path, including for compound goals.
    indirect case comparison(FrameReference, FrameReference)
    case ambiguous

    var comparing: Bool {
        if case .comparison = self { return true }
        return false
    }

    var points: [FrameReference] {
        if case .comparison(let first, let second) = self { return [first, second] }
        return [self]
    }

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
        if text.range(of: #"^(?:请|帮我)?(?:输入|键入|写入|type |enter )"#, options: .regularExpression) != nil { return nil }
        if let bookmark = markedComparison(text) { return bookmark }
        guard
            text.contains("帧") || text.contains("张") || text.contains("幅") || text.contains("秒")
                || text.contains("frame") || text.contains("second")
        else {
            return nil
        }
        let n = #"([0-9零一二两三四五六七八九十]+)"#
        let compare =
            text.trimmed.range(
                of: #"^(?:(?:请你?|帮我|麻烦你?)\s*)*(?:比较|对比|对照|(?:please )?(?:compare|contrast)\b|what changed between\b)"#,
                options: .regularExpression) != nil
        var hits = [(Int, Self)]()
        func read(_ pattern: String, as make: (Int) -> Self) {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let range = Range(match.range(at: 1), in: text),
                    let value = number(String(text[range])), value > 0, value <= 1_000_000
                else {
                    hits.append((match.range.location, .ambiguous))
                    continue
                }
                hits.append((match.range.location, make(value)))
            }
        }
        if ["回看", "共享", "发出", "发过", "发送", "传过", "传的"].contains(where: text.contains) {
            read(#"第\s*"# + n + #"\s*帧"#, as: Self.sent)
            // A request to send a photo is not permission to look up
            // a historical screenshot. The less specific classifier
            // requires an explicit look-back or a shared-view comparison.
            if text.contains("回看") || (compare && (text.contains("共享") || text.contains("发过"))) {
                read(#"第\s*"# + n + #"\s*[张幅](?:画面|屏幕截图|截图|图像|图片)"#, as: Self.sent)
            }
        }
        read(#"\b(?:shared|sent|streamed)\s+frame\s*#?\s*([0-9]+)\b"#, as: Self.sent)
        read(
            #"(?<![.点0-9零一二两三四五六七八九十])"# + n + #"\s*秒(?:钟)?前(?:的|那张|那一张|的那张|那幅|的那幅|的那个)?(?:画面|屏幕|窗口|共享画面|图像|截图|海报)"#,
            as: Self.seconds)
        read(#"(?:开口|开始说话|开始讲话)前\s*"# + n + #"\s*秒"#, as: Self.seconds)
        read(
            #"\b(?:screen|picture|window|shared view|image)\s+(?:from\s+)?(?<!\.)"# + n + #"\s+seconds?\s+ago\b"#,
            as: Self.seconds)
        if compare, !hits.isEmpty || text.contains("shared frames") {
            // In a paired phrase the first time can share the final noun.
            read(
                #"(?<![.点0-9零一二两三四五六七八九十])"# + n
                    + #"\s*秒(?:钟)?前(?=\s*(?:与|和|跟|、|到)\s*[0-9零一二两三四五六七八九十]+\s*秒)"#, as: Self.seconds)
            if text.contains("shared frames") {
                // Parse the entire compact pair. A comma list, third
                // number, range or fraction must not silently select two.
                let prefix = #"\bshared frames\s*#?\s*([0-9]+)\b"#
                let pair = #"\bshared frames\s*#?\s*[0-9]+\s*(?:and|to|vs\.?)\s*#?\s*([0-9]+)\b"#
                let extra = #"(?:[./][0-9]|\s*(?:,|and|to|or|vs\.?|-)\s*(?:and\s*)?#?\s*[0-9])"#
                guard text.range(of: pair, options: .regularExpression) != nil,
                    text.range(of: pair + extra, options: .regularExpression) == nil
                else { return .ambiguous }
                read(prefix, as: Self.sent)
                read(pair, as: Self.sent)
            }
        }
        let points = hits.sorted { $0.0 < $1.0 }.map(\.1)
        guard let first = points.first else { return nil }
        if points.count == 1 { return first }
        guard compare, points.count == 2, !points.contains(.ambiguous), first != points[1] else { return .ambiguous }
        return .comparison(first, points[1])
    }

    // Use just one marked and one contemporaneous frame. Reject
    // conflicting references even when the sentence also requests an
    // edit. An expired or absent bookmark must not turn into a live task.
    private static func markedComparison(_ text: String) -> Self? {
        let clean = text.trimmed
        let command = clean.folded.trimmingCharacters(in: CharacterSet(charactersIn: "？?。.！!"))
        if ["跟现在比有什么变化", "和现在比有什么变化", "跟现在相比有什么变化"].contains(command) {
            return .comparison(.marked, .atRequest)
        }
        guard
            clean.range(
                of:
                    #"^(?:(?:请你?|帮我|麻烦你?)\s*)*(?:比较|对比|对照|跟|和|与|刚才|现在|(?:please )?(?:compare|contrast)\b|what changed)"#,
                options: .regularExpression) != nil,
            clean.range(
                of: #"(?:标记|记住)(?:过)?的(?:共享)?画面|(?:marked|bookmarked) (?:view|frame|screen)\b"#,
                options: .regularExpression) != nil
        else { return nil }
        let tokens =
            #"(?:标记|记住)(?:过)?的(?:共享)?画面|(?:marked|bookmarked) (?:view|frame|screen)\b|现在|当前|\bnow\b|\bcurrent (?:view|frame|screen)\b"#
        guard let regex = try? NSRegularExpression(pattern: tokens),
            clean.range(
                of: #"(?:第\s*[0-9零一二两三四五六七八九十]+|\d+\s*(?:秒|seconds?)|秒前|frames?\s*#?\s*\d+)"#,
                options: .regularExpression) == nil
        else { return .ambiguous }
        let matches = regex.matches(in: clean, range: NSRange(clean.startIndex..., in: clean))
        let points: [Self] = matches.compactMap { item in
            guard let range = Range(item.range, in: clean) else { return nil }
            let word = clean[range]
            return word.contains("标记") || word.contains("记住") || word.contains("marked") ? .marked : .atRequest
        }
        guard points.count == 2, points[0] != points[1] else { return .ambiguous }
        return .comparison(points[0], points[1])
    }

    /// A reference prefix by itself only asks to inspect a picture.
    /// Dropping that prefix when classifying a question preserves a
    /// read-only request such as "describe the selected view".
    static func requestBody(_ goal: String) -> String? {
        guard parse(goal) != nil else { return nil }
        guard
            let range = goal.range(
                of:
                    #"^(?:请)?回看(?:共享的)?(?:第\s*[0-9０-９零一二两三四五六七八九十]+\s*(?:帧|[张幅](?:画面|屏幕截图|截图|图像|图片))|[0-9０-９零一二两三四五六七八九十]+\s*秒前的画面)(?:\s*[,，。！!]?\s*)"#,
                options: .regularExpression)
        else { return nil }
        return String(goal[range.upperBound...]).trimmed
    }

    var hint: String {
        switch self {
        case .sent(let n): return "共享的第 \(n) 帧"
        case .seconds(let n): return "\(n) 秒前最近发出的画面"
        case .marked: return "先前标记的共享画面"
        case .atRequest: return "提出本次问题时已发出的最近一张画面"
        case .comparison(let a, let b): return a.hint + "与" + b.hint
        case .ambiguous: return "请指定一张画面，或用「比较」指定两个不同的时间点。"
        }
    }
}
