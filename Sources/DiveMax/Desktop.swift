import AppKit

@MainActor
final class Desktop: Surface {
    let sandbox = false
    private let marks: Marks
    private let takeover: Takeover
    private let preview: Bool
    private let onLaunch: (NSRunningApplication) -> Void
    private(set) var app: NSRunningApplication?
    private var feed: WindowFeed?
    private var page: AXPage?
    private var cachedWords: (digest: Int, mode: TextScan, words: [Node])?
    private var cachedJPEG: (digest: Int, data: Data)?
    private var lastFrame: Frame?
    private var editProof: TextEditProof?
    private var expectedValue: String?
    private var showingNumbers = false
    private var priorFocus: AXUIElement?

    init(
        target: NSRunningApplication?, marks: Marks, preview: Bool,
        reviewing: @escaping () -> Bool, onStop: @escaping () -> Void,
        onLaunch: @escaping (NSRunningApplication) -> Void = { _ in }
    ) {
        app = target
        self.marks = marks
        self.preview = preview
        self.onLaunch = onLaunch
        takeover = Takeover(reviewing: reviewing, onStop: onStop)
    }
    static func allowed(_ app: NSRunningApplication) -> Bool {
        !app.isTerminated && app.processIdentifier > 0 && app.processIdentifier != getpid()
            && !Policy.blocked((app.localizedName ?? "") + " " + (app.bundleIdentifier ?? ""))
    }

    #if DEBUG
    var testFrame: Frame? { feed?.latest }

    // Only the child fixture may run without activating a real target.
    private var fixture: Process?
    private let probeClock = Stopwatch()
    func bindTestProcess(_ process: Process) throws {
        guard process.executableURL == Bundle.main.executableURL, process.arguments == ["--fixture"],
            process.isRunning, process.processIdentifier == app?.processIdentifier
        else { throw DiveError("Invalid fixture") }
        fixture = process
    }
    #endif

    func start() async throws {
        #if DEBUG
        if fixture?.isRunning == true { return }
        #endif
        guard AXIsProcessTrusted() else { throw DiveError("请先给 Dive Max 授予辅助功能权限") }
        try takeover.install()
        if let app {
            guard Self.allowed(app) else { throw DiveError("应用不可用或属于保护范围") }
            if !preview { try await activate(app) }
        }
        try Task.checkCancellation()
    }

    func activate(_ target: NSRunningApplication) async throws {
        guard Self.allowed(target) else { throw DiveError("目标应用受到保护") }
        if !target.isActive {
            _ = target.activate(options: [])
            let timer = Stopwatch()
            var requestedOpen = false
            while !target.isActive {
                guard timer.ms < 1800 else { throw DiveError("未能切到目标应用，请手动切换后重试") }
                if timer.ms > 220, !requestedOpen, let bundleURL = target.bundleURL {
                    requestedOpen = true
                    // Ask LaunchServices to bring forward the same running bundle.
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = true
                    config.createsNewApplicationInstance = false
                    let broughtForward = try await NSWorkspace.shared.openApplication(
                        at: bundleURL, configuration: config)
                    guard broughtForward.processIdentifier == target.processIdentifier else {
                        throw DiveError("应用实例变化，请重新选择")
                    }
                }
                try await sleepMS(20)
            }
        }
    }

    private func ready(_ app: NSRunningApplication, front: Bool = true) throws {
        try Task.checkCancellation()
        #if DEBUG
        if let fixture, fixture.isRunning, fixture.processIdentifier == app.processIdentifier { return }
        #endif
        guard Self.allowed(app) && (!front || app.isActive) else { throw DiveError("前台应用已切换，已停止") }
    }

    func observe(vision: TextScan, image: Bool) async throws -> Scene {
        try await observe(vision: vision, image: image, retry: true)
    }

    // Streaming frames are context, never use them as authorization to click.
    // Compare before JPEG encoding, including on a moving or blinking canvas.
    func liveFrame() async throws -> Scene {
        try await observe(vision: .none, image: true, retry: false, streaming: true)
    }

    func currentFrame() throws -> Frame {
        guard let frame = feed?.latest else { throw DiveError(feed?.error ?? "未收到有效画面") }
        return frame
    }

    private func observe(vision: TextScan, image: Bool, retry: Bool, streaming: Bool = false) async throws -> Scene {
        try Task.checkCancellation()
        guard let app else { return Scene(scope: "launch", nodes: []) }
        try ready(app, front: !preview)
        let pid = app.processIdentifier
        let reader = Task.detached(priority: .userInitiated) { try AXReader.scan(pid) }
        let fresh = try await withTaskCancellationHandler(
            operation: { try await reader.value }, onCancel: { reader.cancel() })
        try ready(app, front: !preview)
        if let page, page.scope != fresh.scope || !CFEqual(page.window, fresh.window) {
            throw DiveError("目标窗口发生变化，请重新选取")
        }
        page = fresh
        var scene = Scene(scope: fresh.scope, nodes: fresh.nodes, truncated: fresh.truncated, bounds: fresh.bounds)
        let priorDigest = lastFrame?.digest
        lastFrame = nil
        let scan = vision.afterControls(fresh.nodes)
        guard scan != .none || image else {
            feed?.stop()
            feed = nil
            cachedWords = nil
            cachedJPEG = nil
            return scene
        }
        guard !fresh.privateFields else { throw DiveError("窗口含有受保护输入框，已停用采集") }
        if image && fresh.truncated { throw DiveError("无法完整核对窗口，已取消发送图像。可切到仅控件文本模式。") }
        if feed == nil {
            let provider = WindowFeed(allowOnePause: !streaming)
            feed = provider
            try await provider.start(pid: pid, bounds: fresh.bounds) { [weak self] in
                guard let self else { throw CancellationError() }
                try self.ready(app, front: !self.preview)
                let root = try AXReader.root(pid)
                guard root.scope == fresh.scope, CFEqual(root.window, fresh.window) else {
                    throw DiveError("等待画面时窗口已变化，请重新选取")
                }
            }
        }
        try ready(app, front: !preview)
        guard let provider = feed else { throw DiveError("窗口采集已停止") }
        let frame = try await provider.observation()
        try ready(app, front: !preview)
        guard provider === feed else { throw DiveError("窗口采集已更换") }
        #if DEBUG
        if fixture != nil {
            print("frame", frame.number, frame.image.width, frame.image.height, "px", probeClock.ms, "ms")
            fflush(stdout)
        }
        #endif
        lastFrame = frame
        scene.revision = String(frame.digest)
        scene.captureResumed = frame.resumed
        if scan != .none {
            if cachedWords?.digest != frame.digest || cachedWords?.mode != scan {
                let words = try await frame.readText(in: fresh.bounds, mode: scan)
                try Task.checkCancellation()
                #if DEBUG
                if fixture != nil {
                    print("OCR count", words.count, probeClock.ms, "ms")
                    fflush(stdout)
                }
                #endif
                cachedWords = (frame.digest, scan, words)
            }
            scene.nodes = combineNodes(scene.nodes, cachedWords?.words ?? [])
        }
        if image && (!streaming || frame.digest != priorDigest) {
            if !streaming, let same = cachedJPEG, same.digest == frame.digest {
                scene.image = same.data
            } else {
                guard let jpeg = await Task.detached(priority: .userInitiated, operation: { frame.jpeg() }).value
                else { throw DiveError("无法编码窗口画面") }
                scene.image = jpeg
                if !streaming { cachedJPEG = (frame.digest, jpeg) }
            }
        }
        try Task.checkCancellation()
        try ready(app, front: !preview)
        let current: AXPage
        if scene.image != nil || frame.resumed {
            current = try await Task.detached(priority: .userInitiated) { try AXReader.scan(pid) }.value
            try Task.checkCancellation()
            try ready(app, front: !preview)
            guard !current.privateFields, !current.truncated else { throw DiveError("共享期间出现受保护的控件，已终止发送") }
            if frame.resumed && current.nodes != fresh.nodes {
                throw DiveError("恢复采集期间控件已变化，请重新定位")
            }
        } else {
            current = try AXReader.root(pid)
        }
        guard current.scope == fresh.scope, CFEqual(current.window, fresh.window) else {
            throw DiveError("识别期间窗口已变化，请重新定位")
        }
        let latest = try await provider.observation()
        try ready(app, front: !preview)
        guard provider === feed else { throw DiveError("窗口采集已更换") }
        if !streaming && (latest.digest != frame.digest || latest.resumed != frame.resumed) {
            // Retry observation once after a redraw. No action may be repeated.
            guard retry else { throw DiveError("画面持续变化，请等待界面稳定后重试") }
            return try await observe(vision: vision, image: image, retry: false)
        }
        return scene
    }

    func point(_ spot: Spot) throws {
        guard let app, let page, let lastFrame else { throw DiveError("本轮没有可标注的窗口画面") }
        #if DEBUG
        if fixture != nil { throw DiveError("隔离网页测试不绘制桌面标注") }
        #endif
        guard app.isActive else { throw DiveError("请将目标窗口置于前台，再用悬浮栏发起标注") }
        let root = try AXReader.root(page.pid)
        try ready(app)
        guard root.scope == page.scope, CFEqual(root.window, page.window), root.bounds == page.bounds,
            feed?.latest?.digest == lastFrame.digest
        else { throw DiveError("画面已经变化，未显示旧标注") }
        showingNumbers = false
        try marks.point(spot, in: root.bounds)
        marks.bind(page.pid)
    }

    func label(_ text: String) throws {
        guard let app, let page else { throw DiveError("请先选择桌面应用") }
        guard app.isActive else { throw DiveError("请将目标应用置于前台，再用浮窗显示标签") }
        let root = try AXReader.root(page.pid)
        try ready(app)
        guard root.scope == page.scope, CFEqual(root.window, page.window),
            lastFrame == nil || lastFrame?.digest == feed?.latest?.digest
        else { throw DiveError("窗口或画面已改变，未显示标签") }
        #if DEBUG
        if fixture != nil { throw DiveError("隔离网页测试不绘制桌面标注") }
        #endif
        showingNumbers = false
        try marks.label(text, in: root.bounds)
        marks.bind(page.pid)
    }

    func mark(_ items: [Node], numbered: Bool) throws {
        showingNumbers = numbered
        if items.contains(where: { $0.kind == .vision }) {
            guard let lastFrame, let frame = feed?.latest, lastFrame.digest == frame.digest,
                lastFrame.resumed == frame.resumed
            else { throw DiveError("文字所在画面已变化，请重新识别") }
        }
        #if DEBUG
        if fixture != nil { return }
        #endif
        guard let app, let page, app.isActive else { throw DiveError("目标不在前台，未显示高亮。请先切到目标应用，再从浮窗标注。") }
        let current = try AXReader.root(page.pid)
        try ready(app)
        guard current.scope == page.scope, CFEqual(current.window, page.window) else {
            throw DiveError("窗口已变化，未显示高亮")
        }
        marks.show(items, numbered: numbered)
        marks.bind(page.pid)
    }

    private func launch(_ name: String) async throws {
        guard let bundle = Policy.launchTargets[name.folded],
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle)
        else { throw DiveError("此应用不可用") }
        resetObservation()
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        let target = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
        try Task.checkCancellation()
        guard target.bundleIdentifier?.lowercased() == bundle.lowercased() else { throw DiveError("应用标识不匹配") }
        try await activate(target)
        try Task.checkCancellation()
        app = target
        onLaunch(target)
    }

    var supportsNamedEdits: Bool { true }
    func prepareWrite(to field: Node, whole: Bool) throws {
        editProof = nil
        guard let page, let item = page.elements[field.id], field.kind == .field, !AXReader.secure(item) else {
            throw DiveError("原输入框不可用")
        }
        if whole {
            var writable = DarwinBoolean(false)
            guard !page.truncated,
                !page.privateFields,
                AXUIElementIsAttributeSettable(item, kAXValueAttribute as CFString, &writable) == .success,
                writable.boolValue
            else { throw DiveError("该窗口不支持可核实的整段替换。请单独聚焦普通输入框后再输入。") }
        } else if page.focused != item {
            throw DiveError("原输入框焦点已变更")
        }
        let value = AXReader.get(item, kAXValueAttribute) as? String
        editProof = try TextEditProof(
            selection: whole ? TextEditProof.all(value) : AXReader.selectedRange(item), text: value)
    }

    func apply(_ step: Intent, to target: Node?, in scene: Scene) async throws {
        try Task.checkCancellation()
        guard !preview else { throw DiveError("预览模式不允许执行") }
        await Task.yield()
        try Task.checkCancellation()
        if step.op == .launch {
            try await launch(step.value)
            return
        }
        guard let app, let page else { throw DiveError("请先选择桌面应用") }
        try ready(app)
        let pid = app.processIdentifier
        let current = try AXReader.root(pid)
        guard current.scope == scene.scope, CFEqual(current.window, page.window) else {
            throw DiveError("窗口已变化，未执行旧指令")
        }
        let element = target.flatMap { page.elements[$0.id] }
        if let target, target.kind != .vision {
            guard let element, !AXReader.secure(element), AXReader.node(element, id: target.id, page: current) == target
            else {
                throw DiveError("控件位置或状态已变化，未执行旧指令")
            }
        }
        if step.op == .key || step.op == .type {
            guard current.focused == page.focused else { throw DiveError("焦点已改变，请重试") }
        }
        priorFocus = current.focused
        expectedValue = nil
        if target?.kind == .vision || scene.image != nil {
            guard let frame = feed?.latest, frame.resumed == scene.captureResumed,
                scene.revision == String(frame.digest),
                frame.number == lastFrame?.number || frame.digest == lastFrame?.digest
            else {
                throw DiveError("识别画面已变化，需重新定位")
            }
        }
        try ready(app)
        switch step.op {
        case .click where target?.kind == .vision:
            guard let target else { throw DiveError("缺少文字目标") }
            try NativeInput.point(CGPoint(x: target.frame.midX, y: target.frame.midY), pid: pid, window: current.window)
        case .focus where target?.kind == .field, .click where target?.kind == .field:
            if let element, current.focused == element { break }
            guard let element, target?.kind == .field,
                AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success
            else {
                throw DiveError("无法聚焦这个文本框")
            }
        case .click:
            guard let element, target?.kind != .label,
                AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
            else {
                throw DiveError("此控件不支持直接点击。可以开启窗口识别后重试。")
            }
        case .type:
            let whole = step.replacing != nil
            guard let element, !AXReader.secure(element), target?.kind == .field,
                whole ? step.replacing == target?.label : current.focused == element
            else { throw DiveError("没有可写的普通文本框") }
            guard let proof = editProof else { throw DiveError("暂未核实输入位置") }
            editProof = nil
            if let name = step.replacing {
                let fresh = try AXReader.scan(pid)
                guard !fresh.privateFields, !fresh.truncated, fresh.scope == scene.scope,
                    CFEqual(fresh.window, current.window),
                    let field = try? Scene(scope: fresh.scope, nodes: fresh.nodes).resolve(name, for: .focus),
                    field == target, fresh.elements[field.id] == element
                else { throw DiveError("确认期间字段已改变，未替换") }
            }
            let value = AXReader.get(element, kAXValueAttribute) as? String
            let range = whole ? TextEditProof.all(value) : AXReader.selectedRange(element)
            expectedValue = try proof.validatedReplacement(range, in: value, with: step.value)
            try ready(app)
            // WebKit can accept AXValue without changing the field until
            // its own selection is active. Never send a global select-all.
            if whole, let target, AXReader.selectAll(element) {
                let timer = Stopwatch()
                while AXReader.selectedRange(element) != range && timer.ms < 240 {
                    try await sleepMS(10)
                }
                let latest = try AXReader.root(pid)
                try ready(app)
                guard latest.scope == scene.scope, CFEqual(current.window, latest.window),
                    !AXReader.secure(element),
                    let after = AXReader.node(element, id: target.id, page: latest),
                    after.label == target.label, after.frame == target.frame, after.kind == .field,
                    try proof.validatedReplacement(
                        AXReader.selectedRange(element), in: AXReader.get(element, kAXValueAttribute) as? String,
                        with: step.value) == expectedValue
                else { throw DiveError("选区或目标已变化，未执行") }
            }
            let attribute = whole ? kAXValueAttribute : kAXSelectedTextAttribute
            guard AXUIElementSetAttributeValue(element, attribute as CFString, step.value as CFString) == .success
            else {
                throw DiveError("应用不支持直接写入，未改动剪贴板")
            }
        case .key:
            if step.value == "cmd+a", let focused = current.focused, AXReader.selectAll(focused) { break }
            #if DEBUG
            if fixture != nil { throw DiveError("隔离测试不会注入系统键盘事件") }
            #endif
            try NativeInput.key(step.value, pid: pid)
        case .scroll:
            try NativeInput.point(
                CGPoint(x: page.bounds.midX, y: page.bounds.midY), pid: pid, window: current.window, scroll: step.value)
        default: throw DiveError("未识别的桌面动作")
        }
        marks.linger(160)
    }

    func verify(_ step: Intent, target: Node?, before: Scene) async throws -> ResultCheck {
        guard let app else { return .unknown }
        if step.op == .launch {
            return app.isActive ? .verified("已在前台") : .unknown
        }
        guard let page else { return .unknown }
        let pid = page.pid
        let timer = Stopwatch()
        defer { expectedValue = nil }
        var checks = 0
        while timer.ms < 1250 {
            try await sleepMS(checks == 0 ? 24 : 85)
            try ready(app)
            checks += 1
            let current = try AXReader.root(pid)
            if !CFEqual(page.window, current.window) {
                if step.op == .type || step.op == .focus || target?.kind == .toggle { return .unknown }
                return .observed("前台窗口已改变")
            }
            // A redraw or unrelated focus change cannot establish that
            // this switch changed. Keep waiting for a known opposite value.
            if let target, target.kind == .toggle {
                guard !target.state.isEmpty, let element = page.elements[target.id] else { return .unknown }
                if let updated = AXReader.node(element, id: target.id, page: current),
                    updated.confirmsToggle(from: target)
                {
                    return .verified("开关状态已变更")
                }
                continue
            }
            if let target, let element = page.elements[target.id] {
                if step.op == .type {
                    guard !AXReader.secure(element) else { return .unknown }
                    if let value = AXReader.get(element, kAXValueAttribute) as? String,
                        value == expectedValue
                    {
                        return .verified("文本已写入")
                    }
                    continue
                }
                if target.kind == .field {
                    if current.focused == element { return .verified("焦点已命中") }
                    continue
                }
            }
            if step.op == .key, let field = current.focused, step.value == "cmd+a",
                let all = AXReader.get(field, kAXValueAttribute) as? String,
                AXReader.selectedRange(field) == NSRange(location: 0, length: all.utf16.count)
            {
                return .verified("已全选")
            }
            if current.focused != priorFocus { return .observed("焦点已变化") }
            if let old = lastFrame, let new = feed?.latest, new.number > old.number, new.digest != old.digest {
                return .observed("画面已更新")
            }
            if checks == 1 || checks % 3 == 0 {
                let fresh = try await Task.detached(priority: .userInitiated) { try AXReader.scan(pid) }.value
                try Task.checkCancellation()
                try ready(app)
                if fresh.nodes != page.nodes { return .observed("控件已更新") }
            }
        }
        return .unknown
    }

    private func resetObservation() {
        feed?.stop()
        feed = nil
        lastFrame = nil
        cachedWords = nil
        cachedJPEG = nil
        page = nil
        editProof = nil
        expectedValue = nil
        priorFocus = nil
    }
    func finish(keepMarks: Bool) {
        takeover.remove()
        resetObservation()
        if keepMarks { marks.linger(showingNumbers ? 12_000 : 4000) } else { marks.clear() }
    }
}
