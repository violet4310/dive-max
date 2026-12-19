import Foundation

/// Only remember names, never the transcript, its actions, or a control id.
/// Both the spoken answer and the next real observation must identify the
/// same visible name. The planner still needs a new goal and approval.
struct AnswerMentions {
    private let names: [String]
    // A bare option can be checked without saving any transcript. A name
    // embedded in "not that one" is context only, never a choice.
    private let bareName: Bool
    func soleAnswer(in scene: Scene) -> String? {
        guard bareName, let label = visible(in: scene).first, SpeechSelection.matched([label], in: scene) == [label]
        else { return nil }
        return label
    }

    private static func choices(in nodes: [Node]) -> [String] {
        let candidates = nodes.prefix(90).filter { $0.kind == .button || $0.kind == .toggle }
        let groups = Dictionary(grouping: candidates, by: { $0.label.folded })
        return candidates.compactMap { node in
            let name = node.label
            guard (2...64).contains(name.count), !node.anonymous, !name.contains("…"),
                name == name.trimmed, name == TaskMemory.safe(name), groups[name.folded]?.count == 1,
                AgentRecord.valid(name, limit: 64), !Policy.mayCommit(Intent(.click, name), target: node)
            else { return nil }
            return name
        }
    }

    init?(_ answer: String, in nodes: [Node]) {
        guard (1...3000).contains(answer.count), nodes.count <= 90, !Policy.sensitive(answer) else { return nil }
        let matches = Self.choices(in: nodes).compactMap { name -> (String, Range<String.Index>)? in
            let pattern = NSRegularExpression.escapedPattern(for: name)
            // Latin letters and digits embedded in a longer word are not
            // a reference. Chinese captions routinely lack word delimiters.
            let bounded = "(?<![a-zA-Z0-9_])" + pattern + "(?![a-zA-Z0-9_])"
            guard let range = answer.range(of: bounded, options: [.regularExpression, .caseInsensitive]) else {
                return nil
            }
            return (name, range)
        }.sorted { $0.1.lowerBound < $1.1.lowerBound }
        guard (1...6).contains(matches.count),
            zip(matches, matches.dropFirst()).allSatisfy({ !$0.1.overlaps($1.1) })
        else { return nil }
        names = matches.map { $0.0 }
        let ending = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".。!！"))
        bareName =
            names.count == 1 && answer.trimmingCharacters(in: ending).caseInsensitiveCompare(names[0]) == .orderedSame
    }

    func visible(in scene: Scene) -> [String] {
        guard !scene.truncated, scene.nodes.count <= 90 else { return [] }
        let current = Set(Self.choices(in: scene.nodes))
        // Filtering the first name would change the meaning of "second".
        return names.allSatisfy(current.contains) ? names : []
    }
}
