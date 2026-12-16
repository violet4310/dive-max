import Foundation

/// The provider frames tokens with SSE. The model frames proposed actions with
/// newlines. Neither TCP fragments nor partial JSON authorize an action.
struct EventStream {
    let collectText: Bool
    init(collectText: Bool = false) { self.collectText = collectText }
    private var event = [String]()
    private var text = ""
    private(set) var complete = false
    private(set) var records = 0

    mutating func accept(_ line: String) throws -> [String] {
        guard !complete else { return [] }
        if line.hasPrefix("data:") {
            event.append(String(line.dropFirst(5)).trimmed)
            return []
        }
        guard line.isEmpty, !event.isEmpty else { return [] }
        defer { event.removeAll(keepingCapacity: true) }
        let payload = event.joined(separator: "\n")
        if payload == "[DONE]" { return try emit(final: true) }
        guard let json = try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
            json["error"] == nil, let choices = json["choices"] as? [[String: Any]], choices.count <= 1
        else {
            throw DiveError("流式服务返回了错误或多条候选")
        }
        guard let item = choices.first else { return [] }
        if let reason = item["finish_reason"] as? String, reason != "stop" {
            throw DiveError("模型输出被截断，已丢弃未完成的建议")
        }
        if let delta = item["delta"] as? [String: Any] {
            guard delta["tool_calls"] == nil, delta["function_call"] == nil else {
                throw DiveError("此接口只接收逐行 JSON")
            }
            text += delta["content"] as? String ?? ""
        }
        return try emit(final: (item["finish_reason"] as? String) == "stop")
    }

    private mutating func emit(final: Bool) throws -> [String] {
        complete = final
        if collectText {
            guard text.utf8.count <= 16384 else { throw DiveError("只读回复过长") }
            if final {
                records = 1
                return [text.trimmed]
            }
            return []
        }
        var rows = [String]()
        while let index = text.firstIndex(where: { $0.isNewline }) {
            let row = String(text[..<index]).trimmed
            text.removeSubrange(...index)
            if !row.isEmpty { rows.append(row) }
        }
        if final, !text.trimmed.isEmpty {
            rows.append(text.trimmed)
            text = ""
        }
        records += rows.count
        guard records <= 3, text.utf8.count <= 16_384, rows.allSatisfy({ $0.utf8.count <= 16_384 }) else {
            throw DiveError("单批建议过多或过长")
        }
        return rows
    }
}

/// A bounded single-consumer mailbox. Network input runs while the previous
/// action is being highlighted, confirmed, performed or checked.
final class Inbox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var queue = [Value]()
    private var failure: Error?
    private var closed = false
    private let capacity: Int
    init(_ capacity: Int) { self.capacity = capacity }

    func put(_ value: Value) {
        lock.withLock {
            guard !closed else { return }
            if queue.count >= capacity {
                failure = DiveError("建议积压，已停止")
                closed = true
            } else {
                queue.append(value)
            }
        }
    }

    func finish(_ error: Error? = nil) {
        lock.withLock {
            if let error {
                failure = error
                queue.removeAll()
            }
            closed = true
        }
    }

    func take(timeout: Int) async throws -> Value? {
        let clock = Stopwatch()
        repeat {
            try Task.checkCancellation()
            let (value, done): (Value?, Bool) = try lock.withLock {
                if let failure { throw failure }
                return (queue.isEmpty ? nil : queue.removeFirst(), closed)
            }
            if let value { return value }
            if done { return nil }
            try await sleepMS(4)
        } while clock.ms < timeout
        return nil
    }
}

enum Transport {
    // Reuse only the built-in HTTPS origin. The session carries no account
    // state. Each independent request supplies its own Authorization header.
    static let cloud = session()

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 65
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }
}

actor ProposalStream {
    private let session: URLSession
    private let ownsSession: Bool
    private var active: Task<Void, Never>?
    private var inbox: Inbox<Intent>?
    private var origin: Scene?
    private var epoch = Stopwatch()
    private var activeGoal = ""

    init(sharing session: URLSession? = nil) {
        self.session = session ?? Transport.session()
        self.ownsSession = session == nil
    }

    static func reusable(_ step: Intent, from old: Scene, in new: Scene) -> Bool {
        guard step.op == .click || step.op == .focus,
            old.scope == new.scope, let node = try? old.resolve(step.value),
            node.kind != .vision, node.kind != .label, new.nodes.contains(node)
        else { return false }
        return true
    }

    func invalidate() {
        active?.cancel()
        active = nil
        inbox?.finish(CancellationError())
        inbox = nil
        origin = nil
    }

    func shutdown() {
        invalidate()
        if ownsSession { session.invalidateAndCancel() }
    }
    deinit {
        active?.cancel()
        if ownsSession { session.invalidateAndCancel() }
    }

    func next(request: URLRequest, goal: String, scene: Scene, canBatch: Bool, format: ReplyFormat) async throws
        -> Intent
    {
        if format == .steps, canBatch, goal == activeGoal, let inbox, let origin, epoch.ms < 3500,
            let tail = try await inbox.take(timeout: 80), Self.reusable(tail, from: origin, in: scene)
        {
            return tail
        }
        invalidate()
        try Task.checkCancellation()
        var saved = scene
        saved.image = nil
        activeGoal = goal
        let pipe = Inbox<Intent>(3)
        inbox = pipe
        origin = saved
        let session = self.session
        active = Task {
            do {
                try await Self.read(request, session: session, scene: saved, pipe: pipe, format: format)
                pipe.finish()
            } catch { pipe.finish(error) }
        }
        guard let action = try await pipe.take(timeout: 60_000) else {
            invalidate()
            throw DiveError("模型超时或未提交完整动作")
        }
        epoch = Stopwatch()
        return action
    }

    private static func read(
        _ req: URLRequest, session: URLSession, scene: Scene, pipe: Inbox<Intent>, format: ReplyFormat
    ) async throws {
        let (bytes, response) = try await session.bytes(for: req)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw DiveError("模型请求失败（HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)），请检查接口和模型名")
        }
        let events = http.mimeType?.lowercased() == "text/event-stream"
        var data = Data(), decoder = EventStream(collectText: format != .steps), size = 0
        for try await byte in bytes {
            size += 1
            guard size <= 512_000 else { throw DiveError("模型回复超出大小限制") }
            if events && byte == 10 {
                try Task.checkCancellation()
                if data.last == 13 { data.removeLast() }
                guard let line = String(data: data, encoding: .utf8) else { throw DiveError("流式编码无效") }
                data.removeAll(keepingCapacity: true)
                for row in try decoder.accept(line) {
                    pipe.put(try format.decode(row, scene: scene))
                }
                if decoder.complete { return }
            } else {
                data.append(byte)
            }
        }
        try Task.checkCancellation()
        if events { throw DiveError("流式连接中断，未提交完整结果") }
        pipe.put(try HTTPPlanner.parse(data, scene: scene, format: format))
    }
}
