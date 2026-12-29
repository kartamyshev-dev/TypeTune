/// What the engine may offer at the caret (T8.3). Only the text left of the caret is looked at: a finished word
/// followed by one space gives the next word; 2-3 letters (the level decides) of an unfinished ordinary word give
/// its ending. Numbers, links, addresses, identifiers, acronyms and mixed alphabets give nothing.
public enum CompletionTrigger: Equatable, Sendable {
    case nextWord(LayoutSource)
    case completeWord(prefix: String, source: LayoutSource)

    private static let trailing: Set<Character> = [",", ";", ":", ".", "!", "?", "…", "—", "–", "-"]

    /// `minPrefix` nil: the end of a word is never offered (the setting "within words" is off).
    public static func analyze(left: String, minPrefix: Int?) -> CompletionTrigger? {
        analyze(left: left, minPrefix: minPrefix ?? Int.max)
    }

    public static func analyze(left: String, minPrefix: Int) -> CompletionTrigger? {
        guard let last = left.last, !left.isEmpty else { return nil }
        if last == " " {
            let body = left.dropLast()
            guard let before = body.last, before != " ", !before.isNewline else { return nil }
            var token = body.split(separator: " ", omittingEmptySubsequences: true).last.map(String.init) ?? ""
            // A new sentence is a guess the model makes poorly, and it must not be capitalised for the user.
            if let end = token.last, ".!?…".contains(end) { return nil }
            while let end = token.last, trailing.contains(end) { token.removeLast() }
            guard let source = source(of: token), agrees(source, with: body) else { return nil }
            return .nextWord(source)
        }
        let token = left.split(separator: " ", omittingEmptySubsequences: true).last.map(String.init) ?? ""
        guard token.count >= max(1, minPrefix), token.count <= 24, token.last == last,
              let source = source(of: token), agrees(source, with: left.dropLast(token.count)) else { return nil }
        return .completeWord(prefix: token, source: source)
    }

    /// The word before the last one is in the same alphabet, when it is a word at all.
    private static func agrees(_ source: LayoutSource, with head: Substring) -> Bool {
        var tokens = head.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        if head.last != " " { _ = tokens.popLast() }
        guard var previous = tokens.last else { return true }
        while let end = previous.last, trailing.contains(end) { previous.removeLast() }
        guard let other = [LayoutSource.ru, .en].first(where: { LayoutOptions.eligible(previous, in: $0) }) else {
            return true
        }
        return other == source
    }

    /// One ordinary word of one alphabet, not an acronym or a camel-case name.
    private static func source(of word: String) -> LayoutSource? {
        guard !word.isEmpty, word.count <= 32, !WordCorrection.protected(word) else { return nil }
        for source in [LayoutSource.ru, .en] where LayoutOptions.eligible(word, in: source) { return source }
        return nil
    }
}
