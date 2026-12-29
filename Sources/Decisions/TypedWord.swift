/// Modifier state carried by one key event. Platform flags are mapped by the caller.
public struct KeyModifiers: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let shift = Self(rawValue: 1)
    public static let control = Self(rawValue: 2)
    public static let option = Self(rawValue: 4)
    public static let command = Self(rawValue: 8)
    /// Set by macOS on arrows and function keys; it is not a shortcut by itself.
    public static let function = Self(rawValue: 16)
    public static let capsLock = Self(rawValue: 32)
    public static let shortcut: Self = [.control, .option, .command]
}

/// The word typed since the last boundary, collected from key events delivered to the app.
/// It is never logged and never read from the field. The caller feeds an event once,
/// when the app receives it: a held key counts when its replay passes the tap.
public struct TypedWord: Sendable {
    public struct Key: Sendable, Equatable {
        public let character: Character
        public let code: UInt16
        public let shift: Bool
    }

    public enum Reset: String, Sendable {
        case emptyBackspace, navigation, line, shortcut, length, click, focus, tap, secure
        /// The input source changed, not by us (Caps Lock, Globe, the menu): keys may have been read with the old table.
        case source
    }

    public enum Outcome: Sendable, Equatable {
        case typed, erased, boundary, reset(Reset)
        /// Decision 61: a shortcut that writes nothing and moves nothing (`keepsText`): the typed text stays known.
        case kept
    }

    public static let limit = 64
    /// Decision 61: a whole message. At 256 a longer line lost its beginning, and with it its capital and the end of its phrase. What one edit
    /// may erase is another number (`KeystrokeEdit.phraseLimit`).
    public static let historyLimit = 4000
    public private(set) var keys: [Key] = []
    /// False after a reset: the text left of the first key is unknown.
    public private(set) var startsAfterBoundary = false
    /// Decision 54: the typed history begins where a line begins (after Enter, no reset since): the first token of it is a
    /// whole word, not the end of one. False after any other reset (a Backspace on an empty word, Tab, a click, a window).
    public private(set) var originKnown = false
    /// `dropped` when the origin became known: the history lost nothing from its front since (`originIntact`).
    private var originDropped = 0
    /// The history begins at a known line start and has lost nothing from its front since. `dropped` counts for the life of the
    /// buffer, over every app and field, so it is compared with its value at the origin, not with zero.
    public var originIntact: Bool { originKnown && dropped == originDropped }
    /// A late reset (another window found by polling, not by a key or click) came in the middle of a word: its keys
    /// before the reset may have gone to the other field, so the word typed on after it is never decided. Its
    /// boundary ends this.
    public private(set) var partial = false
    /// Text typed since the last reset before the current word, boundaries included. Our own
    /// edits replace its end. Context for fields whose text cannot be read; never logged.
    public private(set) var history = ""
    public var text: String { String(keys.map(\.character)) }

    public init() {}

    // ANSI positions that are letters in the Russian PC or US layout: б, ю, ж, э, х, ъ, ё share
    // keys with signs. A sign on such a key belongs to the word.
    private static let letterKeys: Set<UInt16> = [
        0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 11, 12, 13, 14, 15, 16, 17, 30, 31, 32, 33, 34, 35,
        37, 38, 39, 40, 41, 43, 45, 46, 47, 50
    ]
    private static let navigation: Set<UInt16> = [53, 115, 116, 117, 119, 121, 123, 124, 125, 126]
    private static let line: Set<UInt16> = [36, 48, 76]
    private static let space: UInt16 = 49
    private static let backspace: UInt16 = 51

    /// Decision 61: ⌘C and the screenshot of the screen (⌘⇧3, with ⌃ too) change neither the text nor the caret. Before, each of them made the line
    /// forgotten, and the rest of the message was sent without commas. Any other shortcut may write, erase, move or lead away: ⌘V, ⌘Z, ⌘A,
    /// ⌘Tab, ⌃A, ⌥←. After ⌘⇧4 and ⌘⇧5 a space chooses a window: a key the field never gets.
    static func keepsText(code: UInt16, modifiers: KeyModifiers) -> Bool {
        guard modifiers.contains(.command), !modifiers.contains(.option) else { return false }
        if modifiers.contains(.shift), code == 20 { return true }
        return code == 8 && modifiers.isDisjoint(with: [.control, .shift])
    }

    /// The classification of one keyDown before it is applied. Does not change the buffer.
    public static func kind(code: UInt16, character: Character?, modifiers: KeyModifiers) -> Outcome {
        if !modifiers.isDisjoint(with: .shortcut) { return keepsText(code: code, modifiers: modifiers) ? .kept : .reset(.shortcut) }
        if code == backspace { return .erased }
        if navigation.contains(code) { return .reset(.navigation) }
        if line.contains(code) { return .reset(.line) }
        if code == space { return .boundary }
        guard let character, let scalar = character.unicodeScalars.first,
              !character.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }),
              !(0xF700...0xF8FF).contains(scalar.value) else { return .reset(.navigation) }
        if character.isWhitespace { return .boundary }
        if character.isLetter || character.isNumber || letterKeys.contains(code) { return .typed }
        return .boundary
    }

    @discardableResult
    public mutating func keyDown(code: UInt16, character: Character?, modifiers: KeyModifiers) -> Outcome {
        switch Self.kind(code: code, character: character, modifiers: modifiers) {
        case .typed:
            guard keys.count < Self.limit, let character else {
                reset(.length)
                return .reset(.length)
            }
            if let last = keys.last, !last.character.isLetter, !last.character.isNumber, !Self.letterKeys.contains(last.code) {
                // The sign ended the word before: this key begins the next one.
                remember(text)
                if partial { cut = true }
                keys = []
                startsAfterBoundary = true
                partial = false
            }
            keys.append(Key(character: character, code: code, shift: modifiers.contains(.shift)))
            return .typed
        case .erased:
            if keys.isEmpty, !reopenLastWord() {
                reset(.emptyBackspace)
                return .reset(.emptyBackspace)
            }
            if !reopened { keys.removeLast() }
            reopened = false
            return .erased
        case .boundary:
            // Build 34: a sign right after a word stays with it until the space (or a letter), so its layout is decided too.
            if !keys.isEmpty, keys.count < Self.limit, let character, !character.isWhitespace {
                keys.append(Key(character: character, code: code, shift: modifiers.contains(.shift)))
                return .typed
            }
            remember(text + String(character ?? " "))
            if partial { cut = true }
            keys = []
            startsAfterBoundary = true
            partial = false
            return .boundary
        case .kept:
            return .kept
        case .reset(let reason):
            reset(reason)
            // Enter alone (`.line`), not ⌘↩, ⌃↩, ⌥↩ (`.shortcut`: another effect, the line stays).
            if reason == .line, code == 36 || code == 76 { originKnown = true; originDropped = dropped }
            return .reset(reason)
        }
    }

    /// The first word of the history began before a late reset (`partial`): it is not decided when a Backspace reopens it either.
    private var cut = false
    private var reopened = false
    /// Words reopened by a Backspace: the line is being reworded, so what was decided about its gaps is asked again (`CommaLedger`).
    public private(set) var reopens = 0
    /// The code of a key whose character came back from the history: no physical key (nothing reads it as one).
    static let noCode: UInt16 = .max

    /// Build 34: a Backspace on an empty word erases the boundary at the end of the history, and the word before it is the
    /// current one again. Before, it cleared everything known about the line, so one correction by hand switched off
    /// commas, typos and layout for the rest of the message wherever the text cannot be read. False: nothing typed is known.
    private mutating func reopenLastWord() -> Bool {
        guard !history.isEmpty else { return false }
        history.removeLast()
        let word = history.reversed().prefix { !$0.isWhitespace }.reversed()
        guard word.count < Self.limit else { return false }
        history = String(history.dropLast(word.count))
        keys = word.map { Key(character: $0, code: Self.noCode, shift: $0.isUppercase) }
        partial = cut && history.isEmpty
        startsAfterBoundary = !history.isEmpty || originIntact
        reopened = true
        reopens &+= 1
        return true
    }

    /// Hands the finished word to a decision and starts the next one after this boundary.
    public mutating func take() -> (text: String, keys: [Key], startsAfterBoundary: Bool, history: String) {
        defer {
            remember(text)
            if partial { cut = true }
            keys = []
            startsAfterBoundary = true
            partial = false
        }
        return (text, keys, startsAfterBoundary, history)
    }

    /// T3.1: the word keeps its keys, now read in the other layout (our early edit rewrote them). False, nothing changed,
    /// if `text` is not one character per key.
    public mutating func retype(as text: String) -> Bool {
        let characters = Array(text)
        guard characters.count == keys.count else { return false }
        keys = zip(keys, characters).map { Key(character: $1, code: $0.code, shift: $0.shift) }
        return true
    }

    /// T3.2: the last `count` characters of everything typed since the reset, the current word included: what an edit
    /// of that length erases. Nil if the history does not reach back that far.
    public func ending(_ count: Int) -> String? {
        let typed = history + self.text
        guard count >= 0, typed.count >= count else { return nil }
        return String(typed.suffix(count))
    }

    /// T3.2: an edit that erases `count` characters, the word of `wordLength` among them, may be applied only if the typed
    /// text holds all of them: its undo (double Shift) restores exactly that text. A pair edit with no first word in the
    /// history is refused, not written without an undo (review fix 28).
    public func erasable(_ count: Int, wordLength: Int) -> Bool { count <= wordLength || ending(count) != nil }

    /// Our edit erased `count` characters at the end of the typed text and wrote `text`.
    public mutating func replaceEnd(_ count: Int, with text: String) {
        guard keys.isEmpty, history.count >= count else { return reset(.length) }
        history = String(history.dropLast(count))
        remember(text)
    }

    /// Our command erased `count` characters at the end of everything typed since the reset, the current
    /// word included, and wrote `text`. The written text joins the history.
    public mutating func replaceTyped(_ count: Int, with text: String) {
        let typed = history + self.text
        guard typed.count >= count else { return reset(.length) }
        keys = []
        history = String(typed.dropLast(count))
        remember(text)
    }

    /// The word that stands before the caret: the one being typed, or the end of a suggestion just taken. Empty after a space.
    public var last: Substring {
        guard keys.isEmpty else { return text[...] }
        return history[(history.lastIndex(where: \.isWhitespace).map(history.index(after:)) ?? history.startIndex)...]
    }

    /// Decision 63: the owner took a suggestion: its text stands after what he typed, as if he had typed it. Before, it made the whole line forgotten, and the rest of the
    /// message was not corrected where the text cannot be read.
    public mutating func accepted(_ text: String) {
        if partial { cut = true }
        let typed = self.text + text
        keys = []
        partial = false
        startsAfterBoundary = text.last?.isWhitespace == true
        remember(typed)
    }

    /// Characters dropped from the front of `history` at its limit: a place in the typed text keeps its position.
    public private(set) var dropped = 0

    /// Our comma (G9) at `index` of `history + text`, inside the history: the current word keeps its keys for the
    /// layout decision at the next boundary.
    public mutating func insert(_ text: String, at index: Int) -> Bool {
        insert(text, at: [index])
    }

    /// Our commas of one edit at `indices` of `history + text` as they were before it, all inside the history. False,
    /// and nothing inserted, if any index is outside it.
    public mutating func insert(_ text: String, at indices: [Int]) -> Bool {
        guard !indices.isEmpty, indices.allSatisfy({ $0 > 0 && $0 <= history.count }) else { return false }
        // Trimmed once, after all: trimming between them would move the places still to fill (review T1.2 №7).
        var characters = Array(history)
        for index in Set(indices).sorted().reversed() { characters.insert(contentsOf: text, at: index) }
        history = String(characters)
        trim()
        return true
    }

    /// T6.2: our typo fix replaced `count` characters at `index` of `history + text` with `text`, all inside the history: the
    /// current word keeps its keys for the layout decision at the next boundary. False, and nothing changed, otherwise.
    public mutating func replace(at index: Int, count: Int, with text: String) -> Bool {
        guard index >= 0, count >= 0, index + count <= history.count else { return false }
        var characters = Array(history)
        characters.replaceSubrange(index..<(index + count), with: Array(text))
        history = String(characters)
        trim()
        return true
    }

    /// - late: reported after the fact (`partial`); a key, a click or an app activation is not.
    public mutating func reset(_ reason: Reset, late: Bool = false) {
        partial = late && !keys.isEmpty
        cut = false
        keys = []
        startsAfterBoundary = false
        originKnown = false
        history = ""
    }

    /// The line begins here (`LineStarts`): the next key starts its first word.
    public mutating func beginLine() {
        guard keys.isEmpty, history.isEmpty, !partial else { return }
        originKnown = true
        originDropped = dropped
    }

    /// The field has shown that the line begins with what was typed since the reset (`LineOpening`).
    public mutating func lineProved() { (originKnown, originDropped) = (true, dropped) }

    private mutating func remember(_ text: String) {
        history += text
        trim()
    }

    private mutating func trim() {
        guard history.count > Self.historyLimit else { return }
        dropped += history.count - Self.historyLimit
        history = String(history.suffix(Self.historyLimit))
    }
}

/// The address of the page a field stands on. In a web app the window and the element stay the same when the owner opens another chat, and only the
/// address tells: another address is another field. One that was not read (a timeout) is not known, and nothing is forgotten for it.
public enum PageAddress {
    /// The address of a field at this look: as read now, else as read last in that very field, so that the next one read is compared with it.
    public static func known(read: String?, before: String?) -> String? { read ?? before }

    public static func isAnother(_ address: String?, _ other: String?) -> Bool { address != nil && other != nil && address != other }
}

/// Where the keys go: the front application's focused window and element. Where the text cannot be read (terminals,
/// decision 47) the typed history stands for the text, so another window or element of the same application must end
/// it, even with no key or click (a window opened by a script). Another application is reported by its
/// activation. A part that could not be read never counts as a change.
public struct FocusTarget<Element> {
    public let pid: Int32
    public let window: Element?
    public let element: Element?

    public init(pid: Int32, window: Element?, element: Element?) {
        self.pid = pid
        self.window = window
        self.element = element
    }

    /// The window is not the previous one (an element of the same window is not a window).
    public func windowMoved(from other: Self, same: (Element, Element) -> Bool) -> Bool {
        guard pid == other.pid, let window, let previous = other.window else { return false }
        return !same(window, previous)
    }

    public func moved(from other: Self, same: (Element, Element) -> Bool) -> Bool {
        guard pid == other.pid else { return false }
        if let window, let previous = other.window, !same(window, previous) { return true }
        if let element, let previous = other.element, !same(element, previous) { return true }
        return false
    }
}

/// The last known `FocusTarget`, kept across a moment when a part cannot be read: a window closing before the next one
/// opens, an AX timeout (synthetic run 2026-12-16-1703: the next Terminal window was not counted as another).
public struct FocusWatch<Element> {
    public private(set) var last: FocusTarget<Element>?
    private var switches: UInt32?
    /// The last `moved` was another window, not only another element.
    public private(set) var windowMoved = false

    public init() {}

    /// A readable field's own identity: kept, its changes are found by the field check.
    public mutating func record(_ target: FocusTarget<Element>) { last = target }

    /// Where the keys go now, where the text cannot be read. True if that is another window or element of the same app
    /// and the typed history must end there.
    /// - switches: the tap's count of its own resets by a click, a shortcut or an app activation. One since the last look
    ///   ended the history already, at the right moment (review T1.2 №8): no second, late reset.
    public mutating func moved(to target: FocusTarget<Element>, same: (Element, Element) -> Bool,
                               switches: UInt32? = nil) -> Bool {
        let reset = switches != nil && self.switches != nil && switches != self.switches
        self.switches = switches
        windowMoved = false
        guard let previous = last, previous.pid == target.pid else {
            last = target
            return false
        }
        if target.moved(from: previous, same: same) {
            windowMoved = target.windowMoved(from: previous, same: same)
            last = target
            return !reset
        }
        last = FocusTarget(pid: target.pid, window: target.window ?? previous.window,
                           element: target.element ?? previous.element)
        return false
    }

    /// The field of a comma place where the text cannot be read (`CommaLedger`): the app, and its window and element
    /// while they are the ones watched. A refusal by ⌥Z in one Terminal window is not a refusal in the next.
    public func place(pid: Int32, hash: (Element) -> Int) -> String {
        guard let last, last.pid == pid else { return "\(pid)|keys" }
        return "\(pid)|keys|\(last.window.map(hash) ?? 0)|\(last.element.map(hash) ?? 0)"
    }
}
