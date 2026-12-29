import Foundation

/// T8.3: what the model sees. Only the field text before the caret (512 characters at most), the name of the
/// app and up to two earlier lines of the user's own typing; in a terminal the conversation above an agent's box (`Conversation`). No window title, address or clipboard.
public enum CompletionPrompt {
    public static let fieldLimit = 512
    public static let exampleLimit = 160
    public static let appLimit = 40

    public static func build(field: String, app: String?, examples: [String]) -> String {
        var lines = [String]()
        if let name = clean(app, limit: appLimit) { lines.append("App: " + name) }
        for example in examples.prefix(2) {
            if let text = clean(example, limit: exampleLimit) { lines.append(text) }
        }
        let body = tail(of: field)
        guard !lines.isEmpty else { return body }
        return lines.joined(separator: "\n") + "\n\n" + body
    }

    /// The last `fieldLimit` characters, starting on a word.
    static func tail(of field: String) -> String {
        guard field.count > fieldLimit else { return field }
        var cut = field.suffix(fieldLimit)
        let before = field[field.index(cut.startIndex, offsetBy: -1)]
        if !before.isWhitespace, let space = cut.firstIndex(where: \.isWhitespace) {
            cut = cut[cut.index(after: space)...]
        }
        return String(cut)
    }

    private static func clean(_ text: String?, limit: Int) -> String? {
        guard let text else { return nil }
        let scalars = text.unicodeScalars.map { $0.value < 32 || $0.value == 0x7f || (0x200b...0x200f).contains($0.value)
            || (0x202a...0x202e).contains($0.value) || (0x2066...0x2069).contains($0.value) ? " " : Character($0) }
        let line = String(scalars).split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        guard !line.isEmpty else { return nil }
        return String(line.prefix(limit))
    }

    /// Up to `limit` (never more than 2) lines of history which share the rarest words with the field. The weight
    /// of a word is its inverse document frequency over the history lines; a line is scored by the weights of
    /// the words it shares with the field, softened by its length.
    public static func examples(history: [String], field: String, limit: Int = 2) -> [String] {
        let limit = min(limit, 2)
        guard limit > 0, !history.isEmpty else { return [] }
        let focus = Set(words(in: String(tail(of: field).suffix(240))))
        guard !focus.isEmpty else { return [] }
        let documents = history.map { Set(words(in: $0)) }
        var frequency = [String: Int]()
        for document in documents { for word in document { frequency[word, default: 0] += 1 } }
        let count = Double(history.count)
        func weight(_ word: String) -> Double { log((count + 1) / (Double(frequency[word] ?? 0) + 1)) + 1 }
        let fieldLine = field.trimmingCharacters(in: .whitespacesAndNewlines)
        var scored = [(index: Int, score: Double)]()
        for (index, document) in documents.enumerated() {
            let line = history[index].trimmingCharacters(in: .whitespacesAndNewlines)
            guard line != fieldLine, !fieldLine.hasSuffix(line) else { continue }
            let shared = document.intersection(focus)
            guard !shared.isEmpty else { continue }
            scored.append((index, shared.reduce(0) { $0 + weight($1) } / (1 + 0.1 * Double(document.count))))
        }
        // Newest wins a tie: the history is oldest first.
        scored.sort { $0.score != $1.score ? $0.score > $1.score : $0.index > $1.index }
        return scored.prefix(limit).compactMap { clean(history[$0.index], limit: exampleLimit) }
    }

    private static func words(in text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init).filter { $0.count >= 3 }
    }
}

/// Where every letter asks: the examples stay while a word is typed and are searched for anew at the next one. A search goes through all of the history, and as long as they stay the model
/// need not read the head of the prompt again.
public struct KeptExamples: Sendable {
    /// What stands before the word: the end of it, for the tap's text loses its beginning at every letter (`TypedTail`).
    private var kept: (before: Substring, word: Substring, lines: [String])?

    public init() {}

    public mutating func examples(history: [String], field: String) -> [String] {
        let start = field.lastIndex(where: \.isWhitespace).map(field.index(after:)) ?? field.startIndex
        let before = field[..<start].suffix(64), word = field[start...]
        if let kept, kept.before == before, word.hasPrefix(kept.word) { return kept.lines }
        let lines = CompletionPrompt.examples(history: history, field: field)
        kept = (before, word, lines)
        return lines
    }

    public mutating func forget() { kept = nil }
}
