import Decisions
import Foundation

private enum LayoutFailure: Error { case check(String) }

func checkLayout() throws -> Int {
    var count = 0
    func expect(_ success: Bool, _ name: String) throws {
        guard success else { throw LayoutFailure.check(name) }
        count += 1
    }
    func expanded(_ text: String, _ source: LayoutSource, target: String) throws -> LayoutOptions {
        LayoutOptions(last: try LayoutInput(text: text, source: source)).includingSpelling()
            .includingLetters { $0 == target ? (1, 1) : (3, 10) }
    }
    for (before, after) in [("Good mornng", "morning"), ("Good morxning", "morning"), ("Good mornang", "morning")] {
        let variants = try expanded(before, .en, target: after)
        try expect(variants.lines.contains("Good morning"), "one insertion, deletion or substitution")
        let selected = variants.decide(scores: variants.lines.map { $0 == "Good morning" ? 9 : 0 })
        try expect(selected?.selected?.kind == .typo && selected?.selected?.alternate == after,
                   "model decides on a context-bound replacement")
    }
    // Both deletions cost two tokens on Qwen. Alphabetical order is not a language score.
    let towel = try LayoutInput(text: "Принеси чистое полотенцке", source: .ru)
    let competing = LayoutOptions(last: towel).includingSpelling().includingLetters { word in
        ["полотенке", "полотенце"].contains(word) ? (2, 206393) : (3, 206393)
    }
    try expect(competing.lines.contains("Принеси чистое полотенке") &&
               competing.lines.contains("Принеси чистое полотенце"), "preserve competing deletions for the model")
    let preferred = competing.decide(scores: competing.lines.map { $0 == "Принеси чистое полотенце" ? 9 : 0 })
    try expect(preferred?.selected?.replacingWord(in: "Принеси чистое полотенцке ") == "Принеси чистое полотенце ",
               "context can decide between equal token costs")
    for (line, source) in [("const ghbdtn", LayoutSource.en), ("var ghbtdn", .en),
                           ("func wrold", .en), ("enum ghbdtn", .en), ("struct руддщ", .ru),
                           ("   const  name = ghbdtn", .en), ("def wrold", .en), ("\tlet cache = wrold", .en)] {
        let word = try LayoutInput(text: line, source: source)
        try expect(!word.isEditableWord,
                   "skip declaration before ranking " + line)
    }
    for line in ["let me know", "class starts tomorow", "constant value", "Read the enum ghbdtn"] {
        try expect(try LayoutInput(text: line, source: .en).isEditableWord, "preserve prose " + line)
    }
    let bothEdits = try expanded("Подпиши этот ljrvtyn", .en, target: "документ")
    let combinedChoice = bothEdits.decide(scores: bothEdits.lines.map { $0 == "Подпиши этот документ" ? 9 : 0 })
    try expect(combinedChoice?.selected?.kind == .combined && combinedChoice?.selected?.changesSource == true,
               "one operation for the spelling and language")
    for protected in ["mornng", "Good Mornng", "Good mOrnng", "Good mornng2", "https://example.org mornng",
                      "GitHub mornng", "API mornng", "Пишем mornng"] {
        let options = try expanded(protected, .en, target: "morning")
        try expect(!options.lines.contains { $0.hasSuffix("morning") }, "no broad search for protected input")
    }
    let input = try LayoutInput(text: "👋 Это дело моих her  ", source: .en)
    try expect(input.alternate == "рук", "physical candidate")
    try expect(input.context == "👋 Это дело моих ", "left context")
    try expect(input.replacingWord(in: "👋 Это дело моих her  ") == "👋 Это дело моих рук  ", "spaces")
    try expect(input.replacingWord(in: "👋 Это дело моих here") == nil, "changed")
    try expect(try LayoutInput(text: "руддщю", source: .ru).alternate == "hello.", "ru punctuation")
    try expect(try LayoutInput(text: "Ghbdtn/", source: .en).alternate == "Привет.", "en punctuation")
    try expect(try LayoutInput(text: "Ё,8", source: .ru).alternate == "~?8", "shift")
    try expect((try? LayoutInput(text: "   ", source: .en)) == nil, "blank")
    try expect((try? LayoutInput(text: "hello\nword", source: .en)) == nil, "line")
    try expect((try? LayoutInput(text: String(repeating: "а", count: 513), source: .ru)) == nil, "limit")
    try expect(LayoutChoice.decide(delta: 3) == .switch, "alternate wins")
    try expect(LayoutChoice.decide(delta: -3) == .keep, "typed wins")
    try expect(LayoutChoice.decide(delta: 0) == .review, "tie")
    try expect(LayoutChoice.decide(delta: .nan) == nil, "nan")
    let pair = LayoutOptions(last: try LayoutInput(text: "👋 Ghbdtn  vbh  ", source: .en), freshFrom: 3)
    try expect(pair.lines == ["👋 Ghbdtn  vbh", "👋 Ghbdtn  мир", "👋 Привет  vbh", "👋 Привет  мир"],
               "one common input, including a previous-only control")
    let chosen = pair.decide(scores: [-25, -12, -16, -3])?.selected
    try expect(chosen?.range == NSRange(location: 3, length: 11) && chosen?.isPhrase == true, "phrase offsets")
    try expect(chosen?.replacingWord(in: "👋 Ghbdtn  vbh  ") == "👋 Привет  мир  ", "keep all separators")
    try expect(pair.decide(scores: [-20, -3, -15, -12])?.selected?.typed == "vbh", "prefer narrower edit")
    try expect(pair.decide(scores: [-20, -17, -2, -15])?.choice == .review, "do not edit a prior word alone")
    try expect(pair.decide(scores: [-20, -5, -12, -3])?.choice == .review, "close competition")
    try expect(pair.decide(scores: [-1, -8, -14, -9])?.choice == .keep, "original wins")
    try expect(pair.decide(scores: [-1, .nan, -100, -2]) == nil, "invalid score")
    try expect(pair.decide(scores: [-1, -3]) == nil, "partial scoring")
    for (text, start) in [("ghbdtn vbh", 1), ("ghbdtn\tvbh", 0), ("GitHub ghbdtn", 0),
                          ("foo_bar ghbdtn", 0), ("PR ghbdtn", 0), ("hello мир", 0), ("мир ghbdtn", 0)] {
        let last = try LayoutInput(text: text, source: .en)
        try expect(LayoutOptions(last: last, freshFrom: start).lines.count == 2, "do not extend unsafe range")
    }
    let typo = LayoutOptions(last: try LayoutInput(text: "Я отпарвлю", source: .ru)).includingSpelling()
    guard let index = typo.lines.firstIndex(of: "Я отправлю") else { throw LayoutFailure.check("typo candidate") }
    let corrected = typo.decide(scores: typo.lines.indices.map { $0 == index ? 1 : -9 })?.selected
    try expect(corrected?.alternate == "отправлю", "model promotes a swap")
    let title = LayoutOptions(last: try LayoutInput(text: "Отапврлю", source: .ru)).includingSpelling()
    try expect(title.lines.contains("Тоапврлю") && !title.lines.contains("тОапврлю"), "initial cap stays first")
    let doubled = LayoutOptions(last: try LayoutInput(text: "hello", source: .en)).includingSpelling()
    try expect(Set(doubled.lines).count == doubled.lines.count, "skip repeated letters")
    let extra = LayoutOptions(last: try LayoutInput(text: "👋 Приввет  ", source: .ru)).includingSpelling()
    let shorter = extra.decide(scores: extra.lines.map { $0 == "👋 Привет" ? 6 : 0 })?.selected
    try expect(shorter?.replacingWord(in: "👋 Приввет  ") == "👋 Привет  " &&
               shorter?.kind == .typo && shorter?.changesSource == false, "remove one repeated letter")
    for (from, to, source, kind) in [("helo", "hello", LayoutSource.en, EditKind.typo),
                                     ("youu", "you", .en, .typo),
                                     ("Каса", "Касса", .ru, .typo),
                                     ("ghbddtn", "привет", .en, .combined),
                                     ("рудщ", "hello", .ru, .combined)] {
        let choices = LayoutOptions(last: try LayoutInput(text: from, source: source)).includingSpelling()
        let winner = choices.decide(scores: choices.lines.map { $0 == to ? -1 : -9 })?.selected
        try expect(winner?.alternate == to && winner?.kind == kind &&
                   winner?.changesSource == (kind == .combined), "repeated letter in " + from)
        try expect(choices.decide(scores: choices.lines.map { $0 == to ? -5 : -9 })?.choice == .review,
                   "preserve text on a small margin")
    }
    let punctuationKey = LayoutOptions(last: try LayoutInput(text: "cfgcb,j", source: .en)).includingSpelling()
    try expect(punctuationKey.lines.contains("спасибо"), "comma key inside combined correction")
    for token in [",hello", "hello,", "a,,bc", "a,b,c", "file.ext"] {
        let input = LayoutOptions(last: try LayoutInput(text: token, source: .en))
        try expect(input.includingSpelling().lines == input.lines, "preserve separators: " + token)
    }
    for word in ["GitHub", "HTTP", "PR", "api_key", "some0", "helloмир", "ghbtdn.io", "xx", "abcdefghijklm"] {
        let plain = LayoutOptions(last: try LayoutInput(text: word, source: .en))
        try expect(plain.includingSpelling().lines == plain.lines, "no spelling for " + word)
    }
    return count
}
