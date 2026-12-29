/// One in-memory rejection of an edit by keys, scoped to a verified field by the caller (`SystemMode.keyRejection`): the word
/// restored by undo at its place in the field. A different space count or a pair beginning with the same word is not a new edit.
public struct RejectedEdit {
    private let offset: Int
    private let original: String

    /// A word restored by undo at a UTF-16 offset of its field.
    public init(offset: Int, original: String) {
        self.offset = offset
        self.original = original
    }

    public func suppresses(offset: Int, typed: String) -> Bool {
        guard !original.isEmpty, offset == self.offset else { return false }
        // A sign added to the restored word does not make it another one («то» → «то,»).
        if UndoneWords.bare(typed) == UndoneWords.bare(original) { return true }
        return typed.utf16.elementsEqual(original.utf16) ||
            typed.utf16.starts(with: (original + " ").utf16)
    }
}

/// Build 34: the words whose layout switch the owner took back in this line. A Backspace now reopens such a word instead of forgetting it, and
/// without this the next space would switch it again. Kept by the tap until the typed text is reset.
public struct UndoneWords: Sendable {
    private var words: Set<String> = []

    public init() {}

    /// Without the signs after it. In a Latin word `;`, `,`, `.` and quotes are keys of Russian letters (`nj;` is «тож»): they stay.
    static func bare(_ word: String) -> String {
        let latin = word.contains { $0.isASCII && $0.isLetter }
        return String(word.reversed().drop { latin ? "/?!)^&$".contains($0) : !$0.isLetter && !$0.isNumber }.reversed())
    }

    /// `original`: what the undo restored, one word or a pair.
    public mutating func add(_ original: String) {
        words.formUnion(original.split(separator: " ").map { Self.bare(String($0)) }.filter { !$0.isEmpty })
    }

    public mutating func clear() { words = [] }
    public var isEmpty: Bool { words.isEmpty }

    public func contains(_ word: String) -> Bool { !words.isEmpty && words.contains(Self.bare(word)) }

    /// The first letters of one of them: an early switch would do the same.
    public func begins(_ prefix: String) -> Bool { !prefix.isEmpty && words.contains { $0.hasPrefix(prefix) } }
}
