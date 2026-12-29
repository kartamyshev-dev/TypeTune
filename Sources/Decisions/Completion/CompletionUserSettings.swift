/// T8.3: the three settings a user sees, the same three as Cotabby's continuation settings (ideas only, no code):
/// - length: Cotabby's suggestion word-count presets (SuggestionConfiguration.swift:33-57, stored in
///   SuggestionSettingsStore.swift:135-138); here short / medium / long = 3 / 8 / 12 words at most;
/// - delay: Cotabby's debounce before a request (SuggestionConfiguration.swift:82, default 20 ms at :137, stored in
///   SuggestionSettingsStore.swift:167); here the pause in milliseconds after the last key;
/// - within words: Cotabby's "Suggest while typing a word" (SettingsIndex.swift:22, :123, :345, stored in
///   SuggestionSettingsStore.swift:170); here the ending of a word is offered from 2 letters.
/// How sure the model must be is not a setting in Cotabby either: its floor is fixed in the engine
/// (ConfidenceSuppressionPolicy.swift, used at LlamaRuntimeCore.swift:463). Here it is `CompletionLevel.balanced`;
/// the other two levels exist for evaluation (benchmarks/completion-s8/README.md).
public enum CompletionLength: String, CaseIterable, Sendable {
    case short, medium, long

    public var maxWords: Int {
        switch self {
        case .short: 3
        case .medium: 8
        case .long: 12
        }
    }
}

public struct CompletionUserSettings: Sendable, Equatable {
    public static let delayRange = 0...500

    public var length: CompletionLength
    public var delayMilliseconds: Int
    public var completeWithinWords: Bool

    public init(length: CompletionLength = .medium, delayMilliseconds: Int = 120, completeWithinWords: Bool = true) {
        self.length = length
        self.delayMilliseconds = min(max(delayMilliseconds, Self.delayRange.lowerBound), Self.delayRange.upperBound)
        self.completeWithinWords = completeWithinWords
    }

    /// The pause before a question: the owner's own; else short where the key asks (`OfferFromKey`), and where a field has shown the letter, but not after a wrong one in the same word.
    public static func pause(owner: Int?, fromKey: Bool, missed: Bool = false) -> Int {
        owner.map { min(max($0, delayRange.lowerBound), delayRange.upperBound) } ?? (fromKey && !missed ? OfferFromKey.pause : 120)
    }

    /// Length caps the words of the confidence level; the level keeps its own thresholds.
    public func policy(confidence: CompletionLevel = .balanced) -> CompletionPolicy {
        var policy = CompletionPolicy.standard(confidence)
        policy.maxWords = min(policy.maxWords, length.maxWords)
        if length == .long { policy.maxWords = length.maxWords }
        return policy
    }

    /// Letters needed before the end of a word is offered; nil when words are not completed.
    public func minPrefix(confidence: CompletionLevel = .balanced) -> Int? {
        completeWithinWords ? CompletionPolicy.standard(confidence).minPrefix : nil
    }
}
