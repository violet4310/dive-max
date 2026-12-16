import Foundation

struct LocalFiles {
    let python: URL
    let program: URL
    let weights: URL

    init?(directory: URL, program: URL) {
        python = directory.appendingPathComponent(".local/venv/bin/python")
        weights = directory.appendingPathComponent(".local/model")
        self.program = program
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: python.path),
            fm.isReadableFile(atPath: program.path),
            fm.isReadableFile(atPath: weights.appendingPathComponent("model.safetensors").path)
        else { return nil }
    }

    static var installed: LocalFiles? {
        let bundle = Bundle.main.bundleURL
        if bundle.pathExtension == "app", let entry = Bundle.main.url(forResource: "LocalModel", withExtension: "py") {
            let dist = bundle.deletingLastPathComponent()
            guard dist.lastPathComponent == "dist" else { return nil }
            return LocalFiles(directory: dist.deletingLastPathComponent(), program: entry)
        }
        #if DEBUG
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        return LocalFiles(directory: root, program: root.appendingPathComponent("Resources/LocalModel.py"))
        #else
        return nil
        #endif
    }
}

/// A single local-only lookup. Validate the entire final request and
/// the visible scene (including layout) before using its answer.
struct PendingChoice {
    let packet: String
    let scene: Scene
    let job: Task<String, Error>
    private let began = Stopwatch()

    func applies(to final: String, in current: Scene) -> Bool {
        began.ms < 4500 && final == packet && current.scope == scene.scope && current.nodes == scene.nodes
            && current.revision == scene.revision
    }
}

/// Local MLX selects exactly one visible control. A typed operation and scope
/// come from the host. Screenshots, audio and OS tools never enter this process.
struct LocalPlanner: Planner {
    let worker: MLXWorker
    var pending: PendingChoice? = nil
    let needsImage = false
    let selectsOne = true

    static func request(_ goal: String, scene: Scene, op: String) throws -> String {
        guard !Policy.sensitive(goal) else { throw DiveError("此请求包含敏感内容") }
        let roles: [Node.Kind: String] = [.field: "输入框", .button: "按钮", .toggle: "开关", .label: "标签", .vision: "画面文字"]
        let operation = Op(rawValue: op) ?? .click
        let nodes = scene.nodes.prefix(90).filter { $0.supports(operation) && !Policy.sensitive($0.label) }.map {
            node in
            [
                "id": "#\(node.id)", "name": node.label.brief(80), "role": node.kind.rawValue,
                "help": node.help.isEmpty ? (roles[node.kind] ?? "") : node.help, "state": node.state.brief(40),
            ]
        }
        return try HTTPPlanner.json(
            ["scope": String(scene.scope.hashValue), "goal": goal, "intent": op, "observations": nodes] as [String: Any]
        )
    }
    func prepare(_ scene: Scene) async {
        guard let packet = try? Self.request("", scene: scene, op: "prepare") else { return }
        await worker.prepare(packet)
    }
    func next(goal: String, scene: Scene, history: [String]) async throws -> Intent {
        let op = ModelIntent.classify(goal)
        if op == .answer {
            let selections = scene.nodes.filter { $0.state == "selected" }
            if !selections.isEmpty
                && ["当前", "现在", "哪个", "哪一个", "场景", "selected", "current"].contains(where: goal.folded.contains)
                && !scene.nodes.contains(where: { goal.folded.contains($0.label.folded) && $0.kind == .toggle })
            {
                return Intent(.answer, "当前选中" + selections.map { "「" + $0.label + "」" }.joined(separator: "、"))
            }
        }
        let packet = try Self.request(goal, scene: scene, op: op.rawValue)
        let line: String
        if let pending, pending.applies(to: packet, in: scene),
            let early = try? await withTaskCancellationHandler(
                operation: { try await pending.job.value },
                onCancel: { pending.job.cancel() })
        {
            line = early
            await worker.didReuse()
        } else {
            line = try await worker.ask(packet)
        }
        try Task.checkCancellation()
        let result = try HTTPPlanner.parseAction(line, scene: scene)
        guard [op, .answer, .done, .mark].contains(result.op) else { throw DiveError("本机建议与指令类型不一致") }
        if op == .answer && result.value.hasPrefix("#") {
            let node = try scene.resolve(result.value)
            let state = ["on": "开启", "off": "关闭", "selected": "已选中"][node.state] ?? node.state
            return Intent(.answer, state.isEmpty ? node.hint : "「" + node.label + "」" + state)
        }
        if op == .click && result.op == .click {
            let item = try scene.resolve(result.value)
            if item.kind == .toggle {
                let wantOff = ["不要", "关闭", "移除", "去掉", "不想", "隐藏", "关掉", "禁用", "turnoff"].contains(
                    where: goal.folded.contains)
                let wantOn = ["开启", "打开", "启用", "加上", "增加", "显示", "turnon"].contains(where: goal.folded.contains)
                if (wantOn && item.state == "on") || (wantOff && item.state == "off") {
                    return Intent(.done, "当前开关已经满足要求")
                }
            }
        }
        return result
    }
}

private final class ReplyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = Data()
    private var closed = false

    func receive(_ data: Data) {
        lock.withLock {
            if data.isEmpty || bytes.count + data.count > 32768 { closed = true } else { bytes.append(data) }
        }
    }
    func read() throws -> String? {
        try lock.withLock {
            if let end = bytes.firstIndex(of: 10) {
                let value = String(decoding: bytes[..<end], as: UTF8.self)
                bytes.removeSubrange(...end)
                return value
            }
            if closed { throw DiveError("本机模型已退出，请检查安装或可用内存") }
            return nil
        }
    }
}

actor MLXWorker {
    private var child: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var replies = ReplyBox()
    private var inFlight: UUID?
    private var speculative = false
    private(set) var reuseCount = 0
    private(set) var lastRoute = ""
    private struct Response: Decodable {
        let route: String
        let proposal: [String: String]?
    }
    func didReuse() { reuseCount += 1 }
    private var idle: Task<Void, Never>?
    private var preparedKey: Int?
    private var lastPrepare: Stopwatch?
    private func scheduleRetirement() {
        idle?.cancel()
        idle = Task { [weak self] in
            do { try await sleepMS(90_000) } catch { return }
            await self?.retire()
        }
    }
    func prepare(_ packet: String) {
        guard !Task.isCancelled, inFlight == nil, packet.utf8.count <= 15_000 else { return }
        do {
            if child?.isRunning != true {
                stop()
                try start()
            }
            if preparedKey != packet.hashValue && (lastPrepare?.ms ?? 1000) >= 850 {
                try input?.write(contentsOf: Data((packet + "\n").utf8))
                lastPrepare = Stopwatch()
                preparedKey = packet.hashValue
            }
            scheduleRetirement()
        } catch { stop() }
    }

    private func start() throws {
        guard let files = LocalFiles.installed else { throw DiveError("没有找到本机模型。请在项目原目录启动，或参阅安装说明。") }
        let process = Process(), stdin = Pipe(), stdout = Pipe()
        process.executableURL = files.python
        process.arguments = ["-I", "-B", "-u", files.program.path, files.weights.path]
        process.environment = [
            "HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8",
            "HF_HUB_OFFLINE": "1", "TRANSFORMERS_OFFLINE": "1", "DO_NOT_TRACK": "1",
        ]
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        let box = ReplyBox()
        try process.run()
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            box.receive(data)
            if data.isEmpty { handle.readabilityHandler = nil }
        }
        input = stdin.fileHandleForWriting
        output = stdout.fileHandleForReading
        replies = box
        child = process
    }

    func stop() {
        idle?.cancel()
        idle = nil
        preparedKey = nil
        lastPrepare = nil
        inFlight = nil
        speculative = false
        lastRoute = ""
        output?.readabilityHandler = nil
        try? input?.close()
        if child?.isRunning == true { child?.terminate() }
        child = nil
        input = nil
        output = nil
    }

    func ask(_ request: String, tentative: Bool = false) async throws -> String {
        try Task.checkCancellation()
        if tentative {
            // Do not queue guesses behind other requests or cold startup.
            guard inFlight == nil, child?.isRunning == true, !lastRoute.isEmpty, preparedKey != nil,
                request.utf8.count <= 15000
            else { throw CancellationError() }
        } else {
            // Drain an outdated guess so the next request cannot read its reply.
            // A replaced real task still gets its own, fresh worker process.
            let wait = Stopwatch()
            while speculative && inFlight != nil && wait.ms < 1400 { try await sleepMS(8) }
            try Task.checkCancellation()
        }
        guard request.utf8.count < 48_000 else { throw DiveError("当前窗口控件过多，请缩小范围") }
        idle?.cancel()
        if inFlight != nil || child?.isRunning != true {
            stop()
            try start()
        }
        let id = UUID()
        inFlight = id
        speculative = tentative
        let watch = Stopwatch()
        do {
            guard let input else { throw DiveError("模型通道不可用") }
            var line = request
            if tentative {
                guard var data = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any]
                else { throw DiveError("无法准备本机请求") }
                data["tentative"] = true
                line = try HTTPPlanner.json(data)
            }
            try input.write(contentsOf: Data((line + "\n").utf8))
            while watch.ms < 45_000 {
                try Task.checkCancellation()
                guard inFlight == id else { throw CancellationError() }
                if let line = try replies.read() {
                    inFlight = nil
                    speculative = false
                    scheduleRetirement()
                    guard let reply = try? JSONDecoder().decode(Response.self, from: Data(line.utf8)),
                        ["BGE", "Qwen3"].contains(reply.route)
                    else { throw DiveError("本机推理失败，请核对模型安装") }
                    guard let result = reply.proposal else { throw CancellationError() }
                    lastRoute = reply.route
                    return try HTTPPlanner.json(result)
                }
                try await sleepMS(watch.ms < 500 ? 4 : 15)
            }
            throw DiveError("本机模型超时，已释放")
        } catch {
            if inFlight == id { stop() }
            throw error
        }
    }

    private func retire() {
        if !Task.isCancelled && inFlight == nil { stop() }
    }
}
