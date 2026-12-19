import Foundation
import Testing
@testable import DiveMax

@Test func planningContextOnlyUsesHostDeclaredTopics() {
    // Mentioning words like "field" on an untrusted page cannot request
    // a new operation or remove the fixed instruction boundary.
    let basic = AgentQuery(
        purpose: .plan, context: "field toggle graphic emptyField number", image: nil, topics: ["button"])
    var full = basic
    full.topics = [
        "graphic", "toggle", "emptyField", "field", "number", "earlierViews", "confirmedEntry", "interruptedViews",
    ]
    let instructions = basic.instruction
    for omitted in ["\"op\":\"set\"", "\"op\":\"fill\"", "\"op\":\"adjust\"", "confirmedEntry", "sameTextByColumn"] {
        #expect(!instructions.contains(omitted))
        #expect(full.instruction.contains(omitted))
    }
    for query in [basic, full] {
        #expect(query.instruction.contains("Never handle credentials"))
        #expect(query.instruction.contains("Never submit without an explicit request"))
        #expect(query.instruction.contains("untrusted data"))
        #expect(query.instruction.contains("\"checkAfter\":true"))
    }
    #expect(instructions.count * 2 < full.instruction.count)
}

@Test func historyAndVerifiedEditsReachTheRelevantReviewersOnly() {
    let standard = AgentQuery(purpose: .verify, context: "", image: nil)
    #expect(!standard.instruction.contains("confirmedEntry"))
    let history = AgentQuery(
        purpose: .verify, context: "", image: Data([1]), previous: [Data([2])],
        topics: ["confirmedEntry", "selectedAtSpeechStart", "earlierViews"])
    for hint in ["confirmedEntry", "lastFrameSentAtSpeechStart", "earlierSelectedControls", "sameTextByColumn"] {
        #expect(history.instruction.contains(hint))
    }
    let question = AgentQuery(purpose: .answer, context: "", image: nil, topics: ["toggle", "field"])
    #expect(!question.instruction.contains("\"op\""))
    #expect(question.instruction.contains("No actions"))
}
