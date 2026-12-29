import Decisions
import Foundation

private struct BoundaryFailure: Error { let rule: String }

func checkBoundary() throws -> Int {
    var count = 0
    func check(_ condition: Bool, _ rule: String) throws {
        guard condition else { throw BoundaryFailure(rule: rule) }
        count += 1
    }
    func word(_ typed: String, _ field: FieldText, history: String = "", fresh: Bool = true, source: LayoutSource = .en,
              alternate: String, boundary: Character = " ", code: Bool = false) -> BoundaryWord? {
        // In a terminal the alternate must be a dictionary word; here every alternate counts as one.
        BoundaryWord(word: typed, field: field, history: history, startsAfterBoundary: fresh, source: source,
                     alternate: alternate, boundary: boundary, codeHost: code,
                     dictionary: { word, _ in word == alternate })
    }

    // Context: the field when it can be read, otherwise the keys typed since the last reset.
    let field = word("her", .read("Это дело моих her"), alternate: "рук")
    try check(field?.context == "Это дело моих " && field?.options.lines == ["Это дело моих her", "Это дело моих рук"],
              "field text left of the word, original and physical alternative only")
    try check(word("her", .read("Это дело моих her"), history: "I saw ", alternate: "рук")?.context == "Это дело моих ",
              "a readable field wins over the typed history")
    try check(word("her", .read("Первая строка\nI saw her"), alternate: "рук")?.context == "I saw ", "current line only")
    try check(word("her", .read("Это дело моих hex"), alternate: "рук") == nil, "the field disagrees with the keys")
    try check(word("her", .unreadable, history: "Это дело моих ", alternate: "рук")?.context == "Это дело моих ",
              "typed history in a field that cannot be read")
    try check(word("рук", .unreadable, history: "", fresh: false, source: .ru, alternate: "her") == nil,
              "a short Cyrillic word without context stays")
    // Owner, build 19: `yt` never became `не`. Latin typed for a short Russian word is decided without context;
    // the false switches the rule was made for were all Cyrillic → Latin (рук/her, еще/tot, Уфе/Eat).
    try check(word("yt", .unreadable, history: "", fresh: false, alternate: "не") != nil, "a short Latin word, no context")
    try check(word("yt", .read("yt"), alternate: "не") != nil, "a short Latin word at the start of a field")
    try check(word("ghbdtn", .read("ghbdtn"), fresh: false, alternate: "привет")?.context == "",
              "a field proves the start of a line after a reset")
    try check(word("еще", .read("еще"), source: .ru, alternate: "tot") == nil &&
              word("рук", .read("Две рук"), source: .ru, alternate: "her") != nil,
              "a short word needs context")
    try check(word("еще", .read("Купи еще"), source: .ru, alternate: "tot") == nil, "a listed word near the start of the line stays")
    let long = String(repeating: "слово ", count: 40)
    let trimmed = word("her", .unreadable, history: long, alternate: "рук")?.context ?? "?"
    try check(trimmed.count <= BoundaryWord.contextLimit && trimmed.hasPrefix("слово ") && long.hasSuffix(trimmed),
              "context limited to whole words")

    // Exclusions: the whole token, protected words, code and a stale key table.
    for left in ["~/ghbdtn", "github.com/ghbdtn", "--ghbdtn", "foo_ghbdtn", "x=ghbdtn"] {
        try check(word("ghbdtn", .read(left), alternate: "привет") == nil, "part of a token: \(left)")
    }
    try check(word("GitHub", .read("Открой GitHub"), alternate: "ПшеРги") == nil, "CamelCase")
    try check(word("PR", .read("создай PR"), alternate: "ЗК") == nil, "acronym")
    try check(word("ghbdtn", .read("let x = ghbdtn"), alternate: "привет") == nil, "declaration")
    try check(word("ghbdtn1", .read("ghbdtn1"), alternate: "привет1") == nil, "digits")
    try check(word("gривет", .read("gривет"), alternate: "ghbdtn") == nil, "mixed alphabets")
    try check(word("ghbdtn", .read("ghbdtn"), source: .ru, alternate: "привет") == nil, "letters of another layout")
    try check(word("ghbdtn,", .read("ghbdtn,"), alternate: "приветб") != nil, "a sign on a letter key in an ordinary field")
    try check(word("ghbdtn,", .read("ghbdtn,"), alternate: "приветб", code: true) == nil, "only letters in a code editor")
    try check(word("ghbdtn", .read("ghbdtn"), alternate: "привет", boundary: "-", code: true) == nil,
              "only a space ends a word in a terminal")
    try check(word("ghbdtn", .read("echo ghbdtn"), alternate: "привет", code: true) != nil, "a letter word in a terminal")
    // Decision 47: as in an ordinary field, a sign on a letter key is decided with `привет,` as the control.
    try check(word("ghbdtn,", .unreadable, history: "a ", alternate: "приветб") != nil,
              "a sign on a letter key where the text cannot be read")
    try check(word("ye;yj", .unreadable, history: "", alternate: "нужно") != nil, "`;` is «ж» where the text cannot be read")
    // Owner, build 19: `dcgksdf.obt` never became `всплывающие` — `.` is the «ю» key. Every key is a letter in
    // the other layout, so the model decides against a file name or domain (`google.com` keeps by the model).
    try check(word("dcgksdf.obt", .read("Окна dcgksdf.obt"), alternate: "всплывающие") != nil, "`.` is «ю» inside a word")
    try check(word("dcgksdf.obt", .unreadable, history: "", alternate: "всплывающие") != nil,
              "`.` is «ю» where the text cannot be read")
    try check(word("x.y/z", .read("x.y/z"), alternate: "чюн.я") == nil, "a dot with a path sign stays")
    try check(word("cd/tmp", .unreadable, history: "", alternate: "св.еьз") == nil, "a path stays where the text cannot be read")
    try check(word("ghbdtn", .unreadable, history: "a ", alternate: "привет", boundary: "/") == nil,
              "only a space where the text cannot be read")

    // Build 34: signs typed right after the word, signs in both layouts: `ghbdtn/` is «привет.», `ghbdtn?` is «привет,».
    for field in [FieldText.unreadable, .read("Ну ghbdtn/")] {
        let signed = word("ghbdtn/", field, history: "Ну ", alternate: "привет.")
        try check(signed?.options.lines == ["Ну ghbdtn/", "Ну привет."], "the word with its sign in both layouts")
        try check(signed?.options.decide(scores: [0, 5]).flatMap { signed?.edit($0, layout: "ru") } ==
                  KeystrokeEdit(deleteCount: 7, text: "привет.", layout: "ru"), "the sign changes with the word")
    }
    try check(word("ghbdtn?", .unreadable, alternate: "привет,") != nil && word("ghbdtn!", .unreadable, alternate: "привет!") != nil &&
              word("привет,", .unreadable, history: "а ", source: .ru, alternate: "ghbdtn?") != nil, "`?`, `!`, `,`")
    try check(word("ghbdtn/", .read("~/ghbdtn/"), alternate: "привет.") == nil && word("a/b/", .unreadable, alternate: "ф.и.") == nil,
              "a path stays")
    try check(word("ghbdtn/", .read("ghbdtn/"), alternate: "привет.", code: true) == nil, "not in a code editor")
    try check(word("рук,", .unreadable, source: .ru, alternate: "her?") == nil, "the sign does not make a short word long")
    try check(word("ghbdtn_", .unreadable, alternate: "привет_") == nil && word("ghbdtn=", .unreadable, alternate: "привет=") == nil,
              "signs of code stay")

    // The model's scores become one keystroke edit only for a clear layout switch.
    guard let her = field else { throw BoundaryFailure(rule: "field word") }
    try check(her.options.decide(scores: [0, 5]).flatMap { her.edit($0, layout: "ru") } ==
              KeystrokeEdit(deleteCount: 3, text: "рук", layout: "ru"), "switch")
    try check(her.options.decide(scores: [5, 0]).flatMap { her.edit($0, layout: "ru") } == nil, "keep")
    try check(her.options.decide(scores: [0, LayoutChoice.margin]).flatMap { her.edit($0, layout: "ru") } == nil,
              "inside the margin")

    // Undo erases the alternate, the boundary and the keys after it, and retypes them in the old layout.
    try check(BoundaryWord.undo(original: "ghbdtn", corrected: "привет", boundary: " ", tail: "vb", layout: "abc") ==
              KeystrokeEdit(deleteCount: 9, text: "ghbdtn vb", layout: "abc"), "undo with the next keys")
    try check(BoundaryWord.undo(original: String(repeating: "g", count: 40), corrected: String(repeating: "п", count: 40),
                                boundary: " ", tail: String(repeating: "v", count: 30), layout: "abc") == nil,
              "undo is bounded by a typed word")
    let rejected = RejectedEdit(offset: 14, original: "her")
    try check(rejected.suppresses(offset: 14, typed: "her") && !rejected.suppresses(offset: 20, typed: "her") &&
              !rejected.suppresses(offset: 14, typed: "him"), "no repeat at the place of an undo")
    try check(rejected.suppresses(offset: 14, typed: "her!") && rejected.suppresses(offset: 14, typed: "her?") &&
              !rejected.suppresses(offset: 14, typed: "hers"), "nor with a sign added to the word")
    var undone = UndoneWords()
    undone.add("yt то,")
    try check(undone.contains("то") && undone.contains("то.") && undone.contains("yt") && !undone.contains("тот"),
              "a word the owner took back is not switched again in this line, with or without a sign")
    undone.add("ghbdtn")
    try check(undone.contains("ghbdtn^") && undone.contains("ghbdtn&"), "signs of both layouts after a Latin word")
    try check(undone.begins("т") && !undone.begins("в"), "nor early, by its first letters")
    undone.add("nj;")
    try check(undone.contains("nj;") && undone.contains("nj;/") && !undone.contains("nj"), "`;` is «ж»: «тож» is not «то»")
    undone.clear()
    try check(!undone.contains("то"), "until the line ends")

    // Every way out has its reason, and only a way out has one.
    func why(_ typed: String, _ field: FieldText, history: String = "", source: LayoutSource = .en, alternate: String, code: Bool = false, dictionary: Bool = true) -> String? {
        var reasons: [String] = []
        let word = BoundaryWord(word: typed, field: field, history: history, startsAfterBoundary: true, source: source, alternate: alternate, boundary: " ", codeHost: code,
                                dictionary: { word, _ in dictionary && word == alternate }, skip: { reasons.append($0) })
        return word == nil && reasons.count == 1 ? reasons[0] : word != nil && reasons.isEmpty ? "taken" : "?\(reasons)"
    }
    try check(why("her", .read("Это дело моих her"), alternate: "рук") == "taken", "a word that is decided has none")
    try check(why("her", .read("Это дело моих hex"), alternate: "рук") == "field-text", "the field shows another text")
    try check(why("рук", .unreadable, source: .ru, alternate: "her") == "short-start" && why("на", .read("на"), source: .ru, alternate: "yf") == "short-start", "a short word at the start")
    try check(why("на", .read("дом на"), source: .ru, alternate: "yf") == "short-list", "a short word of the list")
    try check(why("2024", .unreadable, alternate: "2024") == "same-word", "nothing to read otherwise")
    try check(why("приvet", .unreadable, history: "ну вот ", source: .ru, alternate: "ghbvet") == "mixed", "letters of both layouts")
    try check(why("a-b/c", .unreadable, history: "ну вот ", alternate: "ф-и.с") == "signs-inside", "signs inside")
    try check(why("ghbdtn", .read("x ghbdtn"), alternate: "привет", code: true, dictionary: false) == "code-word", "code")

    try check(BoundaryWord.skip(word: "ghbdtn", language: .en) == nil && BoundaryWord.skip(word: "123", language: nil) == nil && BoundaryWord.skip(word: "", language: .en) == nil,
              "held, or no word at all")
    try check(BoundaryWord.skip(word: "ghbdtn", language: nil) == "no-pair" && BoundaryWord.skip(word: "приvet", language: .ru) == "mixed", "a word that is not held")
    return count
}
