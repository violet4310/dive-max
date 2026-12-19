import Foundation

/// A projection of aligned captions, not a second source of records.
/// Row numbers are one-based in observation order. They are never control ids.
/// Only uniform, fully parsed columns receive numeric summaries. In particular
/// "2/3", a score, a year range and a partially visible cell are not numbers.
enum ColumnEvidence {
    private static let literal = try? NSRegularExpression(
        pattern: #"(?<![0-9.,/−–+-])[+-]?[0-9]+(?:,[0-9]{3})*(?:\.[0-9]+)?(?![0-9/]|[.,][0-9])"#)
    private static let locale = Locale(identifier: "en_US_POSIX")

    static func number(_ text: String) -> Decimal? {
        guard !text.isEmpty, text.count <= 24, text.filter(\.isNumber).count <= 18,
            let match = literal?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
            match.range == NSRange(text.startIndex..., in: text)
        else { return nil }
        if text.contains(",") {
            guard let head = text.split(separator: ",").first, head.filter(\.isNumber).count <= 3 else { return nil }
        }
        let cleaned = text.replacingOccurrences(of: ",", with: "")
        guard let n = Decimal(string: cleaned, locale: locale), !n.isNaN else { return nil }
        return n
    }

    private static func thresholds(_ lines: [String]) -> [Decimal] {
        var readings = [Decimal]()
        for line in lines.prefix(40) where !line.hasPrefix("[selected] ") && !Policy.sensitive(line) {
            guard line.count <= 500,
                let matches = literal?.matches(in: line, range: NSRange(line.startIndex..., in: line))
            else { continue }
            for match in matches {
                let cell = (line as NSString).substring(with: match.range)
                if let value = number(cell), !readings.contains(value) { readings.append(value) }
                if readings.count >= 4 { return readings }
            }
        }
        return readings
    }

    // Preserve exact decimal values and avoid silently rounding a repeating
    // mean. The model can still use the exact sum and the number of records.
    static func totals(_ numbers: ArraySlice<Decimal>) -> [String: String]? {
        guard !numbers.isEmpty else { return nil }
        var sum = Decimal.zero
        for var next in numbers {
            var value = Decimal.zero
            guard NSDecimalAdd(&value, &sum, &next, .plain) == .noError else { return nil }
            sum = value
        }
        var result = ["sum": NSDecimalNumber(decimal: sum).stringValue]
        let count = Decimal(numbers.count)
        let mean = sum / count
        let exact = NSDecimalNumber(decimal: mean).stringValue
        if !mean.isNaN, exact.filter(\.isNumber).count <= 30, mean * count == sum {
            result["mean"] = exact
        }
        return result
    }

    /// Include only aggregates reproducible from one coherent group of
    /// previously displayed captions. Never guess how to join two tables,
    /// count overlapping views twice, or choose relevant rows for the user.
    static func summary(_ pages: [[String: Any]], other: [String]) -> [String: Any]? {
        let tables = pages.compactMap { $0["sameTextByColumn"] as? [[String: String]] }
        let rows = tables.flatMap { $0 }
        guard (2...32).contains(rows.count), let first = rows.first else { return nil }
        let headers = first.keys.sorted()
        guard (2...12).contains(headers.count),
            rows.allSatisfy({ $0.keys.sorted() == headers }),
            Set(rows.map { row in headers.compactMap { row[$0] } }).count == rows.count
        else { return nil }
        let captions = pages.filter { $0["sameTextByColumn"] == nil }.flatMap { $0["pastText"] as? [String] ?? [] }
        // Even a missing table fragment can silently remove rows from a
        // count. Raw text remains available to the model in this case.
        guard !captions.contains(where: { $0.contains("|") || $0.contains("\t") }) else { return nil }
        let limits = thresholds(other + captions)
        // Bound the extra context by lengths explicitly mentioned outside
        // the data. A prefix is never assumed to be the "best" group.
        let lengths = (2..<rows.count).filter { limits.contains(Decimal($0)) }.prefix(2)
        var columns = [String: Any]()
        for heading in headers {
            let cells = rows.compactMap { $0[heading] }
            let present = cells.filter { !$0.isEmpty }
            let groups = Dictionary(grouping: cells.indices, by: { cells[$0] })
            var facts: [String: Any] = ["nonempty": present.count, "distinctNonempty": Set(present).count]
            let shared = groups.filter { !$0.key.isEmpty && $0.value.count > 1 }
            if !shared.isEmpty && shared.count <= 6 {
                facts["equalRows"] = shared.mapValues { $0.map { $0 + 1 } }
            }
            let numbers = cells.compactMap(number)
            if numbers.count == cells.count, let low = numbers.min(), let high = numbers.max() {
                let order = Dictionary(grouping: numbers.indices, by: { numbers[$0] })
                // Equal values share a rank. Only the cloud interprets
                // whether a higher value, a lower one or neither is wanted.
                facts["ascendingRowGroups"] = order.keys.sorted().map { key in (order[key] ?? []).map { $0 + 1 } }
                var counts = [String: [String: Int]]()
                // Descriptions can express a limit using words. Expose
                // counts at observed boundaries as well as literal limits.
                // If the table is large, keep the endpoints and literals.
                let points = order.count <= 12 ? Array(order.keys) : [low, high]
                for n in Set(points + limits) where low <= n && n <= high {
                    let above = numbers.filter { $0 > n }.count
                    let equal = order[n]?.count ?? 0
                    counts[NSDecimalNumber(decimal: n).stringValue] = [
                        "above": above, "equal": equal,
                        "below": numbers.count - equal - above,
                    ]
                }
                if !counts.isEmpty { facts["countsByThreshold"] = counts }
                if let whole = totals(numbers[...]) {
                    var slices = ["all": whole]
                    for n in lengths {
                        slices["first\(n)"] = totals(numbers.prefix(n))
                        slices["last\(n)"] = totals(numbers.suffix(n))
                    }
                    facts["totalsInDisplayOrder"] = slices
                }
                // Paired sorted values spare the reader a second join
                // across pages. Each value corresponds to one ranking group.
                facts["ascendingValues"] = order.keys.sorted().map { NSDecimalNumber(decimal: $0).stringValue }
            }
            columns[heading] = facts
        }
        let result: [String: Any] = ["rowsPerView": tables.map { $0.count }, "columns": columns]
        guard let encoded = try? HTTPPlanner.json(result), encoded.utf8.count <= 7200 else { return nil }
        return result
    }
}
