import Foundation
import Testing
@testable import DiveMax

private let setupGoal = "先选擎天，再打开全景开关，保留其余选项"
private let confirm = TaskEffect(id: 1, operation: "click", target: "擎天", effect: "已选中", verified: true)
private let checkedScene = Scene(
    scope: "window",
    nodes: [
        Node(id: 7, label: "擎天", kind: .button, state: "selected"),
        Node(id: 9, label: "全景", kind: .toggle, state: "off"),
    ])

@Test func taskControlNeverConsumesPartOfAnInstruction() {
    for command in ["刚才做到哪一步了？", "进度如何?", "How far along are you?"] {
        #expect(TaskControl(command) == .progress)
    }
    for command in ["请继续刚才的任务。", "继续完成刚才的任务", "Resume the previous task!"] {
        #expect(TaskControl(command) == .resume)
    }
    for other in [
        "继续刚才的任务？", "输入「继续刚才的任务」", "继续刚才的任务，但先别点",
        "进度条", "进度如何，然后请打开全景", "Do not resume the previous task", "continue",
    ] {
        #expect(TaskControl(other) == nil)
    }
}

@Test func resumptionNeverReusesControlIdsOrAnEarlierApproval() throws {
    let pause = try #require(PausedWork(goal: setupGoal, effects: [confirm]))
    #expect(try pause.facts(in: checkedScene) == [["name": "擎天", "state": "selected"]])
    try pause.protect(Intent(.click, "#9"), in: checkedScene)
    #expect(throws: AgentRun.Revision.self) { try pause.protect(Intent(.click, "#7"), in: checkedScene) }
    #expect(throws: AgentRun.Revision.self) { try pause.confirm(in: checkedScene, proof: ["R1", "V9-off"]) }
    try pause.confirm(in: checkedScene, proof: ["V7-selected"])
    for state in ["", "visually-selected", "inactive"] {
        var changed = checkedScene
        changed.nodes[0].state = state
        #expect(throws: DiveError.self) { try pause.current(in: changed) }
    }
    var repeated = checkedScene
    repeated.nodes.append(Node(id: 8, label: "擎天", kind: .button))
    #expect(throws: DiveError.self) { try pause.current(in: repeated) }
    let known = TaskEffect(id: 2, operation: "click", target: "全景", effect: "开关已开启", verified: true, postState: "on")
    let second = try #require(PausedWork(goal: setupGoal, effects: [known]))
    #expect(throws: DiveError.self) { try second.current(in: checkedScene) }
    #expect(PausedWork(goal: setupGoal, effects: [confirm, confirm]) == nil)
    #expect(PausedWork(goal: setupGoal, effects: []) == nil)
    #expect(PausedWork(goal: "继续刚才的任务", effects: [confirm]) == nil)
    #expect(PausedWork(goal: "选择你刚才推荐的", effects: [confirm]) == nil)
    #expect(
        PausedWork(
            goal: setupGoal,
            effects: [TaskEffect(id: 1, operation: "click", target: "草稿", effect: "变动", verified: false)]) == nil)
    #expect(
        PausedWork(
            goal: setupGoal, effects: [TaskEffect(id: 1, operation: "type", target: "备注", effect: "写入", verified: true)]
        ) == nil)
}

@MainActor @Test func pausedWorkIsShortLivedScopedAndConsumedEvenWhenRejected() async throws {
    let memory = TaskMemory(retention: .milliseconds(120))
    func pause() {
        _ = memory.recall(checkedScene.scope)
        memory.save(
            scope: checkedScene.scope, goal: setupGoal, result: "暂停", effects: [confirm], interruptedViews: ViewNotes())
    }
    pause()
    #expect(throws: DiveError.self) { try memory.takePause(in: Scene(scope: "other", nodes: checkedScene.nodes)) }
    #expect(throws: DiveError.self) { try memory.takePause(in: checkedScene) }
    pause()
    memory.discardInterruptedViews()
    #expect(throws: DiveError.self) { try memory.takePause(in: checkedScene) }
    pause()
    try await sleepMS(165)
    #expect(throws: DiveError.self) { try memory.takePause(in: checkedScene) }
    pause()
    #expect(try memory.takePause(in: checkedScene).request == setupGoal)
    #expect(throws: DiveError.self) { try memory.takePause(in: checkedScene) }
}

private struct ResumeModel: AgentModel {
    let needsImage = false
    let phase: Int
    func generate(_ query: AgentQuery, fragment: @escaping @MainActor (String) -> Void) async throws -> String {
        if phase == 0 {
            if query.context.contains("\"effects\"") { try await sleepMS(2000) }
            return ##"{"op":"click","name":"海岸","value":"#2","expect":"背景已切换"}"##
        }
        #expect(query.context.contains("confirmedBeforePause"))
        #expect(query.context.contains("海边的风景"))
        #expect(!query.context.contains("继续刚才的任务"))
        #expect(!query.context.contains("previousApproval"))
        switch query.purpose {
        case .plan: return ##"{"op":"click","value":"#6","name":"网格","to":"on","expect":"网格打开","checkAfter":true}"##
        case .verify: return #"{"status":"met","summary":"保留海岸，已开启网格","proof":["V6-on","V2-selected","R1"]}"#
        default: throw DiveError("Unexpected call")
        }
    }
}

@MainActor @Test func resumeStartsFromTheActualInterruptedState() async throws {
    let desk = Workbench()
    desk.mode = .cloud
    let pilot = desk.pilot, memory = desk.memory
    let first = AgentRun(model: ResumeModel(phase: 0), memory: memory)
    pilot.submit("请先切到海边的风景，再打开网格", to: desk.studio, options: RunOptions(pace: .fast, agent: first))
    try await waitUntil { pilot.steps == 1 && pilot.receipts.last?.level == .verified }
    desk.send("刚才做到哪一步了？")
    #expect(!pilot.active && desk.notes.contains("已核实 1 步") && desk.notes.contains("暂停"))
    #expect(desk.studio.poster == Poster(place: .sea))
    let next = AgentRun(model: ResumeModel(phase: 1), memory: memory)
    pilot.submit("继续刚才的任务", to: desk.studio, options: RunOptions(pace: .fast, agent: next))
    try await waitUntil { !pilot.active }
    #expect(pilot.goalVerified && pilot.steps == 1, "resume status \(pilot.status)")
    #expect(desk.studio.poster == Poster(place: .sea, grid: true))
    #expect(desk.studio.undoStack.count == 2)
    #expect(pilot.progressReport.contains("目标已核实完成"))
}
