/// Double Shift (decision 48): two taps of either Shift with no other key or click between them, the second
/// pressed at most `window` after the first was released. Each tap is a press and a release within `window`.
/// It fires on the second release, so Shift+letter typing never counts. Shift events are only observed.
public struct DoubleShift: Sendable {
    public static let window: Duration = .milliseconds(350)

    /// What the command does: undo the automatic layout edit of the last word (`takesBack`), convert the last word or switch the layout alone
    /// (`LayoutCommand`), or nothing.
    public enum Action: Sendable, Equatable { case none, undo, convert }

    private var shift = false
    private var pressed: ContinuousClock.Instant?
    private var released: ContinuousClock.Instant?

    public init() {}

    /// A modifier change. `others`: ⌃⌥⌘ held with it. Returns true when the second tap is released.
    @discardableResult
    public mutating func flags(shift now: Bool, others: KeyModifiers, at time: ContinuousClock.Instant) -> Bool {
        guard others.isDisjoint(with: .shortcut) else {
            interrupt()
            shift = now
            return false
        }
        guard now != shift else { return false }
        shift = now
        if now {
            // A second press counts only soon after a clean first tap.
            if let released, time - released > Self.window { interrupt() }
            pressed = time
            return false
        }
        guard let pressed, time - pressed <= Self.window else {
            interrupt()
            return false
        }
        self.pressed = nil
        if released == nil {
            released = time
            return false
        }
        released = nil
        return true
    }

    /// Another key pressed or a click: no double Shift across it.
    public mutating func interrupt() {
        pressed = nil
        released = nil
    }

    /// What it takes back of an automatic layout edit: the last word alone, and only while that word is still the last one. Nil: another word is the
    /// last one now, or the words cannot be told apart; the last word is converted instead.
    /// - original, corrected: what the edit erased and wrote, one word or more. after: what the app received from the word's boundary on.
    public static func takesBack(original: String, corrected: String, after: String) -> (original: String, corrected: String)? {
        let was = original.split(whereSeparator: \.isWhitespace), now = corrected.split(whereSeparator: \.isWhitespace)
        // The boundary itself and nothing more. A word joined or split elsewhere in the edit shifts the words: a switched one has as many characters.
        guard after.count == 1, was.count == now.count, let typed = was.last, let written = now.last, typed != written,
              typed.count == written.count else { return nil }
        return (String(typed), String(written))
    }

    /// JetBrains IDEs and Android Studio use double Shift for Search Everywhere.
    public static func action(undoArmed: Bool, bundle: String?) -> Action {
        let id = bundle?.lowercased() ?? ""
        if id.hasPrefix("com.jetbrains.") || id == "com.google.android.studio" { return .none }
        return undoArmed ? .undo : .convert
    }
}

/// The word a manual command converts: the one right before the caret, or the one before a single space,
/// together with that space (as in Punto). Never further back.
public struct LastWord: Sendable, Equatable {
    public let word: String
    /// "" or " ".
    public let trailing: String

    public init(word: String, trailing: String) {
        self.word = word
        self.trailing = trailing
    }

    public init?(left: String) {
        var line = Substring(FieldEdit.currentLine(in: left))
        var trailing = ""
        if line.last == " " {
            trailing = " "
            line = line.dropLast()
        }
        guard let last = line.last, !last.isWhitespace else { return nil }
        let start = line.lastIndex(where: \.isWhitespace).map { line.index(after: $0) } ?? line.startIndex
        let word = String(line[start...])
        // One keystroke edit erases at most a typed word.
        guard word.contains(where: \.isLetter), word.count + trailing.count <= TypedWord.limit else { return nil }
        self.init(word: word, trailing: trailing)
    }
}

/// К1 (third review): what a main-thread command was decided on. It is written only if the tap's state is the
/// same: no key delivered, no reset of the typed text (a click, focus), none of our own edits in between.
public struct TapStamp: Sendable, Equatable {
    public private(set) var fed = 0
    public private(set) var resets = 0
    public private(set) var edits = 0
    public init() {}
    public mutating func delivered() { fed &+= 1 }
    public mutating func reset() { resets &+= 1 }
    public mutating func edited() { edits &+= 1 }
    /// G9: the typed text is the same apart from keys typed since (no reset or click, no edit of ours): a comma
    /// decided on it can still be written at its place.
    public func sameText(as other: Self) -> Bool { resets == other.resets && edits == other.edits }
}

public enum LayoutCommand {
    /// Chromium reports the caret of an empty line at the break before it (`UndoField`): the word read left of it may stand on the line above, and
    /// Backspace would join the lines. Before a break, or where what follows was not read, the word counts only if it was typed there.
    /// - typed: the keys known since the last reset.
    public static func isAtCaret(left: String, right: String?, typed: String) -> Bool {
        if let right, right.first?.isNewline != true { return true }
        guard let last = LastWord(left: left) else { return true }
        return typed.hasSuffix(last.word + last.trailing)
    }

    /// The field already shows the last word as its keys gave it, but for a capital the app may have put itself. Nothing known of the keys (after a click): what it shows is
    /// the text.
    public static func shows(_ left: String, typed: String) -> Bool {
        LastWord(left: typed).map { left.lowercased().hasSuffix(($0.word + $0.trailing).lowercased()) } ?? true
    }

    /// К2: with a selection (UTF-16 length from the field), as in Punto: the selected text converted as a whole and
    /// typed over the selection, no Backspace, then the layout. A selection not read in full is left alone.
    public static func edit(left: String, selected: String?, selectionLength: Int,
                            convert: (String) -> (text: String, layout: String)?) -> KeystrokeEdit? {
        guard selectionLength > 0 else { return edit(left: left, convert: convert) }
        guard let selected, selected.utf16.count == selectionLength, let (text, layout) = convert(selected) else {
            return nil
        }
        return KeystrokeEdit(deleteCount: 0, text: text, layout: layout)
    }

    /// Decision 74: nothing selected and nothing to take back: the last word with the layout; where there is none, or none that reads in the other
    /// layout, the layout alone.
    /// - left: the text left of the caret, nil if it is not known. other: the layout to switch to without a word.
    public static func edit(left: String?, other: String?, convert: (String) -> (text: String, layout: String)?) -> KeystrokeEdit? {
        left.flatMap { edit(left: $0, convert: convert) } ?? other.flatMap { KeystrokeEdit(deleteCount: 0, text: "", layout: $0) }
    }

    /// Erase the last word (and the single space after it), type it converted (and the space), switch the
    /// layout. `convert` gives the word in the other layout and that layout's id.
    public static func edit(left: String, convert: (String) -> (text: String, layout: String)?) -> KeystrokeEdit? {
        guard let last = LastWord(left: left), let (text, layout) = convert(last.word) else { return nil }
        return KeystrokeEdit(deleteCount: last.word.count + last.trailing.count, text: text + last.trailing, layout: layout)
    }
}
