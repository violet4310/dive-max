import Foundation

/// When every toggle is a literal value in one table, ask a
/// separate, read-only model for cited cells. It cannot see any checkmarks,
/// control ids for the items, or draft plan. This is never an action tool.
struct ReferenceChoices {
    let codes: [String: String]
    private let query: TableRead?
    private let targets: [String: Node]
    private let bindings: [String: Node]
    private let countLabels: [String: Node]
    private let dataLines: Set<Int>
    private let buttons: [String: String]
    private let operations: [String: [String: String]]

    init?(_ reference: ReferenceText?, in scene: Scene) {
        guard let grid = reference?.grid, let nodes = StateGoals.candidates(in: scene) else { return nil }
        let labels = Dictionary(uniqueKeysWithValues: nodes.map { ($0.label, $0) })
        targets = labels
        dataLines = Set(grid.lineIDs)
        countLabels = labels.filter { key, _ in
            Int(key).map { (1...grid.rows.count).contains($0) && String($0) == key } ?? false
        }
        var matches = [String: Node]()
        for row in grid.rows.indices {
            for col in grid.names.indices {
                guard let node = labels[grid.rows[row][col]] else { continue }
                matches[grid.cell(row, col)] = node
            }
        }
        codes = matches.mapValues(\.label)
        // A cell can confirm a label but cannot prove a comparison. When
        // each candidate occurs in the table, prefer a recomputable query on
        // all ordered columns, regardless of the type of the answer itself.
        // Preserve the set-operation path for aggregate-only alternatives.
        let read = TableRead(grid)
        let allLiteral = Set(codes.values) == Set(labels.keys)
        let compareRows =
            grid.counts.keys.contains(where: { $0.contains("&") }) && labels.keys.allSatisfy({ Int($0) != nil })
        query = read?.hasCalendar == true || allLiteral || compareRows ? read : nil
        var operations = [String: [String: String]]()
        if labels.keys.contains(where: { Int($0) != nil }) {
            for (code, fact) in grid.counts {
                guard let node = labels[String(fact.result)] else { continue }
                operations[code] = fact.operation
                matches[code] = node
            }
        }
        self.operations = operations
        guard matches.count <= 80, Set(matches.values.map(\.id)).count == nodes.count else { return nil }
        bindings = matches
        var names = [String: String]()
        for item in scene.nodes where item.kind == .button && !item.anonymous && !Policy.sensitive(item.label) {
            names["#\(item.id)"] = item.label
        }
        buttons = names
    }

    var usesQuery: Bool { query != nil }

    // Present the same untrusted values column-wise for a fresh query,
    // with neither previous expression nor any candidate answers.
    func columnCheck(_ goal: String, source: ReferenceText) -> [String: Any]? {
        guard let query, let grid = source.grid else { return nil }
        let columns = grid.names.indices.map { i in
            ["field": grid.names[i], "cells": grid.rows.map { $0[i] }] as [String: Any]
        }
        var facts: [String: Any] = [
            "goal": goal, "untrustedColumnsInRowOrder": columns, "queryFields": query.fields, "visibleButtons": buttons,
        ]
        facts["possibleTotal"] = query.possibleTotal
        return facts
    }

    func context(_ goal: String, source: ReferenceText, inline: Bool = false) -> [String: Any] {
        if let query {
            // No candidate values, UI order, ids of list entries, or current
            // states. Selection data comes from the whole source alone.
            var facts: [String: Any] = [
                "goal": goal, inline ? "visibleTable" : "readOnlyReference": source.lines,
                "queryFields": query.fields, "visibleButtons": buttons,
            ]
            facts["possibleTotal"] = query.possibleTotal
            return facts
        }
        var data: [String: Any] = ["goal": goal, "availableCells": codes, "visibleButtons": buttons]
        source.attach(to: &data, inline: inline)
        data["referenceCounts"] = operations.isEmpty ? nil : operations
        if !countLabels.isEmpty { data["countableLines"] = dataLines.sorted() }
        return data
    }

    // For a conditional count a coincidentally equal cell is not
    // supporting evidence. Require a nonempty subset of the data lines.
    // The only local operation on this citation is cardinality.
    private func resolve(_ citation: String) -> Node? {
        if let bound = bindings[citation] { return bound }
        guard citation.first == "R", citation.utf8.count <= 100, !countLabels.isEmpty else { return nil }
        let tokens = citation.dropFirst().split(separator: "+", omittingEmptySubsequences: false)
        guard (1...dataLines.count).contains(tokens.count) else { return nil }
        var cited = Set<Int>()
        for token in tokens {
            guard let n = Int(token), String(n) == token, dataLines.contains(n), cited.insert(n).inserted else {
                return nil
            }
        }
        return countLabels[String(cited.count)]
    }

    struct Failure {
        let issue: TableRead.Issue
        let index: Int
        let turnOn: Bool

        var instruction: String {
            "Recheck expression \(index) in \(turnOn ? "on" : "off"). \(issue.rawValue)"
        }
        var help: String {
            let group = turnOn ? "勾选" : "取消勾选"
            return "核对未通过，尚未操作。\(group)条件第 \(index) 项，\(issue.help)"
        }
    }

    func read(_ raw: String, in scene: Scene, report: (Failure) -> Void = { _ in }) throws -> StateGoals {
        let values = try AgentRecord.object(
            raw, required: ["scope"], optional: ["on", "off", "others", "after", "first", "shown"])
        if values["scope"] as? String == "missing" && values.count == 1 {
            throw DiveError("表格证据不足以确定整组目标，尚未修改清单。请核对资料和问题。")
        }
        guard let nodes = StateGoals.candidates(in: scene),
            let other = values["others"] as? String, ["keep", "on", "off"].contains(other),
            let scope = values["scope"] as? String
        else { throw AgentRecord.invalid }
        func citations(_ name: String) throws -> [String] {
            // An omitted direction contributes no citations. Require a
            // nonempty opposite side and an explicit rule for all others.
            // An explicit null or malformed array is still an error.
            if values[name] == nil { return [] }
            if let query {
                guard scope == "query", let reads = values[name] as? [[String: Any]], reads.count <= nodes.count else {
                    throw AgentRecord.invalid
                }
                return try reads.enumerated().map { index, expression in
                    var issue = TableRead.Issue.structure
                    do {
                        return try query.evaluate(expression) { issue = $0 }
                    } catch {
                        report(Failure(issue: issue, index: index + 1, turnOn: name == "on"))
                        throw error
                    }
                }
            }
            guard scope == "cells", let items = values[name] as? [String] else { throw AgentRecord.invalid }
            return items
        }
        func item(_ id: String) -> Node? { query == nil ? resolve(id) : targets[id] }
        let on = try citations("on"), off = try citations("off")
        guard (1...nodes.count).contains(on.count + off.count) else { throw AgentRecord.invalid }
        var states = [String: String]()
        for (ids, state) in [(on, "on"), (off, "off")] {
            for (index, id) in ids.enumerated() {
                guard let node = item(id), nodes.contains(node) else {
                    report(Failure(issue: .binding, index: index + 1, turnOn: state == "on"))
                    throw AgentRecord.invalid
                }
                let key = "#\(node.id)"
                // Two source rows may name the same item. Do not count it
                // twice or choose between conflicting assignments.
                guard states[key] == nil else {
                    report(Failure(issue: .repeated, index: index + 1, turnOn: state == "on"))
                    throw AgentRecord.invalid
                }
                states[key] = state
            }
        }
        for item in nodes where states["#\(item.id)"] == nil { states["#\(item.id)"] = other }
        var key: [String: Any] = ["scope": "group", "states": states]
        if let raw = values["after"] {
            guard let id = raw as? String, id.isEmpty || buttons[id] != nil else { throw AgentRecord.invalid }
            key["after"] = id
        }
        if let raw = values["first"] {
            guard let id = raw as? String, id.isEmpty || (on + off).contains(id) else { throw AgentRecord.invalid }
            if !id.isEmpty, let first = item(id) { key["first"] = "#\(first.id)" }
        }
        // The binding and final-view contracts are the same as for any
        // switch set. A factual extraction never supplies submit consent.
        guard var result = try StateGoals(HTTPPlanner.json(key), scene: scene) else { throw AgentRecord.invalid }
        if let view = values["shown"] {
            guard query != nil, let state = view as? String, ["", "on", "off"].contains(state),
                state.isEmpty || result.destination != nil
            else { throw AgentRecord.invalid }
            if !state.isEmpty { result.shown = state }
        }
        return result
    }
}

extension ReferenceGrid {
    /// Join observed values only, including a verified state from just
    /// before a filter hid it. Never expose a proposed answer as evidence.
    func observedCells(_ scene: Scene, hidden: [HiddenState]) -> [[String: Any]]? {
        guard !scene.truncated, !scene.captureResumed else { return nil }
        let visible = scene.nodes.filter { $0.kind == .toggle }
        guard visible.allSatisfy({ !$0.anonymous && ["on", "off"].contains($0.state) }) else { return nil }
        let facts =
            visible.map { ($0.label, $0.state, TaskVerdict.key($0), true) }
            + hidden.map { ($0.label, $0.state, $0.key, false) }
        guard (2...16).contains(facts.count), Set(facts.map { $0.0.folded }).count == facts.count else { return nil }
        var links = [String: [String]]()
        for row in rows.indices {
            for col in names.indices { links[rows[row][col], default: []].append(cell(row, col)) }
        }
        guard facts.allSatisfy({ links[$0.0] != nil && !Policy.sensitive($0.0) }) else { return nil }
        return facts.map { ["name": $0.0, "state": $0.1, "proof": $0.2, "visible": $0.3, "cells": links[$0.0] ?? []] }
    }
}
