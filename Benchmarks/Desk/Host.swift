import AppKit

@MainActor private final class TestWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor private final class Board: NSView {
    var missed: () -> Void = {}
    override func mouseDown(with event: NSEvent) { missed() }
}

@MainActor private final class Tile: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 16, yRadius: 16)
        (isHighlighted ? Host.accent : Host.tile).setFill()
        shape.fill()
        Host.muted.withAlphaComponent(0.25).setStroke()
        shape.stroke()
        let text = NSAttributedString(
            string: title,
            attributes: [
                .font: NSFont.systemFont(ofSize: 23, weight: .semibold),
                .foregroundColor: isHighlighted ? Host.background : NSColor.white,
            ])
        text.draw(at: NSPoint(x: (bounds.width - text.size().width) / 2, y: (bounds.height - text.size().height) / 2))
    }
}

@MainActor private final class Host: NSObject, NSApplicationDelegate, NSTextFieldDelegate {
    static let accent = NSColor(srgbRed: 0.51, green: 0.91, blue: 0.82, alpha: 1)
    static let muted = NSColor(srgbRed: 0.65, green: 0.71, blue: 0.8, alpha: 1)
    static let background = NSColor(srgbRed: 0.05, green: 0.078, blue: 0.123, alpha: 1)
    static let tile = NSColor(srgbRed: 0.122, green: 0.18, blue: 0.258, alpha: 1)
    private var trial = Trial(task: 1, layout: 0)
    private var window: TestWindow!
    private var otherScreens: [NSWindow] = []
    private var card = Board()
    private var note: NSTextField?
    private var revision = 0
    private var log: FileHandle?
    private var hint = false
    private var writing = false
    private var number = 0
    private var identity = UUID().uuidString
    private var first: TimeInterval?
    private var latest = ""
    private var error = false
    private var reveals: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let fm = FileManager.default
        do {
            let root = try fm.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil,
                create: true
            ).appendingPathComponent("DiveBench", isDirectory: true)
            try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let dest = root.appendingPathComponent(identity + ".jsonl")
            guard fm.createFile(atPath: dest.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            log = try FileHandle(forWritingTo: dest)
        } catch { self.error = true }
        buildMenu()
        guard let display = NSScreen.main else {
            NSApp.terminate(nil)
            return
        }
        for screen in NSScreen.screens where screen != display {
            let veil = NSWindow(
                contentRect: screen.frame, styleMask: [.borderless], backing: .buffered,
                defer: false, screen: screen)
            veil.setFrame(screen.frame, display: false)
            veil.backgroundColor = Self.background
            veil.orderFront(nil)
            otherScreens.append(veil)
        }
        window = TestWindow(
            contentRect: display.frame, styleMask: [.borderless], backing: .buffered,
            defer: false, screen: display)
        window.setFrame(display.frame, display: false)
        window.title = "同机实测"
        window.isReleasedWhenClosed = false
        window.backgroundColor = Self.background
        NSApp.presentationOptions = [.autoHideMenuBar, .autoHideDock]
        reset()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        record("closed")
        try? log?.close()
    }
    func applicationDidChangeScreenParameters(_ notification: Notification) {
        if let window, let frame = window.screen?.frame, window.frame.size != frame.size {
            window.setFrame(frame, display: true)
            reset()
        }
    }

    private func buildMenu() {
        let main = NSMenu()
        let menu = NSMenu(title: "同机实测")
        main.addItem(withTitle: "同机实测", action: nil, keyEquivalent: "").submenu = menu
        func add(_ title: String, _ action: Selector, _ key: String, _ tag: Int = 0) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.tag = tag
            item.target = self
        }
        for i in Trial.prompts.indices {
            add("第 \(i + 1) 项", #selector(pick(_:)), String(i + 1), i + 1)
        }
        menu.addItem(.separator())
        add("重测当前项", #selector(reset), "r")
        add("切换布局", #selector(layout), "l")
        add("查看或收起题目", #selector(toggleHint), "/")
        menu.addItem(withTitle: "退出同机实测", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            .target = NSApp
        let edit = NSMenu(title: "编辑")
        main.addItem(withTitle: "编辑", action: nil, keyEquivalent: "").submenu = edit
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        NSApp.mainMenu = main
    }

    @objc private func pick(_ item: NSMenuItem) {
        trial = Trial(task: item.tag, layout: trial.layout)
        reset()
    }
    @objc private func layout() {
        trial = Trial(task: trial.task, layout: (trial.layout + 1) % Trial.layouts.count)
        reset()
    }
    @objc private func toggleHint() {
        hint.toggle()
        record("hint")
        display()
    }
    @objc private func reset() {
        revision += 1
        number = 0
        first = nil
        hint = false
        writing = false
        latest = ""
        reveals?.invalidate()
        trial = Trial(task: trial.task, layout: trial.layout)
        display()
        record("ready")
    }

    // Only record an enumerated event and labels of buttons created here.
    // The note field, microphone, key events and screen contents are never logged.
    private func record(_ kind: String, _ choice: String = "", at time: Date = Date()) {
        number += 1
        let json: [String: Any] = [
            "suite": "desk-v1", "trial": revision, "task": trial.task, "layout": Trial.layouts[trial.layout],
            "seq": number, "event": kind, "choice": choice, "phase": trial.phase.rawValue, "hint": hint,
            "wall": Int64((time.timeIntervalSince1970 * 1000).rounded()),
            "uptime": Int64((ProcessInfo.processInfo.systemUptime * 1000).rounded()),
        ]
        do {
            var bytes = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
            bytes.append(10)
            try log?.write(contentsOf: bytes)
        } catch { self.error = true }
    }
    func controlTextDidChange(_ notification: Notification) {
        guard !writing, note != nil, trial.task == 5 else { return }
        writing = true
        record("edited")
    }
    @objc private func click(_ sender: NSButton) {
        let stamp = Date()
        guard sender.superview == card, !trial.finished else {
            record("late")
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if first == nil { first = now }
        trial.choose(sender.title, note: note?.stringValue ?? "")
        record("button", sender.title, at: stamp)
        if trial.finished {
            latest = "已选「\(sender.title)」"
            if let first, now - first > 0.001 {
                latest += "    ·    两次点击相隔 \(Int(((now - first) * 1000).rounded())) ms"
            }
        }
        display()
        if trial.phase == .waiting {
            let expected = revision
            reveals = Timer.scheduledTimer(withTimeInterval: Trial.delay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.revision == expected, self.trial.phase == .waiting else { return }
                    self.trial.reveal()
                    self.display()
                    self.record("reveal")
                }
            }
        }
    }
    private func display() {
        let size = window.frame.size, mid = size.width / 2, cy = size.height * 0.46
        let width = min(size.width - 84, 870), left = mid - width / 2
        let height = min(88, size.height * 0.108)
        let board = Board(frame: NSRect(origin: .zero, size: size))
        board.missed = { [weak self] in self?.record("background") }
        card = board
        note = nil
        func label(
            _ string: String, x: CGFloat, y: CGFloat, size: CGFloat = 14, color: NSColor? = nil,
            bold: Bool = false, centered: Bool = true
        ) {
            let value = NSTextField(labelWithString: string)
            value.textColor = color ?? Self.muted
            value.font = .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
            value.sizeToFit()
            value.frame.origin = CGPoint(x: x - (centered ? value.frame.width / 2 : 0), y: y - value.frame.height / 2)
            board.addSubview(value)
        }
        func button(_ title: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat) {
            let tile = Tile(title: title, target: self, action: #selector(click(_:)))
            tile.isBordered = false
            tile.setAccessibilityLabel(title)
            tile.frame = NSRect(x: x, y: y - height / 2, width: w, height: height).integral
            board.addSubview(tile)
        }
        let head = min(cy + 2 * height + 60, size.height - 125)
        label("DIVE    /    BENCH", x: left, y: head, size: 15, color: Self.accent, bold: true, centered: false)
        let titles = ["场景", "出行方式", "主题", "色调", "行程单", "本季销量", "颜色"]
        let status = trial.finished ? "已结束" : trial.phase == .waiting ? "加载中" : "等待操作"
        label(
            "0\(trial.task)     /     \(Trial.layouts[trial.layout])       ·       " + status,
            x: mid + width / 2 - 72, y: head, size: 14)
        label(titles[trial.task - 1], x: left, y: head - 45, size: 32, color: .white, bold: true, centered: false)
        if trial.finished {
            let pass = trial.phase == .passed
            label(
                pass ? "通过" : "未通过", x: mid, y: cy + 22, size: 39,
                color: pass ? Self.accent : .orange, bold: true)
            label(latest, x: mid, y: cy - 34, size: 18)
        } else if trial.phase == .waiting {
            label("正在加载选项…", x: mid, y: cy, size: 24, color: .white)
        } else if trial.task == 5 {
            let input = NSTextField(frame: NSRect(x: left + width * 0.17, y: cy - 24, width: width * 0.47, height: 48))
            input.placeholderString = "备注"
            input.font = .systemFont(ofSize: 24)
            input.bezelStyle = .roundedBezel
            input.setAccessibilityLabel("备注")
            input.delegate = self
            note = input
            label("备注", x: left + width * 0.08, y: cy, size: 21, color: .white, bold: true)
            board.addSubview(input)
            button("核对", left + width * 0.69, cy, width * 0.27)
        } else if trial.task == 6 {
            let stride = width / 4
            for (i, title) in trial.choices.enumerated() {
                let x = left + CGFloat(i) * stride
                let h = CGFloat(trial.bars[i]) * height * 0.02
                let bar = NSView(
                    frame: NSRect(x: x + stride * 0.32, y: cy - height * 0.45, width: stride * 0.36, height: h))
                bar.wantsLayer = true
                bar.layer?.backgroundColor = Self.accent.cgColor
                bar.layer?.cornerRadius = 8
                bar.setAccessibilityElement(false)
                board.addSubview(bar)
                button(title, x + 8, cy - height * 1.1, stride - 16)
            }
        } else if trial.choices.count == 1 {
            button(trial.choices[0], mid - 142, cy, 284)
        } else {
            for (i, title) in trial.choices.enumerated() {
                let x = left + CGFloat(i % 3) * (width + 16) / 3
                button(title, x, cy + (i < 3 ? 1 : -1) * (height + 16) / 2, (width - 32) / 3)
            }
        }
        let foot = max(83, cy - 2 * height - 38)
        if hint {
            label(Trial.prompts[trial.task - 1], x: mid, y: foot + 24, size: 17, color: .orange)
        }
        label("⌘ 1–7   选题       ⌘ L   布局       ⌘ R   重来       ⌘ /   题目       ⌘ Q   退出", x: mid, y: foot - 6)
        label(
            error ? "本地记录写入失败" : "仅在本机保存本窗口的操作时间与选项，不保存输入内容",
            x: mid, y: foot - 38, size: 12, color: error ? .orange : Self.muted)
        window.contentView = board
        window.makeFirstResponder(nil)
        window.displayIfNeeded()
    }
}

@main
struct DiveBench {
    // Independent of the input driver. The default interactive session
    // stays open, but a timed session must not silently become unlimited.
    private static func timeLimit(_ arguments: [String]) -> Int? {
        let options = arguments.filter { $0.hasPrefix("--exit-after") }
        if options.isEmpty { return 0 }
        let prefix = "--exit-after="
        guard options.count == 1, let option = options.first, option.hasPrefix(prefix),
            let seconds = Int(option.dropFirst(prefix.count)), (1...3600).contains(seconds)
        else { return nil }
        return seconds
    }

    @MainActor static func main() {
        guard let limit = timeLimit(Array(CommandLine.arguments.dropFirst())) else {
            FileHandle.standardError.write(Data("Expected --exit-after=1…3600 (seconds)\n".utf8))
            exit(2)
        }
        if CommandLine.arguments.contains("--self-test") {
            precondition(timeLimit([]) == 0)
            precondition(timeLimit(["--exit-after=180"]) == 180)
            precondition(timeLimit(["--exit-after=10", "--exit-after=20"]) == nil)
            for invalid in ["", "=", "=0", "=1.5", "=-1", "=3601", "=off"] {
                precondition(timeLimit(["--exit-after" + invalid]) == nil)
            }
            for t in 1...Trial.prompts.count {
                var locations = Set<Int>()
                for l in Trial.layouts.indices {
                    var run = Trial(task: t, layout: l)
                    var bad = run
                    bad.choose(bad.choices.first { $0 != bad.target } ?? "missing")
                    precondition(bad.phase == .failed)
                    let original = run.choices
                    if t == 5 {
                        var typo = run
                        typo.choose("核对", note: "潮汐27")
                        precondition(typo.phase == .failed)
                    }
                    run.choose(run.target, note: "潮汐 27")
                    if t == 3 {
                        precondition(
                            run.phase == .moved && original.firstIndex(of: "海风") != run.choices.firstIndex(of: "海风"))
                    }
                    if t == 4 {
                        precondition(run.phase == .waiting && run.choices.isEmpty)
                        run.reveal()
                    }
                    if !run.finished {
                        locations.insert(run.choices.firstIndex(of: run.target)!)
                        run.choose(run.target)
                    } else {
                        locations.insert(original.firstIndex(of: Trial(task: t, layout: l).target)!)
                    }
                    precondition(run.phase == .passed)
                    run.choose("extra")
                    precondition(run.phase == .passed)
                }
                precondition(t == 5 || locations.count == 3)
            }
            print("PASS · Desk 7 × 3 layouts, wrong choices, exact text and terminal states")
            return
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        if limit > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(limit)) { NSApp.terminate(nil) }
        }
        let host = Host()
        app.delegate = host
        withExtendedLifetime(host) { app.run() }
    }
}
