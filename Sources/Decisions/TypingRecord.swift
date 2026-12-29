import Foundation

/// Decision 62: for two days, with the owner's consent, his typing is recorded on his Mac to find out why corrections are missed: every key with its
/// time, what TypeTune erased and wrote, what was held and why nothing was corrected. A piece goes from one reset of the typed text to the next (Enter, a click, another app).
/// What must not be kept is decided for the whole piece at its end; such a piece keeps its times and the kinds of its keys, no letter.
public struct TypingRecord: Sendable, Equatable {
    public static let duration: TimeInterval = 48 * 3600
    /// The file is deleted this long after the end, whether it was used or not.
    public static let kept: TimeInterval = 14 * 24 * 3600
    static let limit = 8000

    public enum Event: Sendable, Equatable {
        case key(Character), erase, shortcut(UInt16, KeyModifiers = [])
        /// TypeTune's own edit.
        case edit(erased: Int, text: String)
        /// A key was held: for what, how it ended, how long, how many keys waited behind it.
        case hold(kind: String, end: String, ms: Int, waiting: Int)
        /// A decision by its code (`WhyLog`), and codes only. `ms`: how long a suggestion stood on the screen.
        case note(String, ms: Int? = nil)
    }

    public private(set) var start: Date
    public private(set) var events: [(ms: Int, event: Event)] = []
    private var hidden = false
    /// Why no suggestion was shown, the last time. Every letter asks for one (`OfferFromKey`): the same reason again is not told, and none of it counts against `limit`.
    private var refusal: String?
    private var counted = 0
    /// Something but a late decision is in it.
    private var begun = false

    public init(start: Date) { self.start = start }

    public static func == (a: Self, b: Self) -> Bool { a.start == b.start && a.events.map(\.ms) == b.events.map(\.ms) && a.events.map(\.event) == b.events.map(\.event) }

    public mutating func add(_ event: Event, at now: Date) {
        guard !hidden, counted < Self.limit else { return }
        if case .note(let code, let ms) = event, code.hasPrefix("continuation ") {
            let refused = ms == nil && code != "continuation done"
            if refused, code == refusal { return }
            refusal = refused ? code : nil
        } else { counted += 1 }
        if case .note = event {} else if !begun {
            // Decisions that came after the end of the piece before (`TypingRecorder`): this one counts from its first key, as if they were not there.
            begun = true
            if !events.isEmpty { (start, events) = (now, events.map { (0, $0.event) }) }
        }
        events.append((Int((now.timeIntervalSince(start) * 1000).rounded()), event))
    }

    /// A password window has the keys: nothing of this piece is written, not even its times, and what is in memory goes.
    public mutating func hide() {
        hidden = true
        events = []
    }

    /// Letters may stay: nothing of it was typed under Secure Input or in a field that looks secret, no secret is found in it, and it reads as talk. In a
    /// terminal or a code editor that is a Russian phrase of three words (`HistoryLineFilter`): a password typed at a prompt is a line too. So it is in Telegram Desktop, whose own
    /// passcode is typed where nothing says that it is secret.
    public static func keepsText(_ text: String, secure: Bool, code: Bool, app: String) -> Bool {
        guard !secure, SecretScrubber.scrub(text) == text else { return false }
        let words = text.split(whereSeparator: \.isWhitespace), russian = words.filter { $0.contains(where: TailRules.isCyrillic) }.count
        // «correct horse battery staple» reads as a phrase and is a password.
        if code || ScreenText.app(app) == .telegram { return HistoryLineFilter.isText(text) && russian * 2 >= words.count }
        return words.count > 1 || russian == 1 && !text.contains(where: \.isNumber)
    }

    /// Keys whose letters are not written even in a piece that keeps its text: the owner erased them, and the final text says nothing of what they were (a password typed at the
    /// wrong place). A slip of up to three Russian letters stays.
    private var erased: Set<Int> {
        var standing: [Standing] = [], runs: [[Standing]] = [], last = -1
        for (index, entry) in events.enumerated() {
            switch entry.event {
            case .key(let character): standing.append(Standing(character: character, keys: [index]))
            case .erase:
                guard let key = standing.popLast() else { continue }
                if last == index - 1, !runs.isEmpty { runs[runs.count - 1].append(key) } else { runs.append([key]) }
                last = index
            case .edit(let count, let text):
                let old = standing.suffix(count)
                standing.removeLast(old.count)
                standing += Standing.rewritten(Array(old), as: Array(text), whole: old.count == count)
            // It came from the main thread between two ⌫: they are still in a row.
            case .hold, .note: if last == index - 1 { last = index }
            case .shortcut: break
            }
        }
        var gone: Set<Int> = []
        for run in runs where run.count > 3 || !run.allSatisfy({ $0.keys.isEmpty || !$0.character.isASCII || $0.character == " " }) { gone.formUnion(run.flatMap(\.keys)) }
        return gone
    }

    /// A character of the line and the keys it came from: none where TypeTune wrote it itself.
    private struct Standing {
        let character: Character
        var keys: [Int] = []

        /// An edit types most of what it erased again: that keeps its keys, and what it changed (a slip, a word in the other layout) has the keys of what stood there, from the end.
        /// - whole: all it erased is known, from its first character.
        static func rewritten(_ old: [Standing], as text: [Character], whole: Bool) -> [Standing] {
            let head = whole ? zip(old, text).prefix { $0.character == $1 }.count : 0
            let tail = min(zip(old.reversed(), text.reversed()).prefix { $0.character == $1 }.count, old.count - head, text.count - head)
            let changed = text[head..<(text.count - tail)].map { Standing(character: $0) }
            var new = Array(old.prefix(head)) + changed + old.suffix(tail)
            for (index, key) in old[head..<(old.count - tail)].reversed().enumerated() where !new.isEmpty {
                // Nothing in its place: to the character before it.
                new[max(0, min(head, head + changed.count - 1), head + changed.count - 1 - index)].keys += key.keys
            }
            return new
        }
    }

    /// Shortcuts that tell why a line was forgotten: arrows, Tab, Esc, and ⌘C, ⌘V where they are held with ⌘ or ⌃. Any other may stand for a character: ⌥C and ⌥V do.
    private static func tells(_ code: UInt16, _ modifiers: KeyModifiers) -> Bool {
        [48, 53, 123, 124, 125, 126].contains(code) || [8, 9].contains(code) && !modifiers.isDisjoint(with: [.command, .control])
    }

    /// With ⌘ or ⌃ a key types nothing: its code and what was held say which shortcut ended the line, and no letter of the text.
    private static func held(_ modifiers: KeyModifiers) -> String {
        [(KeyModifiers.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")].filter { modifiers.contains($0.0) }.map(\.1).joined()
    }

    /// One line of the file.
    /// - secure: something of it was typed where it is secret: its shortcuts keep their codes to themselves.
    public func line(app: String, end: String, text: String, keepsText: Bool, secure: Bool = false) -> Data? {
        guard !hidden else { return nil }
        let gone = erased
        func bare(_ character: Character) -> String {
            character.isLetter ? "a" : character.isNumber ? "0" : character.isWhitespace ? " " : "."
        }
        let list: [[Any]] = events.enumerated().map { index, entry in
            let ms = entry.ms
            return switch entry.event {
            case .key(let character): [ms, "key", keepsText && !gone.contains(index) ? String(character) : bare(character)]
            case .erase: [ms, "erase"]
            case .shortcut(let code, let modifiers) where !secure && !modifiers.isDisjoint(with: [.command, .control]): [ms, "shortcut", Int(code), Self.held(modifiers)]
            case .shortcut(let code, let modifiers): Self.tells(code, modifiers) ? [ms, "shortcut", Int(code)] : [ms, "shortcut"]
            case .edit(let erased, let written): [ms, "edit", erased, keepsText && text.contains(written) ? written : written.map(bare).joined()]
            case .hold(let kind, let end, let ms1, let waiting): [ms, "hold", kind, end, ms1, waiting]
            case .note(let code, let shown): shown.map { [ms, "note", code, $0] } ?? [ms, "note", code]
            }
        }
        var object: [String: Any] = ["at": ISO8601DateFormatter().string(from: start), "app": app, "end": end, "ev": list]
        if keepsText { object["text"] = text }
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        data.append(10)
        return data
    }
}
