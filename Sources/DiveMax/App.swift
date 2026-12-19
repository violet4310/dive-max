import AppKit
import SwiftUI
import Combine
import Carbon.HIToolbox

final class CommandPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class DiveApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let desk = Workbench(tab: .desktop)
    private var work: NSWindow!
    private var panel: CommandPanel!
    private var prefs: NSWindow?
    private var tray: NSStatusItem!
    private var subscriptions = Set<AnyCancellable>()
    private var handler: EventHandlerRef?
    private var keys = [EventHotKeyRef]()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let pilot = desk.pilot, voice = desk.voice
        let view = WorkbenchView(desk: desk, pilot: pilot, voice: voice)
        work = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1020, height: 724),
            styleMask: [.titled, .miniaturizable, .closable, .resizable], backing: .buffered, defer: false)
        work.isReleasedWhenClosed = false
        work.delegate = self
        work.title = "Dive Max"
        work.titleVisibility = .hidden
        work.titlebarAppearsTransparent = true
        work.backgroundColor = NSColor(Color.night)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = [.minSize]
        work.contentView = host
        work.contentMinSize = NSSize(width: 955, height: 690)
        work.center()
        panel = CommandPanel(
            contentRect: NSRect(x: 0, y: 0, width: 410, height: 152),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.becomesKeyOnlyIfNeeded = true
        let floating = NSHostingView(rootView: FloatingView(desk: desk, pilot: pilot, voice: voice))
        floating.sizingOptions = []
        panel.contentView = floating
        desk.showMain = { [weak self] in self?.openMain() }
        desk.showSettings = { [weak self] in self?.settings() }
        desk.showPanel = { [weak self] in self?.float() }
        desk.closePanel = { [weak self] in self?.hide() }
        // @Published emits from willSet. Synchronously resizing an NSHostingView
        // there can make SwiftUI consume its invalidation with the old value.
        // Text arrives before a final answer, and a native voice reply
        // sometimes has no final text event at all. Reserve the response
        // area as soon as any visible channel has content.
        Publishers.CombineLatest4(pilot.$approval, pilot.$answer, pilot.$draftAnswer, desk.$nativeCaption)
            .map { approval, answer, draft, caption -> CGFloat in
                if approval != nil { return 256 }
                return answer.isEmpty && draft.isEmpty && caption.isEmpty ? 152 : 250
            }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] height in self?.resizePanel(to: height) }
            .store(in: &subscriptions)
        setupMenus()
        if CommandLine.arguments.contains("--ui-check") {
            Task {
                do {
                    try await self.checkWindows()
                    exit(0)
                } catch {
                    print(error.localizedDescription)
                    exit(1)
                }
            }
        } else {
            setupKeys()
            openMain()
        }
    }

    private func reviewButton(_ id: String) -> NSButton? {
        func find(_ view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.identifier?.rawValue == id {
                return button
            }
            for subview in view.subviews {
                if let button = find(subview) { return button }
            }
            return nil
        }
        guard let root = panel.contentView, let button = find(root),
            button.isEnabled, !button.isHiddenOrHasHiddenAncestor, button.bounds.height > 10,
            root.bounds.contains(button.convert(button.bounds, to: root))
        else { return nil }
        return button
    }

    private func checkWindows() async throws {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        work.displayIfNeeded()
        guard work.contentView != nil, work.contentView!.bounds.width >= 955,
            panel.styleMask.contains(.nonactivatingPanel), panel.frame.size == NSSize(width: 410, height: 152)
        else {
            throw DiveError("Window assembly failed")
        }
        print("work", work.contentView!.bounds.size, "panel", panel.frame.size)
        guard desk.tab == .desktop, desk.target == nil, desk.preview,
            desk.sentFrame == nil, !desk.cloud.shareAudio, !desk.cloud.shareWindow
        else {
            throw DiveError("Expected an unshared, preview-only desktop at launch")
        }
        desk.switchTo(.studio)
        desk.pace = .fast
        desk.send(Studio.examples[0])
        try await Bench.waitFor(desk.pilot)
        guard desk.studio.poster.title == "去看海", desk.pilot.steps == 4 else {
            throw DiveError("UI binding failed · " + desk.pilot.status + " · steps " + String(desk.pilot.steps))
        }
        desk.switchTo(.desktop)
        desk.running = []
        desk.target = nil
        desk.preview = true
        panel.setFrameOrigin(NSPoint(x: (NSScreen.screens.map(\.frame.minX).min() ?? 0) - 2200, y: 10))
        panel.ignoresMouseEvents = true
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        try await sleepMS(160)
        desk.nativeCaption = "正在说明当前窗口里的变化"
        try await sleepMS(120)
        guard panel.frame.height == 250, !panel.isKeyWindow else { throw DiveError("Live caption layout failed") }
        desk.nativeCaption = ""
        try await sleepMS(120)
        guard panel.frame.height == 152 else { throw DiveError("Caption area failed to collapse") }
        let sample = Studio(sandbox: false)
        desk.pilot.submit("点击海岸", to: sample, options: RunOptions(pace: .fast, requireEveryStep: true))
        let waiting = Stopwatch()
        while desk.pilot.approval == nil && waiting.ms < 2500 { try await sleepMS(10) }
        guard desk.pilot.approval != nil, sample.poster.place == .peaks else {
            throw DiveError("Missing confirmation")
        }
        try await sleepMS(120)
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        print("review panel height", panel.frame.height)
        guard panel.frame.height == 256, !panel.isKeyWindow else {
            throw DiveError("Review panel is clipped or took focus")
        }
        guard let allow = reviewButton("review.allow"), reviewButton("review.cancel") != nil else {
            throw DiveError("The review controls are missing, disabled or clipped")
        }
        allow.performClick(nil)
        try await Bench.waitFor(desk.pilot)
        try await sleepMS(80)
        guard sample.poster.place == .sea, panel.frame.height == 152 else {
            throw DiveError("Confirmation did not return the panel to its input state")
        }
        desk.pilot.submit("点击雪山", to: sample, options: RunOptions(pace: .fast, requireEveryStep: true))
        let next = Stopwatch()
        while reviewButton("review.cancel") == nil && next.ms < 2500 { try await sleepMS(20) }
        guard let reject = reviewButton("review.cancel"), let second = desk.pilot.approval,
            let nextButton = reviewButton("review.allow"), nextButton !== allow
        else { throw DiveError("Missing fresh review controls") }
        allow.performClick(nil)
        guard desk.pilot.approval?.id == second.id, sample.poster.place == .sea else {
            throw DiveError("A previous button approved a new action")
        }
        reject.performClick(nil)
        try await sleepMS(120)
        guard !desk.pilot.active, desk.pilot.approval == nil, sample.poster.place == .sea, panel.frame.height == 152
        else { throw DiveError("Cancel failed") }
        print("PASS · visible review controls, allow once, stale click rejected, cancel")
        desk.pilot.submit("点击海岸", to: desk.studio, options: RunOptions(pace: .guided))
        try await sleepMS(30)
        desk.stop()
        try await sleepMS(550)
        guard !desk.pilot.active, desk.pilot.steps == 0, !panel.isKeyWindow,
            NSWorkspace.shared.frontmostApplication?.processIdentifier == front
        else { throw DiveError("Stop or focus check failed") }
        print("PASS · application launch, composer binding, stop, foreground preserved")
    }

    private func resizePanel(to height: CGFloat) {
        var f = panel.frame
        f.origin.y += f.height - height
        f.size = NSSize(width: 410, height: height)
        if let screen = panel.screen { f.origin.y = max(screen.visibleFrame.minY, f.origin.y) }
        panel.setFrame(f, display: false)
    }

    @objc func openMain() {
        desk.stop()
        panel.orderOut(nil)
        work.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        desk.refresh()
    }
    @objc func settings() {
        desk.stop()
        if prefs == nil {
            let w = NSWindow(
                contentRect: NSRect(origin: .zero, size: Preferences.windowSize), styleMask: [.titled, .closable],
                backing: .buffered, defer: false)
            w.contentView = NSHostingView(rootView: Preferences(desk: desk) { [weak w] in w?.performClose(nil) })
            w.title = "Dive Max · 设置"
            w.backgroundColor = NSColor(Color.night)
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            w.center()
            prefs = w
        }
        desk.refresh()
        prefs?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    @objc func float() {
        let front = NSWorkspace.shared.frontmostApplication
        let wasVisible = panel.isVisible
        desk.switchTo(.desktop)
        if let front, Desktop.allowed(front), desk.target == nil { desk.pick(front) }
        if !wasVisible {
            let display = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
            if let f = display?.visibleFrame { panel.setFrameTopLeftPoint(NSPoint(x: f.maxX - 432, y: f.maxY - 26)) }
        }
        work.orderOut(nil)
        prefs?.orderOut(nil)
        panel.orderFrontRegardless()
        if !wasVisible && desk.draft.isEmpty { panel.makeKey() } else if panel.isKeyWindow { panel.resignKey() }
    }
    @objc func hide() {
        desk.stop()
        panel.orderOut(nil)
    }
    @objc func togglePanel() {
        if panel.isVisible {
            hide()
        } else {
            if let app = NSWorkspace.shared.frontmostApplication, Desktop.allowed(app) { desk.pick(app) }
            float()
        }
    }
    @objc func stop() { desk.stop() }
    @objc func mic() {
        if !panel.isVisible && !work.isKeyWindow { togglePanel() }
        desk.mic()
    }
    func applicationDidBecomeActive(_ notification: Notification) { desk.refresh() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // A request to reveal an already visible panel must not silently
        // dismiss a running task. Explicit stop, takeover and focus guards remain active.
        if panel.isVisible && (desk.pilot.active || desk.voice.listening || desk.voice.starting) {
            panel.orderFrontRegardless()
            return false
        }
        openMain()
        return true
    }
    func windowWillClose(_ notification: Notification) { desk.stop() }
    func applicationDidHide(_ notification: Notification) {
        // LaunchServices sends an initial hide when loading a packaged,
        // non-activating background process. There was no visible session.
        guard NSApp.activationPolicy() == .regular else {
            if CommandLine.arguments.contains("--ui-check") { print("LaunchServices · background initial hide") }
            return
        }
        desk.stop()
    }
    func windowDidMiniaturize(_ notification: Notification) { desk.stop() }
    func applicationWillTerminate(_ notification: Notification) {
        desk.stop()
        keys.forEach { UnregisterEventHotKey($0) }
        if let handler { RemoveEventHandler(handler) }
    }
    private func setupMenus() {
        let root = NSMenu()
        let menu = NSMenu(title: "Dive Max")
        let items: [(String, Selector, String)] = [
            ("打开工作台", #selector(openMain), ""), ("切换悬浮窗", #selector(togglePanel), ""),
            ("语音输入", #selector(mic), ""), ("停止并接管", #selector(stop), ""),
            ("设置…", #selector(settings), ","), ("退出 Dive Max", #selector(NSApplication.terminate(_:)), "q"),
        ]
        for (name, selector, key) in items {
            let item = menu.addItem(withTitle: name, action: selector, keyEquivalent: key)
            item.target = key == "q" ? NSApp : self
        }
        root.addItem(withTitle: "Dive Max", action: nil, keyEquivalent: "").submenu = menu
        let edit = NSMenu(title: "编辑")
        for (name, key, selector) in [
            ("剪切", "x", "cut:"), ("复制", "c", "copy:"), ("粘贴", "v", "paste:"), ("全选", "a", "selectAll:"),
        ] {
            edit.addItem(withTitle: name, action: NSSelectorFromString(selector), keyEquivalent: key)
        }
        root.addItem(withTitle: "编辑", action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = root
        tray = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        tray.button?.image = NSImage(systemSymbolName: "paperplane.circle.fill", accessibilityDescription: "Dive Max")
        tray.menu = menu.copy() as? NSMenu
    }

    private func setupKeys() {
        var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let result = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ in
                guard let event else { return OSStatus(eventNotHandledErr) }
                var id = EventHotKeyID()
                guard
                    GetEventParameter(
                        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                        MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                    id.signature == 0x444D4158
                else { return OSStatus(eventNotHandledErr) }
                let key = id.id
                MainActor.assumeIsolated {
                    guard let app = NSApp.delegate as? DiveApp else { return }
                    switch key {
                    case 1: app.togglePanel()
                    case 2: app.stop()
                    case 3: app.mic()
                    default: break
                    }
                }
                return noErr
            }, 1, &kind, nil, &handler)
        if result != noErr {
            desk.shortcutsReady = false
            return
        }
        for (index, key) in [kVK_ANSI_D, kVK_ANSI_Period, kVK_ANSI_V].enumerated() {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: 0x444D4158, id: UInt32(index + 1))
            if RegisterEventHotKey(
                UInt32(key), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(), 0, &ref) == noErr,
                let ref
            {
                keys.append(ref)
            } else {
                desk.shortcutsReady = false
            }
        }
    }
}
