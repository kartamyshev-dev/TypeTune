import Foundation

/// Compare complete lines. The model chooses among insertions only.
public struct SignEdits: Sendable {
    public enum Trigger: String, Codable, Sendable { case sentence, command }
    public let text: String
    public let candidates: [String]

    public init(text: String, trigger: Trigger) {
        self.text = text
        self.candidates = Self.lines(text: text, trigger: trigger)
    }

    public struct Change: Sendable {
        public let before, after: String
        public func applying(to current: String, undo: Bool = false) -> String? {
            guard current.utf16.elementsEqual((undo ? after : before).utf16) else { return nil }
            return undo ? before : after
        }
    }

    public struct Ranking: Sendable {
        public let leader: String
        public let gap: Double
        public let preview: Change?
        public var suggested: Change? { gap > 2.0 ? preview : nil }
    }

    public func rank(scores: [Double]) -> Ranking? {
        let lines = candidates
        guard lines.count == scores.count, lines.count > 1, scores.allSatisfy(\.isFinite) else { return nil }
        let order = scores.indices.sorted { scores[$0] > scores[$1] }
        let best = order[0]
        let gap = scores[best] - scores[order[1]]
        guard gap.isFinite else { return nil }
        let preview = best != 0 && gap > 0 ? Change(before: text, after: lines[best]) : nil
        return Ranking(leader: preview?.after ?? text, gap: gap, preview: preview)
    }

    private static func lines(text: String, trigger: Trigger) -> [String] {
        guard text.utf16.count <= 128, !CodeContext.inDeclaration(text), let end = text.last else { return [text] }
        let finished = ".?!".contains(end)
        guard finished || (trigger == .command && end.isLetter) else { return [text] }
        let body = text.dropLast(finished ? 1 : 0)
        let words = body.split(separator: " ", omittingEmptySubsequences: false)
        guard (2...6).contains(words.count), body.last?.isLetter == true,
              words.allSatisfy({ word in
                  let letters = word.dropLast(word.last == "," ? 1 : 0)
                  return !letters.isEmpty && letters.allSatisfy(\.isLetter)
              }) else { return [text] }
        let gaps = body.indices.dropFirst().filter { body[$0] == " " && body[body.index(before: $0)].isLetter }
        var lines = [text]
        for (offset, i) in gaps.enumerated() {
            let prefix = String(text[..<i]) + ","
            lines.append(prefix + text[i...])
            for j in gaps.dropFirst(offset + 1) {
                lines.append(prefix + text[i..<j] + "," + text[j...])
            }
        }
        if !finished {
            lines += lines.flatMap { [$0 + ".", $0 + "?"] }
        }
        return lines
    }
}
