import Foundation

/// T7.2 (capital after `.?!`) and T7.3 (dash, «ёлочки», ellipsis): rules on the line typed so far, no model. The line
/// ends with the space just delivered, and only the word that ended at this space is looked at, so that a fix the owner
/// undid with ⌥Z is not made again at the next space. The result is a change of the tail like a typo fix
/// (`TypoFix.Change`): from the first changed character to the end of the word, written by `CommaPlace(typo:)`.
public enum TailRules {
    /// An edit may be 64 characters; the keys typed while it was decided are typed back after it.
    static let reach = 47

    /// - left: the typed text up to and including the space just delivered. `capitals`: T7.2 (`capitals.v1`);
    ///   `typography`: T7.3 (`typography.v1`). Nil if the rules leave the line alone.
    /// `keepsAsTyped`: a word of the owner's personal dictionary (T5.2) keeps its first letter as typed.
    public static func change(left: String, capitals: Bool, typography: Bool,
                              keepsAsTyped: @escaping (String) -> Bool = { _ in false }) -> TypoFix.Change? {
        let line = FieldEdit.currentLine(in: left)
        guard line.last == " " else { return nil }
        let original = Array(line.dropLast())
        var body = original
        var kinds: [String] = []
        let rules: [(String, Bool, ([Character]) -> [Character]?)] = [
            ("cap", capitals, { capital($0, keepsAsTyped: keepsAsTyped) }), ("dash", typography, dash), ("quote", typography, quotes),
            ("ellipsis", typography, ellipsis)
        ]
        for (name, on, rule) in rules where on {
            if let changed = rule(body) {
                body = changed
                kinds.append(name)
            }
        }
        guard !kinds.isEmpty else { return nil }
        var prefix = 0
        while prefix < original.count, prefix < body.count, original[prefix] == body[prefix] { prefix += 1 }
        let old = String(original[prefix...]), new = String(body[prefix...])
        guard !old.isEmpty || !new.isEmpty, old.count <= reach else { return nil }
        // The place for the memory of refusals (`TypoRefusals`): the rule, the words before and the old letters, so that an
        // undone capital of «как» after «привет.» is not made again there, but is in the next sentence.
        let context = tokens(original).dropLast().suffix(2).map { String($0) }.joined(separator: " ").lowercased()
        return TypoFix.Change(old: old, new: new,
                              pair: rulePrefix + kinds.joined(separator: "+") + "\u{1}" + context + "\u{1}" + old.lowercased())
    }

    /// Pairs of the tail fixes: a rule fix, and «.» → «?» (`QuestionMark`).
    static let rulePrefix = "t7\u{1}"
    static let questionPrefix = "q\u{1}"
    /// A correction of the phrase (`PhraseFix`).
    static let phrasePrefix = "p\u{1}"

    /// A correction of the phrase by its pair.
    public static func isPhrase(pair: String) -> Bool { pair.hasPrefix(phrasePrefix) }

    /// The text before and after a correction of the phrase, from its pair.
    public static func phraseTexts(inPair pair: String) -> (old: String, new: String)? {
        guard isPhrase(pair: pair), let body = pair.components(separatedBy: "\u{1}").last, let arrow = body.range(of: "→") else { return nil }
        return (String(body[..<arrow.lowerBound]), String(body[arrow.upperBound...]))
    }

    /// The name of a whole correction at Enter, for a refusal by ⌥Z.
    public static func phrasePair(from old: String, to new: String) -> String { phrasePrefix + old.lowercased() + "→" + new.lowercased() }

    /// The pair of a tail fix made in one field: the memory of refusals (`TypoRefusals`) then holds the place, not the words
    /// everywhere («привет. как» undone in one chat is capitalised again in another field). A typo pair stays as it is.
    public static func scoped(pair: String, field: String) -> String {
        for prefix in [rulePrefix, questionPrefix, phrasePrefix] where pair.hasPrefix(prefix) {
            return prefix + field + "\u{1}" + pair.dropFirst(prefix.count)
        }
        return pair
    }

    /// A search field, a combo box (address bars): a query is not a sentence, and a quoted phrase there is an operator.
    /// No capital, no typography, no «?» (review 30 №5). Recognised by what accessibility gives cheaply.
    public static func isSearch(role: String?, subrole: String?, roleDescription: String?) -> Bool {
        if role == "AXComboBox" || role == "AXSearchField" || subrole == "AXSearchField" { return true }
        let text = (roleDescription ?? "").lowercased()
        return text.contains("search") || text.contains("поиск")
    }

    /// Decision 54: the change is (also) a capital after a sentence sign: by the rule names in its pair.
    public static func isCapital(pair: String) -> Bool { rules(inPair: pair).contains("cap") }

    /// Decision 54 (review Д5, Е5): the rule judges by the word left of the edit too (a capital after a sentence sign, a dash
    /// between two words): that word must be a whole one.
    public static func looksAtLeftWord(pair: String) -> Bool {
        let names = rules(inPair: pair)
        return names.contains("cap") || names.contains("dash")
    }

    private static func rules(inPair pair: String) -> [Substring] {
        guard pair.hasPrefix(rulePrefix) else { return [] }
        return pair.dropFirst(rulePrefix.count).prefix { $0 != "\u{1}" }.split(separator: "+")
    }

    /// A fix of T7 (not a typo): by the pair of its change.
    public static func isTail(pair: String) -> Bool { [rulePrefix, questionPrefix, phrasePrefix].contains(where: pair.hasPrefix) }

    /// The power class of a fix by its pair: «?» is a model call, the rules are not, a typo is.
    public static func feature(ofPair pair: String) -> PowerPolicy.Feature {
        pair.hasPrefix(questionPrefix) ? .question : pair.hasPrefix(rulePrefix) ? .rules : .typos
    }

    // MARK: Tokens

    /// The words of the line as typed, split on single spaces; a double space leaves an empty one.
    private static func tokens(_ body: [Character]) -> [[Character]] {
        body.split(separator: " ", omittingEmptySubsequences: false).map(Array.init)
    }

    /// Where the last token starts in `body`.
    private static func lastStart(_ body: [Character]) -> Int {
        body.lastIndex(of: " ").map { $0 + 1 } ?? 0
    }

    static func isCyrillic(_ character: Character) -> Bool {
        character.isLetter && character.unicodeScalars.allSatisfy { (0x400...0x4FF).contains($0.value) }
    }

    private static func isLatin(_ character: Character) -> Bool {
        character.isLetter && character.unicodeScalars.allSatisfy { $0.value < 0x250 }
    }

    /// Letters and inner hyphens or apostrophes of one alphabet.
    private static func isPlain(_ word: [Character]) -> Bool {
        guard let first = word.first, first.isLetter, word.last?.isLetter == true else { return false }
        let letters = word.filter(\.isLetter)
        guard word.allSatisfy({ $0.isLetter || $0 == "-" || $0 == "'" || $0 == "’" }) else { return false }
        return letters.allSatisfy(isCyrillic) || letters.allSatisfy(isLatin)
    }

    private static let closing = Set<Character>(",;:.!?…»\")]")
    private static let opening = Set<Character>("«\"([")

    // MARK: T7.2 capital

    /// Abbreviations that end with a dot and go on in the same sentence, lower case, no dot. Dotted ones («т.е.», «и.о.»,
    /// «e.g.») and single letters (initials) are found by their form.
    static let abbreviations: Set<String> = [
        "др", "пр", "гг", "кг", "км", "мм", "мг", "мл", "мес", "нед", "пер", "просп", "тов", "св", "вв", "руб", "коп", "тыс", "млн", "млрд", "трлн", "см", "ул", "им", "напр", "стр", "рис", "табл",
        "проф", "доц", "акад", "ст", "мин", "сек", "кв", "обл", "пос", "англ", "рус", "тел", "гр", "ред", "изд", "корп",
        "оф", "каб", "эт", "долл", "янв", "фев", "апр", "авг", "сент", "окт", "нояб", "дек", "экз", "шт", "чел", "прим", "вкл", "макс", "сокр", "ср", "нач", "зам", "инж", "канд", "докт", "etc", "vs", "mr",
        "mrs", "ms", "dr", "prof", "no", "fig", "approx", "inc", "ltd", "cf", "al"
    ]

    /// A sentence sign, then a space: the next word starts with a capital letter, unless the sign ends an abbreviation, an
    /// initial, a number, a site, an address or a file, or the word is a link, code, a number or has a capital inside.
    private static func capital(_ body: [Character], keepsAsTyped: (String) -> Bool) -> [Character]? {
        let all = tokens(body)
        guard all.count >= 2, let prev = all.dropLast().last, let last = all.last, let sign = prev.last,
              ".?!".contains(sign), !last.isEmpty else { return nil }
        let text = String(prev)
        guard !text.hasSuffix("..") else { return nil }
        let word = Array(prev.drop(while: { opening.contains($0) }).reversed().drop(while: { ".?!".contains($0) }).reversed())
        guard word.contains(where: \.isLetter), word.last != nil else { return nil }
        guard !word.contains(where: { "@/\\_#=<>{}:".contains($0) }), !word.contains(".") else { return nil }
        if let end = word.last, end.isNumber { return nil }
        if sign == "." {
            if word.count == 1 { return nil }
            if abbreviations.contains(String(word).lowercased()) { return nil }
        }
        let core = Array(last.drop(while: { opening.contains($0) }))
        let letters = Array(core.prefix(while: { !closing.contains($0) }))
        let rest = core.dropFirst(letters.count)
        guard let first = letters.first, first.isLowercase, rest.allSatisfy({ closing.contains($0) }),
              isPlain(letters), letters.allSatisfy({ !$0.isUppercase }) else { return nil }
        guard !keepsAsTyped(String(letters)) else { return nil }
        let upper = String(first).uppercased()
        guard upper.count == 1, let capital = upper.first else { return nil }
        var result = body
        result[body.count - core.count] = capital
        return result
    }

    // MARK: T7.3 dash

    private static let particles: Set<String> = ["то", "либо", "нибудь", "таки", "ка"]
    private static let prefixes: Set<String> = ["кое", "по", "из", "в", "во"]

    /// Two halves of one hyphenated word («кто то», «из за», «по русски»): no sign goes between them. A word doubled («еле еле», «чуть чуть») is one too.
    static func isHyphenated(_ left: String, _ right: String) -> Bool {
        let (left, right) = (left.lowercased(), right.lowercased())
        return particles.contains(right) || prefixes.contains(left) || left == right
    }

    /// `слово - слово` between Russian words: the hyphen becomes a dash. `кто - то`, `кое - что`, `из - за`, `по - русски`
    /// are a hyphenated word typed with spaces (a typo, decided by the model), not a dash.
    private static func dash(_ body: [Character]) -> [Character]? {
        let all = tokens(body)
        guard all.count >= 3, all[all.count - 2] == ["-"] else { return nil }
        let left = Array(all[all.count - 3].drop(while: { opening.contains($0) }))
        let right = Array(all[all.count - 1].prefix(while: { !closing.contains($0) }))
        let rest = all[all.count - 1].dropFirst(right.count)
        guard isPlain(left), isPlain(right), left.allSatisfy({ isCyrillic($0) || $0 == "-" }),
              right.allSatisfy({ isCyrillic($0) || $0 == "-" }), rest.allSatisfy({ closing.contains($0) }) else { return nil }
        guard !isHyphenated(String(left), String(right)) else { return nil }
        var result = body
        result[body.count - all[all.count - 1].count - 2] = "—"
        return result
    }

    // MARK: T7.3 quotes

    /// A pair of straight quotes that closes in the last word, in a line with Russian text: «…».
    private static func quotes(_ body: [Character]) -> [Character]? {
        let start = lastStart(body)
        guard let close = body[start...].lastIndex(of: "\""), body.contains(where: isCyrillic) else { return nil }
        let marks = body.indices.filter { body[$0] == "\"" }
        guard let at = marks.firstIndex(of: close), at >= 1, (at - 1) % 2 == 0 else { return nil }
        let open = marks[at - 1]
        guard close > open + 1 else { return nil }
        // The opening one stands after a space, a bracket or at the start and before a letter or a digit.
        let before: Character? = open > 0 ? body[open - 1] : nil
        guard before == nil || " ([«—".contains(before!), body[open + 1].isLetter || body[open + 1].isNumber else { return nil }
        // The closing one stands after a letter, a digit or a sign and before the end of the word or a sign.
        guard body[close - 1].isLetter || body[close - 1].isNumber || ".,!?…)".contains(body[close - 1]) else { return nil }
        if close + 1 < body.count, !",.;:!?…)]".contains(body[close + 1]) { return nil }
        guard !body[(open + 1)..<close].contains("\"") else { return nil }
        var result = body
        result[open] = "«"
        result[close] = "»"
        return result
    }

    // MARK: T7.3 ellipsis

    /// Three dots in the word become «…»: at its end (a closing sign may follow) or at its start. Not four or two, not
    /// inside a word, not in a link, a path or an address.
    private static func ellipsis(_ body: [Character]) -> [Character]? {
        let start = lastStart(body)
        let word = Array(body[start...])
        guard !word.contains(where: { "/\\@".contains($0) }), let first = word.firstIndex(of: ".") else { return nil }
        guard word[first...].count >= 3, word[first..<(first + 3)].allSatisfy({ $0 == "." }) else { return nil }
        if first + 3 < word.count, word[first + 3] == "." { return nil }
        let after = word[(first + 3)...]
        if first == 0 {
            guard after.isEmpty || after.allSatisfy({ closing.contains($0) }) || after.first!.isLetter else { return nil }
        } else {
            guard word[first - 1].isLetter || word[first - 1].isNumber || closing.contains(word[first - 1]),
                  after.allSatisfy({ "?!»\")]".contains($0) }) else { return nil }
        }
        // No other run of dots in the word.
        guard !after.contains(".") else { return nil }
        var result = Array(body[..<(start + first)])
        result.append("…")
        result.append(contentsOf: body[(start + first + 3)...])
        return result
    }
}

extension TypoFix.Change {
    /// The change with its pair scoped to one field (`TailRules.scoped`).
    public func scoped(field: String) -> TypoFix.Change {
        TypoFix.Change(old: old, new: new, pair: TailRules.scoped(pair: pair, field: field))
    }
}

/// T7.1 (decisions 46 and 52, measure `benchmarks/punctuation/t7`): the «.» the owner typed after a question becomes «?».
/// The two lines are the last sentence with the dot and with the question mark, scored in the closed frame as the harness
/// scored `typed_dot` (`g8/ext/qwen_ext.py`); the mark is replaced when S(«?») − S(«.») > t2, t2 = 0 for Qwen 0.8B
/// (`g8/ext/thresholds-endmark46.json`, frozen). «?» on Enter without a typed mark is not made (control P 0,86 < 0,95).
public enum QuestionMark {
    /// Build 34: a clear lead, not any lead. At 0 (`thresholds-endmark46.json`) a statement with a missing comma became a question by
    /// 0.01. On the open part (43 questions, 54 other sentences, `benchmarks/punctuation/t7`): 0 gives 38 right and 8 false, 1 gives 35 and 3.
    public static let threshold = 1.0
    /// The harness's longest sentence has 123 characters.
    static let longest = 160

    public struct Job: Sendable, Equatable {
        /// The sentence with «.» and with «?».
        public let lines: [String]
        /// The dot as the tail change.
        public let change: TypoFix.Change
    }

    /// - left: the typed text, ending with «. » (the dot and the space just delivered).
    public static func job(left: String) -> Job? {
        let line = FieldEdit.currentLine(in: left)
        guard line.hasSuffix(". ") else { return nil }
        let body = Array(line.dropLast(2))
        guard let last = body.last, last.isLetter else { return nil }
        // The last sentence: after the last sign followed by a space.
        var start = 0
        for index in body.indices.dropLast() where ".?!…".contains(body[index]) && body[index + 1] == " " { start = index + 2 }
        let sentence = String(body[start...]).trimmingCharacters(in: .whitespaces)
        guard sentence.count <= longest, sentence.contains(where: TailRules.isCyrillic) else { return nil }
        let word = Array(sentence.split(separator: " ").last ?? "").drop(while: { "«\"([".contains($0) })
        guard !word.contains(where: { "@/\\_.".contains($0) }), word.filter(\.isLetter).count > 1 || word.contains(where: \.isNumber),
              !TailRules.abbreviations.contains(String(word).lowercased()) else { return nil }
        return Job(lines: [sentence + ".", sentence + "?"],
                   change: TypoFix.Change(old: ".", new: "?", pair: TailRules.questionPrefix + sentence.lowercased()))
    }

    /// `scores`: S(«.»), S(«?»).
    public static func replaces(scores: [Double]) -> Bool {
        scores.count >= 2 && scores[1] - scores[0] > threshold
    }
}

/// Build 32 (merge review 31 №1): the comma of a space waits for the typo job of that space, as the tail fixes do, so that it is
/// decided on the text after the fix (the owner's «до мини пк пррброшен тунель»: a comma decided on the typo stood first, took the
/// single ⌥Z and kept the typo from being written).
public enum CommaWait {
    public enum Verdict: Sendable, Equatable {
        /// The job is still running, and the limit is not reached.
        case wait
        /// Decide the comma now: no job, no fix, or the fix was not written (the text is as typed).
        case proceed
        /// Leave the gap undecided for the next space (the reason is for the log): the typo is written, so its ⌥Z is open and the
        /// text changed (the comma is then decided on the new text); or the job did not end in time.
        case skip(String)
    }

    public static func verdict(_ resolution: TypoOutcome.Resolution, expired: Bool) -> Verdict {
        switch resolution {
        case .free: .proceed
        case .written: .skip("typo-written")
        case .wait: expired ? .skip("typo-pending") : .wait
        }
    }
}

/// What became of the typo job of each of the last spaces, for the tail fixes of that space (review 30 delta №1, merge
/// review 29 №1). The tap takes one write per text state, so a tail fix waits for the typo's result: written (the typo's ⌥Z
/// is open, so the tail of that space is not written, merge review 29 №2), not written or no fix (the tail goes on as it
/// was), or a timeout (the caller treats it as «no fix»). Each space has its own answer, the next one does not wipe it.
public struct TypoOutcome: Sendable {
    /// The fix as handed over: the letters it replaced and what stands there now, and the word after them.
    public struct Write: Sendable, Equatable {
        public let old: String
        public let new: String
        public let right: String
        public init(old: String, new: String, right: String) { (self.old, self.new, self.right) = (old, new, right) }
    }

    public enum Resolution: Sendable, Equatable {
        case wait
        case free
        /// The typo was written (its ⌥Z is open).
        case written
    }

    private enum State: Sendable { case running, handed(Write), written, failed, skipped }
    /// Room for the looks after a pause too (`begin(.now)` for each of up to six texts, review 32 №5).
    private static let kept = 12
    private var entries: [(at: ContinuousClock.Instant, state: State)] = []

    public init() {}

    private func index(_ space: ContinuousClock.Instant) -> Int? { entries.firstIndex { $0.at == space } }

    /// The typo job of the space starts.
    public mutating func begin(_ space: ContinuousClock.Instant) {
        entries.removeAll { $0.at == space }
        entries.append((space, .running))
        if entries.count > Self.kept { entries.removeFirst(entries.count - Self.kept) }
    }

    /// It handed its edit to the tap.
    public mutating func hand(_ space: ContinuousClock.Instant, _ write: Write) {
        guard let i = index(space) else { return }
        entries[i].state = .handed(write)
    }

    /// The tap's answer for the handed edit.
    public mutating func result(_ space: ContinuousClock.Instant, posted: Bool) {
        guard let i = index(space), case .handed = entries[i].state else { return }
        entries[i].state = posted ? .written : .failed
    }

    /// The job ended; one that handed nothing is out of the way.
    public mutating func finish(_ space: ContinuousClock.Instant) {
        guard let i = index(space), case .running = entries[i].state else { return }
        entries[i].state = .skipped
    }

    public func resolution(at space: ContinuousClock.Instant) -> Resolution {
        guard let i = index(space) else { return .free }
        switch entries[i].state {
        case .running, .handed: return .wait
        case .written: return .written
        case .failed, .skipped: return .free
        }
    }
}
