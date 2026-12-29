/// «Раскладка» is switched off: a word the owner left in the other layout (`ghbdtn`) stays as typed in every way. No typo of this
/// layout, no capital, comma or «?» is made for it.
public enum OtherLayout {
    /// - word: a word of the text, with the signs typed at it.
    /// - translation: the same keys in the other layout.
    public static func reads(_ word: String, translation: (String) -> String?, knows: (String) -> Bool) -> Bool {
        guard let other = translation(word), let read = core(other), !knows(core(word) ?? word) else { return false }
        return knows(read)
    }

    /// One of the last words of the line: the ones a comma or a «?» is decided by.
    public static func ends(_ line: String, reads: (String) -> Bool) -> Bool {
        line.split(separator: " ").suffix(4).contains { reads(String($0)) }
    }

    /// A line typed in the other layout as a whole, read in the right one: one late answer at its first words, and the model takes the rest,
    /// nonsense after nonsense, for what the owner means. Nil unless most of its words are words of the other layout, none is one of this
    /// layout, and there are two at least.
    public static func whole(_ line: String, translation: (String) -> String?, knows: (String) -> Bool) -> String? {
        let words = line.split(separator: " ").map(String.init).filter { $0.contains(where: \.isLetter) }
        // A word of this layout ends it at once: an ordinary line costs one look.
        guard words.count >= 2, !words.contains(where: { word in core(word).map { $0.count > 1 && knows($0) } ?? false }) else { return nil }
        let read = words.filter { reads($0, translation: translation, knows: knows) }.count
        guard read >= 2, read * 2 > words.count else { return nil }
        var result: [String] = []
        for part in line.split(separator: " ", omittingEmptySubsequences: false).map(String.init) {
            // A number or a dash is the same in both.
            guard part.contains(where: \.isLetter) else { result.append(part); continue }
            guard let other = translation(part) else { return nil }
            result.append(other)
        }
        return result.joined(separator: " ")
    }

    /// The word without the signs around it; nil where the signs are most of it (`k.,.` for «любю») or stand inside.
    private static func core(_ word: String) -> String? {
        let inside = word.drop { !$0.isLetter }.reversed().drop { !$0.isLetter }.reversed()
        guard !inside.isEmpty, inside.count * 2 >= word.count, inside.allSatisfy({ $0.isLetter || $0 == "-" || $0 == "'" }) else { return nil }
        return String(inside)
    }
}
