import Foundation
import Testing
@testable import DiveMax

@Test func transactionLikeNamesRequireARealStripAndExplicitSeparateAction() {
    func item(_ name: String, _ kind: Node.Kind, _ i: Int, _ state: String = "") -> Node {
        Node(id: i, label: name, kind: kind, frame: CGRect(x: 5, y: 60 * i, width: 180, height: 46), state: state)
    }
    func page(_ current: Int) -> Scene {
        let buttons = ["Overview", "Details", "Publish"].enumerated().map {
            item($0.element, .button, $0.offset, $0.offset == current ? "selected" : "")
        }
        let rest =
            current == 2
            ? [item("Title", .field, 3, "empty"), item("Name", .field, 4, "empty"), item("Save", .button, 5)]
            : [item("Values \(current)", .label, 3)]
        return Scene(scope: "doc", nodes: buttons + rest)
    }
    let a = page(0), b = page(1), c = page(2)
    var log = SectionVisits()
    let goal = "Compare the source and details and fill Title and Name on the Publish tab, then Save."
    func allowed(_ scene: Scene, _ index: Int = 2, _ request: String = "", _ start: Scene? = nil) -> Bool {
        let start = start ?? b
        return log.enteredForm(
            start.nodes[2], before: start.nodes, now: scene, step: index, goal: request.isEmpty ? goal : request)
    }
    #expect(!allowed(c))
    log.switched(a.nodes[1], before: a.nodes, after: b, step: 1, clipped: false)
    #expect(allowed(c))
    #expect(Policy.mayCommit(Intent(.click, "#2"), target: b.nodes[2]))
    #expect(Policy.mayCommit(Intent(.click, "#5"), target: c.nodes[5]))
    #expect(!allowed(c, 3))
    #expect(!allowed(c, 2, "Publish then save this document."))
    #expect(!allowed(c, 2, "Inspect the Publish page."))
    var invalid = c
    invalid.nodes[3].state = "filled"
    #expect(!allowed(invalid))
    invalid = c
    invalid.nodes.append(item("Confirmation received", .label, 6))
    #expect(!allowed(invalid))
    invalid = c
    invalid.nodes[2].state = "visually-selected"
    #expect(!allowed(invalid))
    invalid = c
    invalid.nodes[2].frame.origin.x += 10
    #expect(!allowed(invalid))
    invalid = c
    invalid.nodes[1].state = "selected"
    #expect(!allowed(invalid))
    invalid = c
    invalid = Scene(scope: "other", nodes: c.nodes)
    #expect(!allowed(invalid))
    invalid = c
    invalid.captureResumed = true
    #expect(!allowed(invalid))
    invalid = c
    invalid.nodes.removeLast()
    #expect(!allowed(invalid))
    invalid = b
    invalid.nodes[3] = item("Values changed", .label, 3)
    #expect(!allowed(c, 2, goal, invalid))
    log.switched(a.nodes[1], before: a.nodes, after: b, step: 1, clipped: true)
    #expect(!allowed(c))
}
