import Foundation

/// One word of a generated phrase with the model's log-probability of all its tokens. The first word has no
/// leading space (the caller owns the space, or it is the end of the typed word); each further word starts
/// with exactly one space.
public struct GeneratedWord: Sendable, Equatable {
    public let text: String
    public let logprob: Double
    public init(text: String, logprob: Double) {
        self.text = text
        self.logprob = logprob
    }
}

public enum CompletionHide: Sendable, Equatable {
    case empty, lowConfidence, unsafe

    /// The code of `WhyLog`.
    public var code: String {
        switch self {
        case .empty: return "empty"
        case .lowConfidence: return "low-confidence"
        case .unsafe: return "unsafe"
        }
    }
}

public enum CompletionDecision: Sendable, Equatable {
    case show(String)
    case hide(CompletionHide)
}

/// T8.3: shown or not. A wrong offer is worse than none, so the phrase is cut before the first word the model
/// was unsure of, never goes past the end of a phrase, and does not end on a preposition.
public enum CompletionGate {
    private static let dangling: Set<String> = [
        "в", "во", "на", "и", "а", "но", "с", "со", "к", "ко", "у", "о", "об", "от", "по", "за", "из", "для", "что",
        "как", "не", "или", "я", "мы", "вы", "же", "бы", "до", "при", "над", "под", "про",
        "the", "a", "an", "to", "of", "in", "on", "at", "for", "and", "or", "but", "with", "by", "is", "are", "be",
        "that", "this", "my", "your", "i", "we", "you", "it", "as", "if", "so",
    ]
    private static let enders: Set<Character> = [".", "!", "?", "…"]

    /// The same for a phrase cut to the room its line has.
    public static func withoutDangling(_ text: String) -> String {
        var words = text.components(separatedBy: " ")
        while let last = words.last, dangling.contains(bare(last)), words.dropLast().contains(where: { !$0.isEmpty }) { words.removeLast() }
        return words.joined(separator: " ")
    }

    public static func decide(_ words: [GeneratedWord], policy: CompletionPolicy) -> CompletionDecision {
        guard let first = words.first else { return .hide(.empty) }
        guard safe(first.text, leadingSpace: false) else { return .hide(.unsafe) }
        guard first.logprob.isFinite, exp(first.logprob) >= policy.firstWordMin else { return .hide(.lowConfidence) }
        var kept = [first.text]
        var ended = first.text.last.map(enders.contains) == true
        var index = 1
        while !ended, index < words.count, kept.count < policy.maxWords {
            let next = words[index]
            guard safe(next.text, leadingSpace: true), next.logprob.isFinite, exp(next.logprob) >= policy.nextWordMin
            else { break }
            kept.append(next.text)
            ended = next.text.last.map(enders.contains) == true
            index += 1
        }
        // A phrase cut short must not end on a word which needs a continuation. The first word stays.
        if !ended {
            while kept.count > 1, dangling.contains(bare(kept[kept.count - 1])) { kept.removeLast() }
        }
        // Decision 61: the sign that ends a sentence is the owner's.
        var text = kept.joined()
        while let last = text.last, enders.contains(last) { text.removeLast() }
        return text.contains(where: { $0.isLetter || $0.isNumber }) ? .show(text) : .hide(.empty)
    }

    /// A phrase from the owner's own history passes the same test as a word of the model's (no address, number, path).
    public static func isSafePhrase(_ phrase: String) -> Bool {
        let words = phrase.split(separator: " ", omittingEmptySubsequences: true)
        return !words.isEmpty && words.allSatisfy { safe(String($0), leadingSpace: false) }
    }

    private static func bare(_ text: String) -> String {
        text.trimmingCharacters(in: CharacterSet.letters.inverted).lowercased()
    }

    /// A word of letters with marks around it; no digits, address, path or identifier characters.
    private static func safe(_ text: String, leadingSpace: Bool) -> Bool {
        var body = Substring(text)
        if leadingSpace {
            guard body.first == " " else { return false }
            body = body.dropFirst()
        }
        let opening: Set<Character> = ["«", "(", "\"", "„", "“"]
        let closing: Set<Character> = [".", ",", "!", "?", "…", ":", ";", ")", "»", "\"", "”", "“", "—", "–"]
        while let head = body.first, opening.contains(head) { body = body.dropFirst() }
        while let tail = body.last, closing.contains(tail) { body = body.dropLast() }
        guard !body.isEmpty else { return false }
        // Letters only; a hyphen or an apostrophe inside a word is fine, a digit, dot, slash or @ is not.
        return body.first?.isLetter == true && body.last?.isLetter == true && body.allSatisfy {
            $0.isLetter || $0 == "-" || $0 == "'" || $0 == "’"
        }
    }
}

/// T8.2/T8.3: typing the first letters of an offer shortens it instead of asking the model again.
public enum CompletionShortening {
    /// The rest of the offer after `typed`; empty when it was typed in full; nil when the text differs.
    public static func remaining(suggestion: String, typed: String) -> String? {
        guard suggestion.utf16.starts(with: typed.utf16) else { return nil }
        return String(suggestion.dropFirst(typed.count))
    }
}
