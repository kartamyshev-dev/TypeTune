import Foundation

/// Where a line was typed. Terminals (Herdr included) and code editors keep only phrase lines (`HistoryLineFilter`).
/// The app maps a bundle id to a field with `HostFieldPolicy.isTerminal` and `isCodeHost`.
public enum HistoryField: String, Codable, Sendable { case text, terminal, code }

/// One line of typing history: scrubbed text, when, in which app and field.
public struct HistoryEntry: Codable, Sendable, Equatable {
    public let text: String
    public let date: Date
    /// Bundle id of the app.
    public let app: String
    public let field: HistoryField

    public init(text: String, date: Date, app: String, field: HistoryField) {
        self.text = text
        self.date = date
        self.app = app
        self.field = field
    }
}

/// T5.1: typing history (decision 52), in memory. `SealedHistoryFile` keeps it on disk. Every line goes through
/// `record`: terminals and code editors keep phrases only, secrets are hidden or the line is refused, a line shorter
/// than 20 characters (masks not counted) is dropped. The newest 20 000 entries are kept. Never logged.
public struct TypingHistory: Sendable, Equatable {
    public static let capacity = 20_000
    public static let minimumLength = 20
    /// A longer line keeps its end: what was typed last.
    public static let maximumLength = 2_000

    public enum Outcome: Sendable, Equatable {
        case recorded
        case tooShort
        /// `SecretScrubber` refused the line.
        case refused
        /// A line of a terminal, a code editor or Telegram Desktop with no phrase in it.
        case command
        /// The same text as the last entry of the same app.
        case repeated
    }

    /// Oldest first.
    public private(set) var entries: [HistoryEntry]

    /// Entries read from disk, oldest first; beyond `capacity` the oldest are dropped.
    public init(entries: [HistoryEntry] = []) {
        self.entries = Array(entries.suffix(Self.capacity))
    }

    @discardableResult
    public mutating func record(_ text: String, app: String, field: HistoryField, at date: Date) -> Outcome {
        var line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.count >= Self.minimumLength else { return .tooShort }
        // Telegram Desktop has a passcode, and nothing says that its field is secret (`TypingRecord.keepsText`).
        if field != .text || ScreenText.app(app) == .telegram {
            line = HistoryLineFilter.textLines(line).joined(separator: "\n")
            guard !line.isEmpty else { return .command }
        }
        guard let scrubbed = SecretScrubber.scrub(line) else { return .refused }
        line = String(scrubbed.suffix(Self.maximumLength)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.replacingOccurrences(of: SecretScrubber.mask, with: "").count >= Self.minimumLength else {
            return .tooShort
        }
        if entries.last(where: { $0.app == app })?.text == line { return .repeated }
        entries.append(HistoryEntry(text: line, date: date, app: app, field: field))
        if entries.count > Self.capacity { entries.removeFirst(entries.count - Self.capacity) }
        return .recorded
    }

    /// Newest first, only `app` when given: candidates for examples in completions (T8.3).
    public func recent(_ limit: Int, app: String? = nil) -> [HistoryEntry] {
        guard limit > 0 else { return [] }
        return Array(entries.reversed().lazy.filter { app == nil || $0.app == app }.prefix(limit))
    }

    /// For each word of two letters and more, lowercased, the number of distinct days it was typed on in `calendar`
    /// (its time zone decides where a day ends): the personal dictionary takes words seen 3 times and more on
    /// different days (T5.2). Masks and numbers are not words.
    public func wordDays(calendar: Calendar) -> [String: Int] {
        var days: [String: Set<Date>] = [:]
        for entry in entries {
            let day = calendar.startOfDay(for: entry.date)
            for piece in entry.text.split(whereSeparator: { !$0.isLetter && $0 != "-" }) {
                let word = piece.trimmingCharacters(in: CharacterSet(charactersIn: "-")).lowercased()
                if word.count >= 2 { days[word, default: []].insert(day) }
            }
        }
        return days.mapValues(\.count)
    }
}
