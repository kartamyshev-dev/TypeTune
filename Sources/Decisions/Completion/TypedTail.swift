/// What the tap knows of the line being typed, for a suggestion where the field cannot be read (Herdr, Telegram, terminals): its end only.
public struct TypedTail: Sendable, Equatable {
    public static let limit = 200
    public let text: String
    /// Another number: the line was forgotten in between (Enter, a click, an arrow, another window).
    public let run: Int

    public init(_ typed: String = "", run: Int = 0) { (text, self.run) = (String(typed.suffix(Self.limit)), run) }

    /// One to a few letters were typed since `before`, nothing else changed. The end of a long line keeps its length and moves on, so the letters are looked for, not the growth.
    public func grew(from before: Self) -> Bool {
        text != before.text && (run == before.run || before.text.isEmpty) && (1...8).contains { letters in
            text.count == min(before.text.count + letters, Self.limit) && before.text.hasSuffix(text.dropLast(letters))
        }
    }

    /// The last `count` characters, if they are all that was typed since `before`.
    func letters(after before: Self, count: Int) -> String? {
        guard run == before.run, (0...text.count).contains(count), text.count == min(before.text.count + count, Self.limit), before.text.hasSuffix(text.dropLast(count)) else { return nil }
        return String(text.suffix(count))
    }

    /// A new message: nothing stood there, or the one before was sent or forgotten between two looks.
    public func isNew(after before: Self?) -> Bool { before.map { $0.run != run || $0.text.isEmpty } ?? true }
}
