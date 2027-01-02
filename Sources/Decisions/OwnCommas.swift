import Foundation

/// Decision 66: the commas of a phrase by a model made for them. It reads the whole sentence in a few milliseconds, so that every gap is looked at again after every word:
/// a comma is put as soon as the word after it is there, and TypeTune's own comma goes away when the words that came later speak against it. The owner's commas stay.
/// Decision 69: the same for a dash and a colon.
public struct OwnCommas: Sendable {
    /// The signs TypeTune writes inside a phrase.
    public enum Mark: Sendable, CaseIterable {
        case comma, dash, colon

        /// The sign a label of the model means («LOWER_TIRE»). Where the model would end a sentence and the owner went on without a sign, a comma stands:
        /// «я это уберу, мне оно не нужно» (a full stop 0.77, a comma 0.19).
        public init?(label: String) {
            if ["_COMMA", "_PERIOD", "_PERIODCOMMA"].contains(where: label.hasSuffix) { self = .comma }
            else if label.hasSuffix("_TIRE") { self = .dash }
            else if label.hasSuffix("_DVOETOCHIE") { self = .colon }
            else { return nil }
        }

        /// As it is written right after a word; the space before the next one is the owner's.
        var text: String {
            switch self {
            case .comma: ","
            case .dash: " —"
            case .colon: ":"
            }
        }

        /// In the codes of `WhyLog`.
        var name: String { self == .comma ? "comma" : "mark" }

        /// How sure the model must be: with one word after the sign, with two, with more or at the owner's sign. With one word after it only one dash
        /// in five is right (`research/improve-2026-12-28/4-marks.md`).
        var put: (one: Double, two: Double, more: Double) { self == .dash ? (.infinity, 0.9, 0.5) : (0.9, 0.7, 0.5) }
        /// Below it our own sign is taken back. Far from `put`, or it would come and go with every word.
        var take: Double { self == .comma ? 0.3 : 0.2 }
    }

    /// One place, one sign: ours gives way to another only if that one is likelier by this much.
    static let lead = 0.3
    static let longest = 80
    /// Characters from a gap to the end of the line: one farther back would make the edit too long to be written, and all later ones with it.
    static let reach = 200

    private var key = "", run = -1, reopened = 0
    /// The words before which a sign of ours stands, by their number in the line.
    private var ours: [Int: Mark] = [:]
    /// How often the owner removed our sign there: twice, and none is put again.
    private var removed: [Int: Int] = [:]
    /// Places farther back than `reach`, told once.
    private var far: Set<Int> = []
    /// The words of the line up to this one stay as they are (⌥Z).
    private var closed = 0
    private var marked = false
    private var undone = false
    /// The words of the line at the last step, to tell how many of them the next one has lost from its front (`slide`).
    private var seen: [String] = []

    public init() {}

    /// The words of the line's last sentence, for the model; nil: nothing to ask.
    public static func question(_ line: String) -> (first: Int, words: [String])? {
        let words = PhraseFix.tokens(line).words
        let first = max(words.lastIndex { $0.before.contains(where: PhraseEnd.signs.contains) } ?? 0, words.count - longest)
        guard words.count - first > 1 else { return nil }
        return (first, words[first...].map(\.text))
    }

    /// The line with its signs set. The caller keeps the changed value only once the line was written.
    /// - odds: for every word of `question`, how likely each sign stands after it. A sign that is not there is neither put nor taken back.
    /// - terminal: a dash and a colon only between two Russian words.
    /// - reopened: how often the owner went back over a finished word: what stands there now, a sign too, is his.
    /// - moved: the number of the words has just changed («на счет» became one): the places are not to be trusted.
    /// - older: how many words were there before the owner began to type.
    /// - final: the owner's sign is held: no more words to wait for.
    /// - skipped: a sign the model thought of and that is not put: why (a code of `WhyLog`, `comma-…` or `mark-…`), each reason once.
    public mutating func apply(to line: String, first: Int, odds: [Mark: [Double]], terminal: Bool, key: String, run: Int, reopened: Int = 0, moved: Bool = false, older: Int, final: Bool,
                               skipped: (String) -> Void = { _ in }) -> String {
        let words = PhraseFix.tokens(line).words
        if key != self.key || run != self.run { self = OwnCommas(); (self.key, self.run, self.reopened) = (key, run, reopened) }
        slide(line, words.map { $0.text.lowercased() })
        if moved { ours = [:] }
        guard odds.values.allSatisfy({ words.count == first + $0.count }) else { return line }
        if undone { (undone, closed, ours) = (false, words.count, [:]) }
        for (place, mark) in ours where place >= words.count || !words[place].before.contains(mark.text) {
            ours[place] = nil
            if place < words.count { removed[place, default: 0] += 1 }
        }
        if reopened != self.reopened { (self.reopened, ours) = (reopened, [:]) }
        var result = "", place = 0, cut = line.startIndex
        var reasons: [String] = []
        defer { reasons.forEach(skipped) }
        func leave(_ why: String?) { if let why, !reasons.contains(why) { reasons.append(why) } }
        for word in words {
            defer { place += 1 }
            guard place > max(first, older, closed), place > 0 else { continue }
            func odd(_ mark: Mark) -> Double { odds[mark]?[place - 1 - first] ?? 0 }
            func barred(_ mark: Mark) -> String? { mark == .comma ? nil : Self.barred(words, at: place, in: line, terminal: terminal) }
            guard line.distance(from: word.range.lowerBound, to: line.endIndex) <= Self.reach else {
                if word.before.allSatisfy(\.isWhitespace), let mark = Mark.allCases.first(where: { odd($0) >= $0.put.more && barred($0) == nil }), far.insert(place).inserted {
                    leave(mark.name + "-far")
                }
                continue
            }
            let after = words.count - place, end = words[place - 1].range.upperBound
            func sure(_ mark: Mark) -> Bool { odd(mark) >= (final || after > 2 ? mark.put.more : after == 2 ? mark.put.two : mark.put.one) }
            let best = Mark.allCases.filter { sure($0) && barred($0) == nil }.max { odd($0) < odd($1) }
            if word.before.allSatisfy(\.isWhitespace), !word.before.contains(where: \.isNewline), !word.before.isEmpty {
                guard let best, removed[place, default: 0] < 2 else {
                    for mark in Mark.allCases where odd(mark) >= mark.take {
                        leave(removed[place, default: 0] >= 2 ? mark.name + "-removed" : sure(mark) ? barred(mark) : mark.name + "-doubt")
                    }
                    continue
                }
                result += line[cut..<end] + best.text
                cut = end
                ours[place] = best
            } else if let own = ours[place], odds[own] != nil, word.before.hasPrefix(own.text), word.before.dropFirst(own.text.count).allSatisfy(\.isWhitespace) {
                guard best.map({ $0 != own && odd($0) >= odd(own) + Self.lead }) ?? (odd(own) < own.take) else {
                    if let best, best != own { leave("mark-close") }
                    continue
                }
                result += line[cut..<end] + (best?.text ?? "")
                cut = line.index(end, offsetBy: own.text.count)
                ours[place] = best
            }
        }
        if ours.values.contains(where: { $0 != .comma }) { marked = true }
        return result + line[cut...]
    }

    /// A long line is read by its last 512 characters (`FieldPosition.leftOfCaret`) and loses words from its front as it grows: the places move with it. Not found
    /// again, they are forgotten: a sign that stands is then the owner's.
    private mutating func slide(_ line: String, _ words: [String]) {
        defer { seen = words }
        // The first word may be cut: the line is found by the eight after it.
        guard line.utf16.count > 400, words.count > 9, seen.count > 9 else { return }
        let mark = words[1..<9]
        guard let lost = seen.indices.dropLast(8).first(where: { seen[($0 + 1)...].prefix(8) == mark }) else { return (ours, removed, far, closed) = ([:], [:], [], words.count) }
        guard lost > 0 else { return }
        func moved<Value>(_ places: [Int: Value]) -> [Int: Value] {
            Dictionary(uniqueKeysWithValues: places.filter { $0.key > lost }.map { ($0.key - lost, $0.value) })
        }
        (ours, removed, far, closed) = (moved(ours), moved(removed), Set(far.filter { $0 > lost }.map { $0 - lost }), max(0, closed - lost))
    }

    /// Why no dash or colon may stand before this word (a code of `WhyLog`): inside a hyphenated word, between Latin words, at a path, an address or code.
    private static func barred(_ words: [PhraseFix.Word], at place: Int, in line: String, terminal: Bool) -> String? {
        let left = words[place - 1], right = words[place]
        if TailRules.isHyphenated(left.text, right.text) { return "mark-hyphen" }
        let russian = [left, right].map { $0.text.contains(where: TailRules.isCyrillic) }
        // A line that begins with a Latin word may be a command or a name of a setting: «cd Документы».
        guard terminal ? russian == [true, true] : russian[0] || russian[1] && place > 1 else { return "mark-latin" }
        let before = line[..<left.range.upperBound].reversed().prefix { !$0.isWhitespace }.reversed(), after = line[right.range.lowerBound...].prefix { !$0.isWhitespace }
        return TypingComma.isText(String(before)) && TypingComma.isText(String(after)) ? nil : "mark-code"
    }

    /// A dash or a colon was put in the line of this run.
    public func isMarked(run: Int) -> Bool { marked && self.run == run }

    /// The line was left and is given back (`LeftLine`): which signs in it are ours, and what the owner took out, stays so. A line of an earlier message (another `was`) is not
    /// that one.
    public func returned(was: Int, run: Int) -> OwnCommas? {
        guard self.run == was else { return nil }
        var signs = self
        signs.run = run
        return signs
    }

    /// A correction of the phrase was taken back: the line stays as the owner has it.
    public mutating func takenBack() { undone = true }
}
