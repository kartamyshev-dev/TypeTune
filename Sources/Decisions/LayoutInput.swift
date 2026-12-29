import Foundation

public enum LayoutSource: String, Codable, Sendable {
    case ru, en
    public var other: Self { self == .ru ? .en : .ru }
}

public enum LayoutChoice: String, Codable, Sendable {
    case keep, `switch`, review

    // Pilot margin in natural log units, not a calibrated probability.
    public static let margin = 2.0
    public static func decide(delta: Double) -> Self? {
        guard delta.isFinite else { return nil }
        if delta > margin { return .switch }
        if delta < -margin { return .keep }
        return .review
    }
}

public struct LayoutInput: Sendable {
    public enum Invalid: Error { case text }
    public let context: String
    public let typed: String
    public let source: LayoutSource
    public let alternate: String
    public let range: NSRange
    public var isPhrase: Bool { typed.contains(" ") }
    public private(set) var kind: EditKind = .layout
    public private(set) var completionPrefix = ""
    public var changesSource: Bool { !isPhrase && (kind == .layout || kind == .combined) }
    public var isEditableWord: Bool { editable(dotsAreLetters: false) }
    /// For a layout switch at a word boundary: a `.` inside may be the «ю» key (`dcgksdf.obt` → `всплывающие`)
    /// when every key of the word is a letter in the other layout; the model then decides against a file
    /// name or domain, which it keeps (`google.com`).
    public var isEditableLayoutWord: Bool { editable(dotsAreLetters: alternate.allSatisfy(\.isLetter)) }

    private func editable(dotsAreLetters: Bool) -> Bool {
        typed.contains(where: \.isLetter) && !WordCorrection.protected(typed) &&
            !typed.contains(where: { $0.isNumber || "@_:/\\=#$%&".contains($0) }) &&
            (dotsAreLetters || !typed.dropLast().contains(".")) && !CodeContext.inDeclaration(context)
    }

    // Physical positions for the standard US / Russian PC experiment, not a lexicon.
    private static let latin = Array("`qwertyuiop[]asdfghjkl;'zxcvbnm,./~QWERTYUIOP{}ASDFGHJKL:\"ZXCVBNM<>?")
    private static let russian = Array("ёйцукенгшщзхъфывапролджэячсмитьбю.ЁЙЦУКЕНГШЩЗХЪФЫВАПРОЛДЖЭЯЧСМИТЬБЮ,")
    private static let toRussian = Dictionary(uniqueKeysWithValues: zip(latin, russian))
    private static let toEnglish = Dictionary(uniqueKeysWithValues: zip(russian, latin))

    public init(text: String, source: LayoutSource, physical: String? = nil) throws {
        guard text.utf8.count <= 4096, text.count <= 512,
              !text.contains(where: \.isNewline), !text.utf8.contains(0),
              let last = text.lastIndex(where: { !$0.isWhitespace }) else { throw Invalid.text }
        let start = text[..<last].lastIndex(where: \.isWhitespace).map { text.index(after: $0) } ?? text.startIndex
        let word = text[start...last]
        guard word.count <= 64 else { throw Invalid.text }
        self.range = NSRange(start..<text.index(after: last), in: text)
        self.context = String(text[..<start])
        self.typed = String(word)
        self.source = source
        let mapping = source == .en ? Self.toRussian : Self.toEnglish
        if let physical {
            guard physical.count == word.count, !physical.contains(where: \.isWhitespace),
                  physical.rangeOfCharacter(from: .controlCharacters) == nil else { throw Invalid.text }
            self.alternate = physical
        } else {
            self.alternate = String(word.map { mapping[$0] ?? $0 })
        }
    }

    fileprivate init(previous: LayoutInput, spaces: String, last: LayoutInput) {
        context = previous.context
        typed = previous.typed + spaces + last.typed
        alternate = previous.alternate + spaces + last.alternate
        source = last.source
        range = NSRange(location: previous.range.location, length: typed.utf16.count)
    }

    fileprivate init(correcting word: LayoutInput, replacement: String, combined: Bool) {
        context = word.context
        typed = word.typed
        source = word.source
        alternate = replacement
        range = word.range
        kind = combined ? .combined : .typo
    }

    init(completion: String, context: String, source: LayoutSource, typedPrefix: String = "") {
        self.context = context
        typed = ""
        alternate = completion
        self.source = source
        range = NSRange(location: context.utf16.count, length: 0)
        kind = .completion
        completionPrefix = typedPrefix
    }

    init(punctuation: SignEdits.Change, source: LayoutSource) {
        context = ""
        typed = punctuation.before
        alternate = punctuation.after
        self.source = source
        range = NSRange(location: 0, length: typed.utf16.count)
        kind = .punctuation
    }

    public func replacingWord(in original: String) -> String? {
        guard let indices = Range(range, in: original),
              original[..<indices.lowerBound].utf16.elementsEqual(context.utf16),
              original[indices].utf16.elementsEqual(typed.utf16),
              original[indices.upperBound...].allSatisfy({ $0.isWhitespace && !$0.isNewline })
        else { return nil }
        return original.replacingCharacters(in: indices, with: alternate)
    }
}

public struct LayoutDecision: Sendable {
    public enum Choice: Sendable { case keep, review, replace }
    public let choice: Choice
    public let selected: LayoutInput?

    public init(choice: Choice, selected: LayoutInput?) {
        self.choice = choice
        self.selected = selected
    }
}

/// Compare complete lines. The previous-only variant is a control, never a proposed edit.
public struct LayoutOptions: Sendable {
    public private(set) var lines: [String]
    private let last: LayoutInput
    private var edits: [LayoutInput?]
    private var searchLetters = false

    public init(last: LayoutInput, freshFrom: Int? = nil, previousPhysical: ((String) -> String?)? = nil) {
        self.last = last
        var lines = [last.context + last.typed, last.context + last.alternate]
        var pair: LayoutInput?
        if let freshFrom, freshFrom >= 0, last.context.last == " ",
           Self.eligible(last.typed, in: last.source), Self.eligible(last.alternate, in: last.source.other),
           let previous = try? LayoutInput(text: last.context, source: last.source),
           previous.range.location >= freshFrom, Self.eligible(previous.typed, in: last.source) {
            let spaces = String(last.context.dropFirst(previous.context.count + previous.typed.count))
            let physical: String? = if let previousPhysical {
                previousPhysical(previous.typed)
            } else {
                previous.alternate
            }
            if spaces.allSatisfy({ $0 == " " }), let physical,
               Self.eligible(physical, in: last.source.other),
               let first = try? LayoutInput(text: last.context, source: last.source, physical: physical) {
                let both = LayoutInput(previous: first, spaces: spaces, last: last)
                lines.append(first.context + physical + spaces + last.typed)
                lines.append(both.context + both.alternate)
                pair = both
            }
        }
        self.lines = lines
        edits = [nil, last]
        if let pair { edits += [nil, pair] }
    }

    /// A line that competes but is never proposed: if it wins, nothing is edited.
    public func withControl(_ line: String) -> Self {
        guard !lines.contains(line) else { return self }
        var result = self
        result.lines.append(line)
        result.edits.append(nil)
        return result
    }

    /// Keep the original and the physical alternatives in the same comparison.
    public func includingSpelling() -> Self {
        guard (4...12).contains(last.typed.count), last.isEditableWord,
              Self.eligible(last.typed, in: last.source) ||
                (last.source == .en && WordCorrection.hasInteriorComma(last.typed)) else { return self }
        var result = self
        result.searchLetters = true
        for (base, language) in [(last.typed, last.source), (last.alternate, last.source.other)] {
            guard Self.eligible(base, in: language) else { continue }
            for candidate in WordCorrection.variants(base) {
                let line = last.context + candidate
                guard !result.lines.contains(line) else { continue }
                result.lines.append(line)
                result.edits.append(LayoutInput(correcting: last, replacement: candidate, combined: language != last.source))
            }
        }
        return result
    }

    /// Keep a bounded set of distinct guesses, as in KeyType's SystemSpellcheckCorrectionDetector.
    /// Group by resulting length so a cheap substitution cannot crowd out a deletion.
    /// Only the language model can select a change, and the original always competes.
    public func includingLetters(cost: (String) throws -> (count: Int, rank: Int)) rethrows -> Self {
        guard searchLetters else { return self }
        var result = self
        result.searchLetters = false
        for (base, language) in [(last.typed, last.source), (last.alternate, last.source.other)] {
            guard WordCorrection.canExtend(base, source: language, context: last.context) else { continue }
            let original = try cost(base)
            guard original.count > 1 else { continue }
            var groups = [Int: [(Int, Int, String)]]()
            for word in WordCorrection.singleEdits(base, source: language) {
                let value = try cost(word)
                guard value.count < original.count || (original.count >= 3 && value < original) else { continue }
                groups[word.count, default: []].append((value.count, value.rank, word))
            }
            // The token count and highest token ID can coincide for different words.
            // Let the model compare a runner-up in context instead of trusting a lexical tie break.
            let candidates = groups.values.flatMap { $0.sorted(by: <).prefix(2) }
            for (_, _, word) in candidates.sorted(by: <) {
                let line = last.context + word
                guard !result.lines.contains(line) else { continue }
                result.lines.append(line)
                result.edits.append(LayoutInput(correcting: last, replacement: word, combined: language != last.source))
            }
        }
        return result
    }

    // Restrict the larger range to two ordinary words in one source alphabet.
    static func eligible(_ word: String, in source: LayoutSource) -> Bool {
        guard !word.isEmpty, word.dropFirst().allSatisfy(\.isLowercase) else { return false }
        return word.unicodeScalars.allSatisfy { scalar in
            switch source {
            case .en: (65...90).contains(scalar.value) || (97...122).contains(scalar.value)
            case .ru: (1040...1103).contains(scalar.value) || scalar == "Ё" || scalar == "ё"
            }
        }
    }

    public func decide(scores: [Double]) -> LayoutDecision? {
        guard scores.count == lines.count, scores.allSatisfy(\.isFinite) else { return nil }
        let order = scores.indices.sorted { scores[$0] > scores[$1] }
        let winner = order[0]
        let gap = scores[winner] - scores[order[1]]
        guard gap.isFinite else { return nil }
        let selected = edits[winner]
        let margin = selected?.kind == .typo || selected?.kind == .combined ? 4.0 : LayoutChoice.margin
        guard gap > margin, winner == 0 || selected != nil else {
            return LayoutDecision(choice: .review, selected: nil)
        }
        if winner == 0 { return LayoutDecision(choice: .keep, selected: nil) }
        return LayoutDecision(choice: .replace, selected: selected)
    }
}
