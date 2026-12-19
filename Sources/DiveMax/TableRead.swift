import Foundation

/// A second reader describes a selection over the original, bounded table.
/// It sees neither checked states nor the planner's answer. Swift evaluates
/// the expression against every row, including values absent from the UI.
/// It cannot execute code, enter values, call another tool or submit a form.
struct TableRead {
    private let table: ReferenceGrid
    private let ranks: [String: [Decimal?]]
    private enum Kind: String {
        case number = "ascendingNumbers", date = "ascendingDates", period = "ascendingPeriods"
        case monthDay = "ascendingMonthDays", embeddedYear = "ascendingYears"
    }
    private let kinds: [String: Kind]
    private let units: [String: String]
    let fields: [String: String]

    // Accept a space as a thousands separator only in complete groups
    // within an aligned numeric column, never by joining arbitrary words.
    private static func number(_ cell: String) -> Decimal? {
        if let exact = ColumnEvidence.number(cell) { return exact }
        // Some reports omit the leading zero. Preserve the original label
        // for lookup and display. Only the projection gets a leading zero.
        if cell.count <= 20, cell.range(of: #"^[+-]?\.[0-9]+$"#, options: .regularExpression) != nil {
            return ColumnEvidence.number(cell.replacingOccurrences(of: ".", with: "0."))
        }
        guard cell.utf8.count <= 32,
            cell.range(
                of: #"^[+-]?[1-9][0-9]{0,2}(?:[ \u00a0\u202f][0-9]{3})+(?:\.[0-9]+)?$"#,
                options: .regularExpression) != nil
        else { return nil }
        return ColumnEvidence.number(cell.filter { !$0.isWhitespace })
    }

    // Rank displayed measurements only if the ENTIRE populated column
    // has a single, case-sensitive suffix. Never infer conversions or
    // silently compare an unqualified bound with a unit-bearing value.
    private static func measurement(_ cell: String) -> (Decimal, String)? {
        guard (2...44).contains(cell.count) else { return nil }
        let suffix = String(cell.reversed().prefix { $0.isLetter || "%°µ²³".contains($0) }.reversed())
        let prefix = cell.dropLast(suffix.count)
        guard (1...10).contains(suffix.count),
            suffix == "%" || (suffix.contains(where: \.isLetter) && !suffix.contains("%")),
            prefix.last?.isWhitespace == true || suffix == "%" || suffix.hasPrefix("°"),
            let value = number(String(prefix).trimmed)
        else { return nil }
        return (value, suffix)
    }

    // Expose a year as a sortable projection only when the whole column
    // consists of prose with exactly one free-standing calendar year per
    // recorded entry. Do not salvage broken dates, ranges or identifiers.
    private static let embedded = try? NSRegularExpression(
        pattern:
            #"(?:(?<![\p{L}\p{N}_.+/\-–—])[12][0-9]{3}(?![\p{L}\p{N}_+/\-–—]|\.[0-9])|(?<![0-9])[12][0-9]{3}(?=年(?![0-9])))"#
    )

    private static func year(_ text: String) -> Decimal? {
        guard text.count <= 240, text.contains(where: \.isLetter), let embedded else { return nil }
        let hits = embedded.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard hits.count == 1, let hit = hits.first, let span = Range(hit.range, in: text),
            !String(text[..<span.lowerBound]).trimmed.hasSuffix("-"),
            !String(text[span.upperBound...]).trimmed.hasPrefix("-")
        else { return nil }
        return ColumnEvidence.number(String(text[span]))
    }

    init?(_ table: ReferenceGrid) {
        guard !table.names.contains("*") else { return nil }
        var ranks = [String: [Decimal?]](), kinds = [String: Kind](), fields = [String: String]()
        var units = [String: String]()
        for (i, name) in table.names.enumerated() {
            let column = table.rows.map { $0[i] }
            let recorded = column.filter { !ReferenceGrid.missing($0) }
            let ordered: [Decimal]
            guard !recorded.isEmpty else {
                fields[name] = "empty"
                continue
            }
            if let dates = ReferenceGrid.dates(recorded) {
                kinds[name] = .date
                ordered = dates.map { Decimal($0) }
                fields[name] = "calendar date"
            } else if let ordinals = ReferenceGrid.monthDays(recorded) {
                kinds[name] = .monthDay
                ordered = ordinals.map { Decimal($0) }
                fields[name] = "ordered month/day, no year, use exact displayed dates as bounds"
            } else if let years = ReferenceGrid.annualStarts(recorded) {
                kinds[name] = .period
                ordered = years.map { Decimal($0) }
                fields[name] = "annual period by starting year"
            } else if recorded.allSatisfy({ Self.number($0) != nil }) {
                ordered = recorded.compactMap(Self.number)
                fields[name] = "number"
            } else if let unit = Self.measurement(recorded[0])?.1,
                recorded.allSatisfy({ Self.measurement($0)?.1 == unit })
            {
                ordered = recorded.compactMap { Self.measurement($0)?.0 }
                units[name] = unit
                fields[name] = "measurement (include suffix \(unit) in bounds)"
            } else if recorded.allSatisfy({ Self.measurement($0) == nil && Self.year($0) != nil }) {
                kinds[name] = .embeddedYear
                ordered = recorded.compactMap(Self.year)
                fields[name] = "text ordered by its single year"
            } else {
                fields[name] = "literal"
                continue
            }
            // Keep the original row alignment. A blank must never
            // satisfy a numeric predicate or win an extremum as a zero.
            if kinds[name] == nil { kinds[name] = .number }
            var values = ordered.makeIterator()
            ranks[name] = column.map { ReferenceGrid.missing($0) ? nil : values.next() }
            if recorded.count != column.count { fields[name, default: ""] += " with blanks" }
        }
        guard !ranks.isEmpty else { return nil }
        self.ranks = ranks
        self.fields = fields
        self.kinds = kinds
        self.units = units
        self.table = table
    }

    // Supply a checkable structural clue, never an automatic exclusion.
    // A final line that happens to equal a sum can itself be a record.
    var possibleTotal: [String: Any]? {
        guard table.rows.count >= 3, let last = table.rows.last,
            last.contains(where: { $0.contains(where: \.isLetter) })
        else { return nil }
        var complete = [String](), incomplete = [String]()
        for column in table.names.indices {
            guard let sum = Self.number(last[column]), sum != 0 else { continue }
            let cells = table.rows.dropLast().map { $0[column] }.filter { !ReferenceGrid.missing($0) }
            let entries = cells.compactMap(Self.number)
            guard entries.count >= 2, entries.count == cells.count, entries.reduce(0, +) == sum else { continue }
            if cells.count + 1 == table.rows.count {
                // A short run of consecutive row numbers can satisfy
                // the sum equality by accident. It is not corroboration.
                let series = entries + [sum]
                if zip(series, series.dropFirst()).allSatisfy({ next in next.1 - next.0 == 1 }) { continue }
                complete.append(table.names[column])
            } else {
                // Equality to the *known* subtotal cannot certify the
                // missing amounts. Give this evidence its own label.
                incomplete.append(table.names[column])
            }
        }
        guard
            (!complete.isEmpty && last.contains(where: ReferenceGrid.missing)) || complete.count + incomplete.count >= 2
        else { return nil }
        return ["lastRow": last, "matchesSumOfAllPrecedingRows": complete, "matchesSumOfKnownValuesOnly": incomplete]
    }

    var hasCalendar: Bool { kinds.values.contains { $0 == .date || $0 == .period } }

    // The planner and the expression evaluator share the same parsed
    // values. Keep original source line numbers even for a sparse column.
    func describeOrder(_ name: String, in column: inout [String: Any]) {
        guard let data = ranks[name], let kind = kinds[name] else { return }
        var groups = [Decimal: [Int]]()
        for (line, value) in zip(table.lineIDs, data) {
            if let value { groups[value, default: []].append(line) }
        }
        column[kind.rawValue] = groups.keys.sorted().compactMap { groups[$0] }
        column["unit"] = units[name]
        // Only a complete column supports per-row counts. Missing values
        // have no order and cannot serve as a lower or upper bound.
        let values = data.compactMap { $0 }
        if values.count == data.count {
            column["lowerHigher"] = values.map { key in
                [values.filter { $0 < key }.count, values.filter { $0 > key }.count]
            }
        }
    }

    // For a year boundary "before" excludes all days of that year, and
    // "after" starts in the following year. A literal date from a column
    // can use its established convention, even when ambiguous on its own.
    private func threshold(_ raw: String, in name: String, start: Bool) -> Decimal? {
        guard let i = table.names.firstIndex(of: name), let keys = ranks[name] else { return nil }
        if let match = table.rows.firstIndex(where: { $0[i] == raw }) { return keys[match] }
        if let suffix = units[name] {
            guard let (n, unit) = Self.measurement(raw), unit == suffix else { return nil }
            return n
        }
        if kinds[name] == .monthDay { return nil }
        if kinds[name] == .date {
            if raw.count == 4, raw.allSatisfy(\.isNumber), let year = Int(raw), year > 0 {
                return Decimal(year * 10000 + (start ? 101 : 1231))
            }
            guard let date = ReferenceGrid.dates([raw])?.first else { return nil }
            return Decimal(date)
        }
        return Self.number(raw)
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

    // Treat cell content as plain text. Only match full terms, so
    // an identifier / code cannot silently include a longer neighbour.
    private static func matches(_ cell: String, phrase: String, leading: Bool) -> Bool {
        func part(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" }
        var start = cell.startIndex
        while start < cell.endIndex, let hit = cell.range(of: phrase, options: .literal, range: start..<cell.endIndex) {
            if leading && hit.lowerBound != cell.startIndex { return false }
            let left = hit.lowerBound == cell.startIndex || !part(cell[cell.index(before: hit.lowerBound)])
            let right = hit.upperBound == cell.endIndex || !part(cell[hit.upperBound])
            if left && right { return true }
            start = cell.index(after: hit.lowerBound)
        }
        return false
    }

    // The only information a repair may receive from a failed read is
    // an error category and a position. No answer, predicate, model text
    // or control value is copied to the next reader.
    enum Issue: String {
        case structure = "Use the required query schema and exact field names."
        case anchor = "An offset needs a unique anchor. With extra conditions, nest them under relativeTo."
        case outside = "The requested neighbour is outside the original table."
        case literal = "The literal does not exist in its column. Check exact spelling and JSON escaping."
        case order = "The ordered comparison or bound is invalid. Check units, missing values and date formats."
        case empty = "The filters returned no usable result. Check the requested scope and conditions."
        case multiple =
            "The conditions left different answers. Check scope, totals and ties without choosing arbitrarily."
        case binding = "One result could not be linked to a unique item. Check entity counts and scope."
        case repeated = "Two expressions returned the same item. Recheck whether conditions belong in one query."

        var help: String {
            switch self {
            case .structure: return "无法确定列名或查询条件。"
            case .anchor: return "请指定用哪一行作为相邻位置的起点。"
            case .outside: return "所需位置超出原表范围，请确认相邻记录。"
            case .literal: return "筛选文字与原表不一致。"
            case .order: return "无法比较数值或日期。请核对单位和格式。"
            case .empty: return "筛选后没有可用的记录。"
            case .multiple: return "符合条件的记录有不同结果。请说明范围或如何处理并列。"
            case .binding: return "查到的结果无法对应到清单里的唯一一项。"
            case .repeated: return "多个结果指向同一项。请说明是否合并。"
            }
        }
    }

    func evaluate(_ source: [String: Any], report: (Issue) -> Void = { _ in }) throws -> String {
        func invalid(_ issue: Issue) -> DiveError {
            report(issue)
            return AgentRecord.invalid
        }
        // A relative read has two distinct operations. Resolve one row
        // against the entire source, then move in the original order. A
        // filter may remove the neighbour, so never move in a subset.
        let request: [String: Any]
        let move: Int?
        if let raw = source["relativeTo"] {
            guard Set(source.keys) == ["read", "relativeTo", "offset"], let read = source["read"] as? String,
                read != "*",
                table.names.contains(read), var anchor = raw as? [String: Any], !anchor.isEmpty,
                Set(anchor.keys).isDisjoint(with: ["read", "offset", "relativeTo", "blockOffset", "distinct"]),
                let offset = source["offset"], let amount = bound(offset, for: "offset"),
                let delta = Int(amount), String(delta) == amount, delta != 0,
                (-table.rows.count...table.rows.count).contains(delta)
            else { throw invalid(.anchor) }
            anchor["read"] = read
            request = anchor
            move = delta
        } else {
            request = source
            move = nil
        }
        let allowed: Set<String> = [
            "starts", "contains", "position",
            "read", "where", "except", "less", "greater", "atLeast", "atMost", "minimum", "maximum", "same",
            "among", "offset", "mostFrequent", "leastFrequent", "distinct", "above", "below", "blockOffset",
        ]
        guard Set(request.keys).isSubset(of: allowed), let read = request["read"] as? String else {
            throw AgentRecord.invalid
        }
        var rows = Array(table.rows.indices)
        let count = read == "*"
        let offset = request["offset"] ?? request["blockOffset"]
        let block = request["blockOffset"] != nil
        if let anchor = request["above"] ?? request["below"] {
            // The boundary must designate one row of the original
            // source. It is never an index in a filtered or sorted list.
            guard request["above"] == nil || request["below"] == nil,
                let match = anchor as? [String: String], match.count == 1,
                let (field, value) = match.first, !ReferenceGrid.missing(value),
                let col = table.names.firstIndex(of: field)
            else { throw AgentRecord.invalid }
            let hits = rows.filter { table.rows[$0][col] == value }
            guard hits.count == 1, let base = hits.first else { throw AgentRecord.invalid }
            rows = rows.filter { request["above"] != nil ? $0 < base : $0 > base }
        }
        if let subset = request["among"] {
            // Compare a named subset. A guessed singleton is not evidence.
            guard let columns = subset as? [String: [String]], columns.count == 1,
                let (field, names) = columns.first, let col = table.names.firstIndex(of: field),
                (2...table.rows.count).contains(names.count), !names.contains(""), Set(names).count == names.count,
                Set(names).isSubset(of: Set(table.rows.map { $0[col] })),
                let measurement = (request["minimum"] ?? request["maximum"]) as? String,
                let values = ranks[measurement],
                Set(request.keys).isSubset(of: ["read", "among", "minimum", "maximum"])
            else { throw AgentRecord.invalid }
            rows = rows.filter { names.contains(table.rows[$0][col]) }
            guard rows.allSatisfy({ values[$0] != nil }) else { throw AgentRecord.invalid }
        }
        for op in ["starts", "contains"] where request[op] != nil {
            guard let terms = request[op] as? [String: String], (1...3).contains(terms.count) else {
                throw AgentRecord.invalid
            }
            for (name, value) in terms {
                guard name != read, let col = table.names.firstIndex(of: name),
                    value == value.trimmed, (1...120).contains(value.count), value.contains(where: \.isLetter)
                else { throw AgentRecord.invalid }
                let indices = Set(
                    table.rows.indices.filter {
                        Self.matches(table.rows[$0][col], phrase: value, leading: op == "starts")
                    })
                guard !indices.isEmpty else { throw invalid(.literal) }
                rows = rows.filter { indices.contains($0) }
            }
        }
        for op in ["where", "except", "less", "greater", "atLeast", "atMost"] where request[op] != nil {
            guard let terms = request[op] as? [String: Any], (1...3).contains(terms.count) else {
                throw AgentRecord.invalid
            }
            for (name, raw) in terms {
                guard let col = table.names.firstIndex(of: name), let value = bound(raw, for: op),
                    !ReferenceGrid.missing(value)
                else { throw AgentRecord.invalid }
                if op == "where" || op == "except" {
                    // Returning the answer supplied in the predicate would
                    // allow a self-fulfilling lookup without any evidence.
                    guard op == "except" || name != read || offset != nil || move != nil else {
                        throw AgentRecord.invalid
                    }
                    guard table.rows.contains(where: { $0[col] == value }) else { throw invalid(.literal) }
                    // Absence is not evidence of a different value.
                    rows = rows.filter {
                        let field = table.rows[$0][col]
                        return !ReferenceGrid.missing(field) && (field == value) == (op == "where")
                    }
                } else {
                    // A calendar year has two boundaries. "At least" includes
                    // the first day and "at most" includes the last day.
                    let start = op == "less" || op == "atLeast"
                    guard let keys = ranks[name], let cut = threshold(value, in: name, start: start) else {
                        throw invalid(.order)
                    }
                    rows = rows.filter {
                        guard let cell = keys[$0] else { return false }
                        switch op {
                        case "less": return cell < cut
                        case "atMost": return cell <= cut
                        case "atLeast": return cell >= cut
                        default: return cell > cut
                        }
                    }
                }
            }
        }
        if let pair = request["same"] {
            guard let names = pair as? [String], names.count == 2, names[0] != names[1],
                let a = table.names.firstIndex(of: names[0]), let b = table.names.firstIndex(of: names[1]),
                !table.rows.contains(where: { ReferenceGrid.missing($0[a]) || ReferenceGrid.missing($0[b]) })
            else { throw AgentRecord.invalid }
            rows = rows.filter { table.rows[$0][a] == table.rows[$0][b] }
        }
        if let offset {
            // A group lookup may step off a *single contiguous* run of
            // equal values. Never reinterpret an ambiguous single-row read.
            guard !count, Set(request.keys) == ["read", "where", block ? "blockOffset" : "offset"],
                let raw = bound(offset, for: "offset"), let distance = Int(raw), distance != 0,
                (-table.rows.count...table.rows.count).contains(distance),
                let first = rows.first, let last = rows.last
            else { throw invalid(.anchor) }
            if block {
                guard abs(distance) == 1, last - first + 1 == rows.count,
                    let term = request["where"] as? [String: String], term.count == 1, term[read] != nil
                else { throw AgentRecord.invalid }
            } else if first != last {
                throw invalid(.multiple)
            }
            let next = (distance < 0 ? first : last) + distance
            guard table.rows.indices.contains(next) else { throw invalid(.outside) }
            rows = [next]
        }
        let orders = ["minimum", "maximum", "mostFrequent", "leastFrequent"].filter { request[$0] != nil }
        guard orders.count <= 1 else { throw AgentRecord.invalid }
        if let placement = request["position"] {
            // Explicit display order cannot act as an arbitrary tiebreaker
            // for an extremum. A time order needs a real date column.
            guard let order = placement as? String, ["first", "last"].contains(order),
                !count, orders.isEmpty, let index = order == "first" ? rows.first : rows.last
            else { throw AgentRecord.invalid }
            rows = [index]
        }
        if let order = orders.first {
            guard let name = request[order] as? String, let col = table.names.firstIndex(of: name) else {
                throw AgentRecord.invalid
            }
            let keys: [Decimal?]
            if order == "mostFrequent" || order == "leastFrequent" {
                let occurrences = Dictionary(grouping: rows, by: { table.rows[$0][col] })
                keys = table.rows.map { row in
                    ReferenceGrid.missing(row[col]) ? nil : occurrences[row[col]].map { Decimal($0.count) }
                }
            } else {
                if let values = ranks[name] {
                    keys = values
                } else {
                    // A text-only annotation can prevent ordering an entire
                    // column. If another predicate already removed it, verify
                    // every remaining cell in a single date convention.
                    guard rows.count < table.rows.count, !rows.isEmpty,
                        let days = ReferenceGrid.dates(rows.map { table.rows[$0][col] })
                    else { throw invalid(rows.isEmpty ? .empty : .order) }
                    var restricted = [Decimal?](repeating: nil, count: table.rows.count)
                    for (row, day) in zip(rows, days) { restricted[row] = Decimal(day) }
                    keys = restricted
                }
            }
            let values = rows.compactMap { keys[$0] }
            let low = order == "minimum" || order == "leastFrequent"
            guard let key = low ? values.min() : values.max() else { throw invalid(.empty) }
            rows = rows.filter { keys[$0] == key }
        }
        if let move {
            guard let anchor = rows.first else { throw invalid(.empty) }
            // Identical projected names are still distinct locations.
            guard rows.count == 1 else { throw invalid(.multiple) }
            let next = anchor + move
            guard table.rows.indices.contains(next) else { throw invalid(.outside) }
            rows = [next]
        }
        if let field = request["distinct"] {
            guard count, let name = field as? String, let col = table.names.firstIndex(of: name) else {
                throw AgentRecord.invalid
            }
            let values = rows.map { table.rows[$0][col] }.filter { !ReferenceGrid.missing($0) }
            return String(Set(values).count)
        }
        if count { return String(rows.count) }
        guard let col = table.names.firstIndex(of: read) else { throw AgentRecord.invalid }
        guard let first = rows.first else { throw invalid(.empty) }
        let result = table.rows[first][col]
        // No arbitrary tie breaking, even if only one tied value appears
        // among the available controls.
        guard !ReferenceGrid.missing(result) else { throw invalid(.empty) }
        guard rows.allSatisfy({ table.rows[$0][col] == result }) else { throw invalid(.multiple) }
        return result
    }
}
