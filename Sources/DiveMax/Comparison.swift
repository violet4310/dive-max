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

extension Comparison {
    // Multiple measurements in one accessible name are common. A date,
    // model number or range is not a safe basis for comparing the row.
    // Order only explicitly named, bounded decimals with the same unit.
    private static let reading = try? NSRegularExpression(
        pattern:
            #"^([\p{L}_][\p{L} _-]{0,22}?)(?:\s*[:=：]\s*|\s+)([¥￥€$£]?)([+-]?(?:0|[1-9][0-9]{0,11})(?:\.[0-9]{1,6})?)\s*([%‰°\p{L}]{0,7})$"#
    )

    // Keep exact amounts for the independent rule evaluator. Rebuilding
    // differences from rank numbers would lose the distance between rows.
    static func measurements(_ nodes: [Node]) -> [String: [String: Decimal]]? {
        guard let reading, (2...16).contains(nodes.count), Set(nodes.map(\.id)).count == nodes.count else { return nil }
        let delimiters = CharacterSet(charactersIn: "|·•;；\t")
        var measurements = [String: [(id: String, value: Decimal)]]()
        for node in nodes {
            guard !node.anonymous, !Policy.sensitive(node.label), node.label.count <= 220 else { return nil }
            var present = Set<String>()
            for item in node.label.components(separatedBy: delimiters) {
                let text = item.trimmed as NSString
                guard
                    let match = reading.firstMatch(in: text as String, range: NSRange(location: 0, length: text.length))
                else { continue }
                let name = text.substring(with: match.range(at: 1)).trimmed
                let unit = text.substring(with: match.range(at: 2)) + text.substring(with: match.range(at: 4))
                let raw = text.substring(with: match.range(at: 3))
                // A duplicate field or mixed units cannot supply an order.
                guard present.insert(name.folded).inserted,
                    let amount = Decimal(string: raw, locale: locale), !amount.isNaN
                else { return nil }
                let key = unit.isEmpty ? name : "\(name) [\(unit)]"
                measurements[key, default: []].append(("#\(node.id)", amount))
            }
        }
        var result = [String: [String: Decimal]]()
        for (field, rows) in measurements where rows.count == nodes.count {
            let amounts = Dictionary(uniqueKeysWithValues: rows)
            if Set(amounts.values).count > 1 { result[field] = amounts }
        }
        return (1...5).contains(result.count) ? result : nil
    }

    static func orderedFields(_ nodes: [Node]) -> [String: [[String]]]? {
        measurements(nodes)?.mapValues { groups($0, over: nodes.map { "#\($0.id)" }) }
    }

    // Preserve the original order within ties for an identical observation.
    static func groups(_ values: [String: Decimal], over ids: [String]) -> [[String]] {
        var groups = [Decimal: [String]]()
        for id in ids {
            if let amount = values[id] { groups[amount, default: []].append(id) }
        }
        return groups.keys.sorted().compactMap { groups[$0] }
    }
}

/// A reader can specify a comparison instead of voting on row labels.
/// The initial checkmarks are intentionally absent from the eligible set.
/// They describe the work remaining after selection, not the sample.
struct MeasuredOrder {
    let all: [String: [[String]]]
    let remaining: [String: [[String]]]
    private let values: [String: [String: Decimal]]
    private let fixed: [String: String]
    private let ids: [String]

    init?(_ nodes: [Node], changes: [String: String]?) {
        guard let amounts = Comparison.measurements(nodes) else { return nil }
        let keys = nodes.map { "#\($0.id)" }
        let fields = amounts.mapValues { Comparison.groups($0, over: keys) }
        values = amounts
        var prior = [String: String]()
        for (name, state) in changes ?? [:] {
            guard let node = nodes.first(where: { $0.label == name }), node.state == state,
                ["on", "off"].contains(state)
            else { return nil }
            prior["#\(node.id)"] = state
        }
        guard prior.count == (changes?.count ?? 0) else { return nil }
        all = fields
        ids = keys
        fixed = prior
        remaining =
            prior.isEmpty
            ? [:]
            : fields.mapValues { groups in
                groups.map { group in group.filter { prior[$0] == nil } }.filter { !$0.isEmpty }
            }
    }

    /// A filter can hide the winner and renumber every visible control.
    /// Bind ranks to observed proof keys, never to stale control ids or to
    /// the planner's proposed winners. Omit the hint if any row is lost.
    static func evidence(
        now: Scene, reviewed: Scene?, before: [Node], hidden: [HiddenState], changes: [String: String]?
    ) -> [String: [String: [[String]]]]? {
        guard !now.truncated, !now.captureResumed, now.nodes.count <= 90 else { return nil }
        let visible = now.nodes.filter { $0.kind == .toggle }
        let full = hidden.isEmpty ? now : Scene(scope: now.scope, nodes: before)
        guard let rows = StateGoals.candidates(in: full),
            rows.count == visible.count + hidden.count,
            Set(visible.map(\.id)).count == visible.count,
            visible.allSatisfy({ !$0.anonymous && $0.help != "exclusive" }),
            let order = MeasuredOrder(rows, changes: changes)
        else { return nil }
        if let reviewed {
            guard !reviewed.captureResumed, reviewed.scope == now.scope, reviewed.bounds == now.bounds,
                reviewed.inputs == now.inputs, let initial = StateGoals.candidates(in: reviewed),
                Set(initial.map(\.label)) == Set(rows.map(\.label))
            else { return nil }
        } else if !hidden.isEmpty {
            return nil
        }

        var proofs = [String: String]()
        for row in rows {
            let live = visible.filter { $0.label == row.label && $0.state == row.state }
            let prior = hidden.filter { $0.label == row.label && $0.state == row.state }
            guard live.count + prior.count == 1 else { return nil }
            proofs["#\(row.id)"] = live.first.map(TaskVerdict.key) ?? prior.first?.key
        }
        guard Set(proofs.values).count == rows.count else { return nil }
        func bind(_ fields: [String: [[String]]]) -> [String: [[String]]] {
            fields.mapValues { groups in groups.map { group in group.compactMap { proofs[$0] } } }
        }
        var facts = ["ascending": bind(order.all)]
        if !order.remaining.isEmpty { facts["excludingPriorChanges"] = bind(order.remaining) }
        return facts
    }

    // A condition refers only to observed values. Never take an amount,
    // row number or label from a proposed action as a threshold.
    private func eligible(_ raw: Any?, mode: String) throws -> [String] {
        let population = ids.filter { mode == "all" || fixed[$0] == nil }
        guard let raw else { return population }
        guard let limit = raw as? [String: String], Set(limit.keys) == ["field", "op", "reference"],
            let field = limit["field"], let column = values[field],
            let anchor = limit["reference"], ["justChecked", "justUnchecked"].contains(anchor),
            let op = limit["op"], ["lt", "le", "eq", "ge", "gt"].contains(op)
        else { throw AgentRecord.invalid }
        let matches = fixed.filter { $0.value == (anchor == "justChecked" ? "on" : "off") }
        guard matches.count == 1, let id = matches.first?.key, let threshold = column[id] else {
            throw DiveError("上次操作无法确定唯一的比较对象，请说明要参照哪一项。")
        }
        return try population.filter { id in
            guard let value = column[id] else { throw AgentRecord.invalid }
            switch op {
            case "lt": return value < threshold
            case "le": return value <= threshold
            case "eq": return value == threshold
            case "ge": return value >= threshold
            case "gt": return value > threshold
            default: throw AgentRecord.invalid
            }
        }
    }

    private func scores(_ field: String, subtract raw: Any?) throws -> [String: Decimal] {
        guard let column = values[field] else { throw AgentRecord.invalid }
        guard let raw else { return column }
        // Units are part of the observed field key. No implicit conversion.
        guard let key = raw as? String, key != field, let other = values[key],
            let unit = field.firstIndex(of: "["), key.hasSuffix(String(field[unit...]))
        else { throw DiveError("无法确认两列使用相同单位，请说明比较方法。") }
        var result = [String: Decimal]()
        for id in ids {
            guard let a = column[id], let b = other[id] else { throw AgentRecord.invalid }
            result[id] = a - b
        }
        return result
    }

    func targets(_ rule: [String: Any], layout: VisibleOrder? = nil) throws -> [String: String] {
        let selection = rule["positions"] == nil ? "count" : "positions"
        guard Set(rule.keys).subtracting(["where", "subtract", "offsets"]) == ["field", "order", selection, "base"],
            let key = rule["field"] as? String, let mode = rule["base"] as? String,
            mode == "all" || (["keep", "exclude"].contains(mode) && !fixed.isEmpty),
            let direction = rule["order"] as? String, ["min", "max"].contains(direction)
        else { throw AgentRecord.invalid }
        func index(_ item: Any?, in bounds: ClosedRange<Int>) throws -> Int {
            guard let size = item as? NSNumber, CFGetTypeID(size) != CFBooleanGetTypeID(),
                let value = Int(size.stringValue), bounds.contains(value)
            else { throw AgentRecord.invalid }
            return value
        }
        func indices(_ value: Any?, in bounds: ClosedRange<Int>) throws -> [Int] {
            guard let raw = value as? [Any], (1...ids.count).contains(raw.count) else { throw AgentRecord.invalid }
            let positions = try raw.map { try index($0, in: bounds) }
            guard Set(positions).sorted() == positions else { throw AgentRecord.invalid }
            return positions
        }
        let selected: Set<Int>
        if selection == "positions" {
            selected = Set(try indices(rule[selection], in: 1...ids.count))
        } else {
            selected = Set(1...(try index(rule[selection], in: 1...ids.count)))
        }
        let eligible = try eligible(rule["where"], mode: mode)
        let scores = try scores(key, subtract: rule["subtract"])
        var groups = Comparison.groups(scores, over: eligible)
        if direction == "max" { groups.reverse() }
        var result = Dictionary(uniqueKeysWithValues: ids.map { ($0, "off") })
        if mode == "keep" { result.merge(fixed) { _, value in value } }
        // Ranks refer to positions in the eligible population, independent
        // of checkmarks. Never break a tie by a row id or a display order.
        var matched = [String]()
        var start = 1
        for group in groups {
            let end = start + group.count
            let positions = start..<end
            start = end
            guard positions.contains(where: selected.contains) else { continue }
            guard positions.allSatisfy(selected.contains) else {
                throw DiveError("入选边界有并列值，未操作。请说明怎样处理并列项。")
            }
            matched.append(contentsOf: group)
        }
        guard selected.allSatisfy({ $0 < start }) else {
            throw DiveError("可供排序的项目不足，请确认范围和数量。")
        }
        if let raw = rule["offsets"] {
            // Rank the source, then project onto the ORIGINAL visual order.
            // Never wrap, clamp, or quietly omit a missing offset.
            guard mode == "all", let layout, matched.count == 1,
                let anchor = matched.first, let origin = layout.items.firstIndex(where: { "#\($0.id)" == anchor }),
                Set(layout.items.map { "#\($0.id)" }) == Set(ids)
            else { throw DiveError("无法确定唯一的参照行或屏幕顺序，未执行。") }
            let offsets = try indices(raw, in: (1 - ids.count)...(ids.count - 1))
            for offset in offsets {
                let target = origin + offset
                guard layout.items.indices.contains(target) else {
                    throw DiveError("相对位置超出完整可见列表，未执行。")
                }
                result["#\(layout.items[target].id)"] = "on"
            }
        } else {
            for id in matched { result[id] = "on" }
        }
        return result
    }
}
