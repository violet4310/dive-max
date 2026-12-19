import Foundation

/// These credentials may only be used at their configured origin. Custom APIs
/// have their own in-memory secret and cannot inherit the relay credential.
struct CloudSettings: Equatable {
    static let origin = "https://router.shengsuanyun.com/api"
    static let chat = origin + "/v1/chat/completions"
    static let realtime = "wss://router.shengsuanyun.com/api/v1/realtime"
    static let available = [
        "ali/qwen3.5-flash", "google/gemini-3.1-flash-lite", "google/gemini-3.5-flash-lite", "google/gemini-3-flash",
        "openai/gpt-4.1-mini",
        "bytedance/doubao-seed-2-0-mini", "ali/qwen3.7-flash", "ali/qwen3.7-plus", "ali/qwen4-max",
        "google/gemini-4-hydrogen", "google/gemini-4-neon", "openai/gpt-6-luna", "openai/gpt-6.2-sol",
    ]
    static let automatic = "自动 · 按任务选择"
    static let deliberate = "自动 · 分歧时深入复核"
    private var routesAutomatically: Bool { model == Self.automatic || model == Self.deliberate }
    var model = automatic

    func resolvedModel(goal: String?) -> String {
        guard routesAutomatically else { return model }
        guard let goal, ModelIntent.classify(goal) != .answer, !ModelIntent.singleChoice(goal),
            !ModelIntent.requestsSpot(goal), !ModelIntent.requestsLabel(goal)
        else { return Self.available[0] }
        return "ali/qwen4-max"
    }
    var shareWindow = false {
        didSet { if !shareWindow { allowVisualAreas = false } }
    }
    var allowVisualAreas = false
    var shareAudio = false
    var prepareWhileSpeaking = true
    var prepareChecks = false
    var checkTranscript = false
    var remember = true { didSet { if !remember { indexFrames = false } } }
    var indexFrames = false
    var token = ""
    private static var environmentKey: String {
        ProcessInfo.processInfo.environment["SSY_API_KEY"]?.trimmed ?? ""
    }
    static var present: Bool { !environmentKey.isEmpty }

    func key() throws -> String {
        var value = token.trimmed
        if value.isEmpty { value = Self.environmentKey }
        guard !value.isEmpty, value.count <= 2048,
            !value.unicodeScalars.contains(where: CharacterSet.whitespacesAndNewlines.contains),
            !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { throw DiveError("请在云端 API 设置中填写胜算云密钥") }
        return value
    }
    func chatOptions(studio: Bool, goal: String? = nil) throws -> ModelOptions {
        let model = resolvedModel(goal: goal)
        guard Self.available.contains(model) else { throw DiveError("无效的云端视觉模型") }
        let reviewer = routesAutomatically ? "google/gemini-3.5-flash-lite" : nil
        return ModelOptions(
            endpoint: Self.chat, model: model, disputeModel: reviewer, deepReview: self.model == Self.deliberate,
            token: try key(),
            shareImage: studio || shareWindow, stream: true)
    }
    func voiceOptions(studio: Bool) throws -> LiveOptions {
        guard shareAudio else { throw DiveError("请先启用云端语音") }
        return LiveOptions(
            vendor: .seed, model: LiveVendor.seed.model, token: try key(), gateway: Self.realtime,
            shareImage: studio || shareWindow, shareAudio: true)
    }
}
