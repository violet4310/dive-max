import Foundation

/// A well-formed server "final" can cover only the last few syllables.
/// Remember counts, never executable text from provisional hypotheses.
struct SpeechIntegrity {
    enum Verdict: Equatable {
        case clear, incomplete, assent

        var warning: String? {
            switch self {
            case .clear: return nil
            case .incomplete: return "语音可能被截断，未执行。请重新说完整目标。"
            case .assent: return "未执行。请说明具体目标，或在窗口中确认操作。"
            }
        }
    }

    private(set) var peak = 0
    private var divided = false
    private var firstByte: Int?

    mutating func begin(_ gate: SpeechOnset) {
        if firstByte == nil { firstByte = gate.voicedBytes }
    }

    mutating func split() { divided = true }

    mutating func observe(_ text: String) {
        peak = max(peak, Self.length(text))
    }

    static func length(_ text: String) -> Int {
        text.lazy.filter { $0.isLetter || $0.isNumber }.count
    }

    // The independent provider has to return a full-length final for
    // exactly this PCM span. It cannot mint a resume command, assent or
    // a replacement based only on interim text.
    func recover(_ full: String, gate: SpeechOnset) -> Bool {
        if Commands.stop(full) { return true }
        let count = Self.length(full)
        guard firstByte != nil, count >= max(6, (peak * 4 + 4) / 5), TaskControl(full) == nil,
            !Policy.sensitive(full), SpeechIntegrity().check(full, gate: gate) == .clear
        else { return false }
        return true
    }

    func check(_ text: String, gate: SpeechOnset) -> Verdict {
        if Commands.stop(text) { return .clear }
        let count = Self.length(text)
        let voicedMS = (gate.voicedBytes - (firstByte ?? gate.voicedBytes)) / 32
        // Detect split items, severe revisions or several seconds of
        // speech with almost no intermediate text.
        if divided || count == 0 || (peak >= 8 && count * 2 < peak) || (voicedMS >= 2400 && count <= 3) {
            return .incomplete
        }
        // Assent alone cannot authorize a click or resurrect a cancelled
        // plan. A named command such as “点击确认” remains unambiguous.
        let word = text.folded.trimmingCharacters(in: .punctuationCharacters)
        switch word {
        case "好", "好的", "是", "嗯", "行", "同意", "确认", "采纳", "确定", "可以", "继续",
            "ok", "okay", "yes", "confirm", "continue", "approve", "sure", "goahead":
            return .assent
        default: return .clear
        }
    }
}
