import Foundation

/// A single rectangular excerpt. Keep original one-based lines, including
/// gaps for notes. Blanks stay in their own column. They are never zero.
struct ReferenceGrid: Equatable, Sendable {
    let header: Int
    let names: [String]
    let lineIDs: [Int]
    let rows: [[String]]
    static let separators = ["|", " / ", " · ", " • "]

    static func hasNumericRows(_ lines: [String]) -> Bool {
        // Fail closed for malformed numeric tables. Isolated punctuation in
        // prose is common and does not establish a table by itself.
        separators.contains { separator in
            let rows = lines.filter { $0.contains(separator) }
            return rows.count >= 3 && rows.dropFirst().contains { $0.contains(where: \.isNumber) }
        }
    }

    // A secondary mark can be part of a name inside a pipe-delimited
    // field. Accept words only, not disguised quantities or another table.
    private static func nameSeparator(_ mark: String, in line: String) -> Bool {
        guard mark != "|", line.contains("|") else { return false }
        return line.components(separatedBy: "|").filter { $0.contains(mark) }.allSatisfy { cell in
            cell.components(separatedBy: mark).allSatisfy { word in
                word.contains(where: \.isLetter) && !word.contains(where: \.isNumber)
            }
        }
    }

    static func delimiter(_ lines: [String]) -> String? {
        let eligible = separators.filter { token in
            lines.lazy.filter { $0.contains(token) }.prefix(3).count == 3
        }
        if eligible.count == 1 { return eligible.first }
        guard eligible.contains("|"), eligible.count == 2,
            let mark = eligible.first(where: { $0 != "|" }),
            lines.filter({ $0.contains(mark) }).allSatisfy({ nameSeparator(mark, in: $0) }),
            lines.contains(where: { $0.contains("|") && !$0.contains(mark) })
        else { return nil }
        return "|"
    }

    init?(_ lines: [String]) {
        guard let token = Self.delimiter(lines) else { return nil }
        let indices = lines.indices.filter { lines[$0].contains(token) }
        guard let start = indices.first, (3...25).contains(indices.count) else { return nil }
        for other in Self.separators where other != token {
            for line in lines where line.contains(other) {
                // Keep annotations in the original excerpt. Do not silently
                // drop numeric cells written with a second delimiter.
                if token == "|", line != lines[start], Self.nameSeparator(other, in: line) { continue }
                guard !line.contains(token),
                    !line.components(separatedBy: other).contains(where: {
                        ColumnEvidence.number($0.trimmed) != nil
                    })
                else { return nil }
            }
        }
        let cells = indices.map { lines[$0].components(separatedBy: token).map(\.trimmed) }
        let names = cells[0]
        guard (2...12).contains(names.count), Set(names.map(\.folded)).count == names.count,
            names.allSatisfy({ !$0.isEmpty && $0.count <= 36 }),
            names.contains(where: { $0.contains(where: \.isLetter) }),
            cells.dropFirst().allSatisfy({
                $0.count == names.count && $0.map(\.folded) != names.map(\.folded)
                    && $0.contains(where: { !$0.isEmpty }) && !$0.contains(where: { $0.contains("…") })
            })
        else { return nil }
        header = start + 1
        self.names = names
        lineIDs = Array(indices.dropFirst()).map { $0 + 1 }
        rows = Array(cells.dropFirst())
    }

    func cell(_ row: Int, _ column: Int) -> String { "L\(lineIDs[row])C\(column+1)" }

    private static let months: [String: Int] = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        var names = [String: Int]()
        for series in [calendar.monthSymbols, calendar.shortMonthSymbols] {
            for (index, value) in series.enumerated() { names[value.lowercased()] = index + 1 }
        }
        return names
    }()

    // A localized DateFormatter may silently normalize a nonexistent day
    // or supply a missing year. Parse whole columns in one layout and send
    // each date through the same strict Gregorian check as numeric dates.
    private static func namedDates(_ values: [String]) -> [Int]? {
        var layout: String?
        var parts = [[Int]]()
        for raw in values {
            let fields = raw.components(separatedBy: " ")
            let y: String, m: Int, d: String, kind: String
            if fields.count == 3, let month = months[fields[0].lowercased()], fields[1].hasSuffix(",") {
                (y, m, d, kind) = (fields[2], month, String(fields[1].dropLast()), "MDY")
            } else if fields.count == 3, let month = months[fields[1].lowercased()] {
                (y, m, d, kind) = (fields[2], month, fields[0], "DMY")
            } else if raw.hasSuffix("日") {
                let fields = raw.dropLast().components(separatedBy: "年")
                guard fields.count == 2 else { return nil }
                let md = fields[1].components(separatedBy: "月")
                guard md.count == 2, (1...2).contains(md[0].count), md[0].allSatisfy(\.isNumber),
                    let month = Int(md[0])
                else { return nil }
                (y, m, d, kind) = (fields[0], month, md[1], "YMD")
            } else {
                return nil
            }
            guard layout == nil || layout == kind, y.count == 4, (1...2).contains(d.count),
                (y + d).allSatisfy(\.isNumber), let year = Int(y), let day = Int(d)
            else { return nil }
            layout = kind
            parts.append([year, m, day])
        }
        return checkedDates(parts, y: 0, m: 1, d: 2)
    }

    /// Order an explicitly yearless month/day column without supplying a
    /// real year. Require one visible calendar run; an apparent year wrap
    /// is not evidence of which entries belong to which year.
    static func monthDays(_ values: [String]) -> [Int]? {
        guard values.count >= 3, let first = values.first else { return nil }
        let chinese = first.hasSuffix("日")
        let expanded = values.map { chinese ? "2000年" + $0 : $0 + ", 2000" }
        guard let full = namedDates(expanded) else { return nil }
        let dates = full.map { $0 % 10000 }
        let ascending = dates.sorted()
        guard dates == ascending || dates == ascending.reversed() else { return nil }
        return dates
    }

    /// Distinguish day/month only when the whole column establishes one
    /// calendar convention. An ambiguous or impossible date has no rank.
    static func dates(_ values: [String]) -> [Int]? {
        guard let first = values.first else { return nil }
        if first.contains(" ") || first.hasSuffix("日") { return namedDates(values) }
        guard let separator = first.first(where: { ".-/".contains($0) }) else { return nil }
        let fields = values.map { $0.split(separator: separator, omittingEmptySubsequences: false) }
        guard
            fields.allSatisfy({
                $0.count == 3 && $0.allSatisfy { (1...4).contains($0.count) && $0.allSatisfy(\.isNumber) }
            })
        else { return nil }
        let parts = fields.map { $0.compactMap { Int($0) } }
        guard parts.allSatisfy({ $0.count == 3 }) else { return nil }
        let y: Int, m: Int, d: Int
        if fields.allSatisfy({ $0[0].count == 4 && $0[1].count <= 2 && $0[2].count <= 2 }) {
            (y, m, d) = (0, 1, 2)
        } else if fields.allSatisfy({ $0[2].count == 4 && $0[0].count <= 2 && $0[1].count <= 2 }) {
            let left = parts.contains { $0[0] > 12 }, right = parts.contains { $0[1] > 12 }
            guard left != right else { return nil }
            (y, m, d) = left ? (2, 1, 0) : (2, 0, 1)
        } else {
            return nil
        }
        return checkedDates(parts, y: y, m: m, d: d)
    }

    private static func checkedDates(_ parts: [[Int]], y: Int, m: Int, d: Int) -> [Int]? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        guard
            parts.allSatisfy({
                $0[y] > 0 && DateComponents(year: $0[y], month: $0[m], day: $0[d]).isValidDate(in: calendar)
            })
        else { return nil }
        return parts.map { $0[y] * 10000 + $0[m] * 100 + $0[d] }
    }

    // A short suffix like 04 can also mean April. Infer consecutive
    // year spans only across a complete column with a single layout
    // and at least one unambiguous span. Never guess at a blank date.
    static func annualStarts(_ values: [String]) -> [Int]? {
        guard values.count > 1, let first = values.first,
            let separator = first.first(where: { "-–—/".contains($0) })
        else { return nil }
        var starts = [Int](), width: Int?, decisive = false
        for value in values {
            let pieces = value.split(separator: separator, omittingEmptySubsequences: false)
            guard pieces.count == 2, pieces[0].count == 4, [2, 4].contains(pieces[1].count),
                value.allSatisfy({ $0 == separator || $0.isASCII && $0.isNumber }),
                width == nil || width == pieces[1].count,
                let start = Int(pieces[0]), (1000...9998).contains(start),
                let end = Int(pieces[1]), end == (start + 1) % (pieces[1].count == 2 ? 100 : 10_000)
            else { return nil }
            width = pieces[1].count
            if !(1...12).contains(end) { decisive = true }
            starts.append(start)
        }
        guard decisive, Set(starts).count > 1 else { return nil }
        return starts
    }

    func index() -> [String: Any]? {
        var columns = [[String: Any]]()
        for i in names.indices {
            let values = rows.map { $0[i] }
            let present = values.indices.filter { !values[$0].isEmpty }
            let nonempty = present.map { values[$0] }
            var column: [String: Any] = ["name": names[i], "cells": values]
            let shared = Dictionary(grouping: present, by: { values[$0] }).values.filter { $0.count > 1 }
            if !shared.isEmpty {
                column["same"] = shared.map { $0.map { lineIDs[$0] } }.sorted { $0.lexicographicallyPrecedes($1) }
            }
            func ordered<T: Hashable & Comparable>(_ keys: [T]) -> [[Int]] {
                let byKey = Dictionary(grouping: keys.indices, by: { keys[$0] })
                return byKey.keys.sorted().map { key in (byKey[key] ?? []).map { lineIDs[present[$0]] } }
            }
            // Count rows on either side of a boundary without breaking
            // ties. Partial columns may be ranked but never counted.
            func bounds<T: Comparable>(_ keys: [T]) -> [[Int]]? {
                guard keys.count == rows.count else { return nil }
                return keys.map { key in
                    [keys.filter { $0 < key }.count, keys.filter { $0 > key }.count]
                }
            }
            let amounts = nonempty.compactMap(ColumnEvidence.number)
            if !amounts.isEmpty && amounts.count == nonempty.count {
                column["ascendingNumbers"] = ordered(amounts)
                column["lowerHigher"] = bounds(amounts)
            } else if let stamps = Self.dates(nonempty) {
                column["ascendingDates"] = ordered(stamps)
                column["lowerHigher"] = bounds(stamps)
            } else if present.count == rows.count, let years = Self.annualStarts(nonempty) {
                column["ascendingPeriods"] = ordered(years)
                column["lowerHigher"] = bounds(years)
            }
            columns.append(column)
        }
        let value: [String: Any] = ["lines": lineIDs, "columns": columns]
        guard let data = try? HTTPPlanner.json(value), data.utf8.count <= 6200 else { return nil }
        return value
    }
}

extension ReferenceGrid {
    /// Counts are operations, not copies of a conveniently equal numeral
    /// in another column. The code can be resolved without any model text.
    struct Count {
        var operation: [String: String]
        let result: Int
    }

    var counts: [String: Count] {
        // A missing value in the excluded column could change the answer.
        // Only project comparisons between complete, overlapping domains.
        let sets = names.indices.map { i in Set(rows.map { $0[i] }) }
        let complete = names.indices.filter { !sets[$0].contains("") }
        var facts = ["N": Count(operation: ["scope": "all data rows"], result: rows.count)]
        for i in complete {
            let id = "D\(i+1)"
            let a = sets[i]
            facts[id] = Count(operation: ["distinct": names[i]], result: a.count)
            for j in complete where i != j && !a.isDisjoint(with: sets[j]) {
                let b = sets[j]
                facts[id + "-\(j+1)"] = Count(
                    operation: ["distinct": names[i], "excluding": names[j]], result: a.subtracting(b).count)
                if i < j {
                    facts[id + "&\(j+1)"] = Count(
                        operation: ["distinct": names[i], "alsoIn": names[j]], result: a.intersection(b).count)
                }
            }
        }
        // Omit an oversized inventory as a whole. A prefix might omit
        // the reverse direction and bias the interpretation.
        guard facts.count <= 32, let encoded = try? HTTPPlanner.json(facts.mapValues(\.operation)),
            encoded.utf8.count <= 2100
        else { return [:] }
        return facts
    }
}
