/// Where the text cannot be read, does the line typed now begin at its first key? After Enter it does; in an app where nothing was typed
/// since its last Enter it does too: the owner comes to an empty prompt. Not where a line was left unfinished (another window, a click, an
/// arrow, a paste): the caret may stand in the middle of it, and its first word is left alone. Per app, in memory only.
public struct LineStarts: Sendable {
    private var unfinished: Set<String> = []
    /// Apps where a line was ever left for another window: which of their windows it stands in is not known.
    private var left: Set<String> = []
    /// Apps where a half-typed line was ever left with a shortcut or a click, for another tab or pane: any shortcut or click may lead back to it.
    /// No Enter takes this off: it sends the line of the pane it is pressed in, and which pane that is is not known.
    private var parted: Set<String> = []
    /// Apps where a half-typed line was left by a key that stays in it (`stays`): it still stands there, though it is not known any more. Until the Enter that sends it.
    private var edited: Set<String> = []

    public init() {}

    /// The typed text ended.
    /// - app: the app it was typed into; typed: there was any.
    /// - code, modifiers: the key that ended it, if a key did.
    /// - terminal: a click there does not move the caret; anywhere else it may put it into a text.
    public mutating func ended(app: String?, typed: Bool, reason: TypedWord.Reset, code: UInt16? = nil, modifiers: KeyModifiers = [], terminal: Bool = false) {
        guard let app else { return }
        // A click may choose another pane, and so may keys that passed unseen.
        if [.click, .focus, .tap].contains(reason), edited.contains(app) || reason == .click && typed { parted.insert(app) }
        switch reason {
        // Tab too ends a piece of typing (`TypedWord`): a shell completes the word there, a form goes on in another field.
        case .line: if code == 36 || code == 76 { unfinished.remove(app); edited.remove(app) } else { unfinished.insert(app) }
        // It may also lead back to a line left half typed. Mostly it leads to an empty prompt, so that is assumed only where the field itself is asked then (`LineOpening`): in Herdr.
        case .click: if typed || !terminal || app == "dev.herdr.app" && parted.contains(app) { unfinished.insert(app) }
        // Something was erased that is not known.
        case .emptyBackspace, .length: unfinished.insert(app)
        // Esc writes nothing; an arrow moves into a text or brings an old one.
        case .navigation: if typed || code != 53 { unfinished.insert(app) }
        // With nothing typed only a key that puts a text in counts: ⌘V, ⌘Z, ⌃V, ⌃Y, and ⌃R, ⌃P, ⌃N, which bring an old line. Decision 61: before, any other
        // shortcut did too, so that a tab or a pane switched by keys left the next message without its capital until an Enter (Herdr,
        // live 2026-12-28).
        // Outside terminals ⌘A and the arrows too may stand in a draft.
        case .shortcut:
            let key = code ?? 9
            // ⌘Tab leads to another app; ⌃Tab is the next tab.
            let stays = Self.stays(key, modifiers), away = key == 48 && !modifiers.contains(.control)
            // ⌥⌫ and ⌥← with nothing typed: a text that is not known stands before the caret, as for `emptyBackspace`.
            if typed || stays || parted.contains(app) && !away || [9, 6, 16, 15, 35, 45].contains(key) || !terminal && [0, 115, 119, 123, 124, 125, 126].contains(key) { unfinished.insert(app) }
            // ⌘V and ⌘Z stay in the line too: none of them leaves it for another pane.
            if typed || edited.contains(app), !away, ![9, 6].contains(key) {
                if stays { edited.insert(app) } else { parted.insert(app) }
            }
        // Keys may have passed unseen.
        case .tap: unfinished.insert(app)
        case .focus:
            if typed {
                unfinished.insert(app)
                left.insert(app)
            }
        case .secure, .source: if typed { unfinished.insert(app) }
        }
    }

    /// ⌫ and ⌦ with any modifier erase in the line; ⌥← and ⌥→ go by words in it (text fields, Terminal, Herdr). An arrow with ⌘ or ⌃ may lead to another tab or pane.
    private static func stays(_ key: UInt16, _ modifiers: KeyModifiers) -> Bool {
        [51, 117].contains(key) || [123, 124].contains(key) && modifiers.isDisjoint(with: [.command, .control])
    }

    /// - window: another window of an app, noticed after the fact.
    public func begins(in app: String?, window: Bool = false) -> Bool {
        app.map { !unfinished.contains($0) && !(window && left.contains($0)) } ?? false
    }
}

/// A line typed where its beginning is not known. What has stood typed since its first key, until the agent's own field tells (`AgentField`) whether that is all of it.
///
/// The field answers a moment late (0.25 s from a server), so it is compared with everything that has stood there, not with what is typed by then. Two pictures are needed: one alone may be
/// an old draft of the same letters («не » before «не надо») that the new ones have not reached yet, and an empty one does not say that the keys go into it. Typed words that are seen
/// growing there by `growth`, with nothing before them, begin the line.
public struct LineOpening: Sendable {
    /// Letters between the two: that draft and the first letters of the new words may still read as their beginning («не н»).
    static let growth = 3
    /// Pictures of the typed text that are kept: the answer comes within them or not at all.
    static let limit = 60
    public let run: Int
    private let dropped: Int
    private var stood: [String] = []
    /// The least of it that the field has shown.
    private var shown: String?

    /// - run: the count of resets it is typed in; dropped: `TypedWord.dropped` at its first key.
    public init(run: Int, dropped: Int) { (self.run, self.dropped) = (run, dropped) }

    public mutating func stands(_ typed: String) {
        // Erased or forgotten: what comes next is another beginning.
        if typed.isEmpty { (stood, shown) = ([], nil) } else if stood.last != typed, stood.count < Self.limit { stood.append(typed) }
    }

    /// The field shows that the line begins with the first key of this run.
    /// - run: the line the field was looked at for: the answer about the one before may be of another pane.
    public mutating func isProved(by field: AgentField, run: Int, dropped: Int) -> Bool {
        guard run == self.run, dropped == self.dropped, !stood.isEmpty, let now = field.isEmpty ? "" : stood.first(where: field.isWhole) else { return false }
        guard let least = shown, least.count <= now.count else {
            shown = now
            return false
        }
        return now.count >= least.count + Self.growth
    }
}
