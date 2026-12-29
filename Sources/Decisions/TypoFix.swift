import Foundation

/// T6.2 (decision 52): a typo fixed after the next word is typed (R1, `Candidates.Calibration.nextWord`). The word's line
/// and the next word are scored by the model off the key path; the fix is written as a place in the typed text, like a
/// comma (`CommaPlace`), after any keys typed meanwhile, and ⌥Z restores the old letters (`CommaUndo`).
public enum TypoFix {
    /// The line up to the end of the word to check, and the word after it as typed, with its space before it.
    public struct Job: Sendable, Equatable {
        public let head: String
        public let right: String
    }

    /// What a candidate changes: the characters from the first difference to the end of `head` (`old`) and what takes
    /// their place (`new`). `pair` names the fix by whole words, lower case: the memory of refusals.
    public struct Change: Sendable, Equatable {
        public let old: String
        public let new: String
        public let pair: String
    }

    /// `left`: the typed text up to and including the space just delivered. The word before the last one is checked, with
    /// the last one as its right context; the harness scored `head + right` the same way (`ortho.py lines`, R1).
    public static func job(left: String) -> Job? {
        let line = FieldEdit.currentLine(in: left)
        guard line.last == " " else { return nil }
        let parts = line.dropLast().split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, let next = parts.last, let target = parts.dropLast().last,
              !next.isEmpty, !target.isEmpty, isPlainRight(next) else { return nil }
        return Job(head: TypingComma.trimmed(parts.dropLast().joined(separator: " ")), right: " " + next)
    }

    /// Letters with signs around them: no link, number, mention or code to the right of the word.
    private static func isPlainRight(_ word: String) -> Bool {
        word.contains(where: \.isLetter) && word.allSatisfy { $0.isLetter || "-'’.,!?;:…«»\"()—–".contains($0) }
    }

    /// The change from `head` to a candidate's head; nil if they are the same.
    public static func change(head: String, candidate: String) -> Change? {
        let a = Array(head), b = Array(candidate)
        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
        guard prefix < a.count || prefix < b.count else { return nil }
        // «ё» and «е» are one word (full run 2026-12-19-1103: «нашёл» became «нашел»): a candidate that only takes the «ё» out is no fix.
        if onlyYo(a, b) { return nil }
        let start = a[..<prefix].lastIndex(of: " ").map { $0 + 1 } ?? 0
        return Change(old: String(a[prefix...]), new: String(b[prefix...]),
                      pair: named(a[start...]) + "→" + named(b[start...]))
    }

    /// The words of a pair without the signs around them: «раскадку.» at the end of a message is the word undone as «раскадку».
    private static func named(_ words: ArraySlice<Character>) -> String {
        let plain = words.drop { !$0.isLetter && !$0.isNumber }.reversed().drop { !$0.isLetter && !$0.isNumber }.reversed()
        return String(plain).lowercased()
    }

    /// The two lines differ only by «ё» → «е» (the journal reason `typo skip=yo`).
    public static func onlyYo(head: String, candidate: String) -> Bool { onlyYo(Array(head), Array(candidate)) }

    private static func onlyYo(_ a: [Character], _ b: [Character]) -> Bool {
        a != b && a.count == b.count && zip(a, b).allSatisfy { $0 == $1 || ($0 == "ё" && $1 == "е") || ($0 == "Ё" && $1 == "Е") }
    }

    /// A word of one or two letters is only joined, hyphenated, split or given its «ё» (the spelling norms): every
    /// other change of it makes another word, and a false edit is worse than a miss. The T6.2 paragraph run (207 words,
    /// frozen parameters) had one: «а Олег» → «в Олег». An app rule over the frozen calibration, not a parameter.
    public static func permits(original: String, kind: Candidate.Kind) -> Bool {
        original.count > 2 || [.join, .hyphen, .split, .yo].contains(kind)
    }

    /// One ⌥Z undoes one edit (`commaUndo` is one slot): a typo fix is not written while a comma undo is open, or ⌥Z would
    /// undo the invisible fix of a word instead of the comma the owner sees. The fix is skipped, never written wrong.
    /// A ⌥Z waiting at the barrier (`zPending`) was decided on the text and the undo the owner sees: no new edit under it
    /// (review r3 №1), or the ⌥Z would take back the new fix instead of the old one.
    public static func blocksWrite(undo: CommaUndo?, zPending: Bool = false, at now: ContinuousClock.Instant) -> Bool {
        if zPending { return true }
        guard let undo else { return false }
        return undo.holdsTypos(at: now)
    }

    /// T32 (variant Б): how long the open ⌥Z of a comma holds back the fix of another word. Later the typo is written and takes the ⌥Z
    /// (⌥Z undoes the last edit); the comma's own ⌥Z window (`CommaUndo.window`) does not change. One constant: variant А is `CommaUndo.window`.
    public static let commaHold: Duration = .seconds(2)

    /// T7: a tail fix (capital, dash, quotes, ellipsis, «?») changes the word at the caret, which the owner sees at once, so
    /// ⌥Z undoing it is the right one: it takes the single undo slot like a comma does and is not held back by an open
    /// comma undo as the invisible fix of an earlier word is. A ⌥Z waiting at the barrier (`zPending`) blocks it too.
    /// `pair`: the fix's pair.
    /// `layoutUndo`: the double-Shift undo of a layout switch is armed (decision 48, the main manual undo): a tail fix does
    /// not take it away (a typo fix does, stage 6), the place is left as typed.
    public static func blocksWrite(undo: CommaUndo?, zPending: Bool = false, layoutUndo: Bool = false, pair: String,
                                   at now: ContinuousClock.Instant) -> Bool {
        if zPending { return true }
        // The phrase comes two words behind a switch of the layout: long enough for the double Shift.
        if TailRules.isPhrase(pair: pair) { return false }
        if TailRules.isTail(pair: pair) { return layoutUndo }
        return blocksWrite(undo: undo, at: now)
    }

    /// The tap has one pending write. A tail fix (capital, «?», typography) never pushes out a typo fix waiting there
    /// (merge review 29 №1): the typo is the rarer edit. `existing`, `new`: the pairs of the fixes, nil for commas.
    public static func mayReplacePending(existing: String?, new: String?) -> Bool {
        guard let existing, let new else { return true }
        return TailRules.isTail(pair: existing) || !TailRules.isTail(pair: new)
    }

    /// Decision 48, «just now»: the double-Shift undo holds back a tail fix that lies in or left of the word it switched (the
    /// same space, and — T6.3, a fix written late — any earlier word while the undo is open, which is the safe side). `index`: where the fix starts in the typed text; the undo covers `correctedCount` letters of the
    /// switched word and `deliveredCount` typed after it, up to the end of `typedCount`. A fix past the switched word (a later
    /// space) is written, and the undo is cleared (`layout undo cleared why=tail`), never rebuilt over a changed span.
    public static func layoutUndoCovers(index: Int, typedCount: Int, correctedCount: Int, deliveredCount: Int) -> Bool {
        index < typedCount - (correctedCount + deliveredCount) + correctedCount
    }

    /// Delta review 30 №3: a layout undo (double Shift) held back a tail fix only while it can still be used.
    public static func layoutUndoOpen(until: ContinuousClock.Instant?, at now: ContinuousClock.Instant) -> Bool {
        guard let until else { return false }
        return now < until
    }

    /// The word of the log line `<label> skip why=…` for a write that did not happen.
    public static func skipLabel(pair: String) -> String { TailRules.isTail(pair: pair) ? "tail" : "typo" }

    /// T5.2: a word of the owner's personal dictionary is never fixed as a typo (the dictionary's own switch: `enabled`).
    /// A capital letter at the start does not hide it.
    public static func keepsAsTyped(_ word: String, in dictionary: PersonalDictionary, enabled: Bool) -> Bool {
        enabled && (PersonalWordPolicy.keepsAsTyped(word, in: dictionary)
                    || PersonalWordPolicy.keepsAsTyped(word.lowercased(), in: dictionary))
    }

    /// The system checker has a dictionary of the language (`BoundaryDecision.isWord` counts a missing one as no word, so
    /// nothing is edited): `available` are `NSSpellChecker.availableLanguages`.
    public static func hasDictionary(language: LayoutSource, available: [String]) -> Bool {
        available.contains { $0.hasPrefix(language.rawValue) }
    }

    /// Why typos do not run now (reason code for the log), nil if they may. `bundle`: the frontmost app.
    /// `feature`: the power class of what is written (T7: the rules never pause, «?» does, T2.4).
    public static func skip(enabled: Bool, power: PowerPolicy, feature: PowerPolicy.Feature = .typos, pause: PausePolicy,
                            exclusions: AppExclusions, bundle: String?, at now: Date) -> String? {
        if !enabled { return "off" }
        if !power.allows(feature) { return "power" }
        if pause.isPaused(at: now) { return "pause" }
        if exclusions.contains(bundle) { return "excluded" }
        // Decision 54 (lifting the limits of decision 52): code editors, terminals and search fields get these fixes too;
        // only the excluded apps and the secret fields (`FieldPolicy`, the caller) do not.
        return nil
    }
}

/// Decision 54: in a field that cannot be read a typo fix is written only if no key came after its request (`exact`), so with fast
/// typing most jobs are dropped. After a pause in typing the last words are looked at again, with the same guards, a word at most
/// twice, and never while keys keep coming.
public struct BlindRetry: Sendable {
    public static let pause: Duration = .milliseconds(450)
    public static let attemptsPerWord = 2
    /// The most boundaries (the last typed texts) one pause looks at. In the pause no key comes, so the write is the same guarded one
    /// (`exact`, the 1.5 s window, `unchangedSince`) and the erase stays within 64 characters (T32: six, was two).
    public static let boundaries = 6
    private var attempts: [String: Int] = [:]

    public init() {}

    /// Whether this place may be tried again (review №11: a look that is cancelled before its write does not count).
    public func allows(_ place: String) -> Bool { attempts[place, default: 0] < Self.attemptsPerWord }

    /// Counts a try: made right before the write.
    public mutating func record(_ place: String) {
        attempts[place, default: 0] += 1
        if attempts.count > 128 { attempts = [place: attempts[place] ?? 1] }
    }

    /// Whether this place may be tried again, counting the try.
    public mutating func admits(_ place: String) -> Bool {
        guard allows(place) else { return false }
        record(place)
        return true
    }

    /// A look writes blindly only this long after the owner's last key: later the screen may have changed without keys
    /// (a dialog an agent opened in a TUI, another pane), and keys retyped into it are no longer the owner's typing.
    public static let writeWindow: Duration = .milliseconds(1500)

    public static func mayWrite(sinceLastKey: Duration) -> Bool { sinceLastKey <= writeWindow }

    /// Review №9: a look may take up a boundary only if since it nothing of ours was written (a comma, a tail fix, a layout, a
    /// typo: `edits`) and nothing reset the typed text (`resets`), apart from what this look wrote itself (`ownWrites`). Only keys
    /// of the owner may have come: so no newer ⌥Z or double Shift is taken over by an older word's fix.
    public static func unchangedSince(_ recorded: TapStamp, now: TapStamp, ownWrites: Int) -> Bool {
        now.resets == recorded.resets && now.edits == recorded.edits &+ ownWrites
    }

    /// The typed texts of one look, newest first: the text now, and the same text without its last word, without the last two, …
    /// (each ends with the space before the word dropped), up to `boundaries`. Taken from the text itself, so that after a fix has
    /// changed a word the next look still sees the words before it (review Ж5).
    public static func texts(now: String) -> [String] {
        var result = [now]
        let spaces = now.indices.filter { now[$0] == " " }
        var back = 2
        while result.count < boundaries, spaces.count >= back {
            let earlier = String(now[...spaces[spaces.count - back]])
            guard !earlier.trimmingCharacters(in: .whitespaces).isEmpty else { break }
            result.append(earlier)
            back += 1
        }
        return result
    }
}

extension TypoFix {
    /// Decision 54, review №1: in a field whose text cannot be read the typed history stands for it. If it does not begin at
    /// a known line start (`CommaBoundary.originKnown`), its first token may be the end of a word (`приает␣⌫⌫⌫⌫вет`: the
    /// history holds `вет`), and a fix guessed from it would retype the wrong letters. A blind edit does not start inside
    /// that token. `tail` is the typed text the edit erases (`CommaPlace.tail`), at the end of `typed`.
    /// `capital`: the rule looks at the word before the tail too (a sentence sign ends it), so that word must not be the first
    /// token either: `апр. так` on a screen that says `напр. так` would otherwise become `Так`.
    public static func mayEditBlind(typed: String, tail: String, originKnown: Bool, leftWord: Bool = false) -> Bool {
        guard !originKnown else { return true }
        guard typed.hasSuffix(tail) else { return false }
        var before = typed.dropLast(tail.count)
        if leftWord { while before.last?.isWhitespace == true { before = before.dropLast() } }
        return before.contains { $0.isWhitespace }
    }
}

/// Fixes the owner undid with ⌥Z: the same word is never fixed the same way again (decision 52). In memory of the process;
/// nothing is written to disk. The undo hands its pair back as a place (`CommaUndo.places`).
public struct TypoRefusals: Sendable {
    static let limit = 512
    static let prefix = "typo\u{1}"
    private var pairs: [String] = []

    public init() {}

    public static func place(pair: String) -> String { prefix + pair }

    /// The pair of such a place; nil for any other place.
    public static func pair(in place: String) -> String? {
        place.hasPrefix(prefix) ? String(place.dropFirst(prefix.count)) : nil
    }

    /// The original words of the typo places among `places` (for the personal dictionary: a word whose fix the owner
    /// undid is kept as typed). A pair is `original→fix`, lower case.
    public static func originals(in places: [String]) -> [String] {
        places.compactMap { pair(in: $0) }.filter { !TailRules.isTail(pair: $0) }.compactMap { $0.components(separatedBy: "→").first }.filter { !$0.isEmpty }
    }

    public func admits(_ pair: String) -> Bool { !pairs.contains(pair) }

    /// Takes the typo places among `places`; the rest are not ours.
    public mutating func refuse(places: [String]) {
        for place in places {
            guard let pair = Self.pair(in: place), !pairs.contains(pair) else { continue }
            pairs.append(pair)
        }
        if pairs.count > Self.limit { pairs.removeFirst(pairs.count - Self.limit) }
    }
}
