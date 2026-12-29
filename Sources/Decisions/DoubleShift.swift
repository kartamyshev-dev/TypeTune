/// Double Shift (decision 48): two taps of either Shift with no other key or click between them, the second
/// pressed at most `window` after the first was released. Each tap is a press and a release within `window`.
/// It fires on the second release, so Shift+letter typing never counts. Shift events are only observed.
public struct DoubleShift: Sendable {
    public static let window: Duration = .milliseconds(350)

    /// What the command does: undo the automatic layout edit, convert the last word, or nothing.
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

    /// Erase the last word (and the single space after it), type it converted (and the space), switch the
    /// layout. `convert` gives the word in the other layout and that layout's id.
    public static func edit(left: String, convert: (String) -> (text: String, layout: String)?) -> KeystrokeEdit? {
        guard let last = LastWord(left: left), let (text, layout) = convert(last.word) else { return nil }
        return KeystrokeEdit(deleteCount: last.word.count + last.trailing.count, text: text + last.trailing, layout: layout)
    }
}
