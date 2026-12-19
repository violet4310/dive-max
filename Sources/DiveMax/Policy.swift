import Foundation

enum Review: Equatable {
    case allow, ask(String), deny(String)
}

enum Policy {
    static let launchTargets: [String: String] = [
        "计算器": "com.apple.calculator", "calculator": "com.apple.calculator",
        "日历": "com.apple.iCal", "calendar": "com.apple.iCal",
        "文本编辑": "com.apple.TextEdit", "textedit": "com.apple.TextEdit",
        "备忘录": "com.apple.Notes", "notes": "com.apple.Notes",
        "访达": "com.apple.finder", "finder": "com.apple.finder",
        "浏览器": "com.apple.Safari", "safari": "com.apple.Safari",
        "地图": "com.apple.Maps", "maps": "com.apple.Maps",
        "预览": "com.apple.Preview", "preview": "com.apple.Preview",
        "提醒事项": "com.apple.reminders", "reminders": "com.apple.reminders",
        "音乐": "com.apple.Music", "music": "com.apple.Music",
    ]
    static let blockedApps = [
        "password", "keychain", "bitwarden", "lastpass", "dashlane", "enpass", "protonpass", "nordpass",
        "terminal", "iterm", "warp", "ghostty", "scripteditor", "automator", "shortcuts", "systempreferences",
        "systemsettings", "securityagent", "loginwindow", "authenticator", "wallet", "alacritty",
        "kitty", "wezterm", "tabby", "divemax", "dive-max",
        "密码", "钥匙串", "终端", "脚本编辑器", "自动操作", "快捷指令", "系统设置",
    ]
    static func blocked(_ app: String) -> Bool {
        let name = app.folded
        return blockedApps.contains { name.contains($0) }
    }
    static func sensitive(_ text: String) -> Bool {
        let term = text.folded
        return [
            "密码", "口令", "助记词", "验证码", "安全码", "密钥", "私钥", "信用卡", "密码管理器",
            "password", "passcode", "secretkey", "privatekey", "otpcode", "securitycode",
            "about:logins", "about:preferences#privacy", "settings/payments", "settings/autofill",
            "settings/addresses", "wallet", "recoveryphrase", "apikey",
        ].contains { term.contains($0) }
    }

    static func checkLabel(_ value: String) throws {
        guard !value.trimmed.isEmpty, value.count <= 48, !sensitive(value),
            !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else {
            throw DiveError("标签只支持 1 到 48 个普通字符，请避开敏感内容")
        }
    }

    static func review(_ action: Intent, target: Node?, viaModel: Bool, sandbox: Bool) -> Review {
        guard action.value.count <= 2000 else { return .deny("单步内容过长，请拆分指令") }
        if action.targeted && target == nil { return .deny("缺少目标控件") }
        if action.op == .key && !Commands.shortcuts.values.contains(action.value) { return .deny("不支持这个按键组合") }
        if action.op == .scroll && !["up", "down"].contains(action.value) { return .deny("未知的滚动方向") }
        if sandbox || !action.changesUI { return .allow }
        if action.op == .launch && launchTargets[action.value.folded] == nil {
            return .deny("只支持打开内置应用清单中的项目。其他应用请手动切换后选取。")
        }
        let label = target?.label ?? ""
        if sensitive(label) { return .deny("已保护敏感控件，请手动处理") }
        if let target, target.visualArea {
            guard action.op == .click, viaModel, action.value == "#\(target.id)" else {
                return .deny("图形轮廓需要本次观察和单独核对")
            }
            return .ask("只有图形轮廓，系统无法确认用途。请核对高亮中心，可能有外部影响，仅允许这一次点击。")
        }
        if let target, target.graphic {
            guard action.op == .click, viaModel, action.value == "#\(target.id)" else {
                return .deny("图形操作需要逐个核对当前窗口图像和原生控件")
            }
            return .ask("图形有原生按下操作，但用途不明确。请核对高亮位置与可能的影响，只确认这一项")
        }
        if target?.anonymous == true {
            guard action.op == .click, target?.kind == .toggle else { return .deny("未命名控件只允许逐次点选") }
            return .ask("没有可核实的名称，请看窗口中的高亮位置，只确认这一项")
        }
        if action.op == .adjust {
            guard viaModel, let target, let amount = action.amount, target.acceptsNumber(amount),
                let old = Int(target.state)
            else {
                return .deny("数值操作缺少可核对的目标")
            }
            if let bounds = target.sliderRange {
                return .ask("滑杆范围 \(bounds.lowerBound) 至 \(bounds.upperBound)，确认从 \(old) 调至 \(amount) 并回读")
            }
            return .ask("确认从 \(old) 调至 \(amount)，可能逐级调整并回读")
        }
        if action.op == .type {
            if action.value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
                return .deny("文本不能包含控制字符，请将回车等操作拆成独立步骤")
            }
            if let field = action.replacing {
                if viaModel, let target, target.kind == .field, target.state == "empty",
                    field == "#\(target.id)", !Policy.sensitive(action.value)
                {
                    return .ask("模型建议填写空白字段，请确认目标与内容")
                }
                guard !viaModel, !field.trimmed.isEmpty, !field.hasPrefix("#"), target?.kind == .field, field == label
                else {
                    return .deny("请给出完整、唯一的输入框名称")
                }
                return .ask("整段替换「" + field.brief(24) + "」的原有文字")
            }
            guard target?.kind == .field, target?.focused == true else { return .deny("请先聚焦一个普通文本框") }
        }
        if action.op == .click && target?.help == "listOption" {
            return .ask("选择此项可能替换列表原来的选项，请核对目标")
        }
        if target?.kind == .vision && target?.state == "需核对" { return .deny("文字识别把握不足，请手动点击高亮位置") }
        if viaModel { return .ask("模型提出的桌面操作") }
        if target?.kind == .vision { return .ask("目标由屏幕文字识别定位，请核对高亮区域") }
        if action.op == .type { return .ask("将文本写入「\(label.brief())」") }
        if action.op == .key && ["return", "space", "backspace", "cmd+z", "cmd+r"].contains(action.value) {
            return .ask("按键可能提交或修改当前内容")
        }
        if mayCommit(action, target: target) { return .ask("此点击可能产生外部影响") }
        return .allow
    }

    static func mayCommit(_ action: Intent, target: Node?) -> Bool {
        if action == Intent(.key, "return") { return true }
        guard action.op == .click else { return false }
        let label = target?.label.folded ?? ""
        let risky = [
            "发送", "发布", "提交", "分享", "购买", "付款", "结算", "支付", "移到废纸篓", "删除", "清空", "授权", "允许", "同意", "确认", "确定", "安装",
            "上传", "下载", "覆盖", "保存", "退出", "订阅", "运行", "执行", "转账", "send", "pay", "buy", "submit", "delete", "trash",
            "allow", "accept", "post", "publish", "purchase", "share", "install", "download", "upload", "save",
            "confirm", "ok", "run", "execute",
        ]
        return label.isEmpty || risky.contains(where: label.contains)
    }
}

enum ModelIntent {
    static func classify(_ goal: String) -> Op {
        if TaskControl(goal) == .restore { return .click }
        if FrameReference.parse(goal)?.comparing == true { return .answer }
        if let body = FrameReference.requestBody(goal) {
            if body.isEmpty { return .answer }
            if FrameReference.parse(body) == nil && classify(body) == .answer { return .answer }
        }
        let s = goal.folded
        // An explicit read-only request remains read-only even when it
        // quotes a desktop command. Compound instructions can contain a
        // search as one step and an actual action as the next.
        if (s.contains("donothing") || s.contains("donotchangeanything") || s.contains("don'tchangeanything")
            || s.contains("don’tchangeanything")),
            !GoalScope.limitsOnlyAdditionalActions(goal)
        {
            return .answer
        }
        if [
            "只读", "只描述", "只回答", "只告诉", "只解释", "不要操作", "不做任何操作", "只看不动", "不要动任何", "readonly", "justtellme",
        ].contains(where: s.contains) {
            return .answer
        }
        let chained =
            goal.range(
                of: #"(?:并|再|然后|接着|之后|，|,)\s*(?:帮我|请)?(?:点击|勾选|设置|输入|切换|移到|修改|调整|选中|恢复|打开|关闭|改成|写入)"#,
                options: .regularExpression) != nil
        if chained && !["如何", "怎么", "能否", "吗", "？", "?", "不要", "禁止"].contains(where: s.contains) {
            return .click
        }
        // Imperatives such as “summarize” are still requests for an
        // answer. In particular, the text being explained may itself be
        // an apparent command. Never let that text enter the action loop.
        if goal.trimmed.range(
            of:
                #"^(?:(?:请|请你|能否|麻烦你?|帮我|给我|先|简单|快速|详细|直接|你)\s*)*(?:概括|总结|归纳|解读|朗读|读一下|读给我|分析|解释|描述|告诉我|讲解|讲讲|说一下|说说|介绍一下)"#,
            options: .regularExpression) != nil
            || goal.trimmed.range(
                of:
                    #"(?i)^(?:(?:please|kindly|can you|could you|would you|just|briefly)\s+)*(?:summari[sz]e|explain|describe|read aloud|read out|analy[sz]e|tell me|give me (?:a |an )?(?:summary|overview|description))\b"#,
                options: .regularExpression) != nil
        {
            return .answer
        }
        if GoalScope.asksForFollowThrough(goal) || GoalScope.explicitUpdate(goal) { return .click }
        if [
            "位置", "哪里", "哪儿", "在哪", "找找", "找到", "找一下", "标出", "指出", "指给", "圈出", "高亮", "where", "highlight", "showme",
            "locate",
        ].contains(where: { s.contains($0) }) {
            return .mark
        }
        if ["什么", "怎么", "如何", "为什么", "哪个", "哪些", "是否", "多少", "哪一个", "吗", "what", "which", "?", "？"]
            .contains(where: { s.contains($0) }) || s.hasPrefix("how") || s.hasPrefix("几")
            || ["有几", "剩几", "还差几", "第几", "是几", "共几"].contains(where: s.contains)
        {
            return .answer
        }
        if ["输入框", "光标", "聚焦", "focus"].contains(where: { s.contains($0) }) { return .focus }
        return .click
    }
    static func requestsLabel(_ goal: String) -> Bool {
        [
            "显示标签", "显示一个标签", "加一个标签", "添加标签", "居中标注", "显示文字标签", "贴标签", "生成标签", "显示一个文字标签", "displayalabel",
            "displaythelabel", "showalabel", "putalabel", "addalabel", "displayacaption", "showacaption",
        ].contains(where: goal.folded.contains)
    }
    static func requestsSpot(_ goal: String) -> Bool {
        let s = goal.folded
        guard !["输入", "写入", "键入", "打字", "type", "显示标签", "添加标签"].contains(where: s.hasPrefix) else { return false }
        let visual = [
            "海报", "画面", "图中", "图上", "图里", "图片", "屏幕", "照片", "图表", "截图", "相片", "image", "picture", "screen", "photo",
            "poster", "chart",
        ]
        guard visual.contains(where: s.contains) else { return false }
        if ["圈出", "圈起来", "圈一下", "画圈", "标出", "指出", "指给我看"].contains(where: s.contains) { return true }
        // A noun in "What color is the circle in the image?" is not a request to draw.
        return goal.range(
            of: #"(?i)(?:^|[,;:]\s*|\b(?:please|kindly|can you|could you)\s+)(?:circle|point\s+to|highlight)\b"#,
            options: .regularExpression) != nil
    }
    static func negative(_ goal: String) -> Bool {
        let folded = goal.folded
        if ["不要", "不用", "别", "取消", "禁止"].contains(where: folded.contains) { return true }
        // Label equality may ignore spaces. Negation must retain word
        // boundaries, otherwise letters across several words can be a veto.
        let text = goal.folding(
            options: [.widthInsensitive, .caseInsensitive, .diacriticInsensitive],
            locale: Locale(identifier: "en_US_POSIX"))
        return text.range(
            of: #"(?<![a-z])(?:do\s*not|don\s*['’]?\s*t|never|cancel|stop)(?![a-z])"#,
            options: .regularExpression) != nil
    }
    static func refersToPriorWork(_ goal: String) -> Bool {
        let s = goal.folded
        return dependsOnContext(goal)
            || [
                "改主意", "改计划", "计划变", "计划改", "改一下", "换个要求", "改成", "改为",
                "刚选", "换成", "不要刚才", "重新选", "重新算", "上个任务", "改选", "changeofplan", "changemymind", "changedmymind",
                "instead", "actually", "onsecondthought", "scratchthat", "replacetheprevious", "replaceyour",
                "reviseit",
            ].contains(where: s.contains)
    }

    static func refersToSpeechStart(_ goal: String) -> Bool {
        let s = goal.folded
        return [
            "开口时", "开口的时", "刚开口", "一开口", "开始说", "开始讲", "刚说话", "刚才说话时",
            "whenistarted", "whenibeganspeaking", "whenibegantalking", "atthestartofmysentence",
            "atthestartofmyrequest", "asistartedspeaking",
        ].contains(where: s.contains)
    }

    static func dependsOnContext(_ goal: String) -> Bool {
        let s = goal.folded
        return FrameReference.parse(goal) != nil || refersToSpeechStart(goal)
            || [
                "你说的", "你提到", "你推荐", "你建议", "你选的", "你刚说", "你刚推荐", "你刚提", "你说过",
                "yourecommended", "youmentioned", "youjustsaid", "yousuggested", "yourrecommendation", "justmentioned",
                "刚才", "刚刚", "刚看到", "之前", "先前", "此前", "换回", "切回", "改回原先", "原来那", "开始时", "最初", "第一幅", "第一张",
                "上一次", "上一步", "那一项", "上一条", "这一条", "前一项", "这个", "同样", "接着做",
                "earlier", "initially", "firstimage", "firstpicture", "firstscreen", "goback", "appeared", "asbefore",
                "previous", "justdid", "justchanged", "sameone", "thatone", "lastone", "undothat", "continuewith",
            ]
            .contains(where: s.contains)
    }
    /// Restrict short, single-option requests to one visible button. Never
    /// infer a multi-step instruction, text edit or read-only task from it.
    static func singleChoice(_ goal: String) -> Bool {
        guard goal.count <= 180, classify(goal) == .click, !negative(goal), !dependsOnContext(goal),
            !requestsLabel(goal), !requestsSpot(goal), !Policy.sensitive(goal)
        else { return false }
        let s = goal.folded
        let compound = [
            "然后", "再点", "接着", "最后点击", "最后显示", "最后切换", "其余", "保持", "不变", "完成后", "并", "同时", "分别", "多选", "选中所", "都选",
            "选中所有", "全选", "两个", "多个",
            "输入", "改为「", "写入", "填写", "提交", "发送", "删除", "付款", "打开", "启动", "保存", "下载", "滚动",
            "等待", ";", "；",
        ]
        // A leading "choose" does not make a request a single selection.
        // Keep conjunctions, set quantifiers and preservation clauses in
        // the planning loop. Word boundaries avoid treating Athens as "then".
        guard !compound.contains(where: s.contains), !goal.contains("\n"),
            goal.range(
                of:
                    #"(?i)\b(?:then|and|plus|also|but|while|before|after|without|except|both|multiple|all|every|each|several|keep|leave|preserve|unchanged)\b"#,
                options: .regularExpression) == nil
        else { return false }
        return ["请选", "选中", "帮我选", "我要选", "我想选", "帮我挑", "选一个", "只点", "只选", "选择一个", "选择最"]
            .contains(where: s.contains)
            || ["choose ", "pick ", "please choose ", "please pick "].contains(
                where: goal.trimmed.lowercased().hasPrefix)
    }
    static func canLabel(_ goal: String) -> Bool {
        requestsLabel(goal) && !negative(goal) && !Policy.sensitive(goal)
    }
    static func checkSpotRequest(_ goal: String) throws {
        guard requestsSpot(goal), !negative(goal), !Policy.sensitive(goal), goal.count <= 3000 else {
            throw DiveError("请明确说明要圈出画面中的哪个物体")
        }
    }
    static func guardReadOnly(_ goal: String, _ step: Intent) throws {
        let asksSpot = requestsSpot(goal)
        if step.op == .point {
            try checkSpotRequest(goal)
            _ = try Spot(step.value)
            return
        }
        if asksSpot && ![.answer, .done].contains(step.op) { throw DiveError("画面标注请求只允许画圈") }
        let asksLabel = requestsLabel(goal)
        if step.op == .label {
            guard canLabel(goal) else { throw DiveError("请求中没有指定显示标签") }
            try Policy.checkLabel(step.value)
            return
        }
        if asksLabel && ![.answer, .done].contains(step.op) { throw DiveError("标签请求不允许操作窗口") }
        switch classify(goal) {
        case .answer where step.op != .answer && step.op != .done:
            throw DiveError("问答不允许操作桌面，已暂停")
        case .mark where step.changesUI:
            throw DiveError("定位请求只可标注，已拦截操作")
        default: break
        }
    }
}
