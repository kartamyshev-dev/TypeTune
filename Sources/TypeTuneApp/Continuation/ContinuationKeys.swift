// Key machine for continuations (T8.2, logic only). It looks at one key at a time and answers: does the
// key go to the app, and what text must be inserted. It never taps, posts or writes anything itself.
// Acceptance semantics follow the KeyType/Cotabby ideas in docs/upstream-ideas-session16.md; the code is TypeTune's own.
import Foundation

struct ContinuationModifiers: OptionSet, Equatable, CustomStringConvertible {
    let rawValue: Int
    static let shift = ContinuationModifiers(rawValue: 1)
    static let control = ContinuationModifiers(rawValue: 2)
    static let option = ContinuationModifiers(rawValue: 4)
    static let command = ContinuationModifiers(rawValue: 8)
    /// Set by the hardware on arrow keys; carries no meaning for the shortcut.
    static let function = ContinuationModifiers(rawValue: 16)
    var description: String { "[\(rawValue)]" }
}

struct ContinuationKeyEvent: Equatable {
    var keyCode: Int
    /// Characters the key produces (empty for keys that print nothing).
    var characters: String
    var flags: ContinuationModifiers
    var isRepeat: Bool
}

enum ContinuationHost: Equatable {
    case regular
    /// Terminals and code editors: Esc belongs to the app.
    case terminalOrCode
}

enum ContinuationDisposition: Equatable {
    /// The key reaches the app untouched.
    case pass
    /// The key is swallowed.
    case consume
}

struct ContinuationOutcome: Equatable {
    var disposition: ContinuationDisposition
    var visible: Bool
    var remaining: String
}

struct ContinuationKeyMachine {
    static let escape = 53

    private(set) var remaining = ""
    private(set) var visible = false
    private(set) var host = ContinuationHost.regular

    mutating func present(text: String, host: ContinuationHost, yielding: Bool = false) {
        self.host = host
        remaining = yielding ? "" : text
        visible = !yielding && !text.isEmpty
    }

    /// A click, another field, the app's own suggestion, a write that failed: ours goes away.
    mutating func reset() {
        remaining = ""
        visible = false
    }

    /// Decision 63: what a tap of the right ⌘ (the next word) or of the right ⌥ (`all`) puts into the field; nil: nothing is on the screen.
    /// No key that types or moves the caret does it: Tab, → and Return are always the app's.
    mutating func take(all: Bool) -> String? {
        guard visible else { return nil }
        var piece = all ? remaining : Self.firstWord(of: remaining)
        remaining = String(remaining.dropFirst(piece.count))
        // A rest of blanks is not worth a second tap: it goes with this one.
        if remaining.allSatisfy(\.isWhitespace) {
            piece += remaining
            remaining = ""
        }
        visible = !remaining.isEmpty
        return piece
    }

    mutating func handle(_ event: ContinuationKeyEvent) -> ContinuationOutcome {
        guard visible else { return outcome(.pass) }
        let flags = event.flags.subtracting(.function)
        if event.keyCode == Self.escape, host == .regular, flags.isEmpty, !event.isRepeat {
            reset()
            return outcome(.consume)
        }
        // A typed letter reaches the app either way; it only decides whether the suggestion stays.
        guard flags.isSubset(of: [.shift, .option]), let rest = Self.dropping(event.characters, from: remaining) else {
            reset()
            return outcome(.pass)
        }
        remaining = rest
        visible = !rest.isEmpty
        return outcome(.pass)
    }

    private func outcome(_ disposition: ContinuationDisposition) -> ContinuationOutcome {
        ContinuationOutcome(disposition: disposition, visible: visible, remaining: remaining)
    }

    /// Leading blanks plus the following run of non-blank characters.
    static func firstWord(of text: String) -> String {
        var index = text.startIndex
        while index < text.endIndex, text[index].isWhitespace { index = text.index(after: index) }
        while index < text.endIndex, !text[index].isWhitespace { index = text.index(after: index) }
        return String(text[..<index])
    }

    /// `text` without its first `typed` characters, if `typed` is exactly that prefix (scalar for scalar) and
    /// ends on a character boundary. nil otherwise.
    static func dropping(_ typed: String, from text: String) -> String? {
        guard !typed.isEmpty, text.unicodeScalars.starts(with: typed.unicodeScalars) else { return nil }
        var scalars = 0
        for character in text {
            if scalars == typed.unicodeScalars.count { break }
            scalars += character.unicodeScalars.count
        }
        guard scalars == typed.unicodeScalars.count else { return nil }
        return String(String.UnicodeScalarView(text.unicodeScalars.dropFirst(scalars)))
    }
}
