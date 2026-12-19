import Foundation
import Testing

@testable import DiveMax

@Test func boundAutomaticGatewayQueueAndContentSeparately() throws {
    let options = ModelOptions(model: "ali/qwen4-max", disputeModel: "google/gemini-3.5-flash-lite", deepReview: true)
    var query = AgentQuery(purpose: .plan, context: "{}", image: nil)
    func request(_ config: ModelOptions, _ item: AgentQuery) throws -> URLRequest {
        try HTTPPlanner(options: config).taskRequest(item)
    }
    func model(_ req: URLRequest) throws -> String {
        let object = try JSONSerialization.jsonObject(with: try #require(req.httpBody)) as? [String: Any]
        return try #require(object?["model"] as? String)
    }
    let first = try request(options, query)
    #expect(try model(first) == options.model)
    #expect(first.timeoutInterval == 11)
    #expect(first.value(forHTTPHeaderField: "x-stream-header-timeout-action") == "abort")
    #expect(first.value(forHTTPHeaderField: "x-stream-header-timeout") == "8")
    var budget = try #require(StreamBudget(first))
    try budget.observe("  ", elapsedMS: 10999)
    #expect(!budget.receivedText)
    #expect(throws: URLError.self) { try budget.observe("", elapsedMS: 11000) }
    var active = try #require(StreamBudget(first))
    try active.observe("{", elapsedMS: 7900)
    try active.observe("ok", elapsedMS: 16000)
    #expect(throws: URLError.self) { try active.observe("}", elapsedMS: 22000) }
    query.retry = true
    #expect(try model(request(options, query)) == options.model)
    query.transportRetry = true
    #expect(try model(request(options, query)) == "ali/qwen3.7-plus")
    let reading = AgentQuery(purpose: .derive, context: "{}", image: nil, transportRetry: true)
    #expect(try model(request(options, reading)) == options.disputeModel)
    let deeper = try request(options, AgentQuery(purpose: .reread, context: "{}", image: nil))
    #expect(deeper.value(forHTTPHeaderField: "x-stream-header-timeout") == "18")
    var fixed = options
    fixed.disputeModel = nil
    let fixedRequest = try request(fixed, query)
    #expect(try model(fixedRequest) == fixed.model)
    #expect(StreamBudget(fixedRequest) == nil)
    fixed.endpoint = "https://example.test"
    #expect(throws: DiveError.self) { try request(fixed, query) }
}

private actor DelayedTransport: AgentModel {
    nonisolated let needsImage = false
    var attempts = [AgentQuery]()
    let neverReturns: Bool
    init(neverReturns: Bool) { self.neverReturns = neverReturns }
    func generate(_ query: AgentQuery, fragment: @escaping @MainActor (String) -> Void) async throws -> String {
        attempts.append(query)
        if neverReturns || (query.purpose == .verify && !query.transportRetry) { throw URLError(.timedOut) }
        switch query.purpose {
        case .plan: return ##"{"op":"click","value":"#2","name":"海岸","expect":"切换","checkAfter":true}"##
        case .verify: return #"{"status":"met","summary":"海岸","proof":["V2-selected","R1"]}"#
        default: throw DiveError("unexpected")
        }
    }
}

@MainActor @Test func aTransportFailureDuringVerificationNeverRepeatsTheAction() async throws {
    for fail in [true, false] {
        let pilot = Pilot(), board = Studio(), model = DelayedTransport(neverReturns: fail)
        pilot.submit("请把背景换成海边的风景", to: board, options: RunOptions(pace: .fast, agent: AgentRun(model: model)))
        try await waitUntil { !pilot.active }
        let attempts = await model.attempts
        #expect(attempts.map(\.transportRetry) == (fail ? [false, true] : [false, false, true]))
        #expect(attempts.map(\.purpose) == (fail ? [.plan, .plan] : [.plan, .verify, .verify]))
        #expect(pilot.goalVerified != fail && pilot.steps == (fail ? 0 : 1))
        #expect(pilot.replans == 1)
        #expect(board.undoStack.count == (fail ? 0 : 1))
    }
}
