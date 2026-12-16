import AppKit
import AVFoundation
import Speech

struct Access {
    var accessibility = AXIsProcessTrusted()
    var screen = CGPreflightScreenCaptureAccess()
    var mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    var speech = SFSpeechRecognizer.authorizationStatus() == .authorized
    static var localSpeech: Bool {
        SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))?.supportsOnDeviceRecognition == true
    }

    var summary: String {
        "accessibility=\(accessibility) screenCapture=\(screen) microphone=\(mic) speech=\(speech) zhOnDevice=\(Self.localSpeech)"
    }
}

#if DEBUG
import WebKit
final class InkSample: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill()
        bounds.fill()
        let text = ProcessInfo.processInfo.environment["DIVE_TEST_LOCALE"] == "zh" ? "山中小屋" : "Amber Lake"
        (text as NSString).draw(
            at: NSPoint(x: 8, y: 3),
            withAttributes: [.font: NSFont.systemFont(ofSize: 24, weight: .medium), .foregroundColor: NSColor.black])
    }
}

private final class TestPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class Probe {
    private let window = TestPanel(
        contentRect: NSRect(x: 0, y: 0, width: 465, height: 235), styleMask: [.titled, .nonactivatingPanel],
        backing: .buffered, defer: false)
    let field = NSTextView(frame: NSRect(x: 34, y: 132, width: 395, height: 28))
    let result = NSTextField(labelWithString: "Waiting")
    let toggle = NSButton(checkboxWithTitle: "Grid", target: nil, action: nil)
    let button = NSButton(title: "Apply", target: nil, action: nil)

    // A non-key test window. Never fill the secure field, or send its
    // contents to a model. Its mere presence must veto image sharing.
    private func controlsFixture() {
        window.setContentSize(NSSize(width: 730, height: 524))
        window.center()
        window.title = "Dive Max · controls"
        for i in 0..<48 {
            let title = "选项 \(i + 1)"
            let item =
                i % 4 == 0
                ? NSButton(checkboxWithTitle: title, target: nil, action: nil)
                : NSButton(title: title, target: nil, action: nil)
            if i % 8 == 0 { item.state = .on }
            item.frame = NSRect(x: 10 + i % 6 * 118, y: 74 + i / 6 * 36, width: 114, height: 32)
            window.contentView?.addSubview(item)
        }
        for i in 0..<36 {
            let label = NSTextField(labelWithString: "指标 \(i + 1)")
            label.frame = NSRect(x: 15 + i % 6 * 118, y: 376 + i / 6 * 23, width: 105, height: 19)
            window.contentView?.addSubview(label)
        }
        let input = NSTextField(string: "sample text")
        input.setAccessibilityLabel("备注")
        let locked = NSSecureTextField()
        locked.setAccessibilityLabel("保留字段")
        let off = NSButton(title: "停用", target: nil, action: nil)
        off.isEnabled = false
        for (i, item) in [input, locked, off, NSTextField(labelWithString: "就绪")].enumerated() {
            item.frame = NSRect(x: 15 + 177 * i, y: 18, width: 156, height: 28)
            window.contentView?.addSubview(item)
        }
    }

    private static func checkControls(_ child: Process, _ target: NSRunningApplication) throws {
        var reference: [Node]?
        var times = [Int]()
        for index in 0...3 {
            guard child.isRunning, !target.isActive else { throw DiveError("测试窗口失去隔离") }
            let start = DispatchTime.now().uptimeNanoseconds
            let page = try AXReader.scan(child.processIdentifier)
            let duration = Int((DispatchTime.now().uptimeNanoseconds - start) / 1000)
            let nodes = page.nodes
            guard AXReader.text(page.window, kAXTitleAttribute) == "Dive Max · controls",
                !page.truncated, page.privateFields, reference == nil || reference == nodes,
                nodes.contains(where: { $0.kind == .field && $0.label == "备注" }),
                nodes.contains(where: { $0.kind == .label && $0.label == "就绪" }),
                !nodes.contains(where: { ["停用", "保留字段", "sample text"].contains($0.label) })
            else { throw DiveError("控件、状态或受保护输入框核对失败") }
            for i in 0..<48 {
                let hits = nodes.filter { $0.label == "选项 \(i + 1)" }
                guard hits.count == 1, let node = hits.first, node.frame.width > 0, node.frame.height > 0,
                    node.kind == (i % 4 == 0 ? .toggle : .button),
                    node.state == (i % 8 == 0 ? "on" : i % 4 == 0 ? "off" : "")
                else { throw DiveError("选项 \(i + 1) 不一致") }
            }
            for i in 0..<36 {
                guard nodes.filter({ $0.kind == .label && $0.label == "指标 \(i + 1)" }).count == 1 else {
                    throw DiveError("指标 \(i + 1) 不一致")
                }
            }
            reference = nodes
            if index > 0 { times.append(duration) }
        }
        print("PASS · 48 controls, 36 labels, field, disabled and secure field · scan µs", times)
    }

    func show() {
        if let value = ProcessInfo.processInfo.environment["DIVE_TEST_ARENA"], let index = Int(value),
            (1...5).contains(index)
        {
            window.setContentSize(NSSize(width: 1040, height: 680))
            window.center()
            window.title = "Dive Max · offline fixture"
            let web = ArenaCheck.browser(CGRect(x: 0, y: 0, width: 1040, height: 680))
            window.contentView = web
            // WKWebView owns its panel's responder chain. The panel itself
            // cannot become key or receive keyboard input.
            _ = window.makeFirstResponder(web)
            window.hidesOnDeactivate = false
            window.isFloatingPanel = false
            window.ignoresMouseEvents = true
            window.level = .normal
            window.orderBack(nil)
            Task {
                do {
                    let clock = Stopwatch()
                    while (web.isLoading || web.url == nil) && clock.ms < 9500 { try await sleepMS(20) }
                    guard web.url?.standardizedFileURL == ArenaCheck.file.standardizedFileURL else { exit(3) }
                    let layout = ProcessInfo.processInfo.environment["DIVE_TEST_LAYOUT"] ?? "A"
                    guard ["A", "B", "C"].contains(layout) else { exit(3) }
                    _ = try await web.evaluateJavaScript("el('seed').value='\(layout)'; true")
                    for _ in 1..<index {
                        _ = try await web.evaluateJavaScript("el('skip').click();el('next').click(); true")
                    }
                    window.title = "Dive Max · ready"
                    // Read the page's own stopwatch. No access to another
                    // WKWebView or to a user's browser. No actions via JS.
                    let row = try await web.callAsyncJavaScript(
                        """
                        return await new Promise(resolve=>{
                          const done = () => {
                            if (phase === 'scored' && scores.length === index) {
                              observer.disconnect();
                              resolve(JSON.stringify(scores[index-1]));
                            }
                          };
                          const observer=new MutationObserver(done);
                          observer.observe(el('stage'),{childList:true});
                          done();
                        });
                        """, arguments: ["index": index], in: nil, contentWorld: .page)
                    if let record = row as? String {
                        print("PAGE_SCORE", record)
                        fflush(stdout)
                    }
                } catch { exit(3) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 65) { exit(0) }
            return
        }
        if let layout = ProcessInfo.processInfo.environment["DIVE_TEST_CHART"] {
            FrameProbe.populate(window, layout: layout)
        } else if ProcessInfo.processInfo.environment["DIVE_TEST_CONTROLS"] == "1" {
            controlsFixture()
        } else {
            standardFixture()
        }
        window.hidesOnDeactivate = false
        window.isFloatingPanel = false
        window.ignoresMouseEvents = true
        window.level = .normal
        window.orderBack(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 75) { exit(0) }
    }

    private func standardFixture() {
        window.center()
        window.title = "Dive Max · isolated test"
        field.isRichText = false
        field.font = .systemFont(ofSize: 15)
        field.string = ProcessInfo.processInfo.environment["DIVE_TEST_RANGE"] == "1" ? "A🌒Z" : "晨光"
        if field.string == "A🌒Z" { field.setSelectedRange(NSRange(location: 1, length: 2)) }
        field.setAccessibilityLabel("Headline")
        if ProcessInfo.processInfo.environment["DIVE_TEST_LOCALE"] == "zh" {
            toggle.title = "网格"
            button.title = "应用"
        }
        if ProcessInfo.processInfo.environment["DIVE_TEST_MIXED"] == "1" {
            toggle.allowsMixedState = true
            toggle.state = .mixed
        }
        toggle.frame = NSRect(x: 34, y: 85, width: 140, height: 30)
        button.frame = NSRect(x: 285, y: 83, width: 145, height: 32)
        button.target = self
        button.action = #selector(apply)
        result.frame = NSRect(x: 34, y: 28, width: 390, height: 25)
        for view in [field, toggle, button, result] { window.contentView?.addSubview(view) }
        window.contentView?.addSubview(InkSample(frame: NSRect(x: 34, y: 177, width: 280, height: 38)))
    }

    @objc func apply() { result.stringValue = "Result " + field.string + (toggle.state == .on ? " 1" : " 0") }

    static func textBench() async throws {
        let size = NSSize(width: 490, height: 90)
        let source = NSImage(size: size)
        source.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        let sample = "Amber Lake · 山中小屋"
        (sample as NSString).draw(
            at: NSPoint(x: 20, y: 18),
            withAttributes: [.font: NSFont.systemFont(ofSize: 30), .foregroundColor: NSColor.black])
        source.unlockFocus()
        guard let image = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw DiveError("CGImage error")
        }
        let frame = Frame(image: image, number: 1, stamp: 0, digest: 0)
        for fast in [true, false, false] {
            let clock = Stopwatch()
            do {
                let words = try await Task.detached {
                    try frame.recognize(in: CGRect(origin: .zero, size: size), fast: fast)
                }.value
                print(fast ? "fast" : "accurate", clock.ms, "ms", words.map(\.label))
            } catch { print(error) }
            fflush(stdout)
        }
    }

    static func endpoint(_ port: UInt16) async throws {
        let studio = Studio(), pilot = Pilot()
        let options = ModelOptions(
            endpoint: "http://127.0.0.1:\(port)/v1/chat/completions", model: "local-test", shareImage: true)
        pilot.submit("请把风景切到海边", to: studio, options: .init(pace: .fast, planner: HTTPPlanner(options: options)))
        try await Bench.waitFor(pilot)
        guard pilot.steps == 1, studio.poster.place == .sea, pilot.answer == "以状态为准" else {
            throw DiveError("HTTP observation loop failed " + pilot.status)
        }
        let denied = HTTPPlanner(
            options: ModelOptions(endpoint: "http://127.0.0.1:\(port)/redirect", model: "local-test"))
        do {
            _ = try await denied.next(goal: "测试", scene: Scene(scope: "a", nodes: []), history: [])
            throw DiveError("followed redirect")
        } catch let error as DiveError where error.message.contains("302") {}
        print("PASS · HTTP, JPEG, re-observation, redirect blocked")
        for mode in ["plain", "batch", "stale", "cancel"] {
            let run = Pilot(), canvas = Studio()
            let wire = HTTPPlanner(
                options: ModelOptions(
                    endpoint: "http://127.0.0.1:\(port)/\(mode)", model: "local-test", stream: mode != "plain"))
            run.submit("让这里变成海边，顺便调整月亮", to: canvas, options: .init(pace: .fast, planner: wire))
            if mode == "cancel" {
                try await sleepMS(180)
                run.cancel()
                try await sleepMS(470)
                guard run.steps == 0 && canvas.poster.place == .peaks else {
                    throw DiveError("Late action after cancel")
                }
            } else {
                try await Bench.waitFor(run)
                guard run.steps == (mode == "stale" ? 1 : 2), canvas.poster.place == .sea,
                    canvas.poster.moon == (mode == "stale"), run.answer == "已观察"
                else {
                    throw DiveError("Bad stream state " + mode + " " + run.status)
                }
            }
            print(mode, "ready", run.firstReadyMS ?? -1, "ms, applied", run.steps, "total", run.elapsed, "ms")
            fflush(stdout)
        }
    }

    // This exercises the native text API on the fixture's own background view.
    // It never posts keyboard events or changes the foreground text selection.
    private static func editFixture(_ field: AXUIElement, child: Process) throws {
        var owner = pid_t()
        guard child.isRunning, AXUIElementGetPid(field, &owner) == .success, owner == child.processIdentifier,
            let before = AXReader.get(field, kAXValueAttribute) as? String, before == "A🌒Z",
            let range = AXReader.selectedRange(field), range == NSRange(location: 1, length: 2)
        else { throw DiveError("Test range unavailable") }
        let proof = try TextEditProof(selection: range, text: before)
        let expected = try proof.validatedReplacement(
            AXReader.selectedRange(field),
            in: AXReader.get(field, kAXValueAttribute) as? String, with: "海岸")
        guard expected == "A海岸Z",
            AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, "海岸" as CFString) == .success,
            let after = AXReader.get(field, kAXValueAttribute) as? String, after == expected
        else {
            throw DiveError("Test field readback failed")
        }
        guard (try? proof.validatedReplacement(range, in: after, with: "stale")) == nil else {
            throw DiveError("Stale approval was accepted")
        }
        print("PASS · background NSTextView · A🌒Z → A海岸Z · stale edit rejected")
    }

    // Only the two named controls on our own non-key test panel are eligible.
    // Reuse the same confirmation and AXPress path as a desktop task.
    private static func spokenFixture(
        _ page: AXPage, child: Process, desktop: Desktop, pilot: Pilot, target: NSRunningApplication
    ) async throws {
        let names = ["网格", "应用"]
        func isolated() -> Bool {
            child.isRunning && child.processIdentifier == target.processIdentifier && !target.isActive
                && child.executableURL == Bundle.main.executableURL && child.arguments == ["--fixture"]
        }
        guard isolated(), AXReader.text(page.window, kAXTitleAttribute) == "Dive Max · isolated test",
            page.nodes.contains(where: { $0.label == names[0] && $0.kind == .toggle && $0.state == "off" }),
            page.nodes.contains(where: { $0.label == names[1] && $0.kind == .button })
        else { throw DiveError("Expected an isolated Chinese fixture") }
        let cloud = CommandLine.arguments.contains("--cloud")
        let desk = Workbench()
        defer { desk.stop() }
        var offset = 0
        if cloud {
            guard #available(macOS 26.0, *) else { throw DiveError("Need macOS 26 for the speech file") }
            desk.mode = .cloud
            desk.tab = .desktop
            desk.target = target
            desk.cloud.shareAudio = true
            desk.cloud.shareWindow = false
            let turn = try desk.makeLive()
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: ".build/seed-ax.aiff"))
            let end = try LiveCheck.voicedEnd(file)
            var start = 0
            desk.voice.onFinal = { text in
                guard isolated(), let speech = turn.speechContext, speech.clicks?.targets.map(\.label) == names else {
                    return
                }
                pilot.submit(text, to: desktop, options: .init(pace: .fast, planner: turn, speech: speech))
            }
            try await desk.voice.replay(file, remote: turn) {
                turn.start()
                start = turn.ageMS
            }
            offset = (turn.signalMS ?? 0) - end - start
            print(
                "Seed", turn.connectionMS ?? -1, "ms setup", "audio", turn.audioBytes, "frames", turn.frameCount,
                "voiced", end, "after speech ms · final", turn.finalWordsMS.map { $0 - end - start } ?? -1,
                "phrase", pilot.speech?.clicks?.goal ?? "unmatched")
            guard turn.frameCount == 0, turn.audioBytes > 30000, pilot.active, desk.live == nil else {
                throw DiveError("No matching final speech or session still open")
            }
        } else {
            let words = "请点击网格，然后点击应用。"
            let scene = Scene(scope: page.scope, nodes: page.nodes, truncated: page.truncated)
            guard let clicks = SpokenClicks(words, in: scene) else { throw DiveError("Controls unavailable") }
            pilot.submit(
                words, to: desktop,
                options: .init(
                    pace: .fast,
                    speech: SpeechContext(from: Stopwatch(), firstProposalMS: nil, detected: true, clicks: clicks)))
            print("Simulated final transcript · local AX only")
        }
        let watch = Stopwatch()
        var count = 0
        while pilot.active && watch.ms < 6000 {
            guard isolated() else { throw DiveError("Fixture became active") }
            if let approval = pilot.approval {
                guard names.indices.contains(count), pilot.steps == count,
                    approval.action == "点击 " + names[count], approval.details.hasSuffix(" " + names[count])
                else {
                    throw DiveError("Unexpected approval")
                }
                print("Fixture-only approval", count + 1, approval.details)
                pilot.accept(approval.id)
                count += 1
            }
            try await sleepMS(6)
        }
        print(
            "approvals", count, "review ms", pilot.reviewMS, "dispatch", (pilot.firstActionMS ?? -1) + offset,
            "finished", pilot.elapsed + offset,
            "status", pilot.status)
        for item in pilot.receipts { print(item.ms + offset, item.level.rawValue, item.text) }
        let after = try AXReader.scan(child.processIdentifier)
        guard isolated(), count == 2, !pilot.active, pilot.steps == 2, pilot.receipts.first?.level == .verified,
            pilot.receipts.last?.level == .observed, after.nodes.contains(where: { $0.label == "Result 晨光 1" })
        else { throw DiveError("Final window evidence missing") }
        print("PASS · independent result 晨光 1 · two approvals and two AX actions")
    }

    static func run(vision: Bool, edit: Bool) async throws {
        let access = Access()
        print(access.summary)
        let chart = CommandLine.arguments.contains("--chart")
        guard access.accessibility && (!(vision || chart) || access.screen) else {
            throw DiveError("Missing permissions, no probe launched")
        }
        let original = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let child = Process()
        child.executableURL = Bundle.main.executableURL
        child.arguments = ["--fixture"]
        let chinese = CommandLine.arguments.contains("--zh")
        var environment = ProcessInfo.processInfo.environment
        environment["DIVE_TEST_RANGE"] = edit ? "1" : "0"
        environment["DIVE_TEST_LOCALE"] = chinese ? "zh" : "en"
        let arena = CommandLine.arguments.first { $0.hasPrefix("--arena=") }.flatMap { Int($0.dropFirst(8)) }
        let controls = CommandLine.arguments.contains("--controls")
        environment["DIVE_TEST_CONTROLS"] = controls ? "1" : "0"
        let mixed = CommandLine.arguments.contains("--mixed")
        guard !mixed || (!controls && !vision && !edit && arena == nil && !CommandLine.arguments.contains("--spoken"))
        else { throw DiveError("Choose one fixture at a time") }
        environment["DIVE_TEST_MIXED"] = mixed ? "1" : "0"
        environment["DIVE_TEST_ARENA"] = arena.map(String.init)
        environment["DIVE_TEST_LAYOUT"] =
            CommandLine.arguments.first { $0.hasPrefix("--layout=") }.map { String($0.dropFirst(9)) } ?? "A"
        guard
            !chart
                || (!mixed && !controls && !vision && !edit && arena == nil
                    && !CommandLine.arguments.contains("--spoken"))
        else { throw DiveError("Run --chart on its own") }
        environment["DIVE_TEST_CHART"] = chart ? environment["DIVE_TEST_LAYOUT"] : nil
        child.environment = environment
        try child.run()
        defer {
            if child.isRunning {
                child.terminate()
                child.waitUntilExit()
            }
        }
        let timer = Stopwatch()
        while timer.ms < 4500 {
            if let target = NSRunningApplication(processIdentifier: child.processIdentifier), !target.isTerminated,
                (try? AXReader.root(child.processIdentifier)) != nil
            {
                break
            }
            try await sleepMS(50)
        }
        guard let target = NSRunningApplication(processIdentifier: child.processIdentifier), !target.isTerminated,
            child.isRunning
        else {
            throw DiveError("fixture not active")
        }
        guard !target.isActive else { throw DiveError("unexpected foreground fixture") }
        let pilot = Pilot()
        let desktop = Desktop(
            target: target, marks: Marks(), preview: false, reviewing: { pilot.approval != nil },
            onStop: { pilot.cancel() })
        defer { pilot.cancel() }
        try desktop.bindTestProcess(child)
        if chart {
            defer { desktop.finish(keepMarks: false) }
            try await FrameProbe.check(desktop, child: child, layout: environment["DIVE_TEST_LAYOUT"] ?? "A")
            guard original == NSWorkspace.shared.frontmostApplication?.processIdentifier, !target.isActive else {
                throw DiveError("foreground changed")
            }
            print("PASS · foreground preserved")
            return
        }
        if controls {
            guard arena == nil, !vision, !edit else { throw DiveError("Choose one fixture at a time") }
            try checkControls(child, target)
            guard original == NSWorkspace.shared.frontmostApplication?.processIdentifier, !target.isActive else {
                throw DiveError("foreground changed")
            }
            print("PASS · foreground preserved")
            return
        }
        if let arena {
            guard !vision, !edit else { throw DiveError("Choose one fixture at a time") }
            try await ArenaCheck.probe(arena, desktop: desktop, pilot: pilot, process: child)
            guard !target.isActive, original == NSWorkspace.shared.frontmostApplication?.processIdentifier
            else { throw DiveError("foreground changed") }
            print("PASS · foreground preserved")
            return
        }
        let page = try AXReader.scan(child.processIdentifier)
        print("fixture", page.nodes.map { $0.hint }, "initial focus", page.nodes.filter(\.focused).map(\.id))
        if CommandLine.arguments.contains("--spoken") {
            guard chinese, !edit, !vision else { throw DiveError("Use --spoken --zh alone") }
            try await spokenFixture(page, child: child, desktop: desktop, pilot: pilot, target: target)
            guard original == NSWorkspace.shared.frontmostApplication?.processIdentifier else {
                throw DiveError("foreground changed")
            }
            print("PASS · foreground preserved")
            return
        }
        if edit {
            guard let native = page.nodes.first(where: { $0.kind == .field }), let field = page.elements[native.id]
            else {
                throw DiveError("Missing isolated text view")
            }
            try editFixture(field, child: child)
            guard !target.isActive, original == NSWorkspace.shared.frontmostApplication?.processIdentifier else {
                throw DiveError("foreground changed")
            }
            print("PASS · foreground preserved")
            return
        }
        let paint = chinese ? "山中小屋" : "Amber Lake"
        guard !vision || !page.nodes.contains(where: { $0.label.contains(paint) }) else {
            throw DiveError("OCR sample unexpectedly visible via accessibility")
        }
        let native = chinese ? "点击网格；点击应用；等到「Result 晨光 1」出现" : "点击 Grid；点击 Apply；等到「Result 晨光 1」出现"
        let goal = vision ? "圈出 " + paint : native
        pilot.submit(goal, to: desktop, options: RunOptions(pace: .fast, vision: vision || chinese))
        while pilot.active && timer.ms < (vision ? 66_000 : 8000) {
            guard !target.isActive else { throw DiveError("unexpected fixture activation") }
            guard pilot.approval == nil else { throw DiveError("Unexpected approval in fixture") }
            try await sleepMS(5)
        }
        print(pilot.status, "actions", pilot.steps, "first", pilot.firstActionMS ?? -1, "ms total", pilot.elapsed, "ms")
        for entry in pilot.receipts { print(entry.ms, entry.level.rawValue, entry.text) }
        let after = try AXReader.scan(child.processIdentifier)
        if mixed {
            guard page.nodes.contains(where: { $0.kind == .toggle && $0.state.isEmpty }),
                !pilot.active, pilot.steps == 1, pilot.receipts.last?.level == .pending,
                after.nodes.contains(where: { $0.label == "Waiting" })
            else { throw DiveError("Mixed state allowed a dependent action") }
            print("PASS · unknown toggle state paused the sequence before Apply")
        } else if vision {
            guard pilot.steps == 0, pilot.receipts.last?.level == .verified,
                pilot.receipts.last?.text.contains(paint) == true
            else { throw DiveError("Vision probe failed") }
        } else {
            guard pilot.steps == 2, pilot.receipts.last?.level == .verified,
                after.nodes.contains(where: { $0.label == "Result 晨光 1" })
            else {
                print("after-node count", after.nodes.count)
                throw DiveError("Did not observe expected fixture result")
            }
        }
        guard original == NSWorkspace.shared.frontmostApplication?.processIdentifier else {
            throw DiveError("foreground changed")
        }
        print("PASS · foreground preserved")
    }
}
#endif
