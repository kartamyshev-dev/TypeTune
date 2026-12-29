/// Three levels of how readily a continuation is shown (T8.3). The idea is Cotabby's confidence floor on the
/// model's own probabilities (no code taken); the thresholds are TypeTune's own and are tuned on
/// fixtures/completion-dev.jsonl only (benchmarks/completion-s8/README.md).
public enum CompletionLevel: String, CaseIterable, Sendable { case careful, balanced, eager }

public struct CompletionPolicy: Sendable, Equatable {
    public var level: CompletionLevel
    /// Letters of an unfinished word needed before the word is completed.
    public var minPrefix: Int
    /// Words shown at most.
    public var maxWords: Int
    /// Probability of the first word (or of the rest of the typed word) at which it is shown.
    public var firstWordMin: Double
    /// Probability of each further word at which the phrase keeps growing.
    public var nextWordMin: Double

    public init(level: CompletionLevel, minPrefix: Int, maxWords: Int, firstWordMin: Double, nextWordMin: Double) {
        self.level = level
        self.minPrefix = minPrefix
        self.maxWords = maxWords
        self.firstWordMin = firstWordMin
        self.nextWordMin = nextWordMin
    }

    /// Decision 66: the same for a model that only goes on with a text. It is not sure of itself without reason, as one trained to answer is: at 0.1 it is right in 44 % of its offers
    /// after a word, the other at 0.3 in 24 % (benchmarks/continuation-2026-12-28).
    public var forBaseModel: CompletionPolicy {
        var policy = self
        (policy.firstWordMin, policy.nextWordMin) = (0.1, 0.07)
        return policy
    }

    public static func standard(_ level: CompletionLevel) -> CompletionPolicy {
        // Thresholds are probabilities of the word. Picked on fixtures/completion-dev.jsonl and completion-s8-dev.jsonl
        // (benchmarks/completion-s8/README.md): the score is flat from 0.2 to 0.5, and a word is worth showing when it
        // is right more often than 0.3 of the time, the price of silence on the 1.0 / 0.3 / 0 scale.
        switch level {
        case .careful: CompletionPolicy(level: level, minPrefix: 3, maxWords: 3, firstWordMin: 0.5, nextWordMin: 0.6)
        // Decision 63: whole phrases. At 0.4 for each further word none of 227 places after a word was offered three words; at 0.2 with Gemma 31 % of the offers are that
        // long, and the first word is as often right (benchmarks/continuation-2026-12-28).
        case .balanced: CompletionPolicy(level: level, minPrefix: 2, maxWords: 8, firstWordMin: 0.3, nextWordMin: 0.2)
        case .eager: CompletionPolicy(level: level, minPrefix: 2, maxWords: 12, firstWordMin: 0.2, nextWordMin: 0.1)
        }
    }
}
