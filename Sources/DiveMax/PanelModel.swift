#if DEBUG
import Foundation

/// For equal-model trials only. The same local broker serves all participants
/// with a disposable session and a fixed budget. This adapter cannot read
/// the user's API configuration or target another host.
struct PanelModel: AgentModel {
    let needsImage = true
    let planner: HTTPPlanner

    init() throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = UInt16(env["DIVE_PAIR_PORT"] ?? ""), port > 1023,
            let ticket = env["DIVE_PAIR_SESSION"], ticket.count == 48, ticket.allSatisfy(\.isHexDigit),
            let model = env["DIVE_CLOUD_MODEL"], CloudSettings.available.contains(model)
        else { throw AgentRecord.invalid }
        var options = ModelOptions()
        options.endpoint = "http://127.0.0.1:\(port)/v1/chat/completions"
        options.token = ticket
        options.shareImage = true
        options.model = model
        planner = HTTPPlanner(options: options)
    }

    func generate(_ query: AgentQuery, fragment: @escaping @MainActor (String) -> Void) async throws -> String {
        // Use the real prompt, evidence and streaming decoder. The broker
        // accepts only frames previously published by the offline referee.
        guard query.guide == nil else { throw AgentRecord.invalid }
        let request = try planner.makeRequest(
            instruction: query.instruction, context: query.context, image: query.image,
            previous: query.previous, maxTokens: 1050)
        var reply = ""
        try await ChatStream.read(
            request, session: Transport.cloud, collectText: true,
            fragment: { text in
                await fragment(text)
            }
        ) { row in reply = row }
        try Task.checkCancellation()
        guard !reply.trimmed.isEmpty else { throw EventStream.cutOff }
        return reply
    }
}
#endif
