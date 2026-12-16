import Foundation
import Testing
@testable import DiveMax

@Test func readOnlyQuestions() {
    #expect(ModelIntent.classify("当前是什么？") == .answer)
    #expect(ModelIntent.classify("哪里可以改主题？") == .mark)
    #expect(throws: DiveError.self) { try ModelIntent.guardReadOnly("如何操作", Intent(.click, "#2")) }
    #expect(throws: DiveError.self) { try ModelIntent.guardReadOnly("指出链接位置", Intent(.key, "return")) }
    #expect(throws: DiveError.self) { try ModelIntent.guardReadOnly("what's active?", Intent(.focus, "#1")) }
}

@Test func reportsOnlyVisibleState() async throws {
    let worker = MLXWorker()
    let planner = LocalPlanner(worker: worker)
    let window = Scene(scope: "demo", nodes: [Node(id: 1, label: "海洋", kind: .button, state: "selected")])
    let result = try await planner.next(goal: "当前是什么场景？", scene: window, history: [])
    #expect(result == Intent(.answer, "当前选中「海洋」"))
    await worker.stop()
}

@Test func tentativeLookupBindsWordsScopeLayoutAndState() async throws {
    let original = Scene(scope: "one", nodes: [Node(id: 1, label: "标题", kind: .field, state: "first")])
    let request = try LocalPlanner.request("选择名称", scene: original, op: "click")
    let early = PendingChoice(packet: request, scene: original, job: Task { "unused" })
    #expect(early.applies(to: request, in: original))
    #expect(!early.applies(to: request, in: Scene(scope: "two", nodes: original.nodes)))
    #expect(!early.applies(to: request + "!", in: original))
    var changed = original
    changed.nodes[0].frame = CGRect(x: 1, y: 2, width: 36, height: 22)
    #expect(!early.applies(to: request, in: changed))
    changed = original
    changed.nodes[0].state = "different"
    #expect(!early.applies(to: request, in: changed))
    changed = original
    changed.revision = "new"
    #expect(!early.applies(to: request, in: changed))
}

@MainActor @Test func anticipatedReplyOnlyProposesAfterSubmission() async throws {
    let worker = MLXWorker()
    let studio = Studio()
    let scene = try await studio.observe(vision: .none, image: false)
    let goal = "我希望去海边看浪花"
    let prepared = PendingChoice(
        packet: try LocalPlanner.request(goal, scene: scene, op: "click"), scene: scene,
        job: Task { ##"{"op":"click","value":"#2"}"## })
    let planner = LocalPlanner(worker: worker, pending: prepared)
    _ = try await prepared.job.value
    #expect(studio.poster.place == .peaks && studio.marks.isEmpty)
    let step = try await planner.next(goal: goal, scene: scene, history: [])
    #expect(step == Intent(.click, "#2"))
    #expect(studio.poster.place == .peaks && studio.marks.isEmpty)
    #expect(await worker.reuseCount == 1)
}
