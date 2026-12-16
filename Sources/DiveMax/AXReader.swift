import AppKit
import ApplicationServices

struct AXPage: @unchecked Sendable {
    let pid: pid_t
    let window: AXUIElement
    let bounds: CGRect
    let focused: AXUIElement?
    var elements: [Int: AXUIElement] = [:]
    var nodes = [Node]()
    var privateFields = false
    var truncated = false
    var scope: String { "\(pid):\(CFHash(window)):\(NSStringFromRect(bounds))" }
}

enum AXReader {
    static func get(_ item: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(item, key as CFString, &value) == .success else { return nil }
        return value
    }
    // One interprocess round trip per attribute group. Never include AXValue
    // in a generic batch. Text fields can contain arbitrary private data.
    private static func attributes(_ item: AXUIElement, _ keys: [String]) -> [String: AnyObject] {
        var output: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(item, keys as CFArray, [], &output) == .success,
            let values = output as? [AnyObject], values.count == keys.count
        else {
            // Some older accessibility providers only implement single reads.
            return Dictionary(
                uniqueKeysWithValues: keys.compactMap { key in
                    get(item, key).map { (key, $0) }
                })
        }
        var result: [String: AnyObject] = [:]
        for (key, value) in zip(keys, values) {
            if value is NSNull { continue }
            if CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetType(value as! AXValue) == .axError { continue }
            result[key] = value
        }
        return result
    }
    static func child(_ item: AXUIElement, _ key: String) -> AXUIElement? {
        guard let ref = get(item, key), CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return (ref as! AXUIElement)
    }
    static func text(_ item: AXUIElement, _ key: String) -> String {
        (get(item, key) as? String)?.trimmed ?? ""
    }
    static func bounds(_ item: AXUIElement) -> CGRect? {
        rect(attributes(item, [kAXPositionAttribute, kAXSizeAttribute]))
    }
    private static func rect(_ values: [String: AnyObject]) -> CGRect? {
        guard let p = values[kAXPositionAttribute], CFGetTypeID(p) == AXValueGetTypeID(),
            let s = values[kAXSizeAttribute], CFGetTypeID(s) == AXValueGetTypeID()
        else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &point),
            AXValueGetValue(s as! AXValue, .cgSize, &size), point.x.isFinite, point.y.isFinite,
            size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite
        else { return nil }
        return CGRect(origin: point, size: size)
    }

    static func selectedRange(_ item: AXUIElement) -> NSRange? {
        guard let selection = get(item, kAXSelectedTextRangeAttribute),
            CFGetTypeID(selection) == AXValueGetTypeID()
        else { return nil }
        var range = CFRange()
        guard AXValueGetValue(selection as! AXValue, .cfRange, &range), range.location >= 0, range.length >= 0 else {
            return nil
        }
        return NSRange(location: range.location, length: range.length)
    }

    static func selectAll(_ item: AXUIElement) -> Bool {
        guard fields.contains(text(item, kAXRoleAttribute)), !secure(item),
            let length = get(item, kAXNumberOfCharactersAttribute) as? Int, length >= 0
        else { return false }
        var range = CFRange(location: 0, length: length)
        guard let value = AXValueCreate(.cfRange, &range) else { return false }
        return AXUIElementSetAttributeValue(item, kAXSelectedTextRangeAttribute as CFString, value) == .success
    }

    static func secure(_ item: AXUIElement) -> Bool {
        text(item, kAXRoleAttribute) == "AXSecureTextField" || text(item, kAXSubroleAttribute) == "AXSecureTextField"
            || (get(item, "AXProtectedContent") as? Bool == true)
    }

    private static func singleWindow(_ app: AXUIElement) -> AXUIElement? {
        guard let windows = get(app, kAXWindowsAttribute) as? [AXUIElement], windows.count == 1 else { return nil }
        return windows.first
    }

    static func root(_ pid: pid_t) throws -> AXPage {
        guard AXIsProcessTrusted() else { throw DiveError("请在设置中授权辅助功能后重试") }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.18)
        guard
            let window = child(app, kAXFocusedWindowAttribute) ?? child(app, kAXMainWindowAttribute)
                ?? singleWindow(app),
            let frame = bounds(window)
        else { throw DiveError("目标没有可访问的前台窗口。请先打开一个窗口。") }
        let focus = child(app, kAXFocusedUIElementAttribute)
        if let focus, secure(focus) { throw DiveError("焦点位于受保护的输入框，已暂停") }
        let address = text(window, kAXDocumentAttribute)
        if Policy.sensitive(address) || Policy.sensitive(text(window, kAXTitleAttribute)) {
            throw DiveError("此窗口可能含有敏感信息，已暂停")
        }
        return AXPage(pid: pid, window: window, bounds: frame, focused: focus)
    }

    static let controls = [
        "AXButton", "AXMenuButton", "AXMenuItem", "AXPopUpButton", "AXLink", "AXTab", "AXCell", "AXDisclosureTriangle",
        "AXRow",
    ]
    static let toggles = ["AXCheckBox", "AXRadioButton", "AXSwitch"]
    static let fields = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    // Mixed and unsupported states cannot be used as evidence for "off".
    static func toggleState(_ value: NSNumber?) -> String {
        switch value?.doubleValue {
        case 0: return "off"
        case 1: return "on"
        default: return ""
        }
    }

    static func node(_ item: AXUIElement, id: Int, page: AXPage) -> Node? {
        node(item, role: text(item, kAXRoleAttribute), id: id, page: page)
    }

    private static func node(_ item: AXUIElement, role: String, id: Int, page: AXPage) -> Node? {
        let kind: Node.Kind
        if fields.contains(role) {
            kind = .field
        } else if controls.contains(role) {
            kind = .button
        } else if toggles.contains(role) {
            kind = .toggle
        } else if role == "AXStaticText" {
            kind = .label
        } else {
            return nil
        }
        let attrs = attributes(
            item,
            [
                kAXPositionAttribute, kAXSizeAttribute, kAXEnabledAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
            ])
        guard let frame = rect(attrs), page.bounds.contains(CGPoint(x: frame.midX, y: frame.midY)),
            (attrs[kAXEnabledAttribute] as? Bool) != false
        else { return nil }
        let focused = page.focused.map { CFEqual($0, item) } ?? false
        var label = (attrs[kAXTitleAttribute] as? String)?.trimmed ?? ""
        if label.isEmpty { label = (attrs[kAXDescriptionAttribute] as? String)?.trimmed ?? "" }
        if label.isEmpty && kind == .field { label = text(item, kAXPlaceholderValueAttribute) }
        if label.isEmpty && kind == .field { label = role == "AXTextArea" ? "正文" : "输入框" }
        if label.isEmpty && kind == .label { label = text(item, kAXValueAttribute) }
        if label.isEmpty && kind == .button {
            let children = get(item, kAXChildrenAttribute) as? [AXUIElement] ?? []
            if let title = children.first(where: { text($0, kAXRoleAttribute) == "AXStaticText" }) {
                label = text(title, kAXValueAttribute)
            }
        }
        guard !label.isEmpty, !Policy.sensitive(label) else { return nil }
        var state = ""
        if kind == .toggle { state = toggleState(get(item, kAXValueAttribute) as? NSNumber) }
        return Node(id: id, label: label.brief(120), kind: kind, frame: frame, focused: focused, state: state)
    }

    static func scan(_ pid: pid_t) throws -> AXPage {
        let timer = Stopwatch()
        var page = try root(pid)
        var seen = Set<AXUIElement>()
        var queue = [page.window]
        if let focus = page.focused, fields.contains(text(focus, kAXRoleAttribute)) {
            queue.append(focus)
        }
        var pendingLabels = [(Node, AXUIElement)]()
        var index = 0
        func append(_ entry: Node, _ item: AXUIElement) {
            let id = page.nodes.count + 1
            page.nodes.append(
                Node(
                    id: id, label: entry.label, kind: entry.kind, frame: entry.frame, focused: entry.focused,
                    state: entry.state))
            page.elements[id] = item
        }
        while index < queue.count {
            try Task.checkCancellation()
            if index >= 600 || page.nodes.count >= 95 || timer.ms > 650 {
                page.truncated = true
                break
            }
            let item = queue[index]
            index += 1
            guard seen.insert(item).inserted else { continue }
            let role = text(item, kAXRoleAttribute)
            if role == "AXSecureTextField" || (fields.contains(role) && secure(item)) {
                page.privateFields = true
                continue
            }
            if role == "AXWebArea", let url = get(item, kAXURLAttribute) as? URL, Policy.sensitive(url.absoluteString) {
                throw DiveError("受保护的浏览器页面，已停止")
            }
            if let node = node(item, role: role, id: 0, page: page) {
                if node.kind == .label { pendingLabels.append((node, item)) } else { append(node, item) }
            }
            if ["AXStaticText", "AXButton", "AXTextArea", "AXTextField", "AXImage"].contains(role) { continue }
            var items: CFArray?
            if AXUIElementCopyAttributeValues(item, kAXChildrenAttribute as CFString, 0, 120, &items) == .success,
                let children = items as? [AXUIElement]
            {
                queue.append(contentsOf: children.prefix(max(0, 620 - queue.count)))
                if children.count >= 120 { page.truncated = true }
            }
        }
        for (node, item) in pendingLabels where page.nodes.count < 100 {
            let duplicate = page.nodes.contains { $0.overlapsLabel(of: node) }
            if !duplicate { append(node, item) }
        }
        return page
    }
}
