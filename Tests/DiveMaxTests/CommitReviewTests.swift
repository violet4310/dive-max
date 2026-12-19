import Foundation
import os
import Testing
@testable import DiveMax

private let option = Node(id: 1, label: "Index", kind: .button, frame: CGRect(x: 4, y: 8, width: 100, height: 30))
private let submit = Node(id: 2, label: "Save", kind: .button, frame: CGRect(x: 4, y: 50, width: 100, height: 30))

private func selected() -> Scene {
    var choice = option
    choice.state = "selected"
    return Scene(scope: "a", nodes: [choice, submit])
}

@Test func onlyAUniqueNewRequestedButtonCanStartAnEarlyRead() throws {
    func guess(_ page: Scene, before: [Node] = [option], goal: String = "Choose Index then click Save") -> String? {
        CommitReview.expected(after: option, before: before, in: page, goal: goal)
    }
    let page = selected()
    let candidate = try #require(guess(page))
    #expect(candidate == ##"{"name":"Save","op":"click","value":"#2"}"##)
    #expect(guess(page, before: [option, submit]) == nil)
    #expect(guess(page, goal: "Choose Index") == nil)
    var updated = page
    updated.nodes[0].state = ""
    #expect(guess(updated) == nil)
    updated = page
    updated.truncated = true
    #expect(guess(updated) == nil)
    updated = page
    updated.nodes.append(Node(id: 3, label: "Continue", kind: .button))
    #expect(guess(updated) == nil)
    updated = page
    updated.nodes[1].anonymous = true
    #expect(guess(updated) == nil)
}

private final class EarlyModel: AgentModel, @unchecked Sendable {
    let needsImage = false
    let reads = OSAllocatedUnfairLock(initialState: [String]())
    let veto: Bool
    init(veto: Bool) { self.veto = veto }

    func generate(_ q: AgentQuery, fragment: @escaping @MainActor (String) -> Void) async throws -> String {
        switch q.purpose {
        case .preflight:
            reads.withLock { $0.append(q.context) }
            return veto
                ? #"{"status":"unsure","summary":"missing confirmation"}"#
                : #"{"status":"ready","summary":"selection checked"}"#
        case .verify: return #"{"status":"more","summary":"Save not pressed"}"#
        case .plan:
            if !q.context.contains("proposedChange"), q.context.contains(#""effects":"#) {
                // The second plan cannot complete until review has started.
                for _ in 0..<80 {
                    if !reads.withLock({ $0.isEmpty }) { break }
                    try await sleepMS(10)
                }
                #expect(reads.withLock { $0.count } == 1)
                return ##"{"op":"click","value":"#2","name":"Save","expect":"saved"}"##
            }
            return ##"{"op":"click","value":"#1","name":"Index","expect":"selected"}"##
        default: throw DiveError("unexpected request")
        }
    }
}

@MainActor @Test func speculativeReviewCanVetoButNeverSubmit() async throws {
    for veto in [true, false] {
        let client = EarlyModel(veto: veto)
        let agent = AgentRun(model: client, overlapReview: true)
        let window = FakeWindow()
        window.nodes = [option]
        let first = Scene(scope: window.scope, nodes: window.nodes)
        let goal = "Choose Index then click Save"
        let step = try await agent.next(goal: goal, scene: first, world: window)
        #expect(step == Intent(.click, "#1"))
        agent.willApply(in: first)
        agent.applied(step, target: option, evidence: .verified("selected"))
        let page = selected()
        window.nodes = page.nodes
        do {
            let result = try await agent.next(goal: goal, scene: page, world: window)
            #expect(!veto && result == Intent(.click, "#2"))
        } catch let error as DiveError {
            #expect(veto && error.message.contains("missing confirmation"))
        }
        let expected = client.reads.withLock { $0 }
        #expect(expected.count == 1 && expected[0].contains("proposedChange"))
        #expect(window.actions.isEmpty)
    }
}
