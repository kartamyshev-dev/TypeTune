/// On trial (`offerFromKey.v1`): the key itself asks for a suggestion where the text comes from the keys (Herdr, Telegram, terminals). Before, the poll noticed a letter within 180 ms and a
/// pause of 120 ms began then: at the owner's pace (159 ms a letter) hardly a question was ever answered. The pause of 20 ms is Cotabby's (`SuggestionConfiguration`, the idea only).
/// Here is when a question begins, lives on and ends; the asking is `ContinuationController`'s.
public struct OfferFromKey: Sendable {
    /// What the tap tells once a key has come through.
    public struct Typed: Sendable, Equatable {
        public let tail: TypedTail
        /// Key downs of the user's that had come through by then, or were taken for ours.
        public let keys: Int

        public init(_ tail: TypedTail = TypedTail(), keys: Int = 0) { (self.tail, self.keys) = (tail, keys) }
    }

    public enum Answer: Sendable, Equatable {
        /// What is left of it after the letters typed meanwhile.
        case show(String)
        /// The text went another way: asked about as it is now.
        case again
        case nothing
    }

    public static let pause = 20
    /// Fewer letters than this are typed sooner than read.
    public static let shortest = 3

    private var last: Typed?
    /// The question the model works on.
    private var asked: Typed?
    private var answered: TypedTail?
    /// Letters came before the poll looked at the line.
    private var owed = false
    /// The line the poll looked at last (`TypedTail.run`), if it had letters: a new line may stand in another pane, and the look at its first letters is the one that forgets the
    /// conversation of the pane before.
    private var line: Int?
    /// A suggestion was wrong in the word being typed: the next one waits for a pause (`CompletionUserSettings.pause`). By a calculation on ten phrases a card came back within
    /// 0.3 s of the last 5 times in 100 words, not 19; first words right 34, not 40.
    public private(set) var hasMissed = false

    public init() {}

    /// A key went down. True: the question is taken back. Only a letter may go on with what will be offered; a space and a sign are held for a correction, which has the model first.
    public mutating func pressed(letter: Bool) -> Bool {
        if !letter { stop() }
        return !letter
    }

    /// A key came through, or a correction of ours was written (`edited`). True: ask, after the pause.
    /// - recent: the poll looked a moment ago, and the field is the owner's.
    public mutating func typed(_ now: Typed, recent: Bool, edited: Bool = false) -> Bool {
        let seen = recent && line == now.tail.run
        let grew = last.map { now.tail.grew(from: $0.tail) } ?? false
        last = now
        if !grew || now.tail.text.last?.isLetter != true { hasMissed = false }
        guard edited || grew else { return false }
        if let asked, !edited, Self.letters(asked, now) != nil { return false }
        asked = nil
        owed = !seen
        return seen
    }

    /// The poll has looked at the line. True: ask.
    public mutating func looked(_ now: TypedTail) -> Bool {
        line = now.text.isEmpty ? nil : now.run
        defer { owed = false }
        return owed && line != nil
    }

    /// The pause is over. False: this text was asked about already.
    public mutating func asks(_ now: Typed) -> Bool {
        guard now.tail != answered else { return false }
        asked = now
        return true
    }

    /// - now: the line as it is; nil while a key is on its way.
    public mutating func answer(_ offer: String?, now: Typed?) -> Answer {
        guard let asked else { return .nothing }
        self.asked = nil
        answered = asked.tail
        guard let now, let letters = Self.letters(asked, now) else { return .nothing }
        if letters.isEmpty { return offer.map(Answer.show) ?? .nothing }
        guard let offer, offer.unicodeScalars.starts(with: letters.unicodeScalars), offer.count - letters.count >= Self.shortest else { return .again }
        return .show(String(offer.dropFirst(letters.count)))
    }

    /// What was answered goes too: a letter erased and typed again is worth the same suggestion.
    public mutating func stop() { (asked, answered, owed) = (nil, nil, false) }

    /// The one on the screen ended with another letter.
    public mutating func missed() { hasMissed = true }

    /// The question ended without an answer of the model's.
    public mutating func over() { asked = nil }

    /// The line without a key: a suggestion was taken, or stands and the letters are its own.
    public mutating func note(_ now: Typed?) { last = now ?? last }

    /// Only letters stop no question, so every key since is one.
    private static func letters(_ asked: Typed, _ now: Typed) -> String? { now.tail.letters(after: asked.tail, count: now.keys - asked.keys) }
}

/// Keys of the user's that the tap holds, or has let go of and not seen come through. The text it has is the field's only when there are none.
public struct KeysUnderWay: Sendable {
    public private(set) var count = 0

    public init() {}

    /// - passed: it went on at once.
    /// - idle: nothing was held before it.
    public mutating func pressed(passed: Bool, idle: Bool) {
        if idle { count = 0 }
        if !passed { count += 1 }
    }

    public mutating func came() { count = max(0, count - 1) }
}
