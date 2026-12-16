#if DEBUG
import AppKit
import WebKit
import CryptoKit

/// Both clients see the very same local WebKit page, screenshot and button
/// list. Only DOM clicks inside #stage are possible. No accessibility,
/// screen recording, browser session or system input API participates.
@MainActor
final class WebTrial: Surface {
    private let view: WKWebView
    private let directory: URL
    let sandbox = true
    private var scene = Scene(scope: "board", nodes: [])
    private var started: Stopwatch?
    private var touches: [[String: Any]] = []
    private var frames = [String]()
    private var end: [String: Any]?
    private var pageScore: [String: Any]?
    private var stop: () -> Void = {}

    init(_ view: WKWebView, folder: URL) {
        self.view = view
        self.directory = folder
    }

    private func script(_ script: String, arguments: [String: Any]) async throws -> Any {
        try await withCheckedThrowingContinuation { completion in
            view.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { result in
                completion.resume(with: result)
            }
        }
    }
    static func run() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let client = env["DIVE_CLIENT"], ["dive", "opensky"].contains(client),
            let id = env["DIVE_RUN"], UUID(uuidString: id) != nil,
            let layout = env["DIVE_LAYOUT"], ["A", "B", "C"].contains(layout),
            let key = env["DIVE_LOOPBACK_TOKEN"], let goal = env["DIVE_GOAL"],
            let model = env["DIVE_MODEL"], CloudSettings.available.contains(model),
            let port = UInt16(env["DIVE_TRIAL_PORT"] ?? "")
        else { throw DiveError("测试参数不完整") }
        let before = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let bounds = NSRect(x: 0, y: 0, width: 1000, height: 600)
        let host = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        let web = ArenaCheck.browser(bounds)
        host.contentView = web
        defer {
            web.stopLoading()
            host.orderOut(nil)
        }
        let watch = Stopwatch()
        while web.isLoading && watch.ms < 8000 { try await sleepMS(18) }
        guard web.url?.standardizedFileURL == ArenaCheck.file.standardizedFileURL else { throw DiveError("未载入本地测试页") }
        let root = URL(fileURLWithPath: ".build/board-" + id)
        let trial = WebTrial(web, folder: root)
        // The clock is still running. Hide it to keep both JPEGs identical.
        _ = try await trial.script(
            """
            el('seed').value=layout;current=1;ready();
            el('course').style.cssText='position:fixed;inset:0;z-index:1000;box-sizing:border-box;min-height:0;background:#141e2b;border-radius:0';
            el('timer').style.visibility='hidden';
            await document.fonts.ready;
            return true;
            """, arguments: ["layout": layout])
        try await sleepMS(90)
        try await trial.capture()
        guard trial.scene.nodes.count == 1 else { throw DiveError("起跑按钮不可用") }
        if client == "dive" {
            let pilot = Pilot()
            let opts = ModelOptions(
                endpoint: "http://127.0.0.1:\(port)/v1/chat/completions", model: model, token: key, shareImage: true)
            trial.stop = { [weak pilot] in pilot?.cancel("网页已评分") }
            pilot.submit(goal, to: trial, options: RunOptions(pace: .fast, planner: HTTPPlanner(options: opts)))
            try await Bench.waitFor(pilot)
        } else {
            try await trial.pipe()
        }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == before else {
            throw DiveError("前台已变化，测试无效")
        }
        let result: [String: Any] = [
            "client": client, "clicks": trial.touches, "frames": trial.frames,
            "score": trial.pageScore ?? [:], "end": trial.end ?? ["outcome": "incomplete"], "foreground": true,
        ]
        try JSONSerialization.data(withJSONObject: result, options: .sortedKeys)
            .write(to: root.appendingPathComponent("receipt.json"), options: .atomic)
    }

    private func capture() async throws {
        guard frames.count < 2, view.url?.standardizedFileURL == ArenaCheck.file.standardizedFileURL else {
            throw DiveError("只验收本地网页的两次观察")
        }
        let positions = try await view.evaluateJavaScript(
            """
            [...document.querySelectorAll('#stage button:not(:disabled)')].map(b=>{
                const r=b.getBoundingClientRect();
                return {title:b.textContent,x:r.x*1000/innerWidth,y:r.y*1000/innerHeight,
                    w:r.width*1000/innerWidth,h:r.height*1000/innerHeight}
            })
            """)
        guard let controls = positions as? [[String: Any]], !controls.isEmpty else { throw DiveError("测试页没有可见按钮") }
        let nodes = try controls.enumerated().map { index, item in
            guard let name = item["title"] as? String, let x = item["x"] as? Double, let y = item["y"] as? Double,
                let w = item["w"] as? Double, let h = item["h"] as? Double
            else { throw DiveError("按钮位置无效") }
            return Node(id: index + 1, label: name, kind: .button, frame: CGRect(x: x, y: y, width: w, height: h))
        }
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = NSNumber(value: 1000 / (view.window?.backingScaleFactor ?? 1))
        let image = try await view.takeSnapshot(configuration: config)
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
            let data = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.85]), data.count < 200000
        else { throw DiveError("内置网页图像无效") }
        let n = frames.count
        scene = Scene(scope: "board", nodes: nodes, revision: String(n), image: data)
        let observation = try HTTPPlanner.observation(goal: "", scene: scene, history: [])
        let hint = try HTTPPlanner.json(["observations": observation["observations"] ?? []])
        try data.write(to: directory.appendingPathComponent("\(n).jpg"), options: .atomic)
        try Data(hint.utf8).write(to: directory.appendingPathComponent("\(n).json"), options: .atomic)
        frames.append(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }

    func start() async throws {}
    func observe(vision: TextScan, image: Bool) async throws -> Scene {
        guard end == nil else { throw CancellationError() }
        if started == nil { started = Stopwatch() }
        var current = scene
        if !image { current.image = nil }
        return current
    }
    func mark(_ items: [Node], numbered: Bool) {}
    func finish(keepMarks: Bool) {}
    func apply(_ step: Intent, to target: Node?, in scene: Scene) async throws {
        guard step.op == .click, let target, self.scene.nodes.contains(target) else { throw DiveError("只允许点击本轮按钮") }
        try await press(x: target.frame.midX, y: target.frame.midY)
    }
    func verify(_ step: Intent, target: Node?, before: Scene) async throws -> ResultCheck {
        scene.revision != before.revision ? .observed("网页已更新") : .unknown
    }

    private func press(x: Double, y: Double) async throws {
        guard end == nil, let started, touches.count < 2, (0...1000).contains(x), (0...1000).contains(y) else {
            throw DiveError("测试输入越界")
        }
        let ms = started.ms
        let reply = try await script(
            """
            const b=document.elementFromPoint(x*innerWidth/1000,y*innerHeight/1000)?.closest('#stage button');
            if(!b || b.disabled) return {name:'',outcome:'miss'};
            const name=b.textContent;
            b.click();
            return {name,outcome:phase==='scored'?scores.at(-1).outcome:'active',
                    score:phase==='scored'?scores.at(-1):{}};
            """, arguments: ["x": x, "y": y])
        guard let result = reply as? [String: Any], let name = result["name"] as? String,
            let outcome = result["outcome"] as? String
        else { throw DiveError("没有网页回执") }
        touches.append(["ms": ms, "x": x, "y": y, "button": name])
        if outcome == "active" && touches.count < 2 {
            try await capture()
        } else {
            end = ["outcome": outcome, "ms": started.ms]
            pageScore = result["score"] as? [String: Any]
            stop()
        }
    }

    // The pinned external client is run by the Python test controller. Its
    // stdout can request a screenshot or a single bounded button click.
    private func pipe() async throws {
        for _ in 0..<5 {
            guard let line = await Task.detached(operation: { readLine() }).value, line.utf8.count < 4096,
                let packet = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            else { break }
            var response: [String: Any]
            if packet["frame"] as? Bool == true {
                let current = try await observe(vision: .none, image: true)
                let hint = try String(
                    contentsOf: directory.appendingPathComponent("\(frames.count-1).json"), encoding: .utf8)
                guard let jpeg = current.image else { throw DiveError("缺少网页图像") }
                response = ["image": jpeg.base64EncodedString(), "hint": hint]
            } else if packet["action"] as? String == "click", let x = packet["x"] as? Double,
                let y = packet["y"] as? Double
            {
                try await press(x: x, y: y)
                response = ["done": end != nil]
            } else {
                break
            }
            FileHandle.standardOutput.write(Data((try HTTPPlanner.json(response) + "\n").utf8))
            if end != nil { break }
        }
    }
}
#endif
