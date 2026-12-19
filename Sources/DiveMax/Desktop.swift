import AppKit

/// The conversation owns its live producer. Each task keeps its own AX
/// bindings, edit proofs and planning frame. Sharing a frame producer gives
/// no approval and can never follow a different process, window or geometry.
struct WindowCaptureLease {
    private let pid: pid_t
    private let window: AXUIElement
    private let bounds: CGRect
    private let source: WindowFeed

    init?(_ source: WindowFeed, for page: AXPage) {
        guard !page.privateFields, !page.truncated, !page.bounds.isEmpty, source.canShareLive else { return nil }
        pid = page.pid
        window = page.window
        bounds = page.bounds
        self.source = source
    }

    func borrow(for page: AXPage) throws -> WindowFeed {
        guard pid == page.pid, CFEqual(window, page.window), bounds == page.bounds,
            !page.privateFields, !page.truncated, source.canShareLive
        else {
            throw DiveError("连续对话的共享画面已失效，请重新选择窗口")
        }
        return source
    }

    func owns(_ provider: WindowFeed) -> Bool { source === provider }
}

@MainActor
final class Desktop: Surface {
    let sandbox = false
    private let marks: Marks
    private let takeover: Takeover
    private let preview: Bool
    private let onLaunch: (NSRunningApplication) -> Void
    private(set) var app: NSRunningApplication?
    private var feed: WindowFeed?
    private let shared: WindowCaptureLease?

    var pictureSignal: RevisionSignal? { feed?.pictures }

    var liveProducer: WindowCaptureLease? {
        guard shared == nil, let page, let feed else { return nil }
        return WindowCaptureLease(feed, for: page)
    }

    private func releaseFeed() {
        if let feed, shared?.owns(feed) != true { feed.stop() }
        feed = nil
    }
    private var page: AXPage?
    private var cachedWords: (digest: Int, mode: TextScan, words: [Node])?
    private var cachedJPEG: (digest: Int, data: Data)?
    private var lastFrame: Frame?
    // Keep one reference for planning rather than allowing multiple tiny
    // differences to accumulate. lastFrame always remains the raw capture.
    private var planningFrame: Frame?
    private var similarRawDigest: Int?

    private func matchesPlanningFrame(_ raw: Frame, bounds: CGRect) -> Bool {
        guard let reference = planningFrame, reference.resumed == raw.resumed else { return false }
        if reference.digest == raw.digest || similarRawDigest == raw.digest { return true }
        guard raw.onlyDecorationNoise(since: reference, in: bounds) else { return false }
        similarRawDigest = raw.digest
        return true
    }
    private var editProof: TextEditProof?
    private var expectedValue: String?
    private var pendingWrites = PendingWrites<AXUIElement>()
    private var showingNumbers = false
    private var priorFocus: AXUIElement?
    private let allowVisualAreas: Bool
    private var contours: (revision: Int, areas: [CGRect])?
    private(set) var proposedAreas = [Node]()

    init(
        target: NSRunningApplication?, marks: Marks, preview: Bool,
        shared: WindowCaptureLease? = nil, allowVisualAreas: Bool = false, reviewing: @escaping () -> Bool,
        onStop: @escaping () -> Void,
        onLaunch: @escaping (NSRunningApplication) -> Void = { _ in }
    ) {
        app = target
        self.shared = shared
        self.allowVisualAreas = allowVisualAreas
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
    func testIsBorrowing(_ owner: WindowCaptureLease) -> Bool {
        guard let feed, let shared else { return false }
        return shared.owns(feed) && owner.owns(feed)
    }

    // Only the child fixture may run without activating a real target.
    private var fixture: Process?
    private let probeClock = Stopwatch()
    var fixturePoint: ((CGPoint) throws -> Void)?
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
            try MicrophoneCapture.checkInput()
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
                    try MicrophoneCapture.checkInput()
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
        try MicrophoneCapture.check()
        #if DEBUG
        if let fixture, fixture.isRunning, fixture.processIdentifier == app.processIdentifier { return }
        #endif
        guard Self.allowed(app) && (!front || app.isActive) else { throw DiveError("前台应用已切换，已停止") }
    }

    private let watch = AXWatch()
    private var afterInputRevision: String?

    // Animation can outlive the first capture. A retry has to re-read
    // everything without retaining old JPEGs, extending a permission, or
    // issuing input. Never retry scope changes or loss of capture here.
    struct Redraw: Error {
        let message: String

        static func delay(attempt: Int, image: Bool, elapsedMS: Int) -> Int? {
            let delays = image ? [60, 120, 240, 320, 380] : [60]
            guard delays.indices.contains(attempt), elapsedMS >= 0,
                elapsedMS <= 1400 - delays[attempt]
            else { return nil }
            return delays[attempt]
        }
    }

    func observe(vision: TextScan, image: Bool) async throws -> Scene {
        var attempt = 0
        var changing: Stopwatch?
        while true {
            do {
                return try await sample(vision: vision, image: image, streaming: false)
            } catch let redraw as Redraw {
                try Task.checkCancellation()
                if changing == nil { changing = Stopwatch() }
                guard let delay = Redraw.delay(attempt: attempt, image: image, elapsedMS: changing?.ms ?? 0)
                else { throw DiveError(redraw.message) }
                attempt += 1
                try await sleepMS(delay)
            }
        }
    }

    // A lightweight watcher may cancel a cloud request, but must never
    // replace the page bindings or the text selection proof used by apply.
    func planIsStale(_ evidence: Scene) async throws -> Bool {
        guard let app, let page else { throw DiveError("任务窗口不可用") }
        try ready(app, front: !preview)
        let pid = app.processIdentifier
        let current = try await watch.read(pid)
        try ready(app, front: !preview)
        guard current.scope == evidence.scope, CFEqual(page.window, current.window) else {
            throw DiveError("任务窗口发生变化，已停止")
        }
        if evidence.image != nil && (current.privateFields || current.truncated) {
            throw DiveError("画面共享条件已改变，已停止")
        }
        if !evidence.revision.isEmpty {
            guard let frame = feed?.latest, frame.resumed == evidence.captureResumed else { return true }
            if let reference = planningFrame {
                guard String(reference.digest) == evidence.revision,
                    matchesPlanningFrame(frame, bounds: current.bounds)
                else { return true }
            } else if String(frame.digest) != evidence.revision {
                return true
            }
        }
        return current.nodes != page.nodes || current.truncated != page.truncated || current.bounds != evidence.bounds
    }

    // Streaming frames are context, never use them as authorization to click.
    // Compare before JPEG encoding, including on a moving or blinking canvas.
    func liveFrame() async throws -> Scene {
        try await sample(vision: .none, image: true, streaming: true)
    }

    func currentFrame() throws -> Frame {
        guard let frame = feed?.latest else { throw DiveError(feed?.error ?? "未收到有效画面") }
        return frame
    }

    private func checkWrites(in page: AXPage) throws {
        guard !pendingWrites.isEmpty else { return }
        try pendingWrites.validate { field in
            guard page.elements.values.contains(field), !AXReader.secure(field) else { return nil }
            return AXReader.get(field, kAXValueAttribute) as? String
        }
    }

    private func sample(vision: TextScan, image: Bool, streaming: Bool) async throws -> Scene {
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
        try checkWrites(in: fresh)
        page = fresh
        var scene = Scene(scope: fresh.scope, nodes: fresh.nodes, truncated: fresh.truncated, bounds: fresh.bounds)
        #if DEBUG
        if fixture != nil { scene.inputs = [.click, .focus, .type, .adjust] }
        #endif
        let priorDigest = lastFrame?.digest
        lastFrame = nil
        let scan = vision.afterControls(fresh.nodes)
        if !image || streaming || scan != .none {
            planningFrame = nil
            similarRawDigest = nil
        }
        guard scan != .none || image else {
            releaseFeed()
            cachedWords = nil
            cachedJPEG = nil
            return scene
        }
        guard !fresh.privateFields else { throw DiveError("窗口含有受保护输入框，已停用采集") }
        if image && fresh.truncated { throw DiveError("无法完整核对窗口，已取消发送图像。可切到仅控件文本模式。") }
        if let shared, !streaming {
            // A stopped or paused session cannot turn into a new capture.
            // Revalidate even when a previous observation borrowed it.
            feed = try shared.borrow(for: fresh)
        } else if feed == nil {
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
        let frame: Frame
        if !streaming && image && (priorDigest == nil || afterInputRevision != nil) {
            let prior = afterInputRevision
            afterInputRevision = nil
            frame = try await provider.settled(after: prior)
        } else {
            frame = try await provider.observation()
        }
        try ready(app, front: !preview)
        guard provider === feed else { throw DiveError("窗口采集已更换") }
        #if DEBUG
        if fixture != nil, !streaming {
            print("frame", frame.number, frame.image.width, frame.image.height, "px", probeClock.ms, "ms")
            fflush(stdout)
        }
        #endif
        lastFrame = frame
        if image && !streaming && scan == .none && !matchesPlanningFrame(frame, bounds: fresh.bounds) {
            planningFrame = frame
            similarRawDigest = nil
        }
        let visual = planningFrame ?? frame
        scene.revision = String(visual.digest)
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
            if !streaming, let same = cachedJPEG, same.digest == visual.digest {
                scene.image = same.data
            } else {
                guard let jpeg = await Task.detached(priority: .userInitiated, operation: { visual.jpeg() }).value
                else { throw DiveError("无法编码窗口画面") }
                scene.image = jpeg
                if !streaming { cachedJPEG = (visual.digest, jpeg) }
            }
        }
        proposedAreas = []
        if allowVisualAreas, !streaming, image, scan == .none, !frame.resumed, scene.image != nil {
            if contours?.revision != visual.digest {
                let bounds = fresh.bounds
                let boxes = await Task.detached(priority: .userInitiated) { VisualAreas.detect(visual, in: bounds) }
                    .value
                try Task.checkCancellation()
                contours = (visual.digest, boxes)
            }
            proposedAreas = VisualAreas.targets(contours?.areas ?? [], in: scene)
            scene.nodes += proposedAreas
        }
        try Task.checkCancellation()
        try ready(app, front: !preview)
        let current: AXPage
        if scene.image != nil || frame.resumed {
            current = try await Task.detached(priority: .userInitiated) { try AXReader.scan(pid) }.value
            try Task.checkCancellation()
            try ready(app, front: !preview)
            guard !current.privateFields, !current.truncated else { throw DiveError("共享期间出现受保护的控件，已终止发送") }
            guard current.scope == fresh.scope, CFEqual(current.window, fresh.window) else {
                throw DiveError("识别期间窗口已变化，请重新定位")
            }
            if current.nodes != fresh.nodes {
                // Animation changes AX frames after an expansion. The video
                // upload never confers input authority. Planning, by contrast,
                // needs a complete stable pair of observations.
                if !streaming || frame.resumed {
                    guard !frame.resumed else { throw DiveError("采集期间控件已变化，请重新定位") }
                    throw Redraw(message: "采集期间控件持续变化，请重新定位")
                }
                scene.nodes = current.nodes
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
            // Retry observation after a redraw. No action may be repeated.
            guard latest.resumed == frame.resumed else { throw DiveError("窗口采集曾中断，请重新定位") }
            throw Redraw(message: "画面持续变化，请等待界面稳定后重试")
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
        try MicrophoneCapture.checkInput()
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

    // Some steppers acknowledge setting AXValue without changing their
    // backing model. Prefer the native signed step only for a small interval,
    // checking the value and the full control list before each next input.
    private func adjust(
        _ element: AXUIElement, target: Node, to amount: Int,
        page: AXPage, app: NSRunningApplication
    ) async throws {
        guard let start = Int(target.state), AXReader.canAdjust(element, to: amount, sliderRange: target.sliderRange),
            AXReader.number(element) == start
        else { throw DiveError("数值范围或当前值有变化，已停止") }
        let sign = amount > start ? 1 : -1
        let action = sign > 0 ? kAXIncrementAction : kAXDecrementAction
        var actions: CFArray?
        let relative =
            AXUIElementCopyActionNames(element, &actions) == .success && (actions as? [String] ?? []).contains(action)
        // Slider increments may be non-unit ticks or percentages. Send
        // one absolute value, never repeated gestures or a corrective write.
        guard target.sliderRange == nil, relative, AXReader.useUnitSteps(from: start, to: amount) else {
            try MicrophoneCapture.checkInput()
            guard
                AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, NSNumber(value: amount))
                    == .success
            else { throw DiveError("应用不接受直接调整数值，未重复尝试") }
            return
        }
        guard let index = page.nodes.firstIndex(of: target) else { throw DiveError("当前数值控件不可验证") }
        var expected = page.nodes
        for value in stride(from: start, to: amount, by: sign) {
            try ready(app)
            if value != start {
                let fresh = try AXReader.scan(page.pid)
                try ready(app)
                guard fresh.scope == page.scope, CFEqual(page.window, fresh.window), fresh.nodes == expected,
                    fresh.elements[target.id] == element, !fresh.privateFields, !fresh.truncated
                else { throw DiveError("调整期间界面有变化，已暂停，请核对此前的数值") }
            }
            guard !AXReader.secure(element), AXReader.number(element) == value else {
                throw DiveError("当前控件无法继续调整，请核对数值")
            }
            try MicrophoneCapture.checkInput()
            guard AXUIElementPerformAction(element, action as CFString) == .success
            else { throw DiveError("当前控件无法继续调整，请核对数值") }
            let wait = Stopwatch()
            while AXReader.number(element) == value && wait.ms < 300 { try await sleepMS(14) }
            guard AXReader.number(element) == value + sign else {
                throw DiveError("数值步长或结果与预期不一致，已暂停")
            }
            expected[index].state = String(value + sign)
            await Task.yield()
        }
    }

    func apply(_ step: Intent, to target: Node?, in scene: Scene) async throws {
        try Task.checkCancellation()
        guard !preview else { throw DiveError("预览模式不允许执行") }
        await Task.yield()
        try await MicrophoneCapture.waitForOnset()
        #if DEBUG
        if fixture != nil && ![.click, .focus, .type, .adjust].contains(step.op) {
            throw DiveError("此输入不能用于隔离窗口")
        }
        #endif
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
        if let target, target.kind != .vision, !target.visualArea {
            guard let element, !AXReader.secure(element), AXReader.node(element, id: target.id, page: current) == target
            else {
                throw DiveError("控件位置或状态已变化，未执行旧指令")
            }
        }
        if step.op == .key || step.op == .type {
            guard current.focused == page.focused else { throw DiveError("焦点已改变，请重试") }
        }
        // A web app can rewrite a value after blur without altering any
        // AX label or even the character count. Check again after approval.
        try checkWrites(in: page)
        priorFocus = current.focused
        expectedValue = nil
        if target?.kind == .vision || scene.image != nil {
            guard let frame = feed?.latest, frame.resumed == scene.captureResumed,
                scene.revision == String(planningFrame?.digest ?? frame.digest),
                frame.number == lastFrame?.number || frame.digest == lastFrame?.digest
            else {
                // At this point no input has been issued. Only this explicit
                // pre-dispatch failure permits retrying the observation.
                throw InputNotSent()
            }
        }
        try ready(app)
        try MicrophoneCapture.checkInput()
        switch step.op {
        case .adjust:
            guard let element, let target, target.kind == .number, let amount = step.amount else {
                throw DiveError("缺少数值设置")
            }
            try await adjust(element, target: target, to: amount, page: page, app: app)
        case .click where target?.visualArea == true:
            guard allowVisualAreas, let target, element == nil, scene.nodes.contains(target),
                proposedAreas.contains(target), step.value == "#\(target.id)", scene.image != nil,
                let reference = planningFrame, let frame = feed?.latest, !frame.resumed,
                scene.revision == String(reference.digest), matchesPlanningFrame(frame, bounds: current.bounds),
                !current.privateFields, !page.truncated, !page.privateFields, current.bounds == page.bounds
            else { throw InputNotSent() }
            let point = CGPoint(x: target.frame.midX, y: target.frame.midY)
            #if DEBUG
            if fixture != nil {
                guard let fixturePoint else { throw DiveError("测试窗口未连接图形输入") }
                try fixturePoint(CGPoint(x: point.x - page.bounds.minX, y: point.y - page.bounds.minY))
                break
            }
            #endif
            try NativeInput.point(point, pid: pid, window: current.window, canvasOnly: true)
        case .click where target?.kind == .button && target?.help == "listOption":
            // Set an actual option on the revalidated child. A coordinate
            // click could land under the scrolled list and activate a button.
            guard let element, target?.state == "",
                AXUIElementSetAttributeValue(element, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success
            else { throw DiveError("没有选中这个列表项，请检查列表是否已变化。") }
        case .click where target?.kind == .vision:
            guard let target else { throw DiveError("缺少文字目标") }
            try NativeInput.point(CGPoint(x: target.frame.midX, y: target.frame.midY), pid: pid, window: current.window)
        case .click where target?.kind == .field && target?.state == "picker":
            guard let element, AXUIElementPerformAction(element, kAXPressAction as CFString) == .success else {
                throw DiveError("无法打开此选择器")
            }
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
            let boundEmpty = target.map { $0.state == "empty" && step.replacing == "#\($0.id)" } ?? false
            guard let element, !AXReader.secure(element), target?.kind == .field,
                whole ? (boundEmpty || step.replacing == target?.label) : current.focused == element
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
            if step.replacing?.hasPrefix("#") == true, value != "" {
                throw DiveError("指定字段已有内容，没有覆盖")
            }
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
            try MicrophoneCapture.checkInput()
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
            #if DEBUG
            if fixture != nil { throw DiveError("隔离测试不能发送系统滚动事件") }
            #endif
            try NativeInput.point(
                CGPoint(x: page.bounds.midX, y: page.bounds.midY), pid: pid, window: current.window, scroll: step.value)
        default: throw DiveError("未识别的桌面动作")
        }
        // A submit can navigate away or clear the form. From this point
        // the task must be verified using a new external acknowledgement.
        if Policy.mayCommit(step, target: target) { pendingWrites.clear() }
        marks.linger(160)
    }

    func verify(_ step: Intent, target: Node?, before: Scene) async throws -> ResultCheck {
        if before.image != nil, let lastFrame { afterInputRevision = String(lastFrame.digest) }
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
                    return .verified(updated.state == "on" ? "开关已开启 (on)" : "开关已关闭 (off)")
                }
                continue
            }
            if let target, let element = page.elements[target.id] {
                if step.op == .adjust, target.kind == .number, let value = step.amount {
                    if target.sliderRange != nil {
                        if let updated = AXReader.node(element, id: target.id, page: current),
                            updated.confirmsSlider(from: target, amount: value)
                        {
                            return .verified("滑杆数值已核对 " + String(value))
                        }
                        continue
                    }
                    if !AXReader.secure(element), AXReader.number(element) == value {
                        return .verified("数值已核对 " + String(value))
                    }
                    continue
                }
                if step.op == .click, target.kind == .button,
                    let after = AXReader.node(element, id: target.id, page: current),
                    after.kind == target.kind, after.label == target.label, after.state != target.state
                {
                    if after.state == "current" { return .verified("对应页面已打开 (current)") }
                    if after.state == "selected" { return .verified("控件已选中 (selected)") }
                    if after.state == "visually-selected" { return .observed("链接呈选中样式") }
                }
                if step.op == .type {
                    guard !AXReader.secure(element) else { return .unknown }
                    if let value = AXReader.get(element, kAXValueAttribute) as? String,
                        value == expectedValue
                    {
                        try pendingWrites.remember(element, value: value)
                        return .verified("文本已写入")
                    }
                    continue
                }
                if target.kind == .field && target.state != "picker" {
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
        proposedAreas = []
        contours = nil
        watch.invalidate()
        releaseFeed()
        lastFrame = nil
        afterInputRevision = nil
        planningFrame = nil
        similarRawDigest = nil
        cachedWords = nil
        cachedJPEG = nil
        page = nil
        pendingWrites.clear()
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
