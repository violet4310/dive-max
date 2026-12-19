import Foundation
import Testing
@testable import DiveMax

@Test func alignOnlyUnambiguousCaptionGridsWithOriginalText() throws {
    let captions = ["Inventory", "Port | State | Boxes", "East | On hand | 18", "West | | 0", "Updated"]
    let nodes = captions.enumerated().map { Node(id: $0.offset + 7, label: $0.element, kind: .label) }
    let blank = Scene(scope: "test", nodes: [])
    var notes = ViewNotes()
    notes.record(nodes, beforeStep: 1, fixedPage: true)
    let page = try #require(notes.prior(to: blank).first)
    let rows = try #require(page["sameTextByColumn"] as? [[String: String]])
    #expect(
        rows == [["Port": "East", "State": "On hand", "Boxes": "18"], ["Port": "West", "State": "", "Boxes": "0"]])
    #expect(page["pastText"] as? [String] == captions)
    #expect(page["scrollUnavailable"] as? Bool == true)
    #expect(page["allVisibleCaptionsRetained"] as? Bool == true)
    #expect(notes.prior(to: Scene(scope: "test", nodes: nodes)).isEmpty)
    let mixed = try #require(notes.prior(to: Scene(scope: "test", nodes: [nodes[1]])).first)
    #expect(mixed["sameTextByColumn"] as? [[String: String]] == rows)
    #expect((mixed["pastText"] as? [String])?.contains(captions[1]) == false)
    notes.record(nodes, beforeStep: 2, clipped: true, fixedPage: true)
    let partial = try #require(notes.prior(to: blank).last)
    #expect(partial["allVisibleCaptionsRetained"] == nil && partial["sameTextByColumn"] == nil)
    #expect(partial["scrollUnavailable"] == nil)
    #expect(CaptionGrid.align(["City\t人口", "X\t0"]) == [["City": "X", "人口": "0"]])
    for invalid in [
        ["Boxes 12", "Area 11"], ["A|B", "3"], ["A|B", "1|2|3"], ["A|a", "1|2"],
        ["A|B", "A|B"], ["A|B", "Note", "1|2"], ["A\tB", "1|2"], ["A|B", "1|…"],
        ["A||B", "1||2"], ["1|2", "3|4"], ["A|B", "|"], ["A|B", "Password|Entry"],
    ] {
        #expect(CaptionGrid.align(invalid).isEmpty)
    }
}

@Test func redactionAndBoundsNeverCertifyACompleteView() throws {
    for extra in ["Long " + String(repeating: "a ", count: 120), "", "界面…", "#123", "Secret key"] {
        var notes = ViewNotes()
        let page = ["Date|Stock", "May|10", extra].enumerated().map {
            Node(id: $0.offset, label: $0.element, kind: .label)
        }
        notes.record(page, beforeStep: 2)
        let entry = try #require(notes.prior(to: Scene(scope: "sample", nodes: [])).first)
        #expect(entry["sameTextByColumn"] == nil && entry["allVisibleCaptionsRetained"] == nil)
    }
}

@Test func sectionLoopGuardNeedsTwoUnchangedReadsAndNoInterveningEdit() {
    func view(_ page: Int, changed: Bool = false, shift: Int = 0) -> Scene {
        let tabs = ["Draft", "Warehouse"].enumerated().map {
            Node(
                id: shift + $0.offset, label: $0.element, kind: .button,
                frame: CGRect(x: $0.offset * 140, y: 8, width: 120, height: 30),
                state: page == $0.offset ? "current" : "")
        }
        let caption = Node(
            id: shift + 3, label: page == 0 ? "New order" : (changed ? "13 available" : "12 available"), kind: .label)
        return Scene(scope: "local", nodes: tabs + [caption], revision: "\(shift)")
    }
    let a = view(0), b = view(1)
    func inspect(_ visits: inout SectionVisits, from a: Scene, to b: Scene, step: Int, clipped: Bool = false) {
        let target = a.nodes.first { $0.kind == .button && !$0.indicatesSelection }!
        #expect(ViewProgress.switchedSection(target, before: a.nodes, after: b))
        visits.switched(target, before: a.nodes, after: b, step: step, clipped: clipped)
    }
    var history = SectionVisits()
    inspect(&history, from: a, to: b, step: 1)
    inspect(&history, from: b, to: a, step: 2)
    #expect(history.repeated(in: a, step: 2).isEmpty)
    let branch = history
    inspect(&history, from: a, to: b, step: 3)
    inspect(&history, from: b, to: a, step: 4)
    #expect(history.repeated(in: view(0, shift: 77), step: 4) == ["Warehouse"])
    #expect(history.repeated(in: a, step: 5).isEmpty)
    #expect(history.repeated(in: view(1, changed: true), step: 4).isEmpty)
    for clipped in [false, true] {
        var copy = branch
        let other = view(1, changed: !clipped)
        inspect(&copy, from: a, to: other, step: 3, clipped: clipped)
        inspect(&copy, from: other, to: a, step: 4)
        #expect(copy.repeated(in: a, step: 4).isEmpty)
    }
}

@Test func columnCountsAreMeasuredOnTheSameRecordsWithExplicitTies() throws {
    let a = CaptionGrid.align(["Package | City | Weight", "A | East | 1,250", "B | West | 750.5"])
    let b = CaptionGrid.align(["Package | City | Weight", "C | East | -4", "D | West | 750.50"])
    let pages: [[String: Any]] = [["sameTextByColumn": a], ["sameTextByColumn": b], ["pastText": ["threshold 750.5"]]]
    let summary = try #require(ColumnEvidence.summary(pages, other: ["Use 1,000 if needed"]))
    #expect(summary["rowsPerView"] as? [Int] == [2, 2])
    let columns = try #require(summary["columns"] as? [String: [String: Any]])
    let weights = try #require(columns["Weight"])
    #expect(weights["ascendingRowGroups"] as? [[Int]] == [[3], [2, 4], [1]])
    let counts = try #require(weights["countsByThreshold"] as? [String: [String: Int]])
    #expect(counts["750.5"] == ["below": 1, "equal": 2, "above": 1])
    #expect(counts["-4"] == ["below": 0, "equal": 1, "above": 3])
    #expect(counts["1250"] == ["below": 3, "equal": 1, "above": 0])
    #expect(counts["1000"] == ["below": 3, "equal": 0, "above": 1])
    let cities = try #require(columns["City"])
    #expect(cities["equalRows"] as? [String: [Int]] == ["East": [1, 3], "West": [2, 4]])
    #expect(cities["distinctNonempty"] as? Int == 2 && cities["ascendingRowGroups"] == nil)
    #expect(ColumnEvidence.summary(pages + [pages[0]], other: []) == nil)
    #expect(ColumnEvidence.summary(pages + [["pastText": ["broken | row"]]], other: []) == nil)
    #expect(ColumnEvidence.summary(pages + [["sameTextByColumn": [["other": "text"]]]], other: []) == nil)
}

@Test func numericCaptionsAreNotPartiallyParsed() {
    for text in ["1,20", "2.3.4", "0-8", "2022/07", "1.5kg", "1e3", "1234,012", "--1", "3 000", "75%", "9½", "", "−2"] {
        #expect(ColumnEvidence.number(text) == nil)
    }
    #expect(ColumnEvidence.number("+13") == 13)
    #expect(ColumnEvidence.number("1,010,100") == 1010100)
}

@Test func symbolicAndDatedHeadersRetainTheirColumnIdentities() {
    let text = ["№ | Warehouse | 2024 | 2025 | %", "7 | Field | 18 | 22 | 3", "8 | Park | 11 | 7 | 5"]
    let rows = CaptionGrid.align(text)
    #expect(rows.count == 2 && rows.first?["2024"] == "18" && rows.last?["%"] == "5")
    #expect(CaptionGrid.align(["Site | X | x", "1 | 2 | 3", "4 | 5 | 6"]).isEmpty)
    #expect(CaptionGrid.align(["# | % | 2025", "1 | 8 | 2", "2 | 9 | 3"]).isEmpty)
    #expect(CaptionGrid.align(["Data | 1", "1 | 8"]).isEmpty)
    #expect(CaptionGrid.align(["Site |  | Rate", "A | 0 | 2", "B | 1 | 8"]).isEmpty)
}

@Test func decimalSummariesOverPagesKeepTheObservedOrderAndAvoidInventedPrecision() throws {
    let a = CaptionGrid.align(["Label | Delta | Year", "aa | 0.1 | 1997", "bb | -3.1 | 1998"])
    let b = CaptionGrid.align(["Label | Delta | Year", "cc | 2 | 1999", "dd | 4 | 2000"])
    let pages = [["sameTextByColumn": a], ["sameTextByColumn": b]]
    let summary = try #require(
        ColumnEvidence.summary(pages, other: ["Compare the first 3 and the last 2 measurements"]))
    let columns = try #require(summary["columns"] as? [String: [String: Any]])
    let data = try #require(columns["Delta"])
    let totals = try #require(data["totalsInDisplayOrder"] as? [String: [String: String]])
    #expect(totals["all"] == ["sum": "3", "mean": "0.75"])
    #expect(totals["first2"] == ["sum": "-3", "mean": "-1.5"])
    #expect(totals["last2"] == ["sum": "6", "mean": "3"])
    #expect(totals["first3"] == ["sum": "-1"])
    #expect(totals["last3"]?["sum"] == "2.9" && totals["last3"]?["mean"] == nil)
    #expect(columns["Label"]?["totalsInDisplayOrder"] == nil)
    #expect(totals["first1"] == nil && totals["last4"] == nil)
}

@Test func scrollingComparesContentAndDiscardsHistoryOnEdit() {
    var trail = ScrollTrail()
    let page = Scene(scope: "work", nodes: [], revision: "1", image: Data([4, 8, 9]))
    var other = page
    other.image = Data([8, 9, 7])
    for i in 1...4 {
        trail.record(Intent(.scroll, i % 2 == 1 ? "down" : "up"), before: i % 2 == 1 ? page : other, step: i)
        if i == 2 { #expect(trail.revisits(page) == ["down": [1]]) }
    }
    var next = page
    next.revision = "7"
    #expect(trail.revisits(next) == ["down": [1, 3]])
    #expect(trail.revisits(other) == ["up": [2, 4]])
    next.image = Data([4, 8, 10])
    #expect(trail.revisits(next).isEmpty)
    next = page
    next.nodes.append(Node(id: 1, label: "Ready", kind: .label))
    #expect(trail.revisits(next).isEmpty)
    next = page
    next.captureResumed = true
    #expect(trail.revisits(next).isEmpty)
    trail.record(Intent(.click, "#1"), before: other, step: 5)
    #expect(trail.revisits(page).isEmpty)
}

@Test func aStationaryViewportNeedsPriorMotionAndCannotAttestToAnEdit() {
    var trail = ScrollTrail()
    let top = Scene(scope: "A", nodes: [], revision: "2", image: Data([1]))
    let bottom = Scene(scope: "A", nodes: [], revision: "1", image: Data([2]))
    var fresh = top
    fresh.revision = "3"
    let up = Intent(.scroll, "up")
    #expect(!trail.stationary(up, from: top, to: fresh))
    trail.record(up, before: bottom, step: 1)
    #expect(trail.stationary(up, from: top, to: fresh))
    #expect(!trail.stationary(up, from: bottom, to: bottom))
    #expect(!trail.stationary(up, from: top, to: bottom))
    #expect(!trail.stationary(Intent(.scroll, "down"), from: top, to: fresh))
    #expect(!trail.stationary(Intent(.click, "up"), from: top, to: fresh))
    fresh.truncated = true
    #expect(!trail.stationary(up, from: top, to: fresh))
    trail.record(up, before: top, step: 2)
    #expect(trail.noMotion(in: top) == "up")
    #expect(trail.noMotion(in: bottom) == nil)
}
