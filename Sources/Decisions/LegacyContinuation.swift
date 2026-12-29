/// The old path of continuations (one word after a finished one), removed from the app in T9.2. What is left is the decoder of
/// `LocalModel.continuation` and this input of it: the baseline of T8.3 (`ModelBench completion-base`), so that the numbers of
/// `benchmarks/completion-s8` can be reproduced.
public struct Continuation: Sendable {
    public let context: String
    public let source: LayoutSource

    public init?(context: String, source: LayoutSource) {
        guard context.last == " ", context.utf16.count <= 192, !CodeContext.inDeclaration(context) else { return nil }
        let words = context.dropLast().split(separator: " ", omittingEmptySubsequences: false)
        guard words.count >= 2 else { return nil }
        for token in words {
            let word = String(token.last == "," ? token.dropLast() : token)
            guard (1...32).contains(word.count), LayoutOptions.eligible(word, in: source),
                  !WordCorrection.protected(word) else { return nil }
        }
        self.context = context
        self.source = source
    }

    public func permits(word: String) -> Bool {
        (1...24).contains(word.count) && LayoutOptions.eligible(word, in: source) && !WordCorrection.protected(word)
    }
}
