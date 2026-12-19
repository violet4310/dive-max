import Foundation
import Testing
@testable import DiveMax

@MainActor @Test func supplementalDraftOnlyDefersSpeculation() {
    #expect(DuplexSession.agrees("看一下，有几个", with: nil) == nil)
    #expect(DuplexSession.agrees("改主意了，不要勾选", with: "改主意了不要勾选。") == true)
    for text in ["不要勾选", "改主意了，勾选", "改主意了，不要勾选第二个", "改主意了，不要勾选？"] {
        #expect(DuplexSession.agrees("改主意了，不要勾选", with: text) == false)
    }
    #expect(DuplexSession.agrees("write 1.0", with: "write 10") == false)
    #expect(DuplexSession.agrees("开启A1", with: "开启a1") == false)
    #expect(!SpeechPreparation.eligible("暂停"))
    #expect(!SpeechPreparation.eligible("请问密码是什么？"))
    #expect(SpeechPreparation.settleMS(500) == 860)
}

@Test func packedTargetListPreservesBindingAndOrder() throws {
    let page = Scene(
        scope: "workspace",
        nodes: [
            Node(id: 2, label: "Check in", kind: .toggle, state: "off"),
            Node(id: 8, label: "Order", kind: .toggle, state: "on"),
            Node(id: 9, label: "Approved", kind: .button),
        ])
    let full =
        ##"{"op":"set","states":[{"id":"#8","name":"Order","to":"off"},{"id":"#2","name":"Check in","to":"on"}],"after":{"id":"#9","name":"Approved"},"checkAfter":true}"##
    let compact =
        ##"{"op":"set","states":[["#8","Order","off"],["#2","Check in","on"]],"after":{"id":"#9","name":"Approved"},"checkAfter":true}"##
    #expect(AgentRecord.isControlPlan(compact))
    let first = try ControlPlan(full, scene: page)
    var next = try ControlPlan(compact, scene: page)
    #expect(first.outcomes == next.outcomes && first.destination == next.destination)
    #expect(first.summary == next.summary && first.submission == next.submission)
    #expect(first.final == next.final && first.group?.switches == next.group?.switches)
    let step = try next.next(in: page)
    #expect(step?.value == "#8")
    for invalid in [
        compact.replacingOccurrences(of: "#8", with: "#2"),
        compact.replacingOccurrences(of: "Order", with: "order"),
        compact.replacingOccurrences(of: "off", with: "maybe"),
        compact.replacingOccurrences(of: ",\"off\"", with: ""),
        compact.replacingOccurrences(of: "\"off\"", with: "\"off\",\"ignored\""),
        compact.replacingOccurrences(of: "set", with: "fill").replacingOccurrences(of: "states", with: "fields"),
    ] {
        #expect(throws: DiveError.self) { try ControlPlan(invalid, scene: page) }
    }
}

@Test func visibleListOrderUsesPhysicalSequenceAndRejectsMixedLayouts() throws {
    func item(_ id: Int, _ x: Int, _ y: Int) -> Node {
        Node(
            id: id, label: "Channel \(id)", kind: .toggle, frame: CGRect(x: x, y: y, width: 32, height: 20),
            state: "off")
    }
    let bounds = CGRect(x: 0, y: 0, width: 320, height: 280)
    var page = Scene(scope: "screen", nodes: [item(2, 12, 74), item(7, 10, 8), item(5, 10, 42)], bounds: bounds)
    let column = try #require(VisibleOrder(page))
    #expect(column.items.map(\.id) == [7, 5, 2])
    #expect(column.axis == "top to bottom")
    #expect(column.report["visibleNames"] as? [String] == ["Channel 7", "Channel 5", "Channel 2"])
    for mixed in [item(5, 100, 42), item(5, 10, 190), item(5, 12, 56), item(5, 1, -2)] {
        page.nodes[2] = mixed
        #expect(VisibleOrder(page) == nil)
    }
    page.nodes = [item(7, 90, 12), item(1, 42, 12), item(4, 2, 10)]
    #expect(VisibleOrder(page)?.items.map(\.id) == [4, 1, 7])
    page.truncated = true
    #expect(VisibleOrder(page) == nil)
    page.truncated = false
    page.captureResumed = true
    #expect(VisibleOrder(page) == nil)
}
