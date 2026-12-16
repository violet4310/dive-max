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
        if action.op == .type {
            if action.value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
                return .deny("文本不能包含控制字符，请将回车等操作拆成独立步骤")
            }
            if let field = action.replacing {
                guard !viaModel, !field.trimmed.isEmpty, !field.hasPrefix("#"), target?.kind == .field, field == label
                else {
                    return .deny("请给出完整、唯一的输入框名称")
                }
                return .ask("整段替换「" + field.brief(24) + "」的原有文字")
            }
            guard target?.kind == .field, target?.focused == true else { return .deny("请先聚焦一个普通文本框") }
        }
        if target?.kind == .vision && target?.state == "需核对" { return .deny("文字识别把握不足，请手动点击高亮位置") }
        if viaModel { return .ask("模型提出的桌面操作") }
        if target?.kind == .vision { return .ask("目标由屏幕文字识别定位，请核对高亮区域") }
        if action.op == .type { return .ask("将文本写入「\(label.brief())」") }
        if action.op == .key && ["return", "space", "backspace", "cmd+z", "cmd+r"].contains(action.value) {
            return .ask("按键可能提交或修改当前内容")
        }
        let risky = [
            "发送", "发布", "提交", "分享", "购买", "付款", "结算", "支付", "移到废纸篓", "删除", "清空", "授权", "允许", "同意", "确认", "确定", "安装",
            "上传", "下载", "覆盖", "保存", "退出", "订阅", "运行", "执行", "转账", "send", "pay", "buy", "submit", "delete", "trash",
            "allow", "accept", "post", "publish", "purchase", "share", "install", "download", "upload", "save",
            "confirm", "ok", "run", "execute",
        ]
        if action.op == .click && (risky.contains(where: { label.folded.contains($0) }) || label.isEmpty) {
            return .ask("此点击可能产生外部影响")
        }
        return .allow
    }
}

enum ModelIntent {
    static func classify(_ goal: String) -> Op {
        let s = goal.folded
        if [
            "位置", "哪里", "哪儿", "在哪", "找找", "找到", "找一下", "标出", "指出", "指给", "圈出", "高亮", "where", "highlight", "showme",
            "locate",
        ].contains(where: { s.contains($0) }) {
            return .mark
        }
        if ["什么", "怎么", "如何", "为什么", "哪个", "哪些", "是否", "几", "多少", "哪一个", "吗", "么", "what", "how", "which", "?", "？"]
            .contains(where: { s.contains($0) })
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
        ["不要", "不用", "别", "取消", "禁止", "donot", "don't", "dont", "never", "cancel", "stop"].contains(
            where: goal.folded.contains)
    }
    /// Restrict short, single-option requests to one visible button. Never
    /// infer a multi-step instruction, text edit or read-only task from it.
    static func singleChoice(_ goal: String) -> Bool {
        guard goal.count <= 180, classify(goal) == .click, !negative(goal),
            !requestsLabel(goal), !requestsSpot(goal), !Policy.sensitive(goal)
        else { return false }
        let s = goal.folded
        let compound = [
            "然后", "再点", "接着", "并", "同时", "分别", "多选", "选中所", "都选", "选中所有", "全选", "两个", "多个",
            "输入", "改为「", "写入", "填写", "提交", "发送", "删除", "付款", "打开", "启动", "保存", "下载", "滚动",
            "等待", ";", "；", "then", "andclick", "andselect", "andopen", "both", "multiple", "selectall",
        ]
        guard !compound.contains(where: s.contains), !goal.contains("\n") else { return false }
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
