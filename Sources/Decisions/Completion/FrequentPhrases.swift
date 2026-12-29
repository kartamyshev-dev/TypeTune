import Foundation

/// T8.3: phrases the user types again and again, offered without the model. A sequence of three words
/// (two of context and the next) counts when it was typed at least `minCount` times and, among all the times the
/// two context words were typed, at least `minShare` of them continued with this word. Sentences are separate:
/// no sequence crosses a full stop, a question or exclamation mark or a line break. Built from history lines
/// which `TypingHistory` already scrubbed; kept in memory.
public struct FrequentPhrases: Sendable {
    private struct Next: Sendable { var total = 0; var counts: [String: Int] = [:] }
    private var table: [String: Next] = [:]
    private let minCount: Int
    private let minShare: Double

    public init(lines: [String], minCount: Int = 3, minShare: Double = 0.6) {
        self.minCount = minCount
        self.minShare = minShare
        for line in lines {
            for sentence in Self.sentences(line) where sentence.count >= 3 {
                for i in 2..<sentence.count {
                    let key = sentence[i - 2] + " " + sentence[i - 1]
                    table[key, default: Next()].total += 1
                    table[key, default: Next()].counts[sentence[i], default: 0] += 1
                }
            }
        }
    }

    /// Words to put after `left`: the rest of an unfinished word, or the next word, then more while the same
    /// rule holds. The first word has no leading space; later words are joined by one space.
    public func suggest(left: String, maxWords: Int) -> String? {
        guard maxWords > 0, let last = left.last else { return nil }
        let finished = last == " "
        guard let end = left.trimmingCharacters(in: .whitespaces).last, !".!?…\n".contains(end) else { return nil }
        var context = Self.sentences(left).last ?? []
        var prefix = ""
        if !finished {
            guard let partial = context.popLast() else { return nil }
            prefix = partial
        }
        guard context.count >= 2 else { return nil }
        var out = [String]()
        var window = Array(context.suffix(2))
        var first = true
        while out.count < maxWords, let word = best(after: window, prefix: first ? prefix : "") {
            out.append(first ? String(word.dropFirst(prefix.count)) : word)
            first = false
            window = [window[1], word]
        }
        return out.isEmpty ? nil : out.joined(separator: " ")
    }

    private func best(after window: [String], prefix: String) -> String? {
        guard let entry = table[window[0] + " " + window[1]] else { return nil }
        let candidates = entry.counts.filter { $0.key.hasPrefix(prefix) && $0.key.count > prefix.count }
        guard let top = candidates.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }) else {
            return nil
        }
        guard top.value >= minCount, Double(top.value) >= minShare * Double(entry.total) else { return nil }
        return top.key
    }

    /// Lowercased words without marks around them, one array per sentence.
    private static func sentences(_ text: String) -> [[String]] {
        var result = [[String]]()
        var current = [String]()
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            for raw in line.split(whereSeparator: { $0.isWhitespace }) {
                let word = raw.lowercased().trimmingCharacters(in: CharacterSet.letters.inverted)
                if raw.contains(where: { $0.isNumber }) {
                    if !current.isEmpty { result.append(current) }
                    current = []
                } else if !word.isEmpty { current.append(word) }
                if raw.last.map({ ".!?…".contains($0) }) == true {
                    if !current.isEmpty { result.append(current) }
                    current = []
                }
            }
            if !current.isEmpty { result.append(current) }
            current = []
        }
        return result
    }
}
