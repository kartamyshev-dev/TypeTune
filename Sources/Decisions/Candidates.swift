import Foundation

/// Lexicon lookups come from the caller: the macOS spell checker in ModelBench and the app,
/// a fixed set in checks. It only proposes variants (DECISIONS 43); the model chooses.
public struct Speller {
    public let isWord: (String, LayoutSource) -> Bool
    public let guesses: (String, LayoutSource) -> [String]
    /// A word hardly anyone uses: a variant must win by more (`Candidates.rareCost`).
    public let isRare: (String, LayoutSource) -> Bool

    public init(isWord: @escaping (String, LayoutSource) -> Bool,
                guesses: @escaping (String, LayoutSource) -> [String],
                isRare: @escaping (String, LayoutSource) -> Bool = { _, _ in false }) {
        self.isWord = isWord
        self.guesses = guesses
        self.isRare = isRare
    }
}

public struct Candidate: Hashable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case yo, tsya, join, hyphen, split, confusion, double, sign, transpose, keyboard, guess, delete, insert, substitute
    }

    /// Left context plus the replaced token or window. The caller appends the right context.
    public let head: String
    public let kind: Kind
    public let edits: Int
    /// Prior cost of the edit in nats: cheap for frequent error types, summed over two edits.
    public let cost: Double
    /// Letters the word gains (+1: a doubled letter inserted, -1: one removed). Window edits carry 0.
    public let lengthDelta: Int

    public init(head: String, kind: Kind, edits: Int, cost: Double, lengthDelta: Int = 0) {
        self.head = head
        self.kind = kind
        self.edits = edits
        self.cost = cost
        self.lengthDelta = lengthDelta
    }
}

/// Spelling candidates for the last token of `head` (G5). The original always competes and
/// is never returned. Protected tokens (acronyms, camelCase, code, digits) get no candidates.
public enum Candidates {
    public static let costs: [Candidate.Kind: Double] = [
        .yo: 0.5, .tsya: 1, .join: 1, .hyphen: 1, .split: 1.5, .confusion: 1.5, .double: 1.5, .sign: 1.5,
        .transpose: 2, .keyboard: 2, .guess: 2.5, .delete: 2.5, .insert: 2.5, .substitute: 3
    ]
    static let outer = Set("«»\"'()[]—–.,!?;:…")
    /// The model scores at most this many cheapest variants: the open set lost no correct variant at 16.
    public static let limit = 16
    
    public static let yoLostCost = 1.0
    /// Build 35: added to the cost of a variant only the big dictionary knows (4.5 nats after the next word, 3 at the last one).
    public static let rareCost = 3.0

    public struct Result: Sendable {
        public let original: String
        /// The spell checker knows the original token.
        public let real: Bool
        public let candidates: [Candidate]

        public init(original: String, real: Bool, candidates: [Candidate]) {
            self.original = original
            self.real = real
            self.candidates = candidates
        }
    }

    /// T6.1 constants for Qwen3.5-0.8B-Base i1-Q4_K_M, frozen in `benchmarks/ortho/params-0.8B.json` (SHA-256 23082253…):
    /// fitted on the open set for at most 0.2 % false edits of clean words (benchmarks/ortho/t61/README.md). Natural
    /// log units; another model needs its own.
    public struct Calibration: Sendable {
        public let priorWeight, knownPenalty, formPenalty, threshold: Double
        /// T6.4 (`typoDoubled.v1`, on): see `Candidates.doubledFirstMinimum`.
        public var doubledFirst = true
        /// The word is checked after the next word is typed: one word of right context.
        public static let nextWord = Calibration(priorWeight: 1.5, knownPenalty: 2, formPenalty: 2, threshold: 0.05)
        /// The word is checked on a pause: no right context.
        public static let pause = Calibration(priorWeight: 1, knownPenalty: 4, formPenalty: 3, threshold: 0.35)
    }
    static let form: Set<Candidate.Kind> = [.yo, .hyphen, .join, .split]
    /// T6.4: «тунель» became «турель» (a neighbour key, the model liked the real word) while «туннель» (a missed doubled
    /// consonant, the common slip) was there. When the variants hold a doubled-letter insertion, the same-length swaps of a
    /// letter by a neighbour key or any other letter (`keyboard`, `substitute`) of a word this long are not voted on: the original
    /// stays, or the doubled letter wins on its own margin. A miss, not a false edit (decision 47). Chosen on the open set only
    /// (benchmarks/ortho/t64/README.md): +1 correct, no false edit added, no correct edit lost.
    public static let doubledFirstMinimum = 5
    static let swaps: Set<Candidate.Kind> = [.keyboard, .substitute]

    /// `scores` are the model's sums of log-probabilities: the original line first, then each candidate
    /// in order, all from one comparison. Returns the edit to apply, or nil to keep the original.
    public static func choose(_ result: Result, scores: [Double], _ c: Calibration) -> Candidate? {
        guard scores.count == result.candidates.count + 1, scores.allSatisfy(\.isFinite) else { return nil }
        var best: (margin: Double, candidate: Candidate)?
        let doubledFirst = c.doubledFirst && result.original.count >= doubledFirstMinimum &&
            result.candidates.contains { $0.kind == .double && $0.lengthDelta == 1 }
        for (candidate, score) in zip(result.candidates, scores.dropFirst()) {
            if doubledFirst && swaps.contains(candidate.kind) { continue }
            // A known original is evidence against a word change, not against a spelling norm (ё, hyphen, space).
            let known = result.real ? (form.contains(candidate.kind) ? c.formPenalty : c.knownPenalty) : 0
            let margin = score - scores[0] - c.priorWeight * candidate.cost - known
            if margin > (best?.margin ?? c.threshold) { best = (margin, candidate) }
        }
        return best?.candidate
    }

    public static func generate(head: String, speller: Speller, limit: Int = limit) -> Result? {
        let space = head.lastIndex(where: \.isWhitespace).map { head.index(after: $0) } ?? head.startIndex
        guard space < head.endIndex else { return nil }
        let prefix = String(head[..<space])
        let token = Array(head[space...])
        guard let first = token.firstIndex(where: { !outer.contains($0) }),
              let last = token.lastIndex(where: { !outer.contains($0) }) else { return nil }
        let lead = String(token[..<first]), trail = String(token[(last + 1)...])
        let core = String(token[first...last])
        guard let language = language(of: core), !WordCorrection.protected(core),
              !CodeContext.inDeclaration(prefix) else { return nil }
        let title = core.first!.isUppercase
        func cased(_ word: String) -> String { title ? word.prefix(1).uppercased() + word.dropFirst() : word }
        var known = [String: Bool]()
        func valid(_ word: String) -> Bool {
            if let hit = known[word] { return hit }
            let hit = speller.isWord(word, language)
            known[word] = hit
            return hit
        }
        let word = core.lowercased()
        let real = valid(core)
        var found = [String: (kind: Candidate.Kind, edits: Int, cost: Double)]()
        func add(_ plain: String, _ kind: Candidate.Kind, edits: Int = 1, cost: Double? = nil, check: Bool = true) {
            // Review №16: the owner's «ё» stays through a fix of a neighbour letter («нащёл» → «нашёл», not «нашел»), also when
            // the checker knows only the plain form («ё» is not a typo of the owner's, DECISIONS 43).
            var variant = keepingYo(plain, of: word)
            // Review О3: the checker's guess is another word; the «ё» goes onto it only if that form is a word too.
            if kind == .guess, variant != plain, !valid(cased(variant)) { variant = plain }
            guard variant != word, found[variant] == nil, !check || valid(cased(plain)) || valid(cased(variant)) else { return }
            found[variant] = (kind, edits, cost ?? costs[kind]!)
        }
        for (variant, kind) in singleEdits(word, language) { add(variant, kind) }
        // Two edits only from the frequent types; a full second edit is too large to check.
        for (once, kind) in singleEdits(word, language, broad: false) where kind != .sign {
            for (twice, other) in singleEdits(once, language, broad: false) where other != .sign {
                add(twice, costs[kind]! < costs[other]! ? other : kind, edits: 2, cost: costs[kind]! + costs[other]!)
            }
        }
        let letters = Array(word)
        for i in 1..<max(1, letters.count) {
            let left = String(letters[..<i]), right = String(letters[i...])
            if valid(cased(left)) && valid(right) { add(left + " " + right, .split, check: false) }
            // The system checker accepts any hyphenation of known parts, so keep both parts real-sized.
            if i >= 2 && letters.count - i >= 2 { add(left + "-" + right, .hyphen) }
        }
        if !real {
            for guess in speller.guesses(cased(word), language) {
                add(guess.lowercased(), .guess)
            }
        }
        // T6.4 (the «нащёл» → «надел» case): the typed «ё» is a far key, not a slip; a variant that drops it (another change at the
        // same time) pays one more edit. Works only for words with «ё»; the «ё» → «е» change alone is not a fix (TypoFix.change).
        let yoTyped = word.filter { $0 == "ё" }.count
        var candidates = found.map { variant, value in
            let lost = yoTyped == 0 ? 0 : max(0, yoTyped - variant.filter { $0 == "ё" }.count)
            return Candidate(head: prefix + lead + cased(variant) + trail, kind: value.kind, edits: value.edits,
                      cost: value.cost + Double(lost) * yoLostCost + (value.kind != .split && speller.isRare(cased(variant), language) ? rareCost : 0),
                      lengthDelta: variant.count - word.count)
        }
        if lead.isEmpty { candidates += window(prefix: prefix, word: word, trail: trail, language: language, valid: valid) }
        candidates.sort { ($0.cost, $0.head) < ($1.cost, $1.head) }
        // shortcut: equal priors are cut alphabetically; a word frequency would rank them better.
        return Result(original: core, real: real, candidates: Array(candidates.prefix(limit)))
    }

    /// The typed word has «ё» where the variant has «е» in the same place of the changed part: the variant takes the «ё» back.
    static func keepingYo(_ variant: String, of word: String) -> String {
        guard word.contains("ё") else { return variant }
        let a = Array(word), b = Array(variant)
        var head = 0
        while head < a.count, head < b.count, a[head] == b[head] { head += 1 }
        var tail = 0
        while tail < a.count - head, tail < b.count - head, a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
        guard a.count - head - tail == b.count - head - tail, head + tail < a.count else { return variant }
        // A «ё» the fix itself moved («нёе» → «неё») is the variant's own: nothing is given back.
        guard !b[head..<(b.count - tail)].contains("ё") else { return variant }
        var out = b
        for i in head..<(a.count - tail) where a[i] == "ё" && b[i] == "е" { out[i] = "ё" }
        return String(out)
    }

    /// Join or hyphenate the focus with one or two previous words: «что бы», «кто то», «father in law».
    private static func window(prefix: String, word: String, trail: String, language: LayoutSource,
                               valid: (String) -> Bool) -> [Candidate] {
        let parts = prefix.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count >= 2, parts.last == "" else { return [] }
        var result = [Candidate]()
        for size in 1...2 where parts.count > size {
            let previous = parts[(parts.count - 1 - size)..<(parts.count - 1)].map(String.init)
            guard previous.allSatisfy({ !$0.isEmpty && Self.language(of: $0) == language && !$0.contains("-") &&
                                        !WordCorrection.protected($0) }) else { break }
            // Three words only around a short link, as in «father-in-law».
            if size == 2 && previous[1].count > 2 { break }
            let start = String(prefix.dropLast(previous.joined(separator: " ").count + 1))
            let title = previous[0].first!.isUppercase
            func emit(_ variant: String, _ kind: Candidate.Kind, edits: Int, cost: Double) {
                let shown = title ? variant.prefix(1).uppercased() + variant.dropFirst() : variant
                guard valid(shown) || valid(variant) else { return }
                result.append(Candidate(head: start + shown + trail, kind: kind, edits: edits, cost: cost))
            }
            let lower = previous.map { $0.lowercased() }
            emit((lower + [word]).joined(separator: "-"), .hyphen, edits: size, cost: costs[.hyphen]! * Double(size))
            guard size == 1 else { continue }
            let joined = lower[0] + word
            emit(joined, .join, edits: 1, cost: costs[.join]!)
            for (variant, kind) in singleEdits(joined, language, broad: false) where kind == .confusion || kind == .yo {
                emit(variant, .join, edits: 2, cost: costs[.join]! + costs[kind]!)
            }
            for (variant, kind) in singleEdits(lower[0], language, broad: false) where kind == .yo {
                emit(variant + "-" + word, .hyphen, edits: 2, cost: costs[.hyphen]! + costs[kind]!)
            }
        }
        return result
    }

    static func language(of word: String) -> LayoutSource? {
        var ru = false, en = false
        for scalar in word.unicodeScalars {
            switch scalar.value {
            case 0x410...0x44F, 0x401, 0x451: ru = true
            case 65...90, 97...122: en = true
            case 0x2D, 0x27, 0x2019: continue  // - ' ’ inside a word
            default: return nil
            }
        }
        return ru != en ? (ru ? .ru : .en) : nil
    }

    private static let alphabets: [LayoutSource: [Character]] = [
        .ru: Array("абвгдеёжзийклмнопрстуфхцчшщъыьэюя"), .en: Array("abcdefghijklmnopqrstuvwxyz")
    ]
    private static let pairs: [LayoutSource: [(Character, Character)]] = [
        .ru: [("е", "и"), ("а", "о"), ("е", "я"), ("и", "ы"), ("с", "з"), ("д", "т"), ("б", "п"), ("в", "ф"),
              ("г", "к"), ("ж", "ш"), ("э", "е"), ("ю", "у")],
        .en: [("a", "e"), ("a", "i"), ("a", "o"), ("a", "u"), ("e", "i"), ("e", "o"), ("e", "u"), ("i", "o"),
              ("i", "u"), ("o", "u"), ("i", "y"), ("c", "s"), ("c", "k"), ("s", "z")]
    ]
    // Unpronounced consonants and spelled-as-heard groups.
    private static let sounds: [LayoutSource: [(String, String)]] = [
        .ru: [("сч", "щ"), ("тс", "ц"), ("стн", "сн"), ("здн", "зн"), ("вств", "ств"), ("лнц", "нц"),
              ("ого", "ово"), ("его", "ево")],
        .en: [("ie", "ei"), ("ph", "f")]
    ]
    private static let rows: [LayoutSource: [String]] = [
        .ru: ["йцукенгшщзхъ", "фывапролджэ", "ячсмитьбю"], .en: ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
    ]
    private static let keys: [LayoutSource: [Character: Set<Character>]] = rows.mapValues { rows in
        var near = [Character: Set<Character>]()
        let grid = rows.map(Array.init)
        for (r, row) in grid.enumerated() {
            for (c, key) in row.enumerated() {
                var set = Set<Character>()
                for (dr, dc) in [(0, -1), (0, 1), (-1, 0), (-1, 1), (1, -1), (1, 0)] {
                    let rr = r + dr, cc = c + dc
                    if grid.indices.contains(rr), grid[rr].indices.contains(cc) { set.insert(grid[rr][cc]) }
                }
                near[key] = set
            }
        }
        return near
    }

    /// One edit in priority order. `broad` adds every deletion, insertion and substitution.
    static func singleEdits(_ word: String, _ language: LayoutSource, broad: Bool = true) -> [(String, Candidate.Kind)] {
        let w = Array(word)
        var out = [(String, Candidate.Kind)]()
        func put(_ chars: [Character], _ kind: Candidate.Kind) { out.append((String(chars), kind)) }
        for i in w.indices where w[i] == "е" {
            var c = w; c[i] = "ё"; put(c, .yo)
        }
        if word.hasSuffix("тся") { out.append((word.dropLast(3) + "ться", .tsya)) }
        if word.hasSuffix("ться") { out.append((word.dropLast(4) + "тся", .tsya)) }
        for i in w.indices {
            for (a, b) in pairs[language]! where w[i] == a || w[i] == b {
                var c = w; c[i] = w[i] == a ? b : a; put(c, .confusion)
            }
        }
        for (a, b) in sounds[language]! {
            for (from, to) in [(a, b), (b, a)] {
                var search = word.startIndex
                while let r = word.range(of: from, range: search..<word.endIndex) {
                    out.append((word.replacingCharacters(in: r, with: to), .confusion))
                    search = r.upperBound
                }
            }
        }
        for i in w.indices where w[i].isLetter {
            if i + 1 < w.count && w[i + 1] == w[i] {
                var c = w; c.remove(at: i); put(c, .double)
            } else if i == 0 || w[i - 1] != w[i] {
                var c = w; c.insert(w[i], at: i); put(c, .double)
            }
        }
        if language == .ru {
            for i in w.indices {
                if w[i] == "ь" || w[i] == "ъ" {
                    var c = w; c.remove(at: i); put(c, .sign)
                    c = w; c[i] = w[i] == "ь" ? "ъ" : "ь"; put(c, .sign)
                } else if i > 0 && !"ьъ".contains(w[i - 1]) {
                    for sign: Character in ["ь", "ъ"] { var c = w; c.insert(sign, at: i); put(c, .sign) }
                }
            }
            if let end = w.last, end != "ь" { put(w + ["ь"], .sign) }
        }
        guard broad else { return out }
        for i in w.indices.dropLast() where w[i] != w[i + 1] {
            var c = w; c.swapAt(i, i + 1); put(c, .transpose)
        }
        let near = keys[language]!
        for i in w.indices {
            for key in near[w[i]] ?? [] { var c = w; c[i] = key; put(c, .keyboard) }
        }
        for i in w.indices where w.count > 1 { var c = w; c.remove(at: i); put(c, .delete) }
        let alphabet = alphabets[language]!
        for i in 0...w.count {
            for letter in alphabet { var c = w; c.insert(letter, at: i); put(c, .insert) }
        }
        for i in w.indices where w[i].isLetter {
            for letter in alphabet where letter != w[i] { var c = w; c[i] = letter; put(c, .substitute) }
        }
        return out
    }
}
