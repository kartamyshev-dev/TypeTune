/// G9, first part: a comma while typing (G8). After each space every gap with two words or more to its right not
/// decided yet is decided (k ≥ 2): the line up to w(n) without and with the comma, scored without the final "\n".
/// Decision 50: when the sentence is finished by `.?!` or Enter, its gaps not decided yet are decided too.
/// Only plain words around the gap: mentions, links, digits and code stay as typed.
public struct TypingComma: Sendable, Equatable {
    /// Lines longer than this keep their end, cut at a word: the model sees the recent text only.
    static let lineLimit = 256

    /// Words to the right of the gap.
    public let lag: Int
    public let language: LayoutSource
    /// Without and with the comma: the line up to w(n) while typing, the whole sentence at its end.
    public let lines: [String]
    /// The line before the gap. With the field it names the place.
    public let prefix: String
    /// From the gap to the caret: the typed space, a sentence sign.
    public let tail: String

    /// Frozen in G8 (`benchmarks/punctuation/g8/thresholds.json`: Qwen 0.8B without the final "\n", k = 2,
    /// rule P ≥ 0.98 on the open part): Russian Δ ≥ 0.5, English Δ > 0. The same at every k: at k = 1 the
    /// frozen Russian rule is Δ > 0 (open 130/2/20), Δ ≥ 0.5 gives 120/0/30 — a false edit is worse than a miss.
    public static func decide(delta: Double, language: LayoutSource) -> Bool {
        language == .ru ? delta >= 0.5 : delta > 0
    }

    /// `left`: the text left of the caret, ending with the space just typed.
    public init?(left: String, lag: Int) {
        let line = FieldEdit.currentLine(in: left)
        guard lag >= 1, line.last == " " else { return nil }
        let body = String(line.dropLast())
        let parts = body.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard parts.count > lag else { return nil }
        self.init(parts: parts, gap: parts.count - 1 - lag, from: 0, language: Self.language(of: body), sign: "",
                  space: " ", sentence: false)
    }

    private init?(parts: [String], gap: Int, from start: Int, language: LayoutSource?, sign: String, space: String,
                  sentence: Bool) {
        guard let language, gap >= start, Self.isWord(parts[gap]), gap + 1 < parts.count,
              Self.isWord(Self.bare(parts[gap + 1])), parts[(gap + 1)...].allSatisfy(Self.isText) else { return nil }
        let prefix = parts[...gap].joined(separator: " ")
        let rest = parts[(gap + 1)...].joined(separator: " ")
        let tail = " " + rest + sign + space
        // One keystroke edit writes the tail back with the comma.
        guard tail.count < TypedWord.limit else { return nil }
        let head = sentence ? parts[start...gap].joined(separator: " ") : prefix
        lag = parts.count - 1 - gap
        self.language = language
        self.prefix = prefix
        self.tail = tail
        lines = [Self.trimmed(head + " " + rest), Self.trimmed(head + ", " + rest)]
    }

    /// The one or two words after the gap, without signs and case: with the prefix they name the place for a refusal.
    public var next: [String] {
        tail.split(separator: " ").prefix(2).map { word in
            String(Self.bare(String(word)).lowercased().reversed().drop { !$0.isLetter && !$0.isNumber }.reversed())
        }
    }

    /// - again: the second answer on a near miss, on the whole sentence: a clear lead.
    public func decide(_ scores: [Double], again: Bool = false) -> Bool {
        guard let delta = Self.margin(scores) else { return false }
        return Self.decide(delta: delta, language: language) && (!again || delta >= Self.secondMargin)
    }

    public static func margin(_ scores: [Double]) -> Double? {
        scores.count == 2 && scores.allSatisfy(\.isFinite) ? scores[1] - scores[0] : nil
    }

    /// Build 34: two words to the right are often too few («проверь дополнительно что нет»: 0.497 of 0.5, the whole sentence 2.18). A
    /// gap refused with a margin above `nearMiss` is asked once more when the sentence is finished, and needs `secondMargin` then.
    /// Open part (1640 Russian gaps, benchmarks/ban-audit-2026-12-27): +1 right, +0…1 false; lower limits add false commas faster.
    static let nearMiss = -1.0
    static let secondMargin = 1.0

    /// The gaps to decide now: every gap with two words or more to its right not decided yet (no limit on k,
    /// after the synthetic run), the oldest first, up to text that is not typed back (`isText`) or a tail too long to write. A pair
    /// that is not two plain words («что 0.8B») is no gap itself and does not hide those left of it.
    public static func candidates(left: String, decided: (String) -> Bool) -> [TypingComma] {
        let line = FieldEdit.currentLine(in: left)
        guard line.last == " " else { return [] }
        let parts = line.dropLast().split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        return gaps(parts: parts, last: parts.count - 3, from: 0, language: language(of: line), sign: "", space: " ", sentence: false,
                    decided: decided)
    }

    private static func gaps(parts: [String], last: Int, from start: Int, language: LayoutSource?, sign: String, space: String,
                             sentence: Bool, decided: (String) -> Bool) -> [TypingComma] {
        var gaps: [TypingComma] = []
        for gap in stride(from: last, through: start, by: -1) {
            let right = parts[(gap + 1)...]
            guard right.allSatisfy(isText), right.reduce(1, { $0 + $1.count + 1 }) + sign.count < TypedWord.limit else { break }
            if let comma = TypingComma(parts: parts, gap: gap, from: start, language: language, sign: sign, space: space,
                                       sentence: sentence), !decided(comma.prefix) { gaps.append(comma) }
        }
        return gaps.reversed()
    }

    public enum SentenceEnd: Sendable, Equatable {
        /// `.?!` just typed, perhaps with one space after it.
        case sign
        /// Enter is held: `left` is the text before it, with or without a sign.
        case enter
    }

    /// Decision 50: every gap of the finished sentence not decided yet, each with at least one plain word to its
    /// right (the gap after the last word is not a comma place), up to a word that is not plain or a tail too long
    /// to write. Returned left to right. Lines are the whole sentence without its sign; the tail keeps the sign.
    public static func sentence(left: String, end: SentenceEnd, decided: (String) -> Bool) -> [TypingComma] {
        var body = FieldEdit.currentLine(in: left)
        var space = ""
        if body.last == " " {
            body.removeLast()
            space = " "
        }
        var sign = ""
        while let last = body.last, "?!".contains(last), sign.count < 3 {
            sign.insert(body.removeLast(), at: sign.startIndex)
        }
        // An ellipsis is not a finished sentence; `т.е.` keeps a dot inside its last word.
        if sign.isEmpty, body.last == ".", body.dropLast().last != "." {
            sign = String(body.removeLast())
        }
        let parts = body.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard end == .enter || !sign.isEmpty, parts.last.map(isText) == true else { return [] }
        // The sentence starts after the last word that ends one.
        let start = (parts.dropLast().lastIndex { $0.last.map { ".?!".contains($0) } == true } ?? -1) + 1
        return gaps(parts: parts, last: parts.count - 2, from: start, language: language(of: body), sign: sign, space: space,
                    sentence: true, decided: decided)
    }

    /// Erase from the first chosen gap to the caret and type it back with the commas. All gaps come from
    /// the same text, so their prefixes are prefixes of each other.
    public static func edit(_ chosen: [TypingComma]) -> KeystrokeEdit? {
        guard let first = chosen.min(by: { $0.prefix.count < $1.prefix.count }) else { return nil }
        var text = Array(first.tail)
        for gap in chosen.sorted(by: { $0.prefix.count > $1.prefix.count }) {
            text.insert(",", at: gap.prefix.count - first.prefix.count)
        }
        return KeystrokeEdit(deleteCount: first.tail.count, text: String(text), layout: nil)
    }

    /// Enter: the layout edit of the last word, then the commas found in the corrected text, as one edit. The
    /// commas' tail ends with the corrected word, which replaced `layout.deleteCount` typed characters.
    public static func merge(layout: KeystrokeEdit?, commas: KeystrokeEdit?) -> KeystrokeEdit? {
        guard let commas else { return layout }
        guard let layout else { return commas }
        guard commas.deleteCount >= layout.text.count, commas.text.hasSuffix(layout.text) else { return nil }
        return KeystrokeEdit(deleteCount: commas.deleteCount - layout.text.count + layout.deleteCount, text: commas.text,
                             layout: layout.layout)
    }

    /// A plain word: Russian or English letters, with an inner hyphen or apostrophe. Mentions, links, digits and
    /// code are not. One alphabet (review T1.2 №2: «Пithub» is a word read with a stale layout table, not a word).
    static func isWord(_ word: String) -> Bool {
        guard let first = word.first, first.isLetter, word.last?.isLetter == true,
              word.allSatisfy({ $0.isLetter || $0 == "-" || $0 == "'" || $0 == "’" }) else { return false }
        return BoundaryWord.script(word, .ru) || BoundaryWord.script(word, .en)
    }

    /// Build 34: a token to the right of the gap that is ordinary text, typed back unchanged with the comma before it: words, numbers,
    /// quotes, signs. One of them used to end every gap to its left («запятые то нет,», «что 0.8B»). Code, addresses, flags and the end of
    /// a sentence still do, and so do signs an app may replace while they are typed (`(c)`, `:)`): a blind edit would then erase too much.
    static func isText(_ token: String) -> Bool {
        let characters = Array(token)
        guard let first = characters.first, let last = characters.last, first.isLetter || first.isNumber || opening.contains(first),
              !".?!…".contains(last), characters.contains(where: { $0.isLetter || $0.isNumber }),
              characters.allSatisfy({ $0.isLetter || $0.isNumber || "-'’.,;:«»\"„“”()%".contains($0) }), !token.contains("--") else { return false }
        for (index, character) in characters.enumerated() {
            switch character {
            // Inside a number or a version, not a site or a file.
            case ".": guard index + 1 < characters.count, characters[index + 1].isNumber else { return false }
            // After a word, or in a time; else it may be the start of a smile (`:-D`), which a messenger turns into one symbol.
            case ":", ";":
                let next = index + 1 < characters.count ? characters[index + 1] : " "
                guard !next.isLetter, next != "-", next != "(", next != ")",
                      !next.isNumber || index > 0 && characters[index - 1].isNumber else { return false }
            case "(": guard index == 0 else { return false }
            case ")": guard characters[index - 1].isLetter || characters[index - 1].isNumber else { return false }
            default: break
            }
        }
        let core = characters.reversed().drop { ",;:".contains($0) }.reversed()
        let inner = core.dropFirst().dropLast()
        return !(first == "(" && core.last == ")" && inner.count < 3 && inner.allSatisfy(\.isASCII))
    }

    private static let opening = Set<Character>("«\"„“(")

    /// The word without an opening sign before it and the signs after it. A comma before it is not one: «думаю ,что» is left as typed.
    static func bare(_ token: String) -> String {
        let closing = Set<Character>(",;:»\"“”)")
        return String(token.drop { opening.contains($0) }.reversed().drop { closing.contains($0) }.reversed())
    }

    /// Russian if the line has a Cyrillic letter: a Russian line may hold English terms (GitHub, README) and keeps
    /// the stricter Russian threshold.
    static func language(of line: String) -> LayoutSource? {
        var latin = false
        for character in line where character.isLetter {
            if BoundaryWord.script(String(character), .ru) { return .ru }
            if BoundaryWord.script(String(character), .en) { latin = true }
        }
        return latin ? .en : nil
    }

    static func trimmed(_ line: String) -> String {
        guard line.count > lineLimit else { return line }
        let tail = line.suffix(lineLimit)
        guard let space = tail.firstIndex(of: " ") else { return String(tail) }
        return String(tail[tail.index(after: space)...])
    }
}

/// Decision 49: ⌥Z undoes our last comma edit for 10 s, until a click, an arrow, a shortcut or Enter resets the
/// typed text. Our commas are kept as distances from the end of the typed text, so keys typed after them and our
/// later edits at the end only move them.
public struct CommaUndo: Sendable {
    public static let window: Duration = .seconds(10)
    /// Z on ANSI keyboards.
    public static let key: UInt16 = 6
    /// Farthest first.
    public private(set) var distances: [Int]
    public let places: [String]
    public let until: ContinuousClock.Instant
    /// T6.2: the undo of a typo fix types `old` back over `new` instead of removing commas.
    private let restore: (old: String, new: String)?
    /// The undo of a typo fix, not of commas.
    public var isTypo: Bool { restore != nil }

    /// T6.2: the undo of a typo fix. `distances` are the length of the edit text (from the first changed letter to the
    /// caret) and the distance of the last corrected letter, so an edit of ours that reaches it ends the undo, as for a
    /// comma. Its place is the pair, for the memory of refusals (`TypoRefusals`).
    /// `displacing`: the fix was written while the ⌥Z of a comma was still open (merge review 32 №1): its ⌥Z is then not the owner's
    /// verdict on the word (he is likely after the comma), so it names no place: nothing is refused and no word is learned.
    public init?(typo place: CommaPlace, edit: KeystrokeEdit, at now: ContinuousClock.Instant, displacing: Bool = false) {
        guard let fix = place.fix, !edit.text.isEmpty else { return nil }
        let total = edit.text.count
        distances = [total, fix.new.isEmpty ? total : total - fix.new.count + 1]
        places = displacing ? [] : [TypoRefusals.place(pair: fix.pair)]
        restore = (fix.old, fix.new)
        until = now + Self.window
    }

    /// T6.3: the ⌥Z of a capital (or other tail fix) folded into a layout edit (`EditMerge.layoutTail`): `new` ends the edit's
    /// text and `old` goes back over it. The double-Shift undo of the layout edit is a different one and stays (decision 48).
    public init?(folded old: String, new: String, pair: String, edit: KeystrokeEdit, at now: ContinuousClock.Instant) {
        guard !new.isEmpty, edit.text.hasSuffix(new) else { return nil }
        distances = [new.count, 1]
        places = [TypoRefusals.place(pair: pair)]
        restore = (old, new)
        until = now + Self.window
    }

    /// `indices`: where our commas went into the typed text, ascending (`CommaPlace.edit`). Never found by looking for commas in the
    /// text: it may hold the owner's own, which ⌥Z must leave. `places`: the same gaps for the ledger.
    public init?(edit: KeystrokeEdit, indices: [Int], places: [String], at now: ContinuousClock.Instant) {
        restore = nil
        guard let first = indices.first else { return nil }
        distances = indices.enumerated().map { edit.text.count - ($1 - first + $0) }
        self.places = places
        until = now + Self.window
    }

    /// T32: this undo is a comma's (or an Enter edit's) and still holds back the typo fix of another word (`TypoFix.commaHold` after it was
    /// armed; never longer than its own window).
    public func holdsTypos(at now: ContinuousClock.Instant) -> Bool {
        !isTypo && now < until - Self.window + min(TypoFix.commaHold, Self.window)
    }

    /// A key reached the app. False: the undo is gone.
    public mutating func delivered(_ outcome: TypedWord.Outcome) -> Bool {
        switch outcome {
        case .typed, .boundary:
            return moved(by: 1)
        case .erased:
            return moved(by: -1)
        case .kept:
            return true
        case .reset:
            return false
        }
    }

    /// Our later edit at the end of the typed text: a layout edit, a conversion, a layout undo.
    public mutating func edited(deleteCount: Int, inserted: Int) -> Bool {
        guard let nearest = distances.last, deleteCount < nearest else { return false }
        return moved(by: inserted - deleteCount)
    }

    /// ⌥Z exactly: Option without Shift, Control or Command; Caps Lock does not matter.
    public func swallows(code: UInt16, modifiers: KeyModifiers, at now: ContinuousClock.Instant) -> Bool {
        code == Self.key && modifiers.intersection([.shift, .control, .option, .command]) == [.option] && now < until
    }

    /// Erase from our first comma to the caret and type it back without our commas. `typed`: everything typed
    /// since the last reset, which still holds them.
    public func edit(typed: String) -> KeystrokeEdit? {
        guard let first = distances.first, typed.count >= first else { return nil }
        if let restore {
            let tail = typed.suffix(first)
            guard tail.hasPrefix(restore.new) else { return nil }
            return KeystrokeEdit(deleteCount: first, text: restore.old + tail.dropFirst(restore.new.count), layout: nil, limit: KeystrokeEdit.phraseLimit)
        }
        var tail = Array(typed.suffix(first))
        for distance in distances.reversed() {
            let index = first - distance
            guard tail[index] == "," else { return nil }
            tail.remove(at: index)
        }
        return KeystrokeEdit(deleteCount: first, text: String(tail), layout: nil)
    }

    private mutating func moved(by delta: Int) -> Bool {
        distances = distances.map { $0 + delta }
        return distances.allSatisfy { $0 > 0 }
    }
}

/// Places (field and line before the gap) per decision 49 and the G9 rules: a gap decided in this typing run is
/// not decided again; a comma the owner took back with ⌥Z never comes back before the same words, one he erased not in this line. Our
/// commas are remembered for the current line only, so the next message in the same chat field is decided anew.
/// Build 34: a refusal holds for the words after the gap, not for its beginning alone: one erased comma after «Я думаю» used to
/// end them there for good, in a terminal for every message.
public struct CommaLedger: Sendable {
    static let limit = 512
    private var refused: [(place: String, next: [String])] = []
    /// Our commas of this line and the words after them.
    private var written: [String: [String]] = [:]
    /// Erased by hand in this line, with the same words after them.
    private var erased: [String: [String]] = [:]
    private var decided: Set<String> = []
    /// Refused after two words by a little: asked once more at the end of the sentence (`TypingComma.nearMiss`).
    private var doubtful: Set<String> = []
    private var line = 0
    private var run = 0

    public init() {}

    /// `line` changes with Enter or another field, `run` with every reset of the typed text.
    public mutating func sync(line: Int, run: Int) {
        if line != self.line {
            written = [:]
            erased = [:]
            self.line = line
        }
        if run != self.run {
            decided = []
            doubtful = []
            self.run = run
        }
    }

    /// Without a change: decided. `finished`: the sentence is, so a doubtful gap is asked again.
    public func skips(_ place: String, finished: Bool = false) -> Bool {
        decided.contains(place) && !(finished && doubtful.contains(place))
    }

    /// As far as both are known.
    private static func same(_ a: [String], _ b: [String]) -> Bool { zip(a, b).allSatisfy { $0 == $1 } }

    /// The gap was refused by a little before: its answer now is the second one.
    public func isDoubtful(_ place: String) -> Bool { doubtful.contains(place) }

    /// A gap without a comma where we wrote one: with the same words after it the owner erased it, and it stays so in this line; with
    /// others the line was reworded.
    /// - next: `TypingComma.next`.
    public mutating func admits(_ place: String, next: [String] = [], finished: Bool = false) -> Bool {
        if let was = written.removeValue(forKey: place), Self.same(was, next) { erased[place] = was }
        if let was = erased[place], Self.same(was, next) { return false }
        guard !refused.contains(where: { $0.place == place && Self.same($0.next, next) }) else { return false }
        return !skips(place, finished: finished)
    }

    public mutating func decide(_ places: [String]) {
        decided.formUnion(places)
        doubtful.subtract(places)
    }

    /// Gaps left without a comma, with the model's margins: a near miss stays open for one more answer unless the sentence was finished.
    public mutating func decide(_ places: [String], margins: [Double?], finished: Bool = false) {
        decide(places)
        guard !finished else { return }
        for (place, margin) in zip(places, margins) where (margin ?? -.infinity) > TypingComma.nearMiss { doubtful.insert(place) }
    }

    /// Decision 54: a fix that was decided but not written (a key came first) is looked at again after a pause. Not a refusal,
    /// and not a place we wrote.
    public mutating func undecide(_ places: [String]) { decided.subtract(places.filter { written[$0] == nil }) }

    public mutating func wrote(_ places: [String], next: [[String]] = []) {
        for (index, place) in places.enumerated() { written[place] = index < next.count ? next[index] : [] }
        decided.formUnion(places)
    }

    /// ⌥Z.
    public mutating func refuse(_ places: [String]) {
        for place in places {
            let next = written.removeValue(forKey: place) ?? erased[place] ?? []
            if !refused.contains(where: { $0.place == place && $0.next == next }) { refused.append((place, next)) }
        }
        if refused.count > Self.limit { refused.removeFirst(refused.count - Self.limit) }
    }
}

/// Build 34: the capitals, signs and «?» made in this line, by their pair (`TailRules.scoped`). A Backspace no longer forgets the line, so a
/// fix the owner erased by hand and typed his own way would be made again; it is made once.
public struct MadeTails: Sendable {
    private var pairs: Set<String> = []
    private var run = 0

    public init() {}

    /// `run`: the resets of the typed text (Enter, a click, another window).
    public mutating func sync(run: Int) {
        guard run != self.run else { return }
        pairs = []
        self.run = run
    }

    public func allows(_ pair: String) -> Bool { !pairs.contains(pair) }
    public mutating func made(_ pair: String) { pairs.insert(pair) }
}

/// G9 after the synthetic run: a decided comma as a place in the typed text, not a ready tail. It is written on
/// the tap thread when posting is possible, after any keys typed meanwhile: they are erased and typed back with it.
public struct CommaPlace: Sendable, Equatable {
    /// Position in all text typed since the reset, counting what the history dropped since (`TypedWord.dropped`).
    public let anchor: Int
    /// The typed text after the place at the request. It must still be there, unchanged.
    public let tail: String
    /// Field and line before the gap, for the ledger.
    public let place: String
    /// T6.2: a typo fix instead of a comma. Its `tail` starts with the old letters and ends with the delivered space.
    public let fix: Fix?

    public struct Fix: Sendable, Equatable {
        public let old: String
        public let new: String
        public let pair: String
    }

    /// A typo fix: the changed letters, the next word and the space after it (or the sign that ended the phrase) must end `typed`.
    public init?(typo change: TypoFix.Change, right: String, end: String = " ", typed: String, dropped: Int, place: String) {
        let tail = change.old + right + end
        guard typed.hasSuffix(tail) else { return nil }
        anchor = dropped + typed.count - tail.count
        self.tail = tail
        self.place = place
        fix = Fix(old: change.old, new: change.new, pair: change.pair)
    }

    /// Only inside the typed text: the gap's tail must end `typed` (history and current word at the request).
    public init?(gap: TypingComma, typed: String, dropped: Int, place: String) {
        guard typed.hasSuffix(gap.tail), typed.count > gap.tail.count else { return nil }
        anchor = dropped + typed.count - gap.tail.count
        tail = gap.tail
        self.place = place
        fix = nil
    }

    /// A readable field, with new keys held: it ends with exactly the typed text the edit erases. macOS autocorrect
    /// may have changed a word on a space without our keys; then the history is wrong there and nothing is written.
    public static func fieldAgrees(left: String, typed: String, deleteCount: Int) -> Bool {
        guard deleteCount > 0, typed.count >= deleteCount else { return false }
        return left.utf16.reversed().starts(with: String(typed.suffix(deleteCount)).utf16.reversed())
    }

    /// The edit now: erase from the first place to the caret, type it back with the commas. `indices`: where the
    /// commas go in `typed`, ascending. Nil if a place's text changed or the edit would be too long.
    /// A typo fix (one place): erase from its first changed letter to the caret, type it back corrected; `replace` tells
    /// the typed history what to change (`TypedWord.replace`), and `indices` is empty.
    public static func edit(_ places: [CommaPlace], typed: String, dropped: Int)
        -> (edit: KeystrokeEdit, indices: [Int], replace: (index: Int, count: Int, text: String)?)? {
        let characters = Array(typed)
        if let place = places.first, let fix = place.fix {
            let index = place.anchor - dropped
            let tail = Array(place.tail)
            guard places.count == 1, index >= 0, index + tail.count <= characters.count,
                  Array(characters[index..<(index + tail.count)]) == tail,
                  let edit = KeystrokeEdit(deleteCount: characters.count - index,
                                           text: fix.new + String(characters[(index + fix.old.count)...]), layout: nil,
                                           limit: TailRules.isPhrase(pair: fix.pair) ? KeystrokeEdit.phraseLimit : TypedWord.limit)
            else { return nil }
            return (edit, [], (index, fix.old.count, fix.new))
        }
        var indices: [Int] = []
        for place in places {
            let index = place.anchor - dropped
            let tail = Array(place.tail)
            guard index > 0, index + tail.count <= characters.count,
                  Array(characters[index..<(index + tail.count)]) == tail else { return nil }
            indices.append(index)
        }
        guard let first = indices.min() else { return nil }
        indices = Array(Set(indices)).sorted()
        var text = Array(characters[first...])
        for index in indices.reversed() { text.insert(",", at: index - first) }
        guard let edit = KeystrokeEdit(deleteCount: characters.count - first, text: String(text), layout: nil) else {
            return nil
        }
        return (edit, indices, nil)
    }
}

/// G9: the field a comma decision reads at its space. The space has only just reached the app: AX may not show it yet
/// (Chromium, TextEdit), or may show keys typed after it already (released from a hold). The field is read again every
/// `every` for up to `limit`.
public struct CommaField {
    public enum Reading: Sendable, Equatable {
        /// The text left of the caret.
        case text(String)
        /// A listed app whose text is never readable (a terminal): the typed history stands for it.
        case unreadable
        /// Nothing to read now: no field, or AX does not agree with itself yet.
        case missing
    }

    public enum Step: Sendable, Equatable {
        /// The field's text up to the space.
        case text(String)
        case unreadable
        /// Read again after `every`.
        case again
        /// Reason code for the log.
        case skip(String)
    }

    public static let limit: Duration = .milliseconds(60)
    public static let every: Duration = .milliseconds(10)
    private let typed: String
    private let until: ContinuousClock.Instant
    private var seen = false

    /// - typed: the last typed word and the space after it.
    public init(typed: String, at now: ContinuousClock.Instant, limit: Duration = Self.limit) {
        self.typed = typed
        until = now + limit
    }

    public mutating func next(_ reading: Reading, at now: ContinuousClock.Instant) -> Step {
        switch reading {
        case .unreadable:
            return .unreadable
        case .text(let left):
            seen = true
            if let cut = Self.left(left, ending: typed) { return .text(cut) }
        case .missing:
            break
        }
        return now < until ? .again : .skip(seen ? "field-text" : "no-field")
    }

    /// The field's text up to the typed word and its space: it ends with `typed`, or with `typed` and one word typed
    /// after it (no space). Nil otherwise: the field does not show the typed text there (macOS autocorrect changed a
    /// word, another field), or a later space came, which has its own decision.
    public static func left(_ left: String, ending typed: String) -> String? {
        let after = left.reversed().prefix { !$0.isWhitespace }.count
        guard after <= TypedWord.limit else { return nil }
        let head = String(left.dropLast(after))
        return head.utf16.reversed().starts(with: typed.utf16.reversed()) ? head : nil
    }
}

/// Decision 50 at a held Enter in a readable field (review T1.2 №1): the field must already show what was typed before
/// the Enter. Chromium may not show the last keys yet; commas built on that text would erase the wrong characters, and
/// the check before the write (`stillEnds`) reads the same old text. Read again like `CommaField`: the text must end
/// with the typed line's last word and what follows it; otherwise there is no edit.
public struct EnterField {
    private let tail: String
    private let until: ContinuousClock.Instant
    private var seen = false

    /// - typed: the text typed since the last reset, the word before the Enter included.
    public init(typed: String, at now: ContinuousClock.Instant, limit: Duration = CommaField.limit) {
        tail = Self.tail(typed)
        until = now + limit
    }

    /// The typed line's last word and what follows it: «конечно», «конечно. »; empty if nothing was typed on the line.
    public static func tail(_ typed: String) -> String {
        let line = Array(FieldEdit.currentLine(in: typed))
        guard let last = line.lastIndex(where: { !$0.isWhitespace }) else { return String(line) }
        let start = line[..<last].lastIndex(where: \.isWhitespace).map { $0 + 1 } ?? 0
        return String(line[start...])
    }

    public mutating func next(_ reading: CommaField.Reading, at now: ContinuousClock.Instant) -> CommaField.Step {
        switch reading {
        case .unreadable:
            return .unreadable
        case .text(let left):
            seen = true
            if left.utf16.reversed().starts(with: tail.utf16.reversed()) { return .text(left) }
        case .missing:
            break
        }
        return now < until ? .again : .skip(seen ? "field-text" : "no-field")
    }
}
