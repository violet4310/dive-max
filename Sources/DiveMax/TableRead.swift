import Foundation

/// A second reader describes a selection over the original, bounded table.
/// It sees neither checked states nor the planner's answer. Swift evaluates
/// the expression against every row, including values absent from the UI.
/// It cannot execute code, enter values, call another tool or submit a form.
struct TableRead {
    private let table: ReferenceGrid
    private let ranks: [String: [Decimal]]
    private let days: Set<String>
    let fields: [String: String]

    init?(_ table: ReferenceGrid) {
        guard !table.names.contains("*") else { return nil }
        var ranks = [String: [Decimal]](), days = Set<String>(), fields = [String: String]()
        for (i, name) in table.names.enumerated() {
            let column = table.rows.map { $0[i] }
            if let dates = ReferenceGrid.dates(column) {
                days.insert(name)
                ranks[name] = dates.map { Decimal($0) }
                fields[name] = "calendar date"
            } else if let years = ReferenceGrid.annualStarts(column) {
                ranks[name] = years.map { Decimal($0) }
                fields[name] = "annual period by starting year"
            } else if column.allSatisfy({ ColumnEvidence.number($0) != nil }) {
                ranks[name] = column.compactMap(ColumnEvidence.number)
                fields[name] = "number"
            } else {
                fields[name] = "literal"
            }
        }
        guard !ranks.isEmpty else { return nil }
        self.ranks = ranks
        self.fields = fields
        self.days = days
        self.table = table
    }

    var hasCalendar: Bool { !days.isEmpty || fields.values.contains("annual period by starting year") }

    // For a year boundary "before" excludes all days of that year, and
    // "after" starts in the following year. A literal date from a column
    // can use its established convention, even when ambiguous on its own.
    private func threshold(_ raw: String, in name: String, start: Bool) -> Decimal? {
        guard let i = table.names.firstIndex(of: name), let keys = ranks[name] else { return nil }
        if let match = table.rows.firstIndex(where: { $0[i] == raw }) { return keys[match] }
        if days.contains(name) {
            if raw.count == 4, raw.allSatisfy(\.isNumber), let year = Int(raw), year > 0 {
                return Decimal(year * 10000 + (start ? 101 : 1231))
            }
            guard let date = ReferenceGrid.dates([raw])?.first else { return nil }
            return Decimal(date)
        }
        return ColumnEvidence.number(raw)
    }

    // Permit JSON integers as numeric bounds without treating booleans,
    // lossy floats or formatted identifiers as interchangeable cell text.
    private func bound(_ value: Any, for op: String) -> String? {
        if let text = value as? String { return text }
        guard op != "where", op != "except", let number = value as? NSNumber,
            CFGetTypeID(number) != CFBooleanGetTypeID(),
            let exact = Int64(number.stringValue), (-9007199254740991...9007199254740991).contains(exact)
        else { return nil }
        return String(exact)
    }

    func evaluate(_ request: [String: Any]) throws -> String {
        let allowed: Set<String> = [
            "read", "where", "except", "less", "greater", "atLeast", "atMost", "minimum", "maximum", "same",
        ]
        guard Set(request.keys).isSubset(of: allowed), let read = request["read"] as? String else {
            throw AgentRecord.invalid
        }
        var rows = Array(table.rows.indices)
        let count = read == "*"
        for op in ["where", "except", "less", "greater", "atLeast", "atMost"] where request[op] != nil {
            guard let terms = request[op] as? [String: Any], (1...3).contains(terms.count) else {
                throw AgentRecord.invalid
            }
            for (name, raw) in terms {
                guard let col = table.names.firstIndex(of: name), let value = bound(raw, for: op), !value.isEmpty,
                    !table.rows.contains(where: { $0[col].isEmpty })
                else { throw AgentRecord.invalid }
                if op == "where" || op == "except" {
                    // Returning the answer supplied in the predicate would
                    // allow a self-fulfilling lookup without any evidence.
                    guard (op == "except" || name != read), table.rows.contains(where: { $0[col] == value }) else {
                        throw AgentRecord.invalid
                    }
                    rows = rows.filter { (table.rows[$0][col] == value) == (op == "where") }
                } else {
                    // A calendar year has two boundaries. "At least" includes
                    // the first day and "at most" includes the last day.
                    let start = op == "less" || op == "atLeast"
                    guard let keys = ranks[name], let cut = threshold(value, in: name, start: start) else {
                        throw AgentRecord.invalid
                    }
                    rows = rows.filter {
                        switch op {
                        case "less": return keys[$0] < cut
                        case "atMost": return keys[$0] <= cut
                        case "atLeast": return keys[$0] >= cut
                        default: return keys[$0] > cut
                        }
                    }
                }
            }
        }
        if let pair = request["same"] {
            guard let names = pair as? [String], names.count == 2, names[0] != names[1],
                let a = table.names.firstIndex(of: names[0]), let b = table.names.firstIndex(of: names[1]),
                !table.rows.contains(where: { $0[a].isEmpty || $0[b].isEmpty })
            else { throw AgentRecord.invalid }
            rows = rows.filter { table.rows[$0][a] == table.rows[$0][b] }
        }
        let orders = ["minimum", "maximum"].filter { request[$0] != nil }
        guard orders.count <= 1 else { throw AgentRecord.invalid }
        if let order = orders.first {
            guard let name = request[order] as? String, let keys = ranks[name] else { throw AgentRecord.invalid }
            let values = rows.map { keys[$0] }
            guard let key = order == "minimum" ? values.min() : values.max() else { throw AgentRecord.invalid }
            rows = rows.filter { keys[$0] == key }
        }
        if count { return String(rows.count) }
        guard let col = table.names.firstIndex(of: read), let first = rows.first else { throw AgentRecord.invalid }
        let result = table.rows[first][col]
        // No arbitrary tie breaking, even if only one tied value appears
        // among the available controls.
        guard !result.isEmpty, rows.allSatisfy({ table.rows[$0][col] == result }) else { throw AgentRecord.invalid }
        return result
    }
}
