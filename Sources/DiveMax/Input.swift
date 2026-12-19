import AppKit
import Carbon.HIToolbox

enum NativeInput {
    static let tag = Int64.random(in: 1...Int64.max)
    static func post(_ event: CGEvent, pid: pid_t) {
        event.setIntegerValueField(.eventSourceUserData, value: tag)
        event.postToPid(pid)
    }
    static func key(_ key: String, pid: pid_t) throws {
        let keys: [String: Int] = [
            "cmd+a": kVK_ANSI_A, "cmd+c": kVK_ANSI_C, "cmd+z": kVK_ANSI_Z, "cmd+f": kVK_ANSI_F,
            "cmd+l": kVK_ANSI_L, "cmd+t": kVK_ANSI_T, "cmd+n": kVK_ANSI_N, "cmd+r": kVK_ANSI_R,
            "up": kVK_UpArrow, "down": kVK_DownArrow, "left": kVK_LeftArrow, "right": kVK_RightArrow,
            "backspace": kVK_Delete, "return": kVK_Return, "tab": kVK_Tab, "escape": kVK_Escape, "space": kVK_Space,
        ]
        guard let code = keys[key],
            let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: true),
            let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: false)
        else {
            throw DiveError("不支持此按键")
        }
        // A down/up pair is one gesture. Once started, always release it.
        try MicrophoneCapture.checkInput()
        for event in [down, up] {
            event.flags = key.hasPrefix("cmd+") ? .maskCommand : []
            post(event, pid: pid)
        }
    }
    static func point(_ pt: CGPoint, pid: pid_t, window: AXUIElement, scroll: String? = nil, canvasOnly: Bool = false)
        throws
    {
        var hit: AXUIElement?
        guard
            AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(pt.x), Float(pt.y), &hit) == .success,
            let hit, !AXReader.secure(hit)
        else { throw DiveError("此位置无法确认，请手动操作") }
        var owner = pid_t()
        guard AXUIElementGetPid(hit, &owner) == .success, owner == pid else { throw DiveError("目标被其他窗口遮挡，未执行") }
        let hitWindow = AXReader.child(hit, kAXWindowAttribute) ?? hit
        guard CFEqual(hitWindow, window) else { throw DiveError("位置不在所选窗口，未执行") }
        if canvasOnly {
            // Stop if a native control materialized under the image after
            // the review. Only passive drawing surfaces may accept this path.
            guard scroll == nil,
                ["AXGroup", "AXWebArea", "AXImage", "AXScrollArea", "AXLayoutArea", "AXCanvas"].contains(
                    AXReader.text(hit, kAXRoleAttribute)),
                !Policy.sensitive(AXReader.text(hit, kAXTitleAttribute))
            else {
                throw DiveError("高亮位置现在不是可核对的绘图区域，未点击")
            }
        }
        if let scroll {
            guard
                let event = CGEvent(
                    scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                    wheel1: scroll == "up" ? 440 : -440, wheel2: 0, wheel3: 0)
            else { throw DiveError("无法创建滚动事件") }
            event.location = pt
            try MicrophoneCapture.checkInput()
            post(event, pid: pid)
        } else {
            guard
                let down = CGEvent(
                    mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: pt, mouseButton: .left),
                let up = CGEvent(
                    mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left)
            else {
                throw DiveError("无法创建点击事件")
            }
            try MicrophoneCapture.checkInput()
            for event in [down, up] {
                event.setIntegerValueField(.mouseEventClickState, value: 1)
                post(event, pid: pid)
            }
        }
    }
}

/// Listen only. Never intercept, record or re-emit the user's input.
@MainActor
final class Takeover {
    private var monitor: Any?
    private var local: Any?
    private let onStop: () -> Void
    private let reviewing: () -> Bool
    private var travel: CGFloat = 0
    private var stopped = false

    init(reviewing: @escaping () -> Bool, onStop: @escaping () -> Void) {
        self.onStop = onStop
        self.reviewing = reviewing
    }
    func install() throws {
        let mask: NSEvent.EventTypeMask = [
            .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown, .leftMouseDragged,
        ]
        monitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event, local: false) }
        }
        local = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event, local: true) }
            return event
        }
        if monitor == nil {
            remove()
            throw DiveError("未能监测用户接管，已暂停桌面操作")
        }
    }
    func remove() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let local { NSEvent.removeMonitor(local) }
        monitor = nil
        local = nil
    }
    private func handle(_ event: NSEvent, local: Bool) {
        guard !stopped, event.cgEvent?.getIntegerValueField(.eventSourceUserData) != NativeInput.tag else { return }
        if reviewing() && (local || event.type == .mouseMoved)
            && !(event.type == .keyDown && event.keyCode == kVK_Escape)
        {
            travel = 0
            return
        }
        if event.type == .mouseMoved {
            travel += hypot(event.deltaX, event.deltaY)
            guard travel >= 7 else { return }
        }
        stopped = true
        onStop()
    }
}
