import Foundation

/// A compact table built from *observed* facts on earlier pages. The cloud
/// chooses a common comparison rule. Swift applies it to every candidate.
/// Neither the rule nor the calculated result has permission to click.
struct Comparison {
    struct Row {
        let node: Node
        let evidence: [String]
        let columns: [String: Decimal]
        let terms: Set<String>
        let shape: [Int]
    }
    let rows: [Row]
    private static let locale = Locale(identifier: "en_US_POSIX")
    private static let numbers = try? NSRegularExpression(pattern: #"[+\-]?[0-9]+(?:[.][0-9]+)?"#)
    private static func extract(_ text: String) -> [(NSRange, String)] {
        let source = text as NSString
        return numbers?.matches(in: text, range: NSRange(location: 0, length: source.length)).map {
            ($0.range, source.substring(with: $0.range))
        } ?? []
    }

    init?(matches: [[String: Any]], scene: Scene) {
        guard (2...16).contains(matches.count), !scene.truncated else { return nil }
        var table = [Row]()
        for match in matches {
            guard let name = match["name"] as? String, let lines = match["observedPreviously"] as? [String],
                (1...3).contains(lines.count), !Policy.sensitive(name)
            else { return nil }
            let controls = scene.nodes.filter { $0.label.folded == name.folded && $0.kind == .button }
            guard controls.count == 1, let node = controls.first, node.label == name,
                !Policy.mayCommit(Intent(.click, name), target: node)
            else { continue }
            var values = [String: Decimal](), terms = Set<String>(), tagged = [String](), shape = [Int]()
            for line in lines {
                guard line.hasPrefix(name), !Policy.sensitive(line) else { return nil }
                // Never interpret numeric fragments of a name as measurements.
                let fact = String(line.dropFirst(name.count))
                guard fact.range(of: #"\d[,:/‐–—-]\d|\d[eE][+\-]?\d"#, options: .regularExpression) == nil else {
                    return nil
                }
                var result = fact
                let occurrences = Self.extract(fact)
                let base = values.count
                shape.append(occurrences.count)
                for (offset, pair) in occurrences.enumerated().reversed() {
                    let key = "n\(base + offset + 1)"
                    guard let range = Range(pair.0, in: result), pair.1.count <= 12,
                        let amount = Decimal(string: pair.1, locale: Self.locale)
                    else { return nil }
                    values[key] = amount
                    result.replaceSubrange(range, with: "[\(key)=\(pair.1)]")
                }
                terms.formUnion(
                    fact.components(separatedBy: CharacterSet.letters.inverted).map(\.folded).filter { !$0.isEmpty })
                tagged.append(result)
            }
            guard (1...8).contains(values.count), table.first?.shape == nil || table.first?.shape == shape else {
                return nil
            }
            table.append(Row(node: node, evidence: tagged, columns: values, terms: terms, shape: shape))
        }
        guard table.count >= 2, Set(table.map { $0.node.label.folded }).count == table.count else { return nil }
        rows = table
    }

    var context: [[String: Any]] {
        rows.map { ["name": $0.node.label, "facts": $0.evidence] }
    }

    /// The rule has no row-specific branches or arbitrary expressions.
    /// Bounds must be present in the user instruction, terms in the data.
    struct Ranking {
        let best: Node
        let evidence: [String: Any]
    }

    func rank(_ response: String, goal: String) throws -> Ranking? {
        let record = try AgentRecord.object(
            response, required: ["kind"],
            optional: [
                "direction", "add", "subtract", "limits", "include", "exclude",
            ])
        if record["kind"] as? String == "other", record.count == 1 { return nil }
        guard record["kind"] as? String == "rank",
            let direction = record["direction"] as? String, ["min", "max"].contains(direction),
            let positive = record["add"] as? [String], !positive.isEmpty,
            let negative = record["subtract"] as? [String],
            let limits = record["limits"] as? [[String: String]], limits.count <= 5,
            let include = record["include"] as? [String], let exclude = record["exclude"] as? [String],
            let columns = rows.first?.columns
        else { throw AgentRecord.invalid }
        let terms = Set(rows.flatMap { $0.terms })
        let expected = Set(include.map(\.folded)), forbidden = Set(exclude.map(\.folded))
        let all = positive + negative
        guard Set(all).count == all.count, all.allSatisfy({ columns[$0] != nil }),
            expected.isDisjoint(with: forbidden), expected.union(forbidden).isSubset(of: terms),
            include.count + exclude.count <= 8
        else { throw AgentRecord.invalid }
        let userNumbers = Set(Self.extract(goal).map { $0.1 })
        let comparisons = try limits.map { limit -> (String, String, Decimal) in
            guard limit.count == 3, let key = limit["column"], columns[key] != nil,
                let op = limit["op"], ["le", "ge", "lt", "gt", "eq"].contains(op),
                let bound = limit["value"], userNumbers.contains(bound),
                let value = Decimal(string: bound, locale: Self.locale)
            else { throw AgentRecord.invalid }
            return (key, op, value)
        }
        func satisfies(_ row: Row) -> Bool {
            guard expected.isSubset(of: row.terms), forbidden.isDisjoint(with: row.terms) else { return false }
            return comparisons.allSatisfy { column, op, threshold in
                guard let value = row.columns[column] else { return false }
                switch op {
                case "le": return value <= threshold
                case "ge": return value >= threshold
                case "lt": return value < threshold
                case "gt": return value > threshold
                case "eq": return value == threshold
                default: return false
                }
            }
        }
        let scores = try rows.map { row -> (node: Node, score: Decimal, eligible: Bool) in
            func sum(_ names: [String]) throws -> Decimal {
                try names.reduce(Decimal.zero) { value, key in
                    guard let item = row.columns[key] else { throw AgentRecord.invalid }
                    return value + item
                }
            }
            return (row.node, try sum(positive) - sum(negative), satisfies(row))
        }
        let ranked = scores.filter(\.eligible).sorted {
            direction == "min" ? $0.score < $1.score : $0.score > $1.score
        }
        guard let best = ranked.first, ranked.dropFirst().first?.score != best.score else {
            throw DiveError("没有唯一且符合条件的选项，已暂停。请说明取舍。")
        }
        // Show the same arithmetic for *all* rows on a disagreement.
        // A score is conditional on the interpreted rule, never authority
        // to execute it. Include ineligible rows so omissions are visible.
        let audit = zip(rows, scores).map { row, result -> [String: Any] in
            [
                "name": row.node.label, "observed": row.evidence,
                "eligible": result.eligible, "score": NSDecimalNumber(decimal: result.score).stringValue,
            ]
        }
        return Ranking(best: best.node, evidence: ["rule": record, "rows": audit])
    }
}

extension Comparison {
    /// Numeric order is an observation, not a proposed selection. A single
    /// column with matching units can be compared without asking a model
    /// to sort the same strings separately in each independent read.
    static func orderedColumn(_ nodes: [Node]) -> [[String]]? {
        guard (2...16).contains(nodes.count) else { return nil }
        var rows = [(Decimal, String)]()
        var unit: String?
        for node in nodes {
            let label = node.label, raw = label as NSString
            let values = extract(label)
            guard !node.anonymous, !Policy.sensitive(label),
                values.count == 1, let (range, spelling) = values.first, spelling.count <= 16,
                let value = Decimal(string: spelling, locale: locale), !value.isNaN
            else { return nil }
            // Do not split ranges, dates, powers, serials or comma groups.
            let left = raw.substring(to: range.location)
            let tail = raw.substring(from: NSMaxRange(range)).trimmed
            let currency = left.last.flatMap { "$€¥￥£".contains($0) ? String($0) : nil }
            guard left.last?.isNumber != true, !left.hasSuffix("−"), !left.hasSuffix("–"), !left.hasSuffix("."),
                !left.hasSuffix(","), !left.hasSuffix("/"), !left.hasSuffix(":"),
                !left.hasSuffix("-"), tail.count <= 8, !tail.contains(where: \.isNumber),
                !tail.contains(where: { ".,:/‐-".contains($0) }),
                currency != nil || !tail.isEmpty
            else { return nil }
            let column = (currency ?? "") + tail
            guard unit == nil || unit == column else { return nil }
            unit = column
            rows.append((value, label))
        }
        let groups = Dictionary(grouping: rows, by: { $0.0 })
        guard groups.count > 1 else { return nil }
        return groups.keys.sorted().map { key in (groups[key] ?? []).map { $0.1 } }
    }
}
