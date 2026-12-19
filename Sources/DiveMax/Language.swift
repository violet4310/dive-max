import Foundation

/// The grammar consumes a whole utterance or declines it. Never run an accepted
/// prefix when a later part could be a correction or a qualification.
enum Commands {
    static let maxSteps = 16
    static let shortcuts: [String: String] = [
        "回车": "return", "回车键": "return", "enter": "return", "return": "return",
        "换行": "return", "tab": "tab", "制表键": "tab", "下一个输入框": "tab",
        "esc": "escape", "escape": "escape", "退出键": "escape", "空格": "space", "空格键": "space", "space": "space",
        "全选": "cmd+a", "复制": "cmd+c", "撤销": "cmd+z", "查找": "cmd+f", "刷新": "cmd+r",
        "新建标签页": "cmd+t", "新建文稿": "cmd+n", "地址栏": "cmd+l",
        "上": "up", "下": "down", "左": "left", "右": "right", "退格": "backspace", "退格键": "backspace",
    ]
    static let stopWords: Set<String> = ["停", "停止", "停下", "取消", "暂停", "停一下", "别动", "stop", "cancel"]
    static func stop(_ text: String) -> Bool {
        stopWords.contains(text.folded.trimmingCharacters(in: .punctuationCharacters))
    }

    enum Part: Equatable {
        case action(Intent)
        case choose(String)
    }

    // Mixed commands use the language model only for unresolved clauses. Each
    // clause is grounded in the window observed immediately before that step.
    static func agenda(_ text: String, semantic: Bool, namedEdits: Bool = false) -> [Part]? {
        guard text.count <= 3000, let phrases = parts(text), phrases.count <= maxSteps else { return nil }
        var steps = [Part]()
        var count = 0
        for phrase in phrases {
            let term = phrase.trimmed
            guard !term.isEmpty, !stop(term) else { return nil }
            if let actions = parse(term),
                !(semantic && actions.first?.op == .launch && Policy.launchTargets[actions[0].value.folded] == nil)
            {
                count += actions.count
                if namedEdits, actions.count == 3, actions[0].op == .focus, actions[1] == Intent(.key, "cmd+a"),
                    actions[2].op == .type, !actions[0].value.hasPrefix("#")
                {
                    steps.append(.action(Intent(.type, actions[2].value, replacing: actions[0].value)))
                } else {
                    steps += actions.map(Part.action)
                }
            } else if semantic {
                count += 1
                steps.append(.choose(term))
            } else {
                return nil
            }
        }
        return steps.isEmpty || count > maxSteps ? nil : steps
    }

    /// Keep the zero-network path for literal commands. A sentence that
    /// happens to contain a replacement verb can instead be a request about
    /// a property, or contain an important qualification after a comma.
    static func cloudAgenda(_ text: String, namedEdits: Bool = false) -> [Part]? {
        guard let list = agenda(text, semantic: false, namedEdits: namedEdits),
            let phrases = parts(text)
        else { return nil }
        for phrase in phrases {
            let body = phrase.trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "。！!")).trimmed
            guard let steps = parse(body) else { return nil }
            let quoted = ["」", "”", "\"", "』"].contains { body.hasSuffix($0) }
            if steps.count == 3 && steps[1] == Intent(.key, "cmd+a") && !quoted { return nil }
            // A quoted last word does not quote a whole instruction.
            if quoted, let last = steps.last,
                body.hasSuffix("「" + last.value + "」")
                    || body.hasSuffix("“" + last.value + "”") || body.hasSuffix("\"" + last.value + "\"")
                    || body.hasSuffix("『" + last.value + "』")
            {
                continue
            }
            if body.range(
                of:
                    #"(?i)[.;:]\s*(?:then\s+)?(?:please\s+)?(?:press|click|select|enter|submit|type|move|check|open|fill|save)\b"#,
                options: .regularExpression) != nil
            {
                return nil
            }
            if ModelIntent.dependsOnContext(body) || body.contains(where: { "，,。！？?!、".contains($0) })
                || ModelIntent.classify(body) == .answer
                || [
                    "如果", "保持", "不变", "其余", "最后", "只需", "以外", "除外", "并且", "不要", "不用", "禁止", "分别", "instead", "except",
                    " and ", " without ", " into ", " then ", " in the ", " on the ", " unless ", " if ",
                ]
                .contains(where: body.lowercased().contains)
            {
                return nil
            }
            if let step = steps.first, step.targeted {
                let name = step.value
                // Articles, relative clauses and ordinals often introduce a
                // description, not a literal control title. A fully quoted
                // title was already accepted above, including these words.
                if name.range(
                    of:
                        #"(?i)^(?:(?:on|in|at|to)\s+)?(?:a|an|the|any|all|each|every|both|either|first|last|another|next|previous|some|one\s+of)\s+"#,
                    options: .regularExpression) != nil
                    || name.range(
                        of:
                            #"(?i)\s+(?:whose|which|that|where|with|beside|between|closest|under|above|below|nearest)\s+"#,
                        options: .regularExpression) != nil
                {
                    return nil
                }
                if name.count > 36 || name.contains("的") || name.contains("并") || name.contains("所有")
                    || name.hasPrefix("最") || name.hasPrefix("中") && body.contains("选中")
                {
                    return nil
                }
            }
        }
        return list
    }

    static func parse(_ text: String) -> [Intent]? {
        guard !text.isEmpty, text.count <= 3000, let parts = parts(text), parts.count <= maxSteps else { return nil }
        var plan = [Intent]()
        for raw in parts {
            let phrase = raw.trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "。！？!")).trimmed
            guard !phrase.isEmpty, let steps = parseOne(phrase) else { return nil }
            plan += steps
        }
        guard !plan.isEmpty, plan.count <= maxSteps else { return nil }
        return plan
    }

    // Delimiters inside quoted text belong to the text. Keep bare commas inside
    // ordinary dictation unless what follows begins another instruction.
    static func parts(_ text: String) -> [String]? {
        var list: [String] = [], part = "", close: Character?
        let quotes: [Character: Character] = ["「": "」", "“": "”", "\"": "\"", "『": "』"]
        var rest = text[...]
        while let c = rest.first {
            if let end = close {
                if c == end { close = nil }
            } else if let end = quotes[c] {
                close = end
            } else {
                // A revision invalidates the entire literal plan. In particular
                // "…, 不对，改成…" must not be parsed as a field replacement.
                if "，,。；;！!".contains(c), !part.isEmpty {
                    let next = String(rest.dropFirst().prefix(20)).trimmed.lowercased()
                    if ["不对", "说错了", "错了", "我是说", "改选", "换成", "改成", "算了", "actually", "i mean"]
                        .contains(where: next.hasPrefix)
                    {
                        return nil
                    }
                }
                let sep = ["，然后", "，接着", "，再", "然后", "接着", " and then ", " then ", "；", ";", "\n"].first {
                    rest.hasPrefix($0)
                }
                let comma =
                    (c == "," || c == "，" || c == "、") && startsAction(String(rest.dropFirst().prefix(16)).trimmed)
                if let length = sep?.count ?? (comma ? 1 : nil) {
                    guard !part.trimmed.isEmpty else { return nil }
                    list.append(part)
                    part = ""
                    rest = rest.dropFirst(length)
                    continue
                }
            }
            part.append(c)
            rest = rest.dropFirst()
        }
        guard close == nil, !part.trimmed.isEmpty else { return nil }
        list.append(part)
        return list
    }

    static func startsAction(_ s: String) -> Bool {
        [
            "点击", "点一下", "点开", "按下", "输入", "打字", "聚焦", "打开", "标出", "圈出", "显示", "切换", "向下", "向上", "再", "把标题", "全选", "回车",
            "撤销", "按回车", "按空格", "选择", "加上", "隐藏", "关闭", "click ", "type ", "press ",
        ].contains { s.hasPrefix($0) }
    }

    static func unquote(_ s: String) -> String {
        guard s.count >= 2, let a = s.first, let b = s.last else { return s }
        return ["「」", "“”", "\u{22}\u{22}", "『』"].contains("\(a)\(b)") ? String(s.dropFirst().dropLast()) : s
    }
    static func numbered(_ raw: String) -> String {
        let s = raw.folded
        let number = s.trimmingCharacters(in: CharacterSet(charactersIn: "第号个"))
        if number != s || s.hasPrefix("#") {
            if let n = Int(number.trimmingCharacters(in: CharacterSet(charactersIn: "#"))) { return "#\(n)" }
            if let n = ["一", "二", "三", "四", "五", "六", "七", "八", "九", "十"].firstIndex(of: number) { return "#\(n+1)" }
        }
        return raw
    }

    private static func parseOne(_ raw: String) -> [Intent]? {
        var s = raw
        for word in ["麻烦你", "请帮我", "帮我", "请", "先", "再"] where s.hasPrefix(word) {
            s = String(s.dropFirst(word.count)).trimmed
        }
        func after(_ prefixes: [String]) -> String? {
            guard let prefix = prefixes.first(where: { s.lowercased().hasPrefix($0) }) else { return nil }
            let value = unquote(String(s.dropFirst(prefix.count)).trimmed)
            return value.trimmed.isEmpty ? nil : value
        }
        switch s.folded {
        case "显示编号", "显示号码", "标号", "编号", "有什么", "show", "numbers", "shownumbers", "显示控件": return [Intent(.show)]
        case "向上滚动", "上滚", "往上滚", "向上滚", "往上翻", "scrollup": return [Intent(.scroll, "up")]
        case "向下滚动", "下滚", "往下滚", "向下滚", "往下翻", "scrolldown": return [Intent(.scroll, "down")]
        case "等待", "等一下", "wait": return [Intent(.wait)]
        default: break
        }
        if let t = after(["等待出现", "等到", "等待", "wait for "]) {
            let name = t.hasSuffix("出现") ? String(t.dropLast(2)).trimmed : t
            return name.isEmpty ? nil : [Intent(.awaitTarget, unquote(name))]
        }
        // Literal text must be quoted. Leave open-ended visual requests
        // such as "display a label with the current color" to the model.
        for prefix in ["显示标签", "显示文字标签", "居中标注", "label "] where s.lowercased().hasPrefix(prefix) {
            let arg = String(s.dropFirst(prefix.count)).trimmed
            let text = unquote(arg)
            guard !text.trimmed.isEmpty, text != arg else { return nil }
            return [Intent(.label, text)]
        }
        if let t = after(["title "]) { return [Intent(.focus, "标题"), Intent(.key, "cmd+a"), Intent(.type, t)] }
        if !["输入", "写入", "type ", "键入", "点击", "聚焦", "点", "标注", "圈出"].contains(where: s.hasPrefix) {
            for verb in ["改为", "改成", "设为", "替换为"] {
                guard let r = s.range(of: verb), r.lowerBound != s.startIndex else { continue }
                var field = String(s[..<r.lowerBound]).trimmed
                if field.hasPrefix("把") || field.hasPrefix("将") { field = String(field.dropFirst()).trimmed }
                let value = unquote(String(s[r.upperBound...]).trimmed)
                if !field.isEmpty && !value.isEmpty {
                    return [Intent(.focus, unquote(field)), Intent(.key, "cmd+a"), Intent(.type, value)]
                }
            }
            if s.hasPrefix("在"), let r = s.range(of: "输入") {
                var field = String(s[..<r.lowerBound].dropFirst()).trimmed
                if field.hasSuffix("里") || field.hasSuffix("中") { field.removeLast() }
                let value = unquote(String(s[r.upperBound...]).trimmed)
                if !field.trimmed.isEmpty && !value.isEmpty {
                    return [Intent(.focus, unquote(field)), Intent(.type, value)]
                }
            }
        }
        if let t = after(["输入文字", "输入", "键入", "写入", "打字", "type "]) { return [Intent(.type, t)] }
        if ModelIntent.requestsSpot(s) { return nil }
        if let t = after(["圈出来", "标注", "标记", "标出", "圈出", "指给我看", "指出", "高亮", "highlight ", "mark "]) {
            return [Intent(.mark, numbered(t))]
        }
        if let t = after(["聚焦到", "聚焦", "focus "]) { return [Intent(.focus, numbered(t))] }
        if let t = after(["点击一下", "点一下", "点击", "点开", "按一下", "点", "切换到", "选择", "click ", "select "]) {
            return [Intent(.click, numbered(t))]
        }
        if let t = after(["启动", "打开应用", "打开", "open ", "launch "]) { return [Intent(.launch, t)] }
        let key = (after(["按下", "按", "press "]) ?? s).folded.replacingOccurrences(of: "⌘", with: "cmd+")
        if let name = shortcuts[key] { return [Intent(.key, name)] }
        if shortcuts.values.contains(key) { return [Intent(.key, key)] }
        return nil
    }
}

/// This route consumes only a complete, final cloud transcript. Do not
/// promote a prefix, approximate label, numbered reference or OCR guess.
struct SpokenClicks {
    let goal: String
    let scope: String
    let targets: [Node]

    init?(_ final: String, in scene: Scene) {
        guard !scene.truncated, !Policy.sensitive(final),
            !ModelIntent.negative(final), !ModelIntent.requestsLabel(final), !ModelIntent.requestsSpot(final),
            !final.contains("?"), !final.contains("？"),
            let steps = Commands.parse(final), (1...3).contains(steps.count)
        else { return nil }
        var matches = [Node]()
        for step in steps {
            guard step.op == .click, !step.value.hasPrefix("#"), step.value.count <= 40,
                (try? ModelIntent.guardReadOnly(final, step)) != nil,
                let item = try? scene.resolve(step.value, for: .click),
                item.label == step.value, item.kind == .button || item.kind == .toggle,
                !matches.contains(where: { $0.id == item.id })
            else { return nil }
            matches.append(item)
        }
        self.goal = final
        scope = scene.scope
        targets = matches
    }

    var plan: [Commands.Part] { targets.map { .action(Intent(.click, $0.label)) } }

    func validate(_ scene: Scene, from index: Int) throws {
        guard scene.scope == scope, !scene.truncated, targets.indices.contains(index) else {
            throw DiveError("听写期间目标窗口已变化或控件不完整，未继续")
        }
        for target in targets[index...] {
            guard (try? scene.resolve(target.label, for: .click)) == target else {
                throw DiveError("语音目标「" + target.label + "」已变化，未继续")
            }
        }
    }
}
