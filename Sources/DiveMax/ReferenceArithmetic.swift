import Foundation

/// A bounded projection of one selected table. The question, destination
/// fields and model answers are intentionally absent. A separate reader
/// chooses operations without seeing the resulting sums or the draft.
struct ReferenceLedger: Equatable, Sendable {
    private struct Group: Equatable, Sendable {
        let condition: [String: String]
        let rows: [Int]
        let sums: [String: String]
        let differences: [[String: String]]
    }

    private let header: Int
    private let groups: [Group]
    private let results: [String: String]

    init?(_ grid: ReferenceGrid) {
        let names = grid.names, rows = grid.rows, lineIDs = grid.lineIDs
        // Sparse tables can still be looked up, never totalled here.
        guard names.count <= 9, names.allSatisfy({ $0.count <= 30 && $0.contains(where: \.isLetter) }),
            !rows.contains(where: { $0.contains("") }), Set(rows).count == rows.count
        else { return nil }
        var numbers = [Int: [Decimal]]()
        var results = [String: String]()
        for index in names.indices {
            let values = rows.compactMap { ColumnEvidence.number($0[index]) }
            if values.count == rows.count { numbers[index] = values }
            for row in rows.indices {
                // Keep leading zeroes, units and spelling for direct copies.
                results[grid.cell(row, index)] = rows[row][index]
            }
        }
        guard (1...4).contains(numbers.count) else { return nil }
        let numeric = numbers.keys.sorted()
        var sequence = 0
        func store(_ value: String) -> String {
            sequence += 1
            let id = "F\(sequence)"
            results[id] = value
            return id
        }
        func facts(_ members: [Int], condition: [String: String] = [:]) -> Group? {
            var amounts = [String: String]()
            var sums = [Decimal]()
            for i in numeric {
                guard let column = numbers[i],
                    let total = ColumnEvidence.totals(members.map { column[$0] }[...])?["sum"],
                    let value = Decimal(string: total, locale: Locale(identifier: "en_US_POSIX"))
                else { return nil }
                amounts[names[i]] = store(total)
                sums.append(value)
            }
            var differences = [[String: String]]()
            for i in sums.indices {
                for j in sums.indices where i < j {
                    var a = sums[i], b = sums[j], result = Decimal.zero
                    guard NSDecimalSubtract(&result, &a, &b, .plain) == .noError else { return nil }
                    differences.append([
                        "left": names[numeric[i]], "right": names[numeric[j]],
                        "leftMinusRight": store(NSDecimalNumber(decimal: result).stringValue),
                    ])
                }
            }
            return Group(
                condition: condition, rows: members.map { lineIDs[$0] }, sums: amounts, differences: differences)
        }
        guard let whole = facts(Array(rows.indices)) else { return nil }
        var groups = [whole]
        for i in names.indices where numbers[i] == nil {
            let partitions = Dictionary(grouping: rows.indices, by: { rows[$0][i] })
            guard (2...6).contains(partitions.count), partitions.count < rows.count else { continue }
            for key in partitions.keys.sorted() {
                guard let members = partitions[key], let result = facts(members, condition: [names[i]: key]) else {
                    return nil
                }
                groups.append(result)
            }
        }
        self.header = grid.header
        self.groups = groups
        self.results = results
        for blind in [false, true] {
            guard let raw = try? HTTPPlanner.json(projection(blind: blind)), raw.utf8.count <= 3600 else { return nil }
        }
    }

    func value(for id: String) -> String? { results[id] }

    func projection(blind: Bool) -> [[String: Any]] {
        groups.map { group in
            var item: [String: Any] = ["headerLine": header, "dataLines": group.rows]
            if !group.condition.isEmpty { item["group"] = group.condition }
            item["sums"] = blind ? group.sums : group.sums.compactMapValues { results[$0] }
            item["differences"] = group.differences.map { entry in
                var result = entry
                if !blind { result["leftMinusRight"] = entry["leftMinusRight"].flatMap { results[$0] } }
                return result
            }
            return item
        }
    }
}

extension ReferenceText {
    var arithmetic: [[String: Any]]? { ledger?.projection(blind: false) }

    func attach(to dictionary: inout [String: Any], blind: Bool = false, inline: Bool = false) {
        dictionary[inline ? "visibleTable" : "readOnlyReference"] = lines
        dictionary["referenceIndex"] = grid?.index()
        if let grid, !blind {
            let counts = grid.counts
            if !counts.isEmpty {
                dictionary["referenceCounts"] = counts.mapValues {
                    $0.operation.merging(["count": String($0.result)]) { a, _ in a }
                }
            }
        }
        if blind && numericTable {
            dictionary["referenceFormulas"] = ledger?.projection(blind: true) ?? []
        } else {
            dictionary["referenceArithmetic"] = arithmetic
        }
    }
}
