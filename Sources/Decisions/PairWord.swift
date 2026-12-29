/// T3.2: the first word of a line, up to 3 letters, has no context, so the model leaves `yt` alone; with it before
/// the second word (`pyf.`) even that word's own switch is not clear (`yt pyf.` against `yt знаю`). The two are decided
/// together, in one model call with the second word's own lines (its two, and the sign control of a word ending in a sign):
/// the readings of the two words, whole lines in the app's frame. Both are converted only if that reading beats every
/// other line by the layout margin; otherwise the second word's own decision (its own lines, as before) stands.
public struct PairWord: Sendable {
    /// The first word as typed, the one space, the second word as typed, and their other-layout forms.
    let first, firstAlternate, second, secondAlternate: String
    /// The second word's own options (`BoundaryWord.options`, whose context is the first word and its space: both as typed,
    /// the second converted, maybe a control), then the first converted with the second as typed, then both converted.
    public let lines: [String]
    private let ownCount: Int
    /// What `ShortWords` tells of the first word (true: it stays as typed), and of both: neither is a word as typed and both are in the other layout, so that the model is not asked.
    let firstKeeps: Bool?
    public let listed: Bool

    /// The first word, as typed.
    public var firstWord: String { first }

    /// What the edit replaces: the first word, the space, the second word, as typed.
    public var replaced: String { first + " " + second }

    /// The second word's own decision: its own lines, as they would have been scored alone.
    public func own(scores: [Double]) -> [Double] { Array(scores.prefix(ownCount)) }

    /// Both converted (the last line) must beat every other line by the layout margin.
    public func decide(scores: [Double]) -> Bool {
        guard scores.count == lines.count, scores.allSatisfy(\.isFinite), let rival = scores.dropLast().max() else {
            return false
        }
        // «не и» typed in Russian is not `yt b`, whatever the model says (the owner, 2026-12-28).
        return firstKeeps != true && scores[scores.count - 1] - rival > LayoutChoice.margin
    }

    /// The second word is converted by its own decision: the first goes with it, being no word as typed (`r xtve` is «к чему», not `r чему`).
    public var firstFollows: Bool { firstKeeps == false }

    /// Backspace over both words, both converted in Unicode, then the layout.
    public func edit(layout: String) -> KeystrokeEdit? {
        KeystrokeEdit(deleteCount: first.count + 1 + second.count, text: firstAlternate + " " + secondAlternate,
                      layout: layout)
    }

    init?(first: String, firstAlternate: String, second: String, secondAlternate: String, own: [String], firstKeeps: Bool?, listed: Bool) {
        guard firstAlternate.count == first.count, own.count >= 2 else { return nil }
        self.first = first
        self.firstAlternate = firstAlternate
        self.second = second
        self.secondAlternate = secondAlternate
        ownCount = own.count
        self.firstKeeps = firstKeeps
        self.listed = listed
        lines = own + [firstAlternate + " " + second, firstAlternate + " " + secondAlternate]
    }
}

extension BoundaryWord {
    /// The first word of the line is at most 3 letters of the layout's alphabet, one space follows, nothing else
    /// precedes the second word, and the other-layout form of the first word (`firstAlternate`) is letters of the other
    /// alphabet. Never in a code editor, and only where the second word is made of letters in both layouts.
    /// - enabled: `pairWord.v1`; off, no pair is made.
    /// Never where the text cannot be read: the keys typed since a reset do not say what stands left of the first word
    /// (its `startsAfterBoundary` is false by then), and a false edit is worse than a miss (review fix 28); unless it is known that the
    /// line begins with it (`known`: `TypedWord.originIntact`), or both are listed (`ShortWords`): the edit erases only what was typed since.
    /// - typed: what was typed since the last reset, before the second word: an edit cannot erase a first word typed before it (a click to the end of the line).
    public func pair(firstAlternate: (String) -> String?, enabled: Bool = true, known: Bool = false, typed history: String? = nil) -> PairWord? {
        guard enabled, !codeHost, typed.count <= TypedWord.limit, alternate.allSatisfy(\.isLetter),
              head.hasSuffix(" "), head.dropLast().last != " " else { return nil }
        let first = String(head.dropLast())
        guard (1...3).contains(first.count), history?.hasSuffix(first + " ") ?? true, BoundaryWord.script(first, source),
              let other = firstAlternate(first), other != first, other.count == first.count,
              other.allSatisfy(\.isLetter), BoundaryWord.script(other, source.other) else { return nil }
        let keeps = ShortWords.keeps(first, other, source)
        // `'nj` is «это»: a sign in it is a letter only if the list has that word. Two single letters may be anything.
        let listed = keeps == false && typed.count <= ShortWords.limit && ShortWords.keeps(typed, alternate, source) == false && first.count + typed.count > 2
        guard first.allSatisfy(\.isLetter) || keeps == false, readable || known || listed else { return nil }
        return PairWord(first: first, firstAlternate: other, second: typed, secondAlternate: alternate,
                        own: options.lines, firstKeeps: keeps, listed: listed)
    }
}
