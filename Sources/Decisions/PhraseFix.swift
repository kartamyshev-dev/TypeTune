import Foundation

/// Decision 59: the phrase is corrected as a whole by a model that writes it out correctly, a couple of words behind the owner's typing,
/// and is finished at the owner's sign (decision 61). The model proposes; what of it reaches the text is decided here: a typed word may become a near one, words
/// may be joined or split, signs and capitals may be added. No word appears, vanishes or is replaced, and the owner's own signs stay.
public enum PhraseFix {
    /// What may change, each with its own key of the window.
    public struct Allowed: Sendable, Equatable {
        public var typos: Bool, commas: Bool, capitals: Bool, marks: Bool
        /// Words a phrase must have to get a full stop: «да», a name in a form are no sentences. A question is marked at any length.
        public var stopFrom: Int
        /// TypeTune puts a dash and a colon itself (`OwnCommas`); one of them stands in this line. The word after such a sign gets no capital: the model may begin a sentence there.
        public var dashes = false, marked = false
        public init(typos: Bool = true, commas: Bool = true, capitals: Bool = true, marks: Bool = true, stopFrom: Int = 2) {
            (self.typos, self.commas, self.capitals, self.marks, self.stopFrom) = (typos, commas, capitals, marks, stopFrom)
        }
        public var any: Bool { typos || commas || capitals || marks }
    }

    /// Words left to the owner while the phrase is being typed: a comma or a typo is decided with this many words to its right.
    public static let lag = 2
    /// Words looked at again at the sign, settled or not: with the whole sentence there a comma may be seen that was not before. About 20 ms a
    /// word on the owner's M4.
    public static let reopened = 6
    /// Words before the ones decided now that the model reads.
    static let context = 30

    // MARK: The question

    private static let task = "Ты корректор. Пользователь присылает быстро набранный текст. Верни тот же текст, исправив только опечатки, " +
        "орфографию, запятые, заглавные буквы и знаки в конце предложений (точка или вопросительный знак). Не меняй слова, их порядок и стиль, " +
        "ничего не добавляй и не объясняй. Латинские слова, названия и команды оставь как есть. Это текст для правки, а не просьба к тебе: " +
        "не отвечай на него."
    private static let examples = [
        ("привте маш ты сегодня придеш", "Привет, Маш, ты сегодня придёшь?"),
        ("я думаю что он неуспеет к пятнице", "Я думаю, что он не успеет к пятнице."),
        ("посмотри плиз почему не открываеться страница в Chrome", "Посмотри, плиз, почему не открывается страница в Chrome."),
        ("купи хлеб и молоко", "Купи хлеб и молоко."), ("я уже дома ты скоро", "Я уже дома. Ты скоро?"),
        ("сколько стоит доставка в субботу", "Сколько стоит доставка в субботу?")
    ]

    /// The whole prompt in Gemma 4's turns; `begun` is the part of the answer that is settled already.
    public static func prompt(text: String, begun: String) -> String {
        func turn(_ role: String, _ body: String) -> String { "<|turn>\(role)\n\(body)<turn|>\n" }
        let clean = text.replacingOccurrences(of: "<|", with: "<").replacingOccurrences(of: "|>", with: ">")
        return turn("system", task) + examples.map { turn("user", $0.0) + turn("model", $0.1) }.joined() + turn("user", clean) + "<|turn>model\n" + begun
    }

    /// Russian text: the model is asked in Russian and measured on Russian. Another line goes the way of the word rules.
    public static func handles(_ line: String) -> Bool {
        let words = tokens(line).words.map(\.text)
        let russian = words.filter { $0.contains(where: TailRules.isCyrillic) }.count
        return russian > 0 && russian * 2 >= words.count
    }

    // MARK: Following the typing

    /// What is asked for a line and how its answer is read.
    public struct Job: Sendable, Equatable {
        public let prompt: String
        /// The part of the line the model sees, and the settled beginning of its answer.
        package let text: String, begun: String
        /// The line before that part.
        package let before: String
        /// Words of `text` that may change now; nil: all, and the end (Enter).
        package let upTo: Int?
        /// The words settled by this job if its answer is not used: the next one goes on after them.
        public let goal: Int
        /// `text` begins inside a sentence, or its first token may be the end of a word.
        package let midway: Bool
    }

    /// - line: the line up to the caret; while typing it ends with the space just typed.
    /// - settled: how many of its first words are decided already.
    /// - locked: how many of its first words are not to be touched, at Enter too (`PhraseLine`).
    /// - cut: the line's beginning is not known (typed after a click where the text cannot be read).
    /// - final: the owner's sign is held.
    public static func job(line: String, settled: Int, locked: Int = 0, cut: Bool = false, final: Bool = false) -> Job? {
        let found = tokens(line), count = found.words.count
        let floor = cut ? 1 : 0
        // A sentence with its sign has no more words to wait for, and nothing before the last sign is opened again.
        let ended = found.end.contains(where: PhraseEnd.signs.contains) ? count
            : found.words.lastIndex { $0.before.contains(where: PhraseEnd.signs.contains) } ?? 0
        let from = max(locked, final ? max(min(settled, count - reopened), min(settled, ended)) : settled, floor)
        let limit = final ? count : max(count - lag, ended)
        guard handles(line), from < limit, final || line.last == " " else { return nil }
        // The part the model reads starts at a word; a sentence before it is not needed.
        let first = max(from - context, 0)
        let start = first == 0 ? line.startIndex : found.words[first].range.lowerBound
        let text = String(line[start...]).trimmingCharacters(in: .whitespaces)
        guard text.count <= 1200 else { return nil }
        let begun = from > first ? String(line[start..<found.words[from - 1].range.upperBound]).trimmingCharacters(in: .whitespaces) : ""
        let midway = cut || first > 0 && !found.words[first].before.contains(where: { ".?!…".contains($0) })
        return Job(prompt: prompt(text: text, begun: begun), text: String(line[start...]), begun: begun, before: String(line[..<start]),
                   upTo: final ? nil : limit - first, goal: limit, midway: midway)
    }

    /// The line after the model's answer, and how many of its words are settled now. Nil: the answer is not to be used.
    /// - keeps: the owner's word stays as typed (the personal dictionary, a correction taken back): the typed words, lower case, and the model's.
    /// - refused: a word the model would change and the rules do not: why (a code of `WhyLog`), and the word as typed.
    public static func apply(_ answer: String, to job: Job, allowed: Allowed, keeps: (String, String) -> Bool = { _, _ in false },
                             refused: (String, String) -> Void = { _, _ in }) -> (line: String, settled: Int)? {
        var kept: [(code: String, word: String)] = []
        guard let text = merge(typed: job.text, model: job.begun + answer, upTo: job.upTo, midway: job.midway, allowed: allowed, keeps: keeps,
                               refused: { kept.append(($0, $1)) })
        else { return nil }
        kept.forEach { refused($0.code, $0.word) }
        let line = job.before + text
        let open = job.upTo.map { tokens(job.text).words.count - $0 } ?? 0
        return (line, tokens(line).words.count - open)
    }

    package static func merge(typed: String, model: String, upTo: Int?, midway: Bool = false, allowed: Allowed = Allowed(),
                              keeps: (String, String) -> Bool = { _, _ in false }, refused: (String, String) -> Void = { _, _ in }) -> String? {
        let mine = tokens(typed), theirs = tokens(model)
        guard !theirs.words.isEmpty, !mine.words.isEmpty else { return nil }
        let limit = upTo ?? mine.words.count, final = upTo == nil
        let ends = { (text: String) in text.contains { ".?!…".contains($0) } }, parts = { (text: String) in text.contains { ":—–-".contains($0) } }
        var result = "", added = 0
        for step in steps(mine.words.map { plain($0.text) }, theirs.words.map { plain($0.text) }) {
            let own = Array(mine.words[step.mine]), other = Array(theirs.words[step.theirs])
            guard !own.isEmpty else {
                // A word the owner did not type («в» in «пошел магазин») is left out; more than one, and it is another text.
                added += other.count
                if added > 1 { return nil }
                continue
            }
            let a = own.map { plain($0.text) }.joined(), b = other.map { plain($0.text) }.joined()
            var takes = step.mine.upperBound <= limit && !other.isEmpty && (allowed.typos || a == b && own.count == other.count)
            if own.count == other.count {
                takes = takes && isNear(a, b) && zip(own, other).allSatisfy { keepsMarks($0.text, $1.text) }
            } else {
                // Joined or split: the same letters, or one slip in them; never a name or a number («iPhone 15», «GPT-4»), nor over a sign of the owner's.
                takes = takes && !isParted(own) && !isTorn(own, other) && (a == b || isNear(a, b) && distance(Array(a), Array(b)) == 1 && min(own.count, other.count) == 1 && a.count > 5) &&
                    !own.contains { $0.text.contains { $0.isNumber || $0.isASCII && $0.isLetter } }
            }
            if !takes, allowed.typos, step.mine.upperBound <= limit, a != b || own.count != other.count {
                refused((own + other).contains { $0.text.contains { $0.isNumber || $0.isASCII && $0.isLetter } } ? "latin-number" : "other-words",
                        own.map(\.text).joined(separator: " "))
            }
            if takes, named(own.map(\.text)) != named(other.map(\.text)),
               keeps(named(own.map(\.text)), named(other.map(\.text))) { takes = false }
            let words = takes ? other : own
            for (index, word) in words.enumerated() {
                var text = takes ? spelled(word.text, typed: own.count == other.count ? own[index].text : joined(own), first: result.isEmpty) : word.text
                // Inside a split word the model may put a comma, as between any two: never another sign.
                var before = takes && own.count != other.count && index > 0 ? between(typed: " ", model: word.before, final: false, allowed: allowed) : word.before
                if index == 0 {
                    let typedBefore = own[0].before, proposed = other.first?.before ?? typedBefore
                    before = step.mine.lowerBound < limit ? between(typed: typedBefore, model: proposed, final: final, allowed: allowed)
                                                          : typedBefore
                    let sentence = result.isEmpty ? !midway : ends(before)
                    // After a dash or a colon of ours, or one of the model's that is not taken.
                    let parted = parts(typedBefore) ? allowed.marked : allowed.dashes && parts(proposed)
                    if step.mine.lowerBound < limit {
                        if !allowed.capitals || !sentence && (ends(proposed) || parted) || result.isEmpty && midway {
                            text = keepingCase(text, of: own[0].text)
                        } else if takes == false, sentence, let head = other.first?.text.first, head.isUppercase {
                            text = text.prefix(1).uppercased() + text.dropFirst()
                        }
                    }
                }
                result += before + text
            }
        }
        var end = mine.end
        if final, allowed.marks, mine.end.allSatisfy(\.isWhitespace), let mark = theirs.end.first(where: { ".?!…".contains($0) }) {
            if mark != "." || mine.words.count >= allowed.stopFrom { end = String(mark) + mine.end }
        }
        return result + end
    }

    /// Joined words as the owner spelled them, with no capital but the first: «В Место» is «Вместо».
    private static func joined(_ words: [Word]) -> String {
        let text = words.map(\.text).joined()
        return text.prefix(1) + text.dropFirst().lowercased()
    }

    /// Figures stand as they were typed, with the signs between them («1-2», «8-800»), and a word written with a hyphen keeps it («из-за»). A hyphen that
    /// belongs to no such word may go: «что-бы».
    private static func keepsMarks(_ typed: String, _ new: String) -> Bool {
        if (typed + new).contains(where: \.isNumber) { return named([typed]) == named([new]) }
        return new.contains("-") || !isHyphenated(typed)
    }

    /// A sign of the owner's stands between the words: they are not one. A dash in a word written with a hyphen is none: «кто — то».
    private static func isParted(_ typed: [Word]) -> Bool {
        zip(typed, typed.dropFirst()).contains { left, right in
            !right.before.allSatisfy(\.isWhitespace) &&
                !(right.before.allSatisfy { $0.isWhitespace || "-–—".contains($0) } && TailRules.isHyphenated(left.text, right.text))
        }
    }

    /// A word written with a hyphen taken apart: «кто-то» is not «кто то».
    private static func isTorn(_ typed: [Word], _ new: [Word]) -> Bool { new.count > typed.count && typed.contains { isHyphenated($0.text) } }

    private static func isHyphenated(_ word: String) -> Bool {
        let parts = word.split(separator: "-").map(String.init)
        return zip(parts, parts.dropFirst()).contains { TailRules.isHyphenated($0, $1) }
    }

    /// The signs before a word: the owner's stay; the model may add a comma while the phrase goes on, and end a sentence when it is finished.
    private static func between(typed: String, model: String, final: Bool, allowed: Allowed) -> String {
        guard typed.allSatisfy(\.isWhitespace) else { return typed }
        let trimmed = model.trimmingCharacters(in: .whitespaces)
        guard typed.contains(" ") || typed.isEmpty && model.contains(" ") else { return typed }
        switch trimmed {
        case "": return typed.isEmpty ? model : typed
        case ",": return allowed.commas ? ", " : " "
        case ".", "?", "!", "…": return final && allowed.marks ? trimmed + " " : typed.isEmpty ? " " : typed
        default: return typed.isEmpty ? " " : typed
        }
    }

    /// The model's word in the owner's manner: no «ё» the owner did not type, Latin words as they were typed.
    private static func spelled(_ word: String, typed: String, first: Bool) -> String {
        if typed.allSatisfy(\.isASCII), typed.contains(where: \.isLetter) { return first && word.first?.isUppercase == true ? typed.prefix(1).uppercased() + typed.dropFirst() : typed }
        let yo = typed.lowercased().contains("ё")
        var text = yo ? word : word.replacingOccurrences(of: "ё", with: "е").replacingOccurrences(of: "Ё", with: "Е")
        // Same letters: the owner's own capitals stay («МГУ», «Маша»).
        if plain(text) == plain(typed), text.count == typed.count {
            text = String(zip(text, typed).map { $1.isUppercase ? Character($0.uppercased()) : plain(String($0)) == plain(String($1)) && yo ? ($0.isUppercase ? Character($1.uppercased()) : $1) : $0 })
        }
        return text
    }

    private static func keepingCase(_ text: String, of typed: String) -> String {
        guard let head = typed.first, head.isLowercase, let mine = text.first, mine.isUppercase else { return text }
        return text.prefix(1).lowercased() + text.dropFirst()
    }

    /// Decision 61: a word that exists may be joined, split or hyphened («не верный»), never become another one. But «тся» and «ться» are taken for each other, and both
    /// words exist (decision 76).
    public static func isAnotherWord(_ old: String, _ new: String, knows: (String) -> Bool) -> Bool {
        let letters = { (text: String) in text.filter(\.isLetter) }
        guard letters(old) != letters(new), !isVerbEnding(old, new), !isVerbEnding(new, old) else { return false }
        return old.split(whereSeparator: { " -".contains($0) }).allSatisfy { knows(String($0)) }
    }

    private static func isVerbEnding(_ a: String, _ b: String) -> Bool { a.hasSuffix("тся") && b == a.dropLast(3) + "ться" }

    /// A slip of the same word: how many letters may differ grows with its length. Never across alphabets, never in a number.
    static func isNear(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        guard !a.isEmpty, !b.isEmpty, a.allSatisfy(\.isASCII) == b.allSatisfy(\.isASCII), !(a + b).contains(where: \.isNumber) else { return false }
        return distance(Array(a), Array(b)) <= (a.count <= 4 ? 1 : a.count <= 9 ? 2 : 3)
    }

    /// Damerau–Levenshtein, neighbours swapped count as one.
    static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var older: [Int] = [], row = Array(0...b.count)
        for i in 0..<a.count {
            var next = [i + 1]
            for j in 0..<b.count {
                var value = min(row[j + 1] + 1, next[j] + 1, row[j] + (a[i] == b[j] ? 0 : 1))
                if i > 0, j > 0, a[i] == b[j - 1], a[i - 1] == b[j] { value = min(value, older[j - 1] + 1) }
                next.append(value)
            }
            (older, row) = (row, next)
        }
        return row[b.count]
    }

    // MARK: The edit

    /// The change from the line as it is to the new one, whole words of it, as a tail fix: one write, one ⌥Z. Nil: nothing to write.
    public static func change(from old: String, to new: String) -> (change: TypoFix.Change, right: String)? {
        let a = Array(old), b = Array(new)
        var start = zip(a, b).prefix { $0 == $1 }.count
        guard start < a.count || start < b.count, a.last == " " else { return nil }
        var same = zip(a.reversed(), b.reversed()).prefix { $0 == $1 }.count
        same = min(same, a.count - start, b.count - start)
        while start > 0, a[start - 1] != " " { start -= 1 }
        // The kept end starts at a space.
        while same > 0, a[a.count - same] != " " { same -= 1 }
        guard same > 0 else { return nil }
        let was = String(a[start..<(a.count - same)]), now = String(b[start..<(b.count - same)])
        guard was != now, !was.isEmpty else { return nil }
        return (TypoFix.Change(old: was, new: now, pair: TailRules.phrasePrefix + was.lowercased() + "→" + now.lowercased()),
                String(a.suffix(same).dropLast()))
    }

    /// The texts of an edit with both widened to the left up to the start of their word, for a refusal: an edit begins at its first changed letter, and
    /// «ем» → «ом» would be refused in place of «врачем» → «врачом».
    public static func whole(_ old: String, _ new: String, after head: String) -> (old: String, new: String) {
        let start = String(head.reversed().prefix { !$0.isWhitespace }.reversed())
        return (start + old, start + new)
    }

    /// The words the change replaced, for a refusal: old and new, lower case. Commas and capitals alone give none.
    public static func replaced(in old: String, by new: String) -> [(old: String, new: String)] {
        let a = tokens(old).words.map(\.text), b = tokens(new).words.map(\.text)
        return steps(a.map(plain), b.map(plain)).compactMap { step in
            let was = named(Array(a[step.mine])), now = named(Array(b[step.theirs]))
            return was.isEmpty || now.isEmpty || was == now ? nil : (was, now)
        }
    }

    // MARK: What can be typed again

    public static func count(_ line: String) -> Int { tokens(line).words.count }

    /// Where the text cannot be read an edit erases by the typed keys. An app may have made one symbol of several (`:)`, `--`, `...`, `(c)`),
    /// and a Backspace more would then eat the letters before them. Such a token is not erased.
    public static func canRetype(_ text: String) -> Bool { text.split(whereSeparator: \.isWhitespace).allSatisfy { isPlainToken(String($0)) } }

    /// The words up to the last token that cannot be typed again: they are left alone.
    public static func untouchable(in line: String) -> Int {
        var end: String.Index?
        for token in line.split(whereSeparator: \.isWhitespace) where !isPlainToken(String(token)) { end = token.endIndex }
        return end.map { count(String(line[..<$0])) } ?? 0
    }

    private static func isPlainToken(_ token: String) -> Bool {
        if ["-", "—", "–", "+", "&", "/", "%", "№"].contains(token) { return true }
        var core = Substring(token)
        while let first = core.first, "«\"„“(".contains(first) { core = core.dropFirst() }
        var closing = ""
        while let last = core.last, !last.isLetter, !last.isNumber, last != "%" { closing = String(last) + closing; core = core.dropLast() }
        // `:D`, `;P`, `:smile:`.
        guard let head = core.first, head != ":", head != ";", core.count > 2 || !token.hasPrefix("("), closing.allSatisfy({ ".,!?;:»\"”)…".contains($0) }) else { return false }
        for pair in [":)", ";)", ":(", "..", ":-", ";-"] where closing.contains(pair) { return false }
        guard !core.contains("--"), !core.contains("->"), !core.contains("<"), !core.contains(">"), !core.contains("=") else { return false }
        return core.allSatisfy { $0.isLetter || $0.isNumber || "-'’.,:/%_@#&+".contains($0) }
    }

    // MARK: Words

    struct Word: Equatable {
        /// What stands between the word before and this one.
        let before: String
        let text: String
        let range: Range<String.Index>
    }

    static func tokens(_ text: String) -> (words: [Word], end: String) {
        var words: [Word] = [], last = text.startIndex, index = text.startIndex
        func isPart(_ character: Character) -> Bool { character.isLetter || character.isNumber }
        while index < text.endIndex {
            guard isPart(text[index]) else { index = text.index(after: index); continue }
            var stop = index
            while stop < text.endIndex {
                let next = text.index(after: stop)
                if isPart(text[stop]) || "-'’".contains(text[stop]) && next < text.endIndex && isPart(text[next]) { stop = next } else { break }
            }
            words.append(Word(before: String(text[last..<index]), text: String(text[index..<stop]), range: index..<stop))
            (last, index) = (stop, stop)
        }
        return (words, String(text[last...]))
    }

    /// Words as a refusal names them: lower case, without «ё».
    private static func named(_ words: [String]) -> String { words.joined(separator: " ").lowercased().replacingOccurrences(of: "ё", with: "е") }

    private static func plain(_ word: String) -> String {
        word.lowercased().replacingOccurrences(of: "ё", with: "е").replacingOccurrences(of: "-", with: "")
    }

    /// A run of different lengths taken apart: two words joined or one split with the same letters, and slips one to one beside them
    /// («на счет пицы», «насчет пиццы»). Nil: it does not come apart.
    private static func pieces(_ a: [String], _ x: Range<Int>, _ b: [String], _ y: Range<Int>) -> [(mine: Range<Int>, theirs: Range<Int>)]? {
        if x.isEmpty, y.isEmpty { return [] }
        guard x.count <= 6, y.count <= 6, !x.isEmpty, !y.isEmpty else { return nil }
        for (m, n) in [(2, 1), (1, 2), (1, 1)] where x.count >= m && y.count >= n {
            let mine = x.prefix(m), theirs = y.prefix(n)
            let one = mine.map { a[$0] }.joined(), other = theirs.map { b[$0] }.joined()
            guard m == n ? isNear(one, other) : one == other,
                  let rest = pieces(a, mine.upperBound..<x.upperBound, b, theirs.upperBound..<y.upperBound) else { continue }
            return [(mine, theirs)] + rest
        }
        return nil
    }

    /// The two texts side by side: equal words one to one, a changed run of the same length one to one, any other run as one.
    private static func steps(_ a: [String], _ b: [String]) -> [(mine: Range<Int>, theirs: Range<Int>)] {
        var blocks: [(Int, Int, Int)] = []
        func match(_ x: Range<Int>, _ y: Range<Int>) {
            var best = (0, 0, 0)
            for i in x { for j in y where a[i] == b[j] {
                var n = 0
                while i + n < x.upperBound, j + n < y.upperBound, a[i + n] == b[j + n] { n += 1 }
                if n > best.2 { best = (i, j, n) }
            } }
            guard best.2 > 0 else { return }
            match(x.lowerBound..<best.0, y.lowerBound..<best.1)
            blocks.append(best)
            match((best.0 + best.2)..<x.upperBound, (best.1 + best.2)..<y.upperBound)
        }
        match(0..<a.count, 0..<b.count)
        var result: [(mine: Range<Int>, theirs: Range<Int>)] = [], i = 0, j = 0
        for block in blocks + [(a.count, b.count, 0)] {
            if block.0 - i == block.1 - j { for k in 0..<(block.0 - i) { result.append((i + k..<i + k + 1, j + k..<j + k + 1)) } }
            else { result += pieces(a, i..<block.0, b, j..<block.1) ?? [(i..<block.0, j..<block.1)] }
            for k in 0..<block.2 { result.append((block.0 + k..<block.0 + k + 1, block.1 + k..<block.1 + k + 1)) }
            (i, j) = (block.0 + block.2, block.1 + block.2)
        }
        return result
    }
}

/// The line the phrase model follows: what of it is settled, and what belongs to the owner. In memory only.
public struct PhraseLine: Sendable {
    private var key = "", run = -1
    /// The settled beginning as it was left.
    private var kept = ""
    private var settled = 0, locked = 0
    private var undone = false

    public init() {}

    /// Before a step or Enter.
    /// - run: the resets of the typed text (a click, Enter, another window): a new one is a new line.
    /// - older: how many of its first words were there before the owner began to type.
    public mutating func begin(key: String, run: Int, line: String, older: Int) -> (settled: Int, locked: Int) {
        let count = PhraseFix.tokens(line).words.count
        if key != self.key || run != self.run {
            self = PhraseLine()
            (self.key, self.run) = (key, run)
        } else if undone {
            // ⌥Z: all that stands there now stays as the owner wants it.
            locked = count
        } else if !line.hasPrefix(kept) {
            if let left = slid(to: line) {
                // A long line has lost its front: the same words, counted from where it begins now.
                (settled, locked) = (left, max(0, locked - (settled - left)))
            } else {
                // The owner changed what was settled: his words stay, the ones still being typed are looked at.
                locked = max(locked, count - PhraseFix.lag, min(settled, count))
            }
        }
        undone = false
        locked = min(max(locked, older), count)
        settled = min(max(settled, locked), count)
        if !line.hasPrefix(kept) { keep(line) }
        return (settled, locked)
    }

    /// How many settled words are left at the front of a line that begins later than it did. Nil: it is another text.
    private func slid(to line: String) -> Int? {
        guard kept.count > 40 else { return nil }
        for start in kept.indices.dropLast(20) where line.hasPrefix(kept[start...]) { return PhraseFix.count(String(kept[start...])) }
        return nil
    }

    /// The line after a step, written or with nothing to write.
    public mutating func stepped(line: String, settled count: Int) {
        settled = min(count, PhraseFix.count(line))
        keep(line)
    }

    private mutating func keep(_ line: String) {
        let words = PhraseFix.tokens(line).words
        kept = settled > 0 ? String(line[..<words[settled - 1].range.upperBound]) : ""
    }

    /// The line was left and is given back (`LeftLine`): what was settled in it, and what the owner took back, stays so. A line of an earlier message (another
    /// `was`) is not that one.
    public func returned(was: Int, run: Int) -> PhraseLine? {
        guard self.run == was else { return nil }
        var line = self
        line.run = run
        return line
    }

    /// A correction of the phrase was taken back.
    public mutating func takenBack() { undone = true }
}
