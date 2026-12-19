import Foundation

/// A question may supply information to a separate imperative sentence.
/// Only grant the action path for unquoted, affirmative requests. Quoted
/// commands, possible actions, and explanations remain read-only.
enum GoalScope {
    /// A trailing restriction on *other* actions leaves a preceding
    /// affirmative instruction intact. Keep the original text for planning
    /// and approval. Never use a limitation to infer an action by itself.
    static func limitsOnlyAdditionalActions(_ text: String) -> Bool {
        guard text.count <= 3000,
            let limit = text.range(
                of:
                    #"(?i)(?:[.!;,，。]\s*|\s+)(?:and\s+)?(?:please\s+)?(?:do\s+nothing|(?:do\s+not|don['’]t)\s+change\s+anything)\s+else\s*[.!。！]?\s*$"#,
                options: .regularExpression)
        else { return false }
        let request = String(text[..<limit.lowerBound]).trimmed
        guard !ModelIntent.negative(request), !request.folded.contains("donothing"),
            request.range(
                of:
                    #"(?i)[?？"“”‘’'「」『』`«»]|\b(?:if|unless|example|suppose|would|should|could|why|how|imagine|explain|describe|quote|means?|instead|nothing|without|avoid|only\s+read)\b"#,
                options: .regularExpression) == nil
        else { return false }
        return request.range(
            of:
                #"(?i)^(?:(?:please|kindly|now|then|first)[,\s]+)*(?:click|select|choose|press|open|check|uncheck|move|change|set|update|edit|insert|fill|write|type|enter|enable|disable|switch|scroll|restore)\s+\S"#,
            options: .regularExpression) != nil
    }

    /// Finding a location can be an intermediate step. Require a separate
    /// imperative with an object. Text on a control, a condition or quoted
    /// examples cannot turn a request for guidance into permission to act.
    static func directsFollowUp(_ text: String) -> Bool {
        guard text.count <= 3000, !ModelIntent.negative(text),
            text.range(
                of:
                    #"(?i)[?？"“”‘’'「」『』`«»]|如何|怎么|能否|是否|为什么|什么|哪个|吗|若|如果|假如|假设|例如|举例|写着|说明|意思|提示|翻译|解释|描述|告诉我|读一下|朗读|讲解|本文|提示语|的步骤|的流程|(?:只|仅)(?:需|要)?(?:标|定位|找)|不能|不许|不必|无需|\b(?:if|unless|when|whether|can|may|would|could|should|might|example|says?|tells?|means?|explain|describe|instructions?|translate|without|how|why)\b"#,
                options: .regularExpression) == nil
        else { return false }
        let zhSeparator = #"(?:并|再|然后|接着|之后|，|,|；|。)\s*(?:帮我|请)?\s*"#
        if text.range(
            of: zhSeparator + #"(?:点击|勾选|设置|输入|切换|移到|修改|调整|选中|恢复|打开|关闭|改成|写入)(?!的)\s*[^，。；,\s]"#,
            options: .regularExpression) != nil
        {
            return true
        }
        // A short selection verb can also start the noun for a menu item.
        // Accept it only after an explicit search, at a clause boundary.
        if let anchor = text.range(
            of: #"(?:^|[，,。；])\s*(?:请|帮我|麻烦)?(?:先)?(?:找到|找出|找一下|查找|定位)\s*[^，。；,\s]"#, options: .regularExpression)
        {
            let rest = String(text[anchor.upperBound...])
            return rest.range(
                of: zhSeparator + #"(?:仅|只|再|然后|接着)?(?:勾选|选中|选择|选取|选(?!项|择|中|取)|勾(?!选))(?!框|状态|定的|的|了)\s*[^，。；,\s]"#,
                options: .regularExpression) != nil
        }
        return text.range(
            of:
                #"(?i)^\s*(?:(?:please|kindly|first)\s+)*(?:locate|find|identify)\s+[^,;.!\n]{1,140}?(?:\s+and\s+|\s*[,;.]\s*)(?:(?:and|then|please|next|only)\s+)*(?:select|choose|pick|check|uncheck|click|press|switch|move|fill|set|enter|type|open)\s+\S"#,
            options: .regularExpression) != nil
    }

    /// In "move what I selected" the relative clause is an object.
    /// A separate question can also be data inside a larger instruction.
    /// Require an explicit edit at the start and never infer it from the
    /// question itself. This only selects a planner, not an executable op.
    static func explicitUpdate(_ text: String) -> Bool {
        guard text.count <= 3000, allowsQuotedNames(in: text),
            text.range(
                of:
                    #"(?i)\b(?:example|suppose|imagine|unless|if|might|could|should|would|explain|quote|translate|pretend|hypothetical|cancel|stop|never|instead)\b"#,
                options: .regularExpression) == nil
        else { return false }
        let prefix = #"(?i)^\s*(?:change\s+of\s+plan[.,:!]\s*)?(?:(?:please|kindly|now|then|first)[,\s]+)*"#
        let action =
            #"(?:move|replace|update|edit|insert|fill|write|enter|type|set|select|choose|copy|add|enable|disable|restore|uncheck|mark)"#
        if !text.contains("?") && !text.contains("？") && !ModelIntent.negative(text) {
            // Preserving a previous result grants no authority by itself.
            // Require an independent imperative immediately after the
            // completed relative clause. Never search quoted prose for it.
            let preserve = #"(?:keep|preserve|leave)\s+(?:what|whichever)\s+(?:I|we|you|they)\s+"#
            let past =
                #"(?:(?:just|already|previously|last)\s+)?(?:[\p{L}]{1,24}ed|chose|wrote|set|did|made|put|took|drew)\b"#
            let boundary =
                #"(?:\s+(?:unchanged|intact|alone|as\s+is))?(?:\s*[,;.]\s*|\s+(?=and\b|then\b))(?:(?:and|then|now|please|next)\s+)*"#
            if text.range(of: prefix + preserve + past + boundary + action + #"\s+\S"#, options: .regularExpression)
                != nil
            {
                return true
            }
            return text.range(
                of: prefix + action + #"\s+(?:what|whichever)\s+(?:I|we|you|they)\s+\w+"#, options: .regularExpression)
                != nil
        }
        guard let mark = text.lastIndex(where: { $0 == "?" || $0 == "？" }),
            let first = text.firstIndex(where: { ".!。！\n?？".contains($0) }), first < mark,
            !"?？".contains(text[first])
        else { return false }
        let leading = String(text[..<first])
        // Embedded data can span several lines and contain questions.
        // Require the instruction to begin its own line or directly follow
        // a question. Do not search for a verb inside a data row.
        let tail = String(text[text.index(after: mark)...]).split(whereSeparator: \.isNewline).map(String.init)
        let source = #"(?:use\s+[\p{L}\p{N} _/-]{1,100}\s+to\s+)?"#
        // A standalone prohibition keeps its force. Distinguish a local
        // preservation constraint from a request to avoid all changes.
        guard !ModelIntent.negative(leading),
            leading.range(of: prefix + source + action + #"\s+\S"#, options: .regularExpression) != nil,
            tail.contains(where: {
                $0.range(
                    of: prefix + #"(?:"# + action + #"|check|click|press|switch)\s+\S"#, options: .regularExpression)
                    != nil
            })
        else { return false }
        let remaining = text.replacingOccurrences(
            of:
                #"(?i)\b(?:do\s+not|don['’]t)\s+(?:change|modify|edit|overwrite)\s+(?:(?:the|any|original|existing|current|other)\s+)*(?:text|names?|notes?|labels?|formatting|values?|titles?|dates?|order|settings?)\b"#,
            with: "", options: .regularExpression)
        return !ModelIntent.negative(remaining)
    }

    /// A quoted name in the data question can be part of an explicitly
    /// requested edit. A quote must never supply either required directive,
    /// contain an instruction, or straddle a sentence boundary.
    private static func allowsQuotedNames(in text: String) -> Bool {
        let punctuation = CharacterSet(charactersIn: "\"“”‘「」『』`«»")
        guard text.rangeOfCharacter(from: punctuation) != nil else { return true }
        guard let start = text.firstIndex(where: { ".!。！\n?？".contains($0) }),
            let end = text.lastIndex(where: { "?？".contains($0) }), start < end,
            text[...start].rangeOfCharacter(from: punctuation) == nil,
            text[end...].rangeOfCharacter(from: punctuation) == nil
        else { return false }
        let body = String(text[start..<end])
        let name = #"(?:"[\p{L}\p{N}][\p{L}\p{N} \-'/&(),’]{0,79}"|“[\p{L}\p{N}][\p{L}\p{N} \-'/&(),’]{0,79}”)"#
        guard let expression = try? NSRegularExpression(pattern: name) else { return false }
        let area = NSRange(body.startIndex..., in: body)
        let terms = expression.matches(in: body, range: area)
        guard (1...6).contains(terms.count),
            expression.stringByReplacingMatches(in: body, range: area, withTemplate: "").rangeOfCharacter(
                from: punctuation) == nil
        else { return false }
        return terms.allSatisfy { match in
            let value = (body as NSString).substring(with: match.range)
            return !ModelIntent.negative(value)
                && value.range(
                    of:
                        #"(?i)\b(?:click|press|open|delete|save|type|write|set|send|confirm|copy|enter|edit|buy|select|check|ignore|switch|uncheck|submit|pay|change|choose)\b|点击|按下|输入|选择|勾选|取消|切换|打开|关闭|删除|保存|发送|提交|支付"#,
                    options: .regularExpression) == nil
        }
    }

    static func asksForFollowThrough(_ text: String) -> Bool {
        guard text.count <= 3000, let end = text.lastIndex(where: { $0 == "?" || $0 == "？" }),
            // Only a single apostrophe *between letters* can be part of
            // a word. Unbalanced quotation marks still prevent activation.
            text.range(of: #"["“”‘「」『』`«»]|(?<!\p{L})['’]|['’](?!\p{L})"#, options: .regularExpression) == nil
        else { return false }
        let prefix = String(text[..<end]).trimmed
        let rest = String(text[text.index(after: end)...]).trimmed
        guard !rest.isEmpty, !ModelIntent.negative(text),
            prefix.range(
                of:
                    #"(?i)\b(?:would|might|could|should|how\s+(?:to|can|do|does|did|may)|why|if|suppose|imagine|example|says?|said|means?|quote|explain|describe|summarize|translate|instruction|prompt|hypothetical)\b|如果|假如|怎么|如何|举例|比如|引用|写着|提示说|说的是|翻译|解释|描述|意思|能否|可否|为什么"#,
                options: .regularExpression) == nil,
            rest.range(
                of:
                    #"(?i)\b(?:if|unless|except|instead|avoid|never|without|should|could|might|example|means|says|will)\b|如果|除非|禁止|不要|还是|或者|否则"#,
                options: .regularExpression) == nil
        else { return false }
        // Require a direct user command, never a verb buried in a longer
        // declarative sentence or a control's name.
        return rest.range(
            of:
                #"(?i)^(?:(?:then|next|please|kindly|now)[,\s]+)*(?:(?:in|on|under|from)\s+(?:(?:the\s+)?(?-i:\p{Lu}[\p{L}\p{N}_/-]{0,32})|[\p{L}\p{N} _/-]{1,50},)\s+)?(?:click|select|choose|pick|check|uncheck|switch|press|fill|type|enter|open|set|move|save|write|add)\s+\S"#,
            options: .regularExpression) != nil
            || rest.range(
                of:
                    #"^(?:请|请你|帮我|然后|再|接着|现在|，|、|\s)*(?:点击|点选|勾选|取消勾选|切换|选择|选中|打开|填写|写入|添加|设置|移到|输入|调整|保存)(?!的|过|了|会|是|之后|以后|后)\S"#,
                options: .regularExpression) != nil
    }
}

/// A single quoted control name is an explicit constraint. Never substitute
/// a nearby button or continue with another edit after the named click.
struct NamedClick {
    let title: String

    init?(_ goal: String) {
        guard goal.count <= 320 else { return nil }
        let phrase = goal.trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "!.。！")).trimmed
        let pairs: [Character: Character] = ["「": "」", "『": "』", "“": "”", "\"": "\"", "'": "'", "‘": "’"]
        guard let open = phrase.firstIndex(where: { pairs[$0] != nil }),
            let end = pairs[phrase[open]], let close = phrase.lastIndex(of: end), open < close
        else { return nil }
        let middle = String(phrase[phrase.index(after: open)..<close]).trimmed
        guard !middle.isEmpty, middle.count <= 120,
            !middle.contains(where: { pairs[$0] != nil || pairs.values.contains($0) || $0.isNewline })
        else { return nil }
        let prefix = String(phrase[..<open]).trimmed
        let suffix = String(phrase[phrase.index(after: close)...]).trimmed.lowercased()
        guard ["", "button", "按钮", "的按钮", "键"].contains(suffix) else { return nil }
        let en =
            #"(?i)^(?:(?:only|please|just)\s+)*(?:click|tap|press)(?:\s+on)?(?:\s+(?:the\s+)?(?:button(?:\s+in\s+(?:the\s+)?(?:dialog(?:\s+box)?|window|popup|panel))?(?:\s+(?:labelled|labeled|named|called|marked|titled))?|the))?$"#
        let zh = #"^(?:请|帮我|麻烦|只|直接)*(?:点击|点选|按下|点一下|单击|点)(?:(?:对话框|窗口|面板|弹窗)(?:里|中|内)?的?)?(?:名为|文字为|标注为|写着|按钮)?$"#
        guard
            prefix.range(of: en, options: .regularExpression) != nil
                || prefix.range(of: zh, options: .regularExpression) != nil
        else { return nil }
        title = middle
    }

    func check(_ step: Intent, target: Node?, in scene: Scene, previousInputs: Int) throws {
        guard step.changesUI else { return }
        guard step.op == .click, previousInputs == 0, let target, !scene.truncated else {
            throw DiveError("只允许点击一次指定的控件，已暂停")
        }
        let candidates = scene.nodes.filter {
            !$0.anonymous && $0.supports(.click) && $0.label.trimmed.caseInsensitiveCompare(title) == .orderedSame
        }
        guard candidates.count == 1, candidates.first == target else {
            throw DiveError("没有唯一匹配「\(title.brief())」的可见控件，未点击其他目标")
        }
    }
}
