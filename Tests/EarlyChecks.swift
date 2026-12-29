import Decisions
import Foundation

private struct EarlyFailure: Error { let rule: String }

/// T3.1 (G3b): the early layout decision on the 3rd to 5th letter. All assertions run; failures are listed.
func checkEarlySwitch() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    func early(_ prefix: String, _ field: FieldText, history: String = "", fresh: Bool = true,
               source: LayoutSource = .en, alternate: String, code: Bool = false) -> EarlyWord? {
        EarlyWord(prefix: prefix, field: field, history: history, startsAfterBoundary: fresh, source: source,
                  alternate: alternate, codeHost: code)
    }

    // The unit of the measurement (benchmarks/layout-early): context and prefix against the same in the other layout.
    let word = early("ghb", .read("Привет ghb"), alternate: "при")
    check(word?.lines == ["Привет ghb", "Привет при"], "two lines: the typed prefix and its other-layout keys")
    let limit = EarlyWord.threshold
    check(limit > LayoutChoice.margin, "far above the margin of a space")
    check(word?.decide(scores: [0, limit + 0.5]) == true, "above the threshold")
    check(word?.decide(scores: [0, limit]) == false && word?.decide(scores: [0, 2.5]) == false &&
          word?.decide(scores: [0, limit - 0.1]) == false, "at and below the threshold")
    check(word?.decide(scores: [3, limit + 3.5]) == true && word?.decide(scores: [-40, -40 + limit + 0.5]) == true,
          "a difference, not a score")
    check(word?.decide(scores: [0]) == false && word?.decide(scores: [0, .nan]) == false &&
          word?.decide(scores: [0, .infinity]) == false, "scores that are not two finite numbers")
    check(word?.edit(layout: "ru") == KeystrokeEdit(deleteCount: 3, text: "при", layout: "ru"),
          "the edit erases the prefix and types it in the other layout")

    // Only the 3rd to 5th letter.
    check(early("gh", .read("Привет gh"), alternate: "пр") == nil, "not on the 2nd letter")
    check(early("ghbd", .read("Привет ghbd"), alternate: "прив") != nil &&
          early("ghbdt", .read("Привет ghbdt"), alternate: "приве") != nil, "the 4th and 5th letter")
    check(early("ghbdtn", .read("Привет ghbdtn"), alternate: "привет") == nil, "not on the 6th: the space decides")
    // Only with a left context.
    check(early("ghb", .read("ghb"), alternate: "при") == nil, "no context: the first word in a field")
    check(early("ghb", .read("  ghb"), alternate: "при") == nil, "blanks are no context")
    check(early("ghb", .unreadable, history: "", fresh: false, alternate: "при") == nil, "no history where it cannot be read")
    check(early("ghb", .unreadable, history: "Привет ", alternate: "при")?.lines == ["Привет ghb", "Привет при"],
          "the typed history is the context where it cannot be read")
    check(early("ghb", .read("Первая строка\nghb"), alternate: "при") == nil, "the current line only")
    // Not in a code editor, not on a field that disagrees with the keys, not on a part of a token.
    check(early("ghb", .read("Привет ghb"), alternate: "при", code: true) == nil, "not in a code editor")
    check(early("ghb", .read("Привет ghx"), alternate: "при") == nil, "the field disagrees with the keys")
    for left in ["~/ghb", "--ghb", "x=ghb", "foo_ghb"] {
        check(early("ghb", .read("Привет \(left)"), alternate: "при") == nil, "part of a token: \(left)")
    }
    // Letters only, in the alphabet of the layout: a sign or a digit is not the evidence the threshold was set on.
    check(early("gh,", .read("Привет gh,"), alternate: "прб") == nil, "a sign on a letter key")
    check(early("gh1", .read("Привет gh1"), alternate: "пр1") == nil, "a digit")
    check(early("при", .read("Привет при"), source: .en, alternate: "ghb") == nil, "letters of another layout")
    check(early("при", .read("Привет при"), source: .ru, alternate: "ghb")?.lines == ["Привет при", "Привет ghb"],
          "Cyrillic typed for a Latin word, with context")

    // The tap's own check before it asks the main thread: a typed word of 3 to 5 letters of the current layout, where
    // the main thread allows it, never one begun before a late reset.
    check(EarlyWord.asks(word: "ghb", language: .en, allowed: true, partial: false), "asks on the 3rd letter")
    check(EarlyWord.asks(word: "ghbdt", language: .en, allowed: true, partial: false), "asks on the 5th letter")
    check(!EarlyWord.asks(word: "gh", language: .en, allowed: true, partial: false) &&
          !EarlyWord.asks(word: "ghbdtn", language: .en, allowed: true, partial: false), "only 3 to 5 letters")
    check(!EarlyWord.asks(word: "ghb", language: .en, allowed: false, partial: false), "not where holding is not allowed")
    check(!EarlyWord.asks(word: "ghb", language: nil, allowed: true, partial: false), "no RU/EN pair")
    check(!EarlyWord.asks(word: "ghb", language: .en, allowed: true, partial: true), "not a word begun before a late reset")
    check(!EarlyWord.asks(word: "ghb", language: .ru, allowed: true, partial: false), "letters of another layout")
    check(!EarlyWord.asks(word: "gh1", language: .en, allowed: true, partial: false) &&
          !EarlyWord.asks(word: "gh,", language: .en, allowed: true, partial: false), "letters only")

    // The typed word after our early edit: the same keys, read in the other layout.
    var typed = TypedWord()
    typed.keyDown(code: 5, character: "g", modifiers: [])
    typed.keyDown(code: 4, character: "h", modifiers: [.shift])
    typed.keyDown(code: 11, character: "b", modifiers: [])
    check(typed.retype(as: "при") && typed.text == "при" && typed.keys.map(\.code) == [5, 4, 11] &&
          typed.keys.map(\.shift) == [false, true, false], "retype keeps the key codes")
    check(!typed.retype(as: "пр") && typed.text == "при", "retype needs one character per key")
    typed.keyDown(code: 2, character: "в", modifiers: [])
    check(typed.text == "прив" && typed.history == "", "the word goes on after the edit, history untouched")
    var history = TypedWord()
    for (code, character) in [(17, "y"), (14, "t"), (49, " "), (35, "p")] as [(UInt16, Character)] {
        history.keyDown(code: code, character: character, modifiers: [])
    }
    check(history.ending(2) == " p" && history.ending(4) == "yt p" && history.ending(5) == nil && history.ending(0) == "",
          "the text an edit of that length erases")
    // Review fix 28 (№4): a pair edit erases the first word too; with no first word in the history it is refused (double
    // Shift could not undo it). A single word needs no history.
    check(history.erasable(3, wordLength: 3) && history.erasable(4, wordLength: 1) && !history.erasable(5, wordLength: 1) &&
          TypedWord().erasable(4, wordLength: 4) && !TypedWord().erasable(7, wordLength: 4),
          "an edit over more than the word needs the history behind it")
    if !failed.isEmpty { throw EarlyFailure(rule: failed.joined(separator: "; ")) }
    return count
}

/// T3.2: the first short word with no context, decided with the second one. All assertions run; failures are listed.
func checkShortFirst() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    func word(_ typed: String, _ field: FieldText, history: String = "", source: LayoutSource = .en,
              alternate: String, code: Bool = false) -> BoundaryWord? {
        BoundaryWord(word: typed, field: field, history: history, startsAfterBoundary: true, source: source,
                     alternate: alternate, boundary: " ", codeHost: code, dictionary: { word, _ in word == alternate })
    }
    let table: [String: String] = ["yt": "не", "ok": "щл", "it": "ше", "I": "Ш", "ш": "I", "he": "ре", "that": "ентф"]
    let physical: (String) -> String? = { table[$0] }

    let single = word("pyf.", .read("yt pyf."), alternate: "знаю")
    let pair = single?.pair(firstAlternate: physical)
    // `pyf.` ends in a sign key: the word's own options carry the control `yt зна.` (BoundaryWord).
    check(single?.options.lines == ["yt pyf.", "yt знаю", "yt зна."], "the second word's own options")
    check(pair?.lines == ["yt pyf.", "yt знаю", "yt зна.", "не pyf.", "не знаю"],
          "the own options, the first word converted, both converted")
    // Round 2, B2: the first word of a pair is judged by the personal dictionary too.
    let kept = FilePersonalDictionary(url: FileManager.default.temporaryDirectory
        .appendingPathComponent("TypeTuneChecks-pair-\(UUID().uuidString).txt"))
    defer { try? FileManager.default.removeItem(at: kept.url) }
    check(pair?.firstWord == "yt", "the pair names its first word")
    check(!PersonalWordPolicy.keepsAsTyped(pair?.firstWord ?? "", in: kept), "not in the dictionary: the pair is decided")
    kept.learn("yt")
    check(PersonalWordPolicy.keepsAsTyped(pair?.firstWord ?? "", in: kept), "in the dictionary: the pair is not made")
    check(pair?.decide(scores: [0, 0, 0, 0, 5]) == true, "both words, clear")
    check(pair?.decide(scores: [0, 0, 0, 0, LayoutChoice.margin]) == false && pair?.decide(scores: [0, 0, 0, 0, 1]) == false,
          "inside the margin the first word stays")
    check(pair?.decide(scores: [0, 3.5, 0, 0, 5]) == false && pair?.decide(scores: [0, 0, 0, 3.5, 5]) == false &&
          pair?.decide(scores: [3.5, 0, 0, 0, 5]) == false && pair?.decide(scores: [0, 0, 3.5, 0, 5]) == false,
          "each other reading must lose by the margin")
    check(pair?.decide(scores: [5, 0, 0, 0, 0]) == false && pair?.decide(scores: [0, 0, 0, 0]) == false &&
          pair?.decide(scores: [0, 0, 0, 0, .nan]) == false, "keep, or scores that are not one per line")
    check(pair?.own(scores: [1, 2, 3, 4, 5]) == [1, 2, 3], "the second word's own scores")
    let plain = word("dq", .read("I dq"), alternate: "вй")?.pair(firstAlternate: physical)
    check(plain?.lines == ["I dq", "I вй", "Ш dq", "Ш вй"] && plain?.own(scores: [1, 2, 3, 4]) == [1, 2],
          "a word without a sign: four lines")
    check(pair?.edit(layout: "ru") == KeystrokeEdit(deleteCount: 7, text: "не знаю", layout: "ru"),
          "one edit over both words")
    check(pair?.replaced == "yt pyf.", "what it replaces")
    // Review fix 28 (№3): where the text cannot be read, what stands left of the first word is unknown (a reset leaves its
    // `startsAfterBoundary` false), so no pair: a false edit is worse than a miss.
    check(word("pyf.", .unreadable, history: "yt ", alternate: "знаю") != nil &&
          word("pyf.", .unreadable, history: "yt ", alternate: "знаю")?.pair(firstAlternate: physical) == nil &&
          word("pyf.", .unreadable, history: "yt ", alternate: "знаю")?.pair(firstAlternate: physical, known: true) != nil,
          "no pair where the text cannot be read, unless the line is known to begin there")
    // Review fix 28 (№1): its own switch, `pairWord.v1`.
    check(single?.pair(firstAlternate: physical, enabled: false) == nil && single?.pair(firstAlternate: physical, enabled: true) != nil,
          "a pair is not collected with its switch off")
    check(word("вщ", .read("ш вщ"), source: .ru, alternate: "do")?.pair(firstAlternate: physical)?.lines ==
          ["ш вщ", "ш do", "I вщ", "I do"], "Cyrillic typed for Latin words")
    check(word("pyf.", .read("Yt pyf."), alternate: "знаю")?.pair(firstAlternate: { $0 == "Yt" ? "Не" : nil })?
              .edit(layout: "ru") == KeystrokeEdit(deleteCount: 7, text: "Не знаю", layout: "ru"), "capitals as typed")

    // Only a first word of up to 3 letters with nothing before it on the line.
    check(word("pyf.", .read("Мне yt pyf."), alternate: "знаю")?.pair(firstAlternate: physical) == nil,
          "context before the first word")
    check(word("pyf.", .read("Hello yt pyf."), alternate: "знаю")?.pair(firstAlternate: physical) == nil,
          "a third word: the first one has context")
    check(word("pyf.", .read("Первая строка\nyt pyf."), alternate: "знаю")?.pair(firstAlternate: physical)?.lines.last == "не знаю", "the line is the context, an earlier line is not")
    check(word("pyf.", .read("that pyf."), alternate: "знаю")?.pair(firstAlternate: physical) == nil, "4 letters")
    check(word("pyf.", .read("yt  pyf."), alternate: "знаю")?.pair(firstAlternate: physical) == nil, "two spaces")
    check(word("pyf.", .read("y1 pyf."), alternate: "знаю")?.pair(firstAlternate: { _ in "н1" }) == nil, "a digit")
    check(word("pyf.", .read("yt pyf."), alternate: "знаю")?.pair(firstAlternate: { _ in nil }) == nil,
          "no other-layout form of the first word")
    check(word("pyf.", .read("yt pyf."), alternate: "знаю")?.pair(firstAlternate: { _ in "н" }) == nil,
          "a different length")
    check(word("pyf.", .read("не pyf."), alternate: "знаю")?.pair(firstAlternate: { _ in "yt" }) == nil,
          "a first word already in the other alphabet")
    check(word("pyf.", .read("yt pyf."), alternate: "знаю", code: true) == nil ||
          word("pyf.", .read("yt pyf."), alternate: "знаю", code: true)?.pair(firstAlternate: physical) == nil,
          "never in a code editor")
    check(word("pyf.", .unreadable, history: "", alternate: "знаю")?.pair(firstAlternate: physical) == nil,
          "no first word in the history")

    // `ShortWords`: words of the list stay as typed, the model is not asked. «не и» typed in Russian came out as `yt b` (the owner, 2026-12-28).
    for (first, second, alternate, source) in [("I", "do", "вщ", LayoutSource.en), ("it", "is", "шы", .en), ("ok", "go", "пщ", .en),
                                               ("не", "и", "b", .ru), ("а", "в", "d", .ru), ("я", "с", "c", .ru), ("мы", "вы", "ds", .ru), ("не", "еще", "tot", .ru)] {
        check(word(second, .read("\(first) \(second)"), source: source, alternate: alternate) == nil, "\(first) \(second): stays")
        check(word(second, .unreadable, history: first + " ", source: source, alternate: alternate) == nil, "\(first) \(second): stays where the text cannot be read")
    }
    // The same words typed in the other layout are converted, the model not asked either; where the text cannot be read too, after a click as well.
    let latin: [String: String] = ["ye": "ну", "yt": "не", "'nj": "это", "z": "я", "vs": "мы", "r": "к", "на": "yf", "lf": "да"]
    for (first, second, alternate, both) in [("ye", "b", "и", "ну и"), ("yt", "b", "и", "не и"), ("lf", "b", "и", "да и"), ("'nj", "yt", "не", "это не")] {
        for (field, history) in [(FieldText.read("\(first) \(second)"), ""), (.unreadable, first + " ")] {
            let pair = word(second, field, history: history, alternate: alternate)?.pair(firstAlternate: { latin[$0] })
            check(pair?.listed == true && pair?.edit(layout: "ru") == KeystrokeEdit(deleteCount: first.count + 1 + second.count, text: both, layout: "ru"), "\(first) \(second): \(both)")
        }
    }
    check(word("b", .read("ye b"), alternate: "и")?.pair(firstAlternate: { latin[$0] }, typed: "") == nil && word("b", .read("ye b"), alternate: "и")?.pair(firstAlternate: { latin[$0] }, typed: "ye ") != nil,
          "a first word typed before a click is not part of the edit")
    check(word("и", .read("- не и"), source: .ru, alternate: "b") == nil, "a dash is no word")
    check(word("yt", .read("jq yt"), alternate: "не")?.pair(firstAlternate: { _ in "ой" })?.listed == false, "`jq` is a command: the model decides")
    check(word("пше", .read("ща пше"), source: .ru, alternate: "git")?.pair(firstAlternate: { _ in "of" })?.listed == false, "«ща» is a word")
    let bare = word("b", .read("z b"), alternate: "и")?.pair(firstAlternate: { latin[$0] })
    check(bare != nil && bare?.listed == false, "two single letters: the model decides")
    let two = word("bltv", .read("vs bltv"), alternate: "идем")?.pair(firstAlternate: { latin[$0] })
    check(two?.listed == false && two?.firstFollows == true && two?.decide(scores: [0, 0, 0, 5]) == true, "«мы» with a longer word: the model decides, «мы» follows")
    check(word("her", .read("моих her"), alternate: "рук") != nil && word("her", .read("Две her"), alternate: "рук")?.pair(firstAlternate: { _ in nil }) == nil,
          "a word in both layouts is left to the model")
    check(word("и", .read("Он пришёл и"), source: .ru, alternate: "b") != nil, "further on in the line the model decides, as before")
    // Further on in the line a word of 2 or 3 letters goes by the list where it leaves no doubt; the model left `yt` as typed there.
    func further(_ typed: String, after line: String, source: LayoutSource = .en, alternate: String, code: Bool = false) -> [KeystrokeEdit?] {
        [(FieldText.read(line + typed), ""), (.unreadable, line)].map { field, history in
            word(typed, field, history: history, source: source, alternate: alternate, code: code)?.listedEdit(layout: "x")
        }
    }
    for (line, typed, alternate, source) in [("Но я ", "yt", "не", LayoutSource.en), ("Он понял ", "'nj", "это", .en), ("Мы там были, ", "yj", "но", .en), ("Проверь и ", "Yt", "Не", .en),
                                             ("Он сказал ", "yt/", "не.", .en), ("Открой и ", "пше", "git", .ru), ("I know ", "ше", "it", .ru)] {
        let edit = KeystrokeEdit(deleteCount: typed.count, text: alternate, layout: "x")
        check(edit != nil && further(typed, after: line, source: source, alternate: alternate) == [edit, edit], "\(line)\(typed): \(alternate), the model is not asked")
    }
    for (line, typed, alternate, source, why) in [("Это дело моих ", "her", "рук", LayoutSource.en, "a word in both layouts"), ("Сравни это ", "vs", "мы", .en, "`vs` is written among Russian words"),
                                                  ("Индексы i и ", "j,", "об", .en, "a letter and a comma"), ("Набери там `go ", "to`", "ещё", .en, "the end of a code span"),
                                                  ("Он пришёл ", "b", "и", .en, "a single letter"), ("Он пришёл ", "и", "b", .ru, "a word as typed"), ("I know what ", "is", "шы", .en, "an English word as typed"),
                                                  ("Мы пойдем ", "ljvjq", "домой", .en, "a longer word"),
                                                  ("kubectl get ", "ds", "вы", .en, "a command: no Russian word before it"), ("I know what ", "ns", "ты", .en, "an English line"),
                                                  ("Поставь на сервер brew install ", "yt", "не", .en, "a command in a Russian line"), ("Ну где же git ", "yf", "на", .en, "an English word before it")] {
        check(further(typed, after: line, source: source, alternate: alternate) == [nil, nil], "\(line)\(typed): \(why), the model decides")
    }
    // Names of the trade and abbreviations that people write on purpose after a Russian word too.
    for (typed, alternate) in [("ds", "вы"), ("ns", "ты"), ("ev", "ум"), ("cj", "со"), ("lf", "да"), ("pf", "за"), ("bp", "из"), ("ne", "ту"), ("nt", "те"), ("tk", "ел"),
                               ("tt", "ее"), ("dj", "во"), ("jr", "ок"), ("Ds", "Вы")] {
        check(further(typed, after: "Проверь там ", alternate: alternate) == [nil, nil], "Проверь там \(typed): the model decides")
    }
    for (typed, alternate) in [("афк", "far"), ("ру", "he"), ("ин", "by"), ("утм", "env"), ("утв", "end"), ("цу", "we"), ("сз", "cp")] {
        check(further(typed, after: "Я пока ", source: .ru, alternate: alternate) == [nil, nil], "Я пока \(typed): the model decides")
    }
    for line in ["", "Но ", "- Но ", "Первая строка тут\nНо "] { check(further("yt", after: line, alternate: "не") == [nil, nil], "«\(line)yt»: the first two words have their own rules") }
    check(further("yt", after: "let me see ", alternate: "не", code: true) == [nil, nil], "never in a code editor")
    for line in ["Открой там ~/", "Добавь туда --", "Смотри там a."] { check(further("yt", after: line, alternate: "не") == [nil, nil] , "\(line)yt stays as typed") }
    check(BoundaryWord(word: "yfv", field: .read("Это же yfv"), history: "", startsAfterBoundary: true, source: .en, alternate: "нам", boundary: " ", codeHost: false, whole: false)?.listedEdit(layout: "x") == nil,
          "the beginning of a longer word is not of the list")
    let what = word("xtve", .read("r xtve"), alternate: "чему")?.pair(firstAlternate: { latin[$0] })
    check(what?.listed == false && what?.firstFollows == true, "«к» goes with «чему»")
    let half = word("ыщкен", .read("не ыщкен"), source: .ru, alternate: "sorry")?.pair(firstAlternate: { _ in "yt" })
    check(half != nil && half?.decide(scores: [0, 0, 0, 50]) == false, "«не» is not made `yt`, however sure the model is")
    check(ShortWords.knows("Не", .ru) && ShortWords.knows("The", .en) && !ShortWords.knows("yt", .en), "capitals")
    if !failed.isEmpty { throw EarlyFailure(rule: failed.joined(separator: "; ")) }
    return count
}
