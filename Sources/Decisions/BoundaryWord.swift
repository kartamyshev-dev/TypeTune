/// What the field says about the text left of a held boundary.
public enum FieldText: Sendable, Equatable {
    /// Read from the field: the text left of the caret, which must end with the typed word.
    case read(String)
    /// The field has no readable text. Only the keys typed there since the last reset are known.
    case unreadable
}

/// The word before a held boundary, decided by the key pipeline. Only the typed word and its
/// physical form in the other layout compete; spelling belongs to another step.
public struct BoundaryWord: Sendable {
    /// Left context for the model, in characters. Longer context only adds latency.
    public static let contextLimit = 120

    public let typed: String
    public let alternate: String
    /// The line before the word, as the model sees it.
    public let context: String
    public let options: LayoutOptions
    /// T3.2: the whole line left of the word, the alphabet the word was typed in, and whether it is a code editor.
    let head: String
    let source: LayoutSource
    let codeHost: Bool
    /// The line was read from the field (not the typed history).
    let readable: Bool
    /// From the third word of the line on, a whole word that is of `ShortWords` in the other layout only. A Latin one only after a Russian word: a command stands in a Russian line too.
    let listed: Bool

    /// The tap's check before it holds a boundary, without the main thread: a space after a word whose
    /// letters belong to the current layout, which has a RU/EN pair, in a field the main thread allowed.
    public static func holds(word: String, code: UInt16, modifiers: KeyModifiers, language: LayoutSource?,
                             allowed: Bool) -> Bool {
        guard allowed, let language, code == 49, modifiers.isDisjoint(with: .shortcut),
              word.contains(where: \.isLetter) else { return false }
        return script(word, language)
    }

    /// Why `holds` lets the space after a word go, apart from the field (a code of `WhyLog`). Nil: it is held, or there is no word.
    public static func skip(word: String, language: LayoutSource?) -> String? {
        guard word.contains(where: \.isLetter) else { return nil }
        guard let language else { return "no-pair" }
        return script(word, language) ? nil : "mixed"
    }

    /// - history: text typed since the last buffer reset, before the word.
    /// - boundary: only a space ends a decided word; `@ , . - / ( = #` keep a token together.
    /// - codeHost: a terminal or code editor. There, and in fields without readable text, only a
    ///   plain letter word may change; commands, paths and code stay as typed. In a code host only Latin
    ///   typed for a Russian word changes, the alternate must be a dictionary word and the typed word not.
    /// - whole: false: the beginning of a word that is still typed («при» of «привет»), of which a list of words says nothing.
    /// - skip: told why the word is not taken (a code of `WhyLog`), right before nil.
    public init?(word: String, field: FieldText, history: String, startsAfterBoundary: Bool,
                 source: LayoutSource, alternate: String, boundary: Character, codeHost: Bool,
                 dictionary: ((String, LayoutSource) -> Bool)? = nil, whole: Bool = true, skip: (String) -> Void = { _ in }) {
        guard boundary == " " else { return nil }
        let line: String
        switch field {
        case .read(let left):
            // The field must agree with the keys: Backspace×count may erase only this word.
            let current = FieldEdit.currentLine(in: left)
            guard current.utf16.count >= word.utf16.count,
                  current.utf16.suffix(word.utf16.count).elementsEqual(word.utf16),
                  let head = String(current.utf16.dropLast(word.utf16.count)) else { skip("field-text"); return nil }
            line = head
        case .unreadable:
            // The typed history stands in for the text; the first word after a switch is decided as in a
            // readable field (decision 47), even though the caret may follow other text there.
            line = FieldEdit.currentLine(in: history)
        }
        let context = Self.trimmed(line)
        // Build 34: signs typed right after the word that are signs in both layouts (`ghbdtn/` is «привет.»): the rules below judge the
        // word without them, the model sees and the edit writes the word with them.
        let trail = codeHost ? 0 : Self.signs(word, alternate)
        let core = String(word.dropLast(trail)), other = String(alternate.dropLast(trail))
        let further = context.split(whereSeparator: \.isWhitespace).filter { $0.contains(where: \.isLetter) }.count > 1
        // Without context a Cyrillic word of up to 3 letters is weak evidence (рук/her, еще/tot, Уфе/Eat on
        // layout-dev); Latin typed for a short Russian word (`yt` → `не`) is left to the model (owner, build 19).
        guard other != core else { skip("same-word"); return nil }
        guard core.count > 3 || source == .en || context.contains(where: { !$0.isWhitespace }) else { skip("short-start"); return nil }
        guard Self.script(word, source), Self.script(alternate, source.other) else { skip("mixed"); return nil }
        // At the start of a line «и», «на», `is` stay as typed where the other layout has no such word (`ShortWords`): the model converted some of them. Further on
        // the context tells it enough (but see `listed`).
        guard !whole || further || ShortWords.keeps(core, other, source) != true else { skip("short-list"); return nil }
        guard let input = try? LayoutInput(text: context + word, source: source, physical: alternate),
              // The whole whitespace-delimited token: `~/word`, `a.word` or `--word` stay as typed.
              input.typed == word,
              trail == 0 ? input.isEditableLayoutWord
                         : (try? LayoutInput(text: context + core, source: source, physical: other))?.isEditableLayoutWord == true
        else { skip("signs-inside"); return nil }
        if codeHost {
            // A code editor: only a plain letter word; `ghbdtn,` or `x;` may be code.
            guard word.allSatisfy(\.isLetter), alternate.allSatisfy(\.isLetter) else { skip("code-word"); return nil }
        } else if field == .unreadable {
            // Every key must be a letter in the result: `;` is «ж», so `ye;yj` → `нужно` (owner, build 18);
            // `-`, `_`, `=`, `$` and a `/` inside are signs in both layouts and keep a command or path as typed. A `/` at the end is
            // «.» as well (`signs`): the model decides (0 of 350 for `src/` and the like, benchmarks/b34).
            guard core.contains(where: \.isLetter), other.allSatisfy(\.isLetter) else { skip("signs-inside"); return nil }
        }
        if codeHost {
            // Only Latin typed for a Russian word (prose to agents). Cyrillic typed for a Latin word is a
            // command there (vim normal mode, `пше ыефегы`): Backspace and letters would run as commands.
            guard source == .en, let dictionary, dictionary(alternate, source.other), !dictionary(word, source) else {
                skip("code-word")
                return nil
            }
        }
        typed = word
        self.alternate = alternate
        self.context = context
        head = line
        self.source = source
        self.codeHost = codeHost
        readable = field != .unreadable
        listed = whole && further && !codeHost && ShortWords.replaces(core, other, source) &&
            (source == .ru || context.split(whereSeparator: \.isWhitespace).last { $0.contains(where: \.isLetter) }?.contains { $0.isLetter && Self.script(String($0), .ru) } == true)
        var options = LayoutOptions(last: input)
        // A trailing sign on a letter key (`ghbdtn,`) may be punctuation: the word with that sign kept
        // competes as a control, so `привет,` beats `приветб` and nothing is edited.
        if let sign = word.last, !sign.isLetter, alternate.last?.isLetter == true {
            options = options.withControl(context + alternate.dropLast() + String(sign))
        }
        self.options = options
    }

    /// Backspace over the typed word, the alternate in Unicode, then the other layout.
    public func edit(_ decision: LayoutDecision, layout: String) -> KeystrokeEdit? {
        guard decision.choice == .replace, let selected = decision.selected, selected.kind == .layout,
              !selected.isPhrase, selected.typed == typed, selected.alternate == alternate else { return nil }
        return KeystrokeEdit(deleteCount: typed.count, text: alternate, layout: layout)
    }

    /// The edit of a short word further on in the line where the list tells enough (`ShortWords.replaces`), the model not asked. Nil: the model decides.
    public func listedEdit(layout: String) -> KeystrokeEdit? {
        listed ? KeystrokeEdit(deleteCount: typed.count, text: alternate, layout: layout) : nil
    }

    /// Undo of a written edit: erase the alternate, the boundary and the keys typed after it,
    /// then retype the original, the boundary and those keys as they read in the original layout.
    public static func undo(original: String, corrected: String, boundary: Character, tail: String,
                            layout: String) -> KeystrokeEdit? {
        KeystrokeEdit(deleteCount: corrected.count + 1 + tail.count, text: original + String(boundary) + tail,
                      layout: layout)
    }

    static func trimmed(_ line: String) -> String {
        guard line.count > contextLimit else { return line }
        let start = line.index(line.endIndex, offsetBy: -contextLimit)
        let tail = line[start...]
        if line[line.index(before: start)].isWhitespace { return String(tail) }
        // A cut word is not context.
        guard let space = tail.firstIndex(where: \.isWhitespace) else { return "" }
        return String(tail[tail.index(after: space)...])
    }

    private static let typedSigns = Set("/?!.,;:)&^$\"")

    /// How many signs end the word, signs in both layouts (`/` and `.`, `?` and `,`, `!`). A sign that is a letter in the other
    /// layout is not one: `,` may be «б».
    static func signs(_ word: String, _ alternate: String) -> Int {
        guard word.count == alternate.count else { return 0 }
        return zip(word.reversed(), alternate.reversed()).prefix { typedSigns.contains($0) && !$1.isLetter && !$1.isNumber }.count
    }

    // Every letter belongs to the alphabet of the layout. A stale key table or a mixed word never edits.
    public static func script(_ word: String, _ source: LayoutSource) -> Bool {
        word.allSatisfy { character in
            guard character.isLetter else { return true }
            return character.unicodeScalars.allSatisfy { scalar in
                switch source {
                case .en: (65...90).contains(scalar.value) || (97...122).contains(scalar.value)
                case .ru: (1040...1103).contains(scalar.value) || scalar == "Ё" || scalar == "ё"
                }
            }
        }
    }
}
