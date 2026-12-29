import Decisions
import Foundation

private struct EditFailure: Error {
    let rule: String
}

public func checkEditSession() throws -> Int {
    var count = 0
    func check(_ condition: Bool, _ rule: String) throws {
        guard condition else { throw EditFailure(rule: rule) }
        count += 1
    }

    func field(_ text: String, caret: Int? = nil) -> EditSnapshot {
        EditSnapshot(field: "window1.editor", revision: 1, text: text,
                     selection: NSRange(location: caret ?? text.utf16.count, length: 0), source: "en")
    }

    let before = field("🙂 ghbdtn ")
    let word = NSRange(location: 3, length: 6)
    let layout = EditProposal(kind: .layout, original: "ghbdtn", replacement: "привет", targetSource: "ru")
    var session = EditSession()
    func request() throws -> UUID {
        guard let id = session.begin(before, range: word, kind: .layout, physical: "привет") else {
            throw EditFailure(rule: "valid request")
        }
        return id
    }

    let first = try request()
    try check(session.visible == nil, "request alone cannot publish text")
    try check(session.offer(layout, for: first, current: before), "show layout")
    try check(session.visible?.replacement == "привет", "visible preview")
    var after = field("🙂 привет ")
    after.source = "ru"
    after.revision = 2
    try check(session.accept(before) == after, "accept preserves space, UTF-16 caret and target source")
    try check(session.accept(before) == nil, "single acceptance")
    var restored = before
    restored.revision = 3
    try check(session.undo(after) == restored, "undo restores text, source and caret")
    try check(session.undo(after) == nil, "single undo")

    let late = try request()
    let fresh = try request()
    try check(!session.offer(layout, for: late, current: before), "ignore late reply")
    try check(session.offer(layout, for: fresh, current: before), "preserve newer request")
    try check(!session.offer(layout, for: fresh, current: before), "reject duplicate reply")
    session.dismiss()
    try check(session.accept(before) == nil, "dismiss clears preview")
    try check(!session.offer(layout, for: fresh, current: before), "dismiss cancels request")

    let changes: [(inout EditSnapshot) -> Void] = [
        { $0.revision += 1 }, { $0.text += "x" }, { $0.field = "window2.editor" },
        { $0.selection.location -= 1 }, { $0.selection = NSRange(location: 3, length: 1) },
        { $0.source = "manual" }, { $0.secure = true }, { $0.paused = true }
    ]
    for change in changes {
        var changed = before
        change(&changed)
        try check(!session.offer(layout, for: request(), current: changed), "stale preview")
        try check(session.offer(layout, for: request(), current: before), "show before mutation")
        try check(session.accept(changed) == nil && session.visible == nil, "stale accept")
        try check(session.offer(layout, for: request(), current: before), "fresh preview")
        try check(session.accept(before) == after, "fresh accept")
        changed = after
        change(&changed)
        try check(session.undo(changed) == nil && session.undo(after) == nil, "stale undo")
    }
    let composed = field("é ghbdtn ")
    var decomposed = composed
    decomposed.text = "e\u{301} ghbdtn "
    try check(composed != decomposed, "exact UTF-16 identity even for canonical equivalents")
    for value in [NSRange(location: 0, length: 1), NSRange(location: 1, length: 0)] {
        try check(session.begin(decomposed, range: value, kind: .typo) == nil, "split grapheme")
        try check(session.begin(before, range: value, kind: .typo) == nil, "split surrogate pair")
    }
    for value in [NSRange(location: -1, length: 1), NSRange(location: 0, length: -1),
                  NSRange(location: NSNotFound, length: 1), NSRange(location: 4, length: .max),
                  NSRange(location: 11, length: 0)] {
        try check(session.begin(before, range: value, kind: .typo) == nil, "invalid UTF-16 range")
    }
    let unsafe: [(inout EditSnapshot) -> Void] = [
        { $0.paused = true }, { $0.secure = true }, { $0.source = "" }, { $0.field = "" },
        { $0.selection.location = 1 }, { $0.selection.location = 7 },
        { $0.selection = NSRange(location: 3, length: 1) }, { $0.revision = .max }
    ]
    for mutate in unsafe {
        var bad = before
        mutate(&bad)
        try check(session.begin(bad, range: word, kind: .layout, physical: "привет") == nil, "unsafe request")
    }

    func preview(_ state: EditSnapshot, _ proposal: EditProposal, at range: NSRange? = nil,
                 kind: EditKind? = nil, physical: String? = nil, protected: [NSRange] = []) -> Bool {
        let span = range ?? NSRange(location: 0, length: state.text.utf16.count)
        guard let id = session.begin(state, range: span, kind: kind ?? proposal.kind,
                                     physical: physical, protectedRanges: protected) else { return false }
        return session.offer(proposal, for: id, current: state)
    }
    let plain = field("ghbdtn")
    try check(!preview(plain, layout), "missing physical candidate")
    try check(!preview(plain, layout, physical: "привте"), "different physical candidate")
    try check(!preview(plain, layout, kind: .combined, physical: "привет"), "wrong kind")
    try check(!preview(plain, layout, physical: "привет", protected: [NSRange(location: 3, length: 1)]),
              "protected token")
    try check(!preview(plain, layout, physical: "привет", protected: [NSRange(location: -1, length: 1)]),
              "invalid protection fails closed")
    for proposal in [
        EditProposal(kind: .layout, original: "ghbd", replacement: "привет"),
        EditProposal(kind: .layout, original: "ghbdtn", replacement: "привет", targetSource: "other"),
        EditProposal(kind: .layout, original: "ghbdtn", replacement: "ghbdtn"),
        EditProposal(kind: .layout, original: "ghbdtn", replacement: "пр ивет"),
        EditProposal(kind: .layout, original: "ghbdtn", replacement: "привет\n"),
        EditProposal(kind: .layout, original: "ghbdtn", replacement: "")
    ] {
        try check(!preview(plain, proposal, physical: proposal.replacement), "invalid layout reply")
    }
    let phrase = EditProposal(kind: .layout, original: "ghbdtn vbh ", replacement: "привет мир ")
    try check(preview(field(phrase.original), phrase, physical: phrase.replacement), "phrase preserves spaces")

    let typo = EditProposal(kind: .typo, original: "отпарвлю", replacement: "отправлю")
    let typoState = field("Я отпарвлю отчёт")
    try check(preview(typoState, typo, at: NSRange(location: 2, length: 8)), "whole word")
    try check(session.accept(typoState)?.text == "Я отправлю отчёт", "preserve surrounding text")
    let combined = EditProposal(kind: .combined, original: "ghbtdn", replacement: "привет", targetSource: "ru")
    try check(preview(field("ghbtdn"), combined), "single combined suggestion")
    try check(session.accept(field("ghbtdn"))?.source == "ru", "single combined accept")
    let keyed = EditProposal(kind: .combined, original: "cfgcb,j", replacement: "спасибо", targetSource: "ru")
    try check(!preview(field(keyed.original), keyed), "comma requires physical confirmation")
    try check(!preview(field(keyed.original), keyed, physical: "спасибо"), "physical mapping precedes swap")
    try check(preview(field(keyed.original), keyed, physical: "сапсибо"), "one swap after mapping a comma key")
    let forged = EditProposal(kind: .combined, original: keyed.original, replacement: "здравствуйте", targetSource: "ru")
    try check(!preview(field(keyed.original), forged, physical: "сапсибо"), "comma token cannot be rewritten")
    let trailing = EditProposal(kind: .combined, original: "ghbdtn,", replacement: "приветтб", targetSource: "ru")
    try check(!preview(field(trailing.original), trailing, physical: "приветб"), "no combined edit at a trailing comma")
    try check(!preview(field("aотпарвлю"), typo, at: NSRange(location: 1, length: 8)), "left boundary")
    try check(!preview(field("отпарвлю2"), typo, at: NSRange(location: 0, length: 8)), "right boundary")
    try check(!preview(field("отпарвлю_тест"), typo, at: NSRange(location: 0, length: 8)), "identifier")
    for replacement in ["отправлю всем", "отправлю.", "Отправлю", "новый2", "от\u{202e}правлю"] {
        let reply = EditProposal(kind: .typo, original: typo.original, replacement: replacement)
        try check(!preview(field(typo.original), reply), "reject non-word, changed case or hidden control")
    }
    let switchOnly = EditProposal(kind: .typo, original: typo.original, replacement: typo.replacement,
                                  targetSource: "ru")
    try check(!preview(field(typo.original), switchOnly), "typo cannot switch input source")

    let punctuation = EditProposal(kind: .punctuation, original: "Привет Анна я отправлю отчёт",
                                   replacement: "Привет, Анна, я отправлю отчёт.")
    let sentence = field(punctuation.original)
    try check(preview(sentence, punctuation), "preview sign insertions")
    var marked = field(punctuation.replacement)
    marked.revision = 2
    try check(session.accept(sentence) == marked, "all signs and final caret in one edit")
    try check(session.undo(marked)?.text == sentence.text, "undo all sign insertions only")
    let comma = EditProposal(kind: .punctuation, original: "", replacement: ",")
    let gap = NSRange(location: 6, length: 0)
    try check(preview(sentence, comma, at: gap), "insert one missing sign")
    try check(session.accept(sentence)?.text == "Привет, Анна я отправлю отчёт", "single sign")
    try check(!preview(sentence, comma, at: gap, protected: [NSRange(location: 2, length: 8)]),
              "cannot insert in protected span")
    for (old, new) in [
        ("Привет.", "Привет!"), ("Я знаю", "я знаю,"), ("Я знаю", "Я  знаю."),
        ("10.05", "1,0.05"), ("100", "1.00"), ("кофе", "ко,фе"), ("é", "e\u{301}."),
        ("👍🏻", "👍."), ("Анна", "Анна \n"), ("Да", "Да🙂"), ("Да!", "Да")
    ] {
        let reply = EditProposal(kind: .punctuation, original: old, replacement: new)
        try check(!preview(field(old), reply), "preserve all original code units and boundaries")
    }

    let fragment = field("🙂 Я приду вовремя", caret: 10)
    let insertion = NSRange(location: 10, length: 0)
    let addition = EditProposal(kind: .completion, original: "", replacement: " завтра")
    try check(preview(fragment, addition, at: insertion), "insert continuation")
    var extended = field("🙂 Я приду завтра вовремя", caret: 17)
    extended.revision = 2
    try check(session.accept(fragment) == extended, "preserve right context and reposition caret")
    try check(session.undo(extended)?.text == fragment.text, "undo inserted text")
    try check(!preview(fragment, addition, at: gap), "only insert at current caret")
    for value in [" ", "\u{301}", "x\r", "x\t", "x\u{0}", "x\u{202e}"] {
        let reply = EditProposal(kind: .completion, original: "", replacement: value)
        try check(!preview(fragment, reply, at: insertion), "reject blank or unsafe completion")
    }
    let destructive = EditProposal(kind: .completion, original: "ghbdtn", replacement: "yes")
    try check(!preview(plain, destructive), "completion never replaces")

    session.invalidate()
    try check(preview(plain, layout, physical: "привет"), "fresh layout suggestion")
    session.dismiss()
    try check(!preview(plain, layout, physical: "привет"), "do not show dismissed edit twice")
    var newer = plain
    newer.revision += 1
    try check(preview(newer, layout, physical: "привет"), "new input permits a fresh edit")
    guard let accepted = session.accept(newer), let undone = session.undo(accepted) else {
        throw EditFailure(rule: "accept and undo fresh correction")
    }
    try check(!preview(undone, layout, physical: "привет"), "do not reapply the edit just undone")
    try check(preview(plain, layout, physical: "привет"), "another revision")
    session.invalidate()
    try check(session.visible == nil && session.accept(plain) == nil, "invalidation clears proposal")

    let hello = EditProposal(kind: .layout, original: "руддщ", replacement: "hello", targetSource: "en")
    var russian = field("руддщ ")
    russian.source = "ru"
    try check(preview(russian, hello, at: NSRange(location: 0, length: 5), physical: "hello"), "reverse layout")
    var english = field("hello ")
    english.revision = 2
    try check(session.accept(russian) == english, "reverse text, source, trailing space and caret")
    session.invalidate()
    try check(session.undo(english) == nil, "manual source changes invalidate previous undo")

    let phraseSwitch = EditProposal(kind: .layout, original: phrase.original,
                                    replacement: phrase.replacement, targetSource: "ru")
    try check(!preview(field(phrase.original), phraseSwitch, physical: phrase.replacement),
              "phrase correction cannot switch source")
    let waiting = try request()
    session.invalidate()
    try check(!session.offer(layout, for: waiting, current: before), "cancel before async answer")
    let shown = try request()
    try check(session.offer(layout, for: shown, current: before), "valid reply")
    try check(!session.offer(layout, for: shown, current: after) && session.visible == nil,
              "a duplicate response never leaves a stale preview visible")
    let accented = EditProposal(kind: .typo, original: "é", replacement: "a")
    try check(!preview(field("e\u{301}"), accented), "exact original, even for canonically equivalent text")
    let short = EditProposal(kind: .typo, original: "helo", replacement: "hello")
    let zoned = field("👩‍💻 helo world!")
    try check(preview(zoned, short, at: NSRange(location: 6, length: 4)), "word after joined emoji")
    try check(session.accept(zoned)?.selection.location == 18, "adjust caret by UTF-16 delta")
    let repeatBoth = EditProposal(kind: .combined, original: "ghbddtn", replacement: "привет", targetSource: "ru")
    let duplicate = field("ghbddtn")
    try check(!preview(duplicate, repeatBoth), "length-changing combined edit needs confirmed physical keys")
    try check(!preview(duplicate, repeatBoth, physical: "привееет"), "wrong physical length")
    try check(!preview(duplicate, repeatBoth, physical: "привеет"), "unrelated physical variant")
    try check(preview(duplicate, repeatBoth, physical: "приввет"), "verified physical keys before correction")
    var changed = field("привет")
    changed.source = "ru"
    changed.revision = 2
    try check(session.accept(duplicate) == changed, "shorter combined edit moves caret")
    var restoredDuplicate = duplicate
    restoredDuplicate.revision = 3
    try check(session.undo(changed) == restoredDuplicate, "restore length and source")
    let typoPrompt = field("Good mornng")
    let insert = EditProposal(kind: .typo, original: "mornng", replacement: "morning")
    try check(preview(typoPrompt, insert, at: NSRange(location: 5, length: 6)),
              "one missing non-repeated letter after context")
    try check(session.accept(typoPrompt)?.text == "Good morning", "insert a missing letter")
    for replacement in ["hero", "helping", "ello", "helllo", "he1o"] {
        let unrelated = EditProposal(kind: .typo, original: "helo", replacement: replacement)
        try check(!preview(field("helo"), unrelated), "reject edits outside allowed candidates")
    }
    let invalid = EditProposal(kind: .completion, original: "", replacement: "🙂")
    try check(!preview(zoned, invalid, at: NSRange(location: 3, length: 0)), "joined emoji intact")

    try check(!preview(field("ghbdtn hello"), layout, at: NSRange(location: 0, length: 6),
                       physical: "привет"), "an earlier word cannot switch the source")
    try check(!preview(field("xghbdtn"), layout, at: NSRange(location: 1, length: 6),
                       physical: "привет"), "part of a word cannot trigger source switching")
    var unknown = plain
    unknown.source = "unavailable"
    try check(!preview(unknown, EditProposal(kind: .layout, original: "ghbdtn", replacement: "привет"),
                       physical: "привет"), "unsupported source")
    try check(!preview(field("ghbdtn\n"), layout, at: NSRange(location: 0, length: 6),
                       physical: "привет"), "reject multiline field")
    let joined = EditProposal(kind: .punctuation, original: "👩‍💻 готова", replacement: "👩‍💻 готова.")
    try check(preview(field(joined.original), joined), "retain joined emoji in sentence verbatim")
    return count
}
