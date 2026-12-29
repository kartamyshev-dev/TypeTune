/// T3.1 (G3b, `benchmarks/layout-early`): a word typed in the wrong layout, decided while it is typed, on its 3rd to
/// 5th letter. The unit is the measured one: the line's left context and the typed prefix against the same keys in the
/// other layout, scored as an unfinished line (no final "\n"). Only a difference above `threshold` switches; the space
/// still decides everything else (`BoundaryWord`, margin 2).
public struct EarlyWord: Sendable {
    /// Natural log units. The lowest value on the grid with no false switch on the open part (1739 right-layout words,
    /// 3rd to 5th letter, the app's own rule: `benchmarks/layout-early/README.md`, section «T3.1»), frozen before the
    /// control was counted; never lowered to fit a result. The first measurement gave 10 on prefixes alone; a whole word of
    /// 3 to 5 letters in the open frame (the app cannot tell it is finished) moved it: «Скопируй без изменений руддщ».
    public static let threshold = 18.0
    /// Typed letters at which the decision may be asked. The 2nd letter gave a false switch on the control.
    public static let lengths = 3...5

    public let typed: String
    public let alternate: String
    /// Two lines: the typed prefix and the other-layout prefix, each after the left context.
    public let lines: [String]

    /// The tap's check before it asks the main thread, without Accessibility or the model: a word of 3 to 5 letters of
    /// the current layout (which has a RU/EN pair), where the main thread allows it, not begun before a late reset.
    public static func asks(word: String, language: LayoutSource?, allowed: Bool, partial: Bool) -> Bool {
        guard allowed, !partial, let language, lengths.contains(word.count), word.allSatisfy(\.isLetter) else {
            return false
        }
        return BoundaryWord.script(word, language)
    }

    /// - prefix: the typed word so far; `alternate` the same keys in the other layout.
    /// - field, history, startsAfterBoundary: as for `BoundaryWord`; the line before the word must hold something: the
    ///   first word of a field has no context and waits for the space (measured recall 0.2 to 0.5).
    /// - codeHost: never in an editor of code; the dictionary rule there needs a whole word.
    /// The token rules (`~/word`, `--word`, `x=word`, declarations) are `BoundaryWord`'s own.
    public init?(prefix: String, field: FieldText, history: String, startsAfterBoundary: Bool, source: LayoutSource,
                 alternate: String, codeHost: Bool) {
        guard !codeHost, Self.lengths.contains(prefix.count), alternate.count == prefix.count,
              prefix.allSatisfy(\.isLetter), alternate.allSatisfy(\.isLetter),
              let base = BoundaryWord(word: prefix, field: field, history: history,
                                      startsAfterBoundary: startsAfterBoundary, source: source, alternate: alternate,
                                      boundary: " ", codeHost: false, whole: false),
              base.context.contains(where: { !$0.isWhitespace }) else { return nil }
        typed = prefix
        self.alternate = alternate
        lines = base.options.lines
    }

    /// `scores` of `lines`, in the open frame.
    public func decide(scores: [Double]) -> Bool {
        guard scores.count == 2, scores.allSatisfy(\.isFinite) else { return false }
        return scores[1] - scores[0] > Self.threshold
    }

    /// Backspace over the prefix, the other-layout prefix in Unicode, then the layout.
    public func edit(layout: String) -> KeystrokeEdit? {
        KeystrokeEdit(deleteCount: typed.count, text: alternate, layout: layout)
    }
}
