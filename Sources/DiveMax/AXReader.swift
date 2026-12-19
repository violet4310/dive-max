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

    static func number(_ item: AXUIElement) -> Int? {
        guard let value = get(item, kAXValueAttribute) as? NSNumber, value.doubleValue.isFinite,
            CFGetTypeID(value) != CFBooleanGetTypeID()
        else { return nil }
        return Int(exactly: value.doubleValue)
    }

    static func sliderLimits(minimum: NSNumber?, maximum: NSNumber?, current: Int) -> ClosedRange<Int>? {
        guard let minimum, let maximum, CFGetTypeID(minimum) != CFBooleanGetTypeID(),
            CFGetTypeID(maximum) != CFBooleanGetTypeID(),
            let lower = Int(exactly: minimum.doubleValue), let upper = Int(exactly: maximum.doubleValue),
            lower >= -1_000_000, upper <= 1_000_000, lower < upper,
            lower <= current && current <= upper
        else { return nil }
        return lower...upper
    }

    private static func sliderLimits(_ item: AXUIElement, current: Int) -> ClosedRange<Int>? {
        sliderLimits(
            minimum: get(item, kAXMinValueAttribute) as? NSNumber,
            maximum: get(item, kAXMaxValueAttribute) as? NSNumber, current: current)
    }

    // Some steppers acknowledge AXValue writes without applying them.
    // Prefer advertised relative actions for bounded changes. Every unit
    // is revalidated and read back before the next is sent.
    static func useUnitSteps(from start: Int, to end: Int) -> Bool {
        (-1_000_000...1_000_000).contains(end) && start != end && (end - 64...end + 64).contains(start)
    }

    static func canAdjust(_ item: AXUIElement, to value: Int, sliderRange: ClosedRange<Int>? = nil) -> Bool {
        var writable = DarwinBoolean(false)
        guard text(item, kAXRoleAttribute) == (sliderRange == nil ? "AXIncrementor" : "AXSlider"),
            AXUIElementIsAttributeSettable(item, kAXValueAttribute as CFString, &writable) == .success,
            writable.boolValue, let current = number(item), current != value,
            (-1_000_000...1_000_000).contains(value)
        else { return false }
        if let sliderRange {
            return sliderLimits(item, current: current) == sliderRange && sliderRange.contains(value)
        }
        let minimum = (get(item, kAXMinValueAttribute) as? NSNumber)?.doubleValue ?? -.infinity
        let maximum = (get(item, kAXMaxValueAttribute) as? NSNumber)?.doubleValue ?? .infinity
        return Double(value) >= minimum && Double(value) <= maximum
    }

    static func node(_ item: AXUIElement, id: Int, page: AXPage) -> Node? {
        node(item, role: text(item, kAXRoleAttribute), id: id, page: page)
    }

    // Some accessibility trees expose an unlabeled switch beside the
    // row's sole text node. Use only an unambiguous native relationship.
    // Re-resolve it at dispatch and verification, never infer from order.
    static func paired(_ field: CGRect, with label: CGRect) -> Bool {
        guard field.width >= 8, field.height >= 8, label.width >= 4, label.height >= 4 else { return false }
        let overlap = min(field.maxY, label.maxY) - max(field.minY, label.minY)
        let distance = max(0, max(label.minX - field.maxX, field.minX - label.maxX))
        return overlap >= min(field.height, label.height) * 0.65
            && abs(field.midY - label.midY) <= max(field.height, label.height) * 0.38 && distance <= 48
    }

    private static func adjacentTitle(_ item: AXUIElement, frame: CGRect) -> String {
        if let linked = child(item, kAXTitleUIElementAttribute),
            text(linked, kAXRoleAttribute) == "AXStaticText"
        {
            return text(linked, kAXValueAttribute).trimmed
        }
        guard let group = child(item, kAXParentAttribute), text(group, kAXRoleAttribute) == "AXGroup",
            let children = get(group, kAXChildrenAttribute) as? [AXUIElement], children.count == 2,
            children.contains(item), let label = children.first(where: { !CFEqual($0, item) }),
            text(label, kAXRoleAttribute) == "AXStaticText",
            let rect = bounds(label), paired(frame, with: rect)
        else { return "" }
        return text(label, kAXValueAttribute).trimmed
    }

    // Expose a semantic relation, never the URL, query or fragment. An id
    // changing after navigation says nothing about which view was selected.
    static func sameLocation(_ link: URL, _ area: URL) -> Bool {
        guard let fragment = link.fragment, !fragment.isEmpty else { return false }
        return area.absoluteString == link.absoluteString
    }

    // A web view can expose its visual selection through accessibility
    // without exposing a native selected flag. Only export the styling cue,
    // not site-specific classes. It does not prove a navigation succeeded.
    static func selectionCue(_ classes: [String]) -> Bool {
        classes.contains { ["is-selected", "selected", "is-current", "current"].contains($0.lowercased()) }
    }

    private static func currentLink(_ item: AXUIElement, url: URL) -> Bool {
        guard let fragment = url.fragment, !fragment.isEmpty else { return false }
        var parent = item
        for _ in 0..<12 {
            guard let group = child(parent, kAXParentAttribute) else { return false }
            if text(group, kAXRoleAttribute) == "AXWebArea" {
                guard let location = get(group, kAXURLAttribute) as? URL else { return false }
                return sameLocation(url, location)
            }
            parent = group
        }
        return false
    }

    private static func pressable(_ item: AXUIElement) -> Bool {
        var list: CFArray?
        return AXUIElementCopyActionNames(item, &list) == .success
            && (list as? [String])?.contains(kAXPressAction) == true
    }

    // Zoomed lists can expose fewer AXVisibleChildren than fully
    // displayed rows. In that case use only an enabled native option
    // fully clipped by its own list, with one unambiguous row rectangle.
    // Never target a coordinate or export the remainder of a scrolled list.
    private static func visibleListChild(_ row: AXUIElement, in list: AXUIElement, frame: CGRect) -> Bool {
        guard let viewport = bounds(list), listItemVisible(frame, in: viewport),
            (get(row, "AXHidden") as? Bool) != true
        else { return false }
        if let shown = get(list, kAXVisibleChildrenAttribute) as? [AXUIElement], shown.contains(row) { return true }
        var array: CFArray?
        guard AXUIElementCopyAttributeValues(list, kAXChildrenAttribute as CFString, 0, 65, &array) == .success,
            let children = array as? [AXUIElement], children.count <= 64, children.contains(row)
        else { return false }
        return children.allSatisfy { other in
            if CFEqual(other, row) { return true }
            guard let area = bounds(other) else { return false }
            return !area.contains(CGPoint(x: frame.midX, y: frame.midY))
        }
    }

    static func listItemVisible(_ area: CGRect, in viewport: CGRect) -> Bool {
        !area.isEmpty && !viewport.isEmpty && viewport.contains(area)
    }

    static func unnamedChoice(_ role: String, frame: CGRect, bounds: CGRect, state: String) -> String? {
        guard frame.width >= 8, frame.height >= 8, bounds.contains(frame),
            ["on", "off"].contains(state)
        else { return nil }
        switch role {
        case "AXRadioButton": return "未命名单选项"
        case "AXCheckBox": return "未命名复选框"
        case "AXSwitch": return "未命名开关"
        default: return nil
        }
    }

    // Some apps expose an actionable vector path or image only as an
    // AXImage or AXGroup. Accept its actual native press action, never a
    // coordinate inferred by a model. Large containers are not targets.
    static func graphicName(_ role: String, frame: CGRect, bounds: CGRect) -> String? {
        guard frame.width >= 8, frame.height >= 8, bounds.contains(frame),
            frame.minY >= bounds.minY + 18, frame.width * frame.height <= bounds.width * bounds.height * 0.4
        else { return nil }
        switch role {
        case "AXImage": return "图形"
        case "AXGroup": return "图形区域"
        case "AXButton": return "图标按钮"
        case "AXPopUpButton": return "下拉菜单"
        default: return nil
        }
    }

    /// A collapsed text run can occupy a thin strip on the edge of a
    /// much larger drawing. Its AXValue may describe something not painted.
    /// Keep the native object, but never expose a placeholder as its name.
    static func collapsed(_ rect: CGRect, in area: CGRect) -> Bool {
        if rect.width <= 1 || rect.height <= 1 { return true }
        return rect.height < 12 && rect.height * 8 < area.height
            && (abs(rect.minY - area.minY) <= 2 || abs(rect.maxY - area.maxY) <= 2)
    }

    private static func leafGraphic(_ item: AXUIElement, role: String, frame: CGRect) -> Bool {
        guard !secure(item), !["AXButton", "AXPopUpButton"].contains(role) || pressable(item) else { return false }
        if let parent = child(item, kAXParentAttribute) {
            let parentRole = text(parent, kAXRoleAttribute)
            if controls.contains(parentRole) || fields.contains(parentRole) || toggles.contains(parentRole) {
                return false
            }
        }
        guard role != "AXImage" else { return true }
        let children = get(item, kAXChildrenAttribute) as? [AXUIElement] ?? []
        // Never promote a parent covering a field or several smaller controls.
        // Do not expose the value of a collapsed, one-point text placeholder.
        return children.count <= 1
            && children.allSatisfy { child in
                guard text(child, kAXRoleAttribute) == "AXStaticText", let rect = bounds(child) else { return false }
                return collapsed(rect, in: frame)
            }
    }

    private static func node(_ item: AXUIElement, role: String, id: Int, page: AXPage) -> Node? {
        var kind: Node.Kind
        let graphic = role == "AXImage" || role == "AXGroup"
        if graphic {
            // Avoid fetching arbitrary group text on the common non-actionable path.
            guard pressable(item) else { return nil }
            kind = .button
        } else if role == "AXIncrementor" || role == "AXSlider" {
            kind = .number
        } else if fields.contains(role) {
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
            ] + (kind == .field ? [kAXNumberOfCharactersAttribute] : [])
                + (kind == .button ? [kAXSelectedAttribute] : [])
                + (role == "AXLink" ? [kAXURLAttribute, "AXDOMClassList"] : []))
        // An accessibility node can outlive the visible control during a
        // page transition. Skip 1-point placeholders instead of proposing a
        // click on a collapsed or visually hidden item.
        guard let frame = rect(attrs), frame.width > 1, frame.height > 1,
            page.bounds.contains(CGPoint(x: frame.midX, y: frame.midY)),
            (attrs[kAXEnabledAttribute] as? Bool) != false
        else { return nil }
        let focused = page.focused.map { CFEqual($0, item) } ?? false
        var label = (attrs[kAXTitleAttribute] as? String)?.trimmed ?? ""
        if label.isEmpty { label = (attrs[kAXDescriptionAttribute] as? String)?.trimmed ?? "" }
        if label.isEmpty && kind == .number {
            let name = adjacentTitle(item, frame: frame)
            if name.isEmpty && role == "AXSlider" { return nil }
            label = name.isEmpty ? "数值" : name
        }
        if label.isEmpty && kind == .field { label = text(item, kAXPlaceholderValueAttribute) }
        if label.isEmpty && kind == .field { label = role == "AXTextArea" ? "正文" : "输入框" }
        if kind == .label, frame.height < 12, let parent = child(item, kAXParentAttribute),
            text(parent, kAXRoleAttribute) == "AXGroup", let area = bounds(parent),
            collapsed(frame, in: area), pressable(parent)
        {
            return nil
        }
        if label.isEmpty && kind == .label { label = text(item, kAXValueAttribute) }
        var anonymous = false
        var state = ""
        if kind == .toggle {
            state = toggleState(get(item, kAXValueAttribute) as? NSNumber)
            if label.isEmpty { label = adjacentTitle(item, frame: frame) }
            if label.isEmpty, let roleName = unnamedChoice(role, frame: frame, bounds: page.bounds, state: state),
                pressable(item)
            {
                label = roleName
                anonymous = true
            }
        }
        if label.isEmpty && kind == .button && !graphic {
            let children = get(item, kAXChildrenAttribute) as? [AXUIElement] ?? []
            if let title = children.first(where: { text($0, kAXRoleAttribute) == "AXStaticText" }),
                let area = bounds(title), area.width > 1, area.height > 1, area.intersects(frame)
            {
                label = text(title, kAXValueAttribute)
            }
        }
        if graphic || (["AXButton", "AXPopUpButton"].contains(role) && label.isEmpty) {
            guard let fallback = graphicName(role, frame: frame, bounds: page.bounds),
                leafGraphic(item, role: role, frame: frame)
            else { return nil }
            if label.isEmpty { label = fallback }
            // Even an image description may not name its actual effect.
            anonymous = true
        }
        guard !label.isEmpty, !Policy.sensitive(label) else { return nil }
        // AXCell often means ordinary table data. Conversely, a scripted
        // HTML control may expose its actual press action on static text.
        if ["AXRow", "AXCell"].contains(role), !pressable(item) { kind = .label }
        var hint = role == "AXRadioButton" ? "exclusive" : ""
        if role == "AXStaticText", let parent = child(item, kAXParentAttribute) {
            let role = text(parent, kAXRoleAttribute)
            if role == "AXGroup" && pressable(item) { kind = .button }
            if role == "AXList" {
                // A scrolled list can still export offscreen items with
                // bounds overlapping unrelated controls, including Submit.
                // Recheck clipping and the native selection on every read.
                guard visibleListChild(item, in: parent, frame: frame) else { return nil }
                var mutable = DarwinBoolean(false)
                if !secure(item), !secure(parent), !label.contains("…"), label.count <= 120,
                    AXUIElementIsAttributeSettable(item, kAXSelectedAttribute as CFString, &mutable) == .success,
                    mutable.boolValue, let selected = get(item, kAXSelectedAttribute) as? Bool
                {
                    kind = .button
                    hint = "listOption"
                    state = selected ? "selected" : ""
                }
            }
        }
        var revision: Int?
        var sliderRange: ClosedRange<Int>?
        if kind == .number {
            guard !secure(item), let current = number(item) else { return nil }
            if role == "AXSlider" {
                var writable = DarwinBoolean(false)
                guard label.count <= 120, !label.contains("…"), !Policy.sensitive(label),
                    let limits = sliderLimits(item, current: current),
                    AXUIElementIsAttributeSettable(item, kAXValueAttribute as CFString, &writable) == .success,
                    writable.boolValue
                else { return nil }
                sliderRange = limits
            }
            state = String(current)
        }
        if kind == .field {
            // Share occupancy, never a user's existing field contents. The
            // write path must re-read the actual text just before dispatch.
            let length = attrs[kAXNumberOfCharactersAttribute] as? Int
            let empty = length.map { $0 == 0 } ?? (get(item, kAXValueAttribute) as? String)?.isEmpty
            var writable = DarwinBoolean(false)
            let canSet = AXUIElementIsAttributeSettable(item, kAXValueAttribute as CFString, &writable)
            if canSet == .success && !writable.boolValue {
                // Some date and option pickers look like text fields. Never
                // advertise an AXValue write that the app will refuse.
                state = pressable(item) ? "picker" : "read-only"
                if state == "picker", !secure(item), let value = get(item, kAXValueAttribute) as? String {
                    revision = value.hashValue
                }
            } else if let empty {
                state = empty ? "empty" : "filled"
            }
        }
        if role == "AXLink", let classes = attrs["AXDOMClassList"] as? [String], selectionCue(classes) {
            state = "visually-selected"
        }
        if kind == .button, attrs[kAXSelectedAttribute] as? Bool == true { state = "selected" }
        if role == "AXLink", let url = attrs[kAXURLAttribute] as? URL, currentLink(item, url: url) {
            state = "current"
        }
        return Node(
            id: id, label: label.brief(120), kind: kind, frame: frame, focused: focused, state: state,
            help: hint, valueRevision: revision, sliderRange: sliderRange, anonymous: anonymous)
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
                    state: entry.state, help: entry.help, valueRevision: entry.valueRevision,
                    sliderRange: entry.sliderRange, anonymous: entry.anonymous
                ))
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
