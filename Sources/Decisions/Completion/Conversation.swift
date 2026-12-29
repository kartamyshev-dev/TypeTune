import Foundation

/// Decision 67: what the owner answers: the last turns above an agent's input box in a terminal, for a continuation.
/// Read from the terminal's own text, kept in memory only, never written or logged. The box is told by its shape, as Pretype does: a prompt mark between two rules (Claude Code).
public struct Conversation: Sendable, Equatable {
    public struct Turn: Sendable, Equatable {
        public let mine: Bool
        public var text: String

        public init(mine: Bool, text: String) { (self.mine, self.text) = (mine, text) }
    }

    /// Characters of the last answer and of all of it: more is not read in time.
    static let answerLimit = 700, limit = 1100, mineLimit = 240

    public let turns: [Turn]

    /// Nil: no agent's box on this screen (a shell, an editor), or nothing readable above it.
    /// - agent: it is known otherwise that an agent runs there (Herdr tells).
    public init?(screen: String, agent: Bool = false) {
        let lines = screen.components(separatedBy: "\n")
        guard let box = lines.indices.last(where: { $0 > 0 && Self.isPrompt(lines[$0]) && Self.isRule(lines[$0 - 1]) }) else { return nil }
        // The box one types in now, not one an agent left behind above a shell: closed by a rule, and under it nothing but the agent's own indented lines.
        guard let end = lines[(box + 1)...].prefix(16).firstIndex(where: Self.isRule), lines[(box + 1)..<end].allSatisfy({ $0.hasPrefix("  ") || $0.allSatisfy(\.isWhitespace) }),
              lines[(end + 1)...].filter({ $0.contains { !$0.isWhitespace } }).count <= 14,
              agent || lines[(end + 1)...].allSatisfy({ $0.first?.isWhitespace ?? true }) else { return nil }
        var found: [Turn] = [], open: Turn?, skipping = false
        func close() {
            if var turn = open {
                turn.text = turn.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                // A key or a password on the screen is not for a suggestion.
                if turn.mine ? !turn.text.isEmpty : Self.isProse(turn.text), let clean = SecretScrubber.scrub(turn.text) {
                    turn.text = clean
                    found.append(turn)
                }
            }
            open = nil
        }
        for line in lines[..<(box - 1)] {
            let text = line.trimmingCharacters(in: .whitespaces)
            // Far to the right stands the agent's own notice, not its answer.
            guard let first = text.first, line.prefix(40).contains(where: { !$0.isWhitespace }) else { continue }
            if Self.isPrompt(line) || "●⏺".contains(first) {
                close()
                skipping = false
                open = Turn(mine: Self.isPrompt(line), text: String(text.dropFirst()))
            } else if "⎿└".contains(first) || line.first == first && "✻✳✶✢✽※·".contains(first) {
                // A tool's output, the «working» line: up to the next turn.
                close()
                skipping = true
            } else if !skipping, !Self.isRule(line) {
                // The screen may begin inside an answer.
                if open == nil { open = Turn(mine: false, text: "") }
                open?.text += " " + String(text.map { "│┃┌┐└┘├┤┬┴┼─━".contains($0) ? " " : $0 })
            }
        }
        close()
        var kept: [Turn] = [], left = Self.limit
        for turn in found.reversed() where left > 0 {
            let room = min(left, turn.mine ? Self.mineLimit : kept.contains { !$0.mine } ? Self.mineLimit : Self.answerLimit)
            let text = Self.tail(turn.text, room)
            left -= text.count
            if let last = kept.first, last.mine == turn.mine { kept[0].text = text + " " + last.text } else { kept.insert(Turn(mine: turn.mine, text: text), at: 0) }
        }
        guard kept.contains(where: { !$0.mine }) else { return nil }
        turns = kept
    }

    /// The conversation up to the caret, as a text a base model goes on with.
    public func prompt(typed: String) -> String {
        turns.map { ($0.mine ? "Пользователь: " : "Ассистент: ") + $0.text }.joined(separator: "\n") + "\nПользователь: " + CompletionPrompt.tail(of: typed).replacingOccurrences(of: "\n", with: " ")
    }

    private static func isPrompt(_ line: String) -> Bool {
        guard let first = line.first, "❯›>".contains(first) else { return false }
        return line.dropFirst().first.map { $0 == " " || $0 == "\u{a0}" } ?? true
    }

    static func isRule(_ line: String) -> Bool {
        let body = line.trimmingCharacters(in: .whitespaces)
        return body.count >= 10 && body.filter { $0 == "─" }.count * 10 >= body.count * 8
    }

    /// Words to a person: not a command, a path or a list of files.
    private static func isProse(_ text: String) -> Bool {
        let letters = text.filter(\.isLetter)
        return text.split(separator: " ").count >= 3 && letters.filter { !$0.isASCII }.count * 2 >= letters.count && !letters.isEmpty
    }

    /// The end of a text, from the beginning of a word.
    private static func tail(_ text: String, _ limit: Int) -> String {
        guard text.count > limit else { return text }
        let end = text.suffix(limit)
        return "…" + (end.firstIndex(of: " ").map { String(end[end.index(after: $0)...]) } ?? String(end))
    }
}
