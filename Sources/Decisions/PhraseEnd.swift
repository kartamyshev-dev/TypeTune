/// Decision 61: the owner ends the phrase himself. The sign he types is held for a moment, as a space is for the layout: the last words and the
/// commas before them are corrected, then the sign goes out, and an Enter typed right after it behind it. TypeTune writes no `.`, `?` or
/// `!` of its own, and an Enter without a sign is not touched. Before, the end of the phrase was written at Enter, together with
/// the sending, so that a wrong «?» was seen only in the sent message.
public enum PhraseEnd {
    public static let signs: Set<Character> = [".", "?", "!", "…"]

    /// The tap's check for a key, without the main thread.
    /// - typed: everything typed since the last reset, the current word included.
    /// - word: the current word. A sign after a sign («?!», «...») ends nothing more; after a digit it is a number («3.5», «0.2»); after one letter
    ///   an abbreviation («т.д.»), except «я».
    public static func holds(sign: Character?, code: UInt16, modifiers: KeyModifiers, typed: String, word: String, allowed: Bool) -> Bool {
        guard allowed, let sign, signs.contains(sign), modifiers.isDisjoint(with: .shortcut) else { return false }
        let why = skip(code: code, typed: typed, word: word)
        // A line of Latin words alone may be Russian in the other layout: `ghbdtn rfr ltkf?` (`OtherLayout.whole`). Its dot is «ю», and a command ends with none of the others.
        return why == nil || why == "not-russian" && sign != "." && isLatin(FieldEdit.currentLine(in: typed))
    }

    private static func isLatin(_ line: String) -> Bool { line.allSatisfy { !$0.isLetter || $0.isASCII } }

    /// Why a sign ends nothing here, by the text alone (a code of `WhyLog`); nil: `holds` holds it.
    public static func skip(code: UInt16, typed: String, word: String) -> String? {
        // The dot of the English layout is «ю» in the Russian one: `ghjdthz.` is one word, «проверяю». A phrase that ends so is finished at its space.
        if code == 47 { return "sign-dot" }
        guard let last = word.last, last.isLetter else { return word.last.map(signs.contains) == true ? "sign-again" : "sign-mark" }
        if word.count == 1, word.lowercased() != "я" { return "sign-short" }
        let line = FieldEdit.currentLine(in: typed)
        // One word is an answer, a name or, in a terminal, a password.
        if !line.contains(" ") { return "single-word" }
        return PhraseFix.handles(line) ? nil : "not-russian"
    }
}
