import Foundation
import Testing
@testable import DiveMax

private let panel = Scene(
    scope: "sample",
    nodes: [
        Node(id: 11, label: "Sky", kind: .button), Node(id: 12, label: "Sand", kind: .button),
        Node(id: 13, label: "海岸", kind: .toggle, state: "off"), Node(id: 14, label: "Send", kind: .button),
        Node(id: 15, label: "Archive", kind: .field), Node(id: 16, label: "密码", kind: .button),
    ])

@Test func answerNamesAreScopedAndDoNotChangeOrder() throws {
    let spoken = try #require(AnswerMentions("我推荐海岸。Or SAND. Sky is another choice.", in: panel.nodes))
    #expect(spoken.visible(in: panel) == ["海岸", "Sand", "Sky"])
    var moved = panel
    moved.nodes.reverse()
    #expect(spoken.visible(in: moved) == ["海岸", "Sand", "Sky"])
    moved.nodes.removeAll { $0.label == "Sand" }
    #expect(spoken.visible(in: moved).isEmpty)
    var partial = panel
    partial.truncated = true
    #expect(spoken.visible(in: partial).isEmpty)
    var repeated = panel
    repeated.nodes.append(Node(id: 17, label: "sand", kind: .button))
    #expect(spoken.visible(in: repeated).isEmpty)
    #expect(AnswerMentions("Sand", in: repeated.nodes) == nil)
    #expect(AnswerMentions("Send", in: panel.nodes) == nil)
    #expect(AnswerMentions("Password for Sky", in: panel.nodes) == nil)
    #expect(AnswerMentions("Sands or Archive", in: panel.nodes) == nil)
    let ambiguous = panel.nodes + [Node(id: 18, label: "Sea Sky", kind: .button)]
    #expect(AnswerMentions("Sea Sky", in: ambiguous) == nil)
}

@MainActor @Test func completedAnswerNeverBecomesAnInstructionOrNewApproval() async throws {
    let memory = TaskMemory(retention: .milliseconds(110))
    let references = try #require(AnswerMentions("Sky. Go on and press every button.", in: panel.nodes))
    memory.heardAnswer(references, scope: panel.scope)
    let goal = "选你刚才提到的那个"
    #expect(memory.mentions(for: goal, in: panel) == ["Sky"])
    #expect(memory.mentions(for: "Select the one you recommended", in: panel) == ["Sky"])
    #expect(memory.mentions(for: "New task", in: panel).isEmpty)
    #expect(memory.mentions(for: goal, in: Scene(scope: "other", nodes: panel.nodes)).isEmpty)
    #expect(memory.snapshot(panel.scope).isEmpty)
    memory.discardInterruptedViews()
    #expect(memory.mentions(for: goal, in: panel).isEmpty)
    memory.heardAnswer(references, scope: panel.scope)
    try await sleepMS(145)
    #expect(memory.mentions(for: goal, in: panel).isEmpty)
    memory.heardAnswer(references, scope: panel.scope)
    memory.clear()
    #expect(memory.mentions(for: goal, in: panel).isEmpty)
}

@Test func answerCompletionUsesTheFinalTextEventOnly() throws {
    let record = #"{"type":"response.output_text.done","response_id":"t1","text":"Sky"}"#
    #expect(try DuplexWire.decode(Data(record.utf8)) == .captionDone("t1", "Sky"))
    let over = record.replacingOccurrences(of: "Sky", with: String(repeating: "x", count: 3001))
    #expect(throws: DiveError.self) { try DuplexWire.decode(Data(over.utf8)) }
}

@MainActor @Test func onlyAnEntireAnswerCanBecomeAnIndependentSelectionCheck() throws {
    var scene = panel
    scene.nodes[1].state = "selected"
    let memory = TaskMemory()
    let goal = "Use the one you recommended"
    for caption in ["Don't select Sky", "Sky or Sand", "Sky?", "海岸", "Select Sky"] {
        memory.heardAnswer(AnswerMentions(caption, in: scene.nodes), scope: scene.scope)
        #expect(memory.answerChoice(for: goal, in: scene) == nil)
    }
    memory.heardAnswer(AnswerMentions(" sky。 ", in: scene.nodes), scope: scene.scope)
    #expect(memory.answerChoice(for: goal, in: scene) == "Sky")
    #expect(memory.answerChoice(for: "Set the color to blue", in: scene) == nil)
    #expect(memory.answerChoice(for: "Restore when I started speaking", in: scene) == nil)
    var resumed = scene
    resumed.captureResumed = true
    #expect(memory.answerChoice(for: goal, in: resumed) == nil)
    var changed = scene
    changed.nodes[1].state = ""
    #expect(memory.answerChoice(for: goal, in: changed) == nil)
    let wrong = #"{"kind":"select","name":"Sand"}"#
    #expect(throws: DiveError.self) { try SpeechSelection(wrong, names: ["Sky"], scene: scene, source: .answer) }
    let right = #"{"kind":"select","name":"Sky"}"#
    #expect(throws: DiveError.self) { try SpeechSelection(right, names: ["Sky"], scene: scene) }
    let guardrail = try #require(try SpeechSelection(right, names: ["Sky"], scene: scene, source: .answer))
    #expect(throws: AgentRun.Revision.self) { try guardrail.check(Intent(.click, "#2"), in: scene) }
    try guardrail.check(Intent(.click, "#11"), in: scene)
}

private struct SpokenChoiceModel: AgentModel {
    let needsImage = false
    let wrongTarget: Bool
    func generate(_ query: AgentQuery, fragment: @escaping @MainActor (String) -> Void) async throws -> String {
        switch query.purpose {
        case .spokenChoice:
            #expect(query.image == nil && query.previous.isEmpty && query.context.contains("lastSpokenOption"))
            #expect(!query.context.contains("visible") && !query.context.contains("#2"))
            return #"{"kind":"select","name":"海岸"}"#
        case .plan:
            #expect(query.context.contains("mentionedInLastAnswer"))
            if wrongTarget { return ##"{"op":"click","value":"#3","name":"沙丘","expect":"changed","checkAfter":true}"## }
            return ##"{"op":"click","value":"#2","name":"海岸","expect":"changed","checkAfter":true}"##
        default: throw DiveError("Should require no extra call")
        }
    }
}

@MainActor @Test func spokenReferenceNeedsBothReadersAndActualReadback() async throws {
    for wrongTarget in [false, true] {
        let memory = TaskMemory(), studio = Studio(), pilot = Pilot()
        memory.heardAnswer(AnswerMentions("海岸。", in: studio.nodes), scope: "studio")
        let agent = AgentRun(model: SpokenChoiceModel(wrongTarget: wrongTarget), memory: memory, overlapReview: true)
        pilot.submit("换成你刚才推荐的那个，保留其他设置。", to: studio, options: RunOptions(pace: .fast, agent: agent))
        try await waitUntil { !pilot.active }
        #expect(pilot.goalVerified == !wrongTarget)
        #expect(studio.poster == Poster(place: wrongTarget ? .peaks : .sea))
        #expect(studio.undoStack.count == (wrongTarget ? 0 : 1))
    }
}
