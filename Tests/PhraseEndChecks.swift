import Decisions

/// Decision 61: the owner's sign ends the phrase, Enter does not, and the line is not forgotten by a key that writes nothing.
func checkPhraseEnd() throws -> Int {
    var count = 0
    var failed: [String] = []
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    func holds(_ sign: Character?, _ typed: String, _ modifiers: KeyModifiers = [], code: UInt16 = 44, allowed: Bool = true) -> Bool {
        let word = typed.split(separator: " ", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        return PhraseEnd.holds(sign: sign, code: code, modifiers: modifiers, typed: typed, word: word, allowed: allowed)
    }
    for sign: Character in [".", "?", "!", "…"] { check(holds(sign, "я думаю что он прав"), "«\(sign)» after a phrase is held") }
    check(holds("?", "что думаешь", .shift), "Shift types the sign")
    check(holds(".", "это я") && holds(".", "открой страницу в Chrome"), "«я» and a Latin word end a phrase too")
    check(!holds("\r", "я думаю что он прав") && !holds(nil, "я думаю что он прав"), "Enter is never held")
    check(!holds(",", "я думаю") && !holds(" ", "я думаю"), "nor a comma or a space here")
    check(!holds(".", "да") && !holds("!", "пароль"), "one word is no phrase")
    check(!holds(".", "версия 0") && !holds(".", "и т") && !holds(".", "ну и ладно."), "a number, an abbreviation, a sign after a sign")
    check(!holds(".", "git commit now") && !holds(".", "первая строка\nls -la src"), "not a Russian line")
    check(!holds(".", "я думаю что он прав", .command) && !holds(".", "я думаю что он прав", allowed: false), "not with ⌘, not where edits are off")

    check(!holds(".", "я открыл ghjdthz", code: 47), "the dot of the English layout may be «ю»")

    // Why a sign is not held.
    func why(_ typed: String, code: UInt16 = 44) -> String? {
        PhraseEnd.skip(code: code, typed: typed, word: typed.split(separator: " ", omittingEmptySubsequences: false).last.map(String.init) ?? "")
    }
    check(why("я думаю что он прав") == nil && why("это я") == nil, "a sign that is held has no reason")
    check(why("я открыл ghjdthz", code: 47) == "sign-dot" && why("ну и ладно.") == "sign-again", "the space or the sign before decides")
    check(why("версия 0") == "sign-mark" && why("он сказал «да»") == "sign-mark" && why("и т") == "sign-short", "after a number, a quote, one letter")
    check(why("привет") == "single-word" && why("git commit now") == "not-russian", "no phrase, no Russian line")

    // What is forgotten and what is not.
    func typed(_ text: String, into word: inout TypedWord) {
        for character in text { word.keyDown(code: character == " " ? 49 : 0, character: character, modifiers: []) }
    }
    var line = TypedWord()
    line.keyDown(code: 36, character: "\r", modifiers: [])
    typed("начинай работу", into: &line)
    check(line.keyDown(code: 8, character: "c", modifiers: .command) == .kept, "⌘C keeps the line")
    check(line.keyDown(code: 20, character: "3", modifiers: [.command, .shift]) == .kept &&
          line.keyDown(code: 20, character: "3", modifiers: [.command, .shift, .control]) == .kept, "a picture of the screen keeps it, to the clipboard too")
    typed(" используй субагентов", into: &line)
    check(line.history + line.text == "начинай работу используй субагентов" && line.originIntact, "and the word goes on where it was")
    for (code, character, modifiers) in [(9, "v", .command), (6, "z", .command), (0, "a", .command), (48, "\t", .command), (50, "`", .command), (8, "c", .control),
                                         (8, "c", [.command, .shift]), (21, "4", [.command, .shift]), (23, "5", [.command, .shift]), (8, "c", [.command, .option]), (123, " ", .option)] as [(UInt16, Character, KeyModifiers)] {
        var other = line
        check(other.keyDown(code: code, character: character, modifiers: modifiers) == .reset(.shortcut) && other.history.isEmpty,
              "key \(code) with \(modifiers.rawValue) ends it")
    }
    var long = TypedWord()
    long.keyDown(code: 36, character: "\r", modifiers: [])
    for _ in 0..<120 { typed("слово за словом ", into: &long) }
    check(long.originIntact && long.history.count == 1920, "a long message keeps its beginning")
    check(KeystrokeEdit(deleteCount: 256, text: "а", layout: nil, limit: KeystrokeEdit.phraseLimit) != nil &&
          KeystrokeEdit(deleteCount: 257, text: "а", layout: nil, limit: KeystrokeEdit.phraseLimit) == nil, "one edit is as short as before")

    // A suggestion taken: the line goes on with it (decision 63).
    var offered = TypedWord()
    offered.keyDown(code: 36, character: "\r", modifiers: [])
    typed("закрой окно чт", into: &offered)
    offered.accepted("обы не было сквозняков")
    check(offered.history == "закрой окно чтобы не было сквозняков" && offered.text.isEmpty && offered.originIntact, "the line is not forgotten")
    check(offered.last == "сквозняков", "a sign right after a suggestion ends the phrase")
    check(PhraseEnd.holds(sign: ".", code: 44, modifiers: [], typed: offered.history, word: String(offered.last), allowed: true), "and is held")
    typed(" спасибо", into: &offered)
    check(offered.history + offered.text == "закрой окно чтобы не было сквозняков спасибо", "and goes on after it")
    check(offered.last == "спасибо", "the word being typed")
    typed(" ", into: &offered)
    check(offered.last.isEmpty, "nothing after a space")

    // ⌘Tab and back.
    let now = ContinuousClock.now
    func left(_ change: (inout LeftLine) -> Void) -> TypedWord? {
        var lines = LeftLine()
        lines.tab(app: "herdr", word: line, at: now)
        change(&lines)
        return lines.back(app: "herdr", at: now + .seconds(60))?.word
    }
    check(left { _ in }?.history == line.history, "the line is given back")
    check(left { $0.touch(app: "chrome"); $0.touch(app: "chrome"); $0.tab(app: "chrome", word: TypedWord(), at: now) }?.text == line.text,
          "typing and clicking elsewhere do not matter if he comes back with ⌘Tab")
    check(left { $0.touch(app: "chrome") } == nil, "coming back with a click, or a key typed before the way back is reported: never without that key")
    check(left { $0.touch(app: "herdr") } == nil, "a key or a click there first: the line begins anew")
    check(left { $0.drop(app: "herdr"); $0.tab(app: "chrome", word: TypedWord(), at: now) } == nil, "back in another window: not given to a later one either")
    check(left { $0.tab(app: "herdr", word: TypedWord(), at: now + .seconds(400)); $0.tab(app: "x", word: TypedWord(), at: now) } == nil, "kept no longer than its time")
    var lines = LeftLine()
    lines.tab(app: "herdr", word: line, at: now)
    check(lines.back(app: "chrome", at: now) == nil && lines.back(app: "herdr", at: now + LeftLine.limit) == nil, "another app; too late")
    lines.tab(app: "herdr", word: line, at: now)
    check(lines.back(app: "herdr", at: now) != nil && lines.back(app: "herdr", at: now) == nil, "once")
    lines.tab(app: "herdr", word: TypedWord(), at: now)
    lines.tab(app: "bank", word: line, secret: true, at: now)
    check(lines.back(app: "herdr", at: now) == nil && lines.back(app: "bank", at: now) == nil && lines.isEmpty, "nothing was typed; nothing secret is kept")

    // Another app came to the front with no ⌘Tab (a gesture, a window of the system). Every danger of build 41 is a case here: given back only as it stands on the screen.
    let text = line.history + line.text, second = Duration.seconds(1)
    /// Left at 10 s, told to be in front again at 60 s.
    func gone(seen: Bool = true, word: TypedWord? = nil, secret: Bool = false, reported: Duration = .seconds(60), _ change: (inout LeftLine) -> Void = { _ in }) -> TypedWord? {
        var lines = LeftLine()
        lines.touch(app: "herdr", at: now + second * 9.8)
        lines.leave(app: "herdr", word: word ?? line, secret: secret, at: now + second * 10)
        change(&lines)
        return lines.back(app: "herdr", at: now + reported + .milliseconds(300), reported: now + reported, seen: seen)?.word
    }
    check(gone()?.history == line.history && gone()?.text == line.text, "seen on the screen as it was left: given back, the last key before leaving does not matter")
    check(gone(seen: false) == nil, "not seen, or something else stands there")
    check(gone { $0.touch(app: "chrome", at: now + second * 30); $0.touch(app: "chrome", at: now + second * 58.9) } != nil, "typing and clicking in another app, over a second ago")
    check(gone { $0.touch(app: "chrome", at: now + second * 59.8) } == nil, "a click on its window or a key just before the way back is reported may be its own")
    check(gone { $0.touch(app: "chrome", at: now + second * 60.1) } == nil, "a key typed since, whatever app it is laid to")
    check(gone { $0.touch(app: "herdr", at: now + second * 20) } == nil, "a key or a click in that app")
    check(gone { $0.drop(app: "herdr") } == nil, "back in another window or pane: not given to a later one either")
    check(gone(reported: LeftLine.limit + second * 10) == nil, "too late")
    check(gone(word: TypedWord()) == nil && gone(secret: true) == nil, "nothing typed; typed where it is secret")
    var torn = TypedWord()
    typed("при", into: &torn)
    torn.reset(.focus, late: true)
    typed("вет", into: &torn)
    check(torn.partial && gone(word: torn) == nil, "a word begun in another window")
    check(gone { _ = $0.back(app: "herdr", at: now + second * 40, reported: now + second * 40, seen: false) } == nil, "once, also if it was not seen")
    check(gone { $0.tab(app: "chrome", word: TypedWord(), at: now + second * 50) } != nil && gone(seen: false) { $0.tab(app: "chrome", word: TypedWord(), at: now + second * 50) } == nil,
          "back with ⌘Tab: it must be seen too")
    check(gone { $0.leave(app: "herdr", word: TypedWord(), at: now + second * 11) } != nil, "the same leaving told twice")
    func needs(_ change: (inout LeftLine) -> Void) -> String? {
        var lines = LeftLine()
        change(&lines)
        return lines.kept(app: "herdr")?.mustShow
    }
    check(needs { $0.leave(app: "herdr", word: line, at: now) } == text && needs { _ in } == nil, "what must be on the screen")
    check(needs { $0.tab(app: "herdr", word: line, at: now) } == nil && needs { $0.tab(app: "herdr", word: line, at: now); $0.leave(app: "herdr", word: TypedWord(), at: now + second) } == nil,
          "⌘Tab there and back: as before, nothing is looked at")
    check(needs { $0.tab(app: "herdr", word: line, at: now); $0.touch(app: "chrome", at: now + second) } == text, "left with ⌘Tab, back in some other way: it must be seen")

    // ⌘Tab to the browser, a click back into another pane, ⌘Tab away at once and back again: the click was reported on the app before, and the second ⌘Tab forgets it.
    for told in [true, false] {
        var hasty = LeftLine()
        hasty.tab(app: "herdr", word: line, at: now)
        hasty.touch(app: "chrome", at: now + second)
        if told { hasty.reported(app: "herdr", at: now + second + .milliseconds(100)) }
        hasty.tab(app: "chrome", word: TypedWord(), at: now + second * 2)
        check((hasty.back(app: "herdr", at: now + second * 3, reported: now + second * 3) == nil) == told, "a click just before the app came to the front may have been its own: told \(told)")
    }
    var calm = LeftLine()
    calm.tab(app: "herdr", word: line, at: now)
    calm.reported(app: "herdr", at: now + second)
    check(calm.back(app: "herdr", at: now + second * 2, reported: now + second)?.word.text == line.text, "⌘Tab there and back with nothing pressed: given back")
    // The screen is read for up to a few seconds: by then another line of that app may be the one that is kept.
    var two = LeftLine(), other = TypedWord()
    typed("другая строка", into: &other)
    two.leave(app: "herdr", word: line, run: 1, at: now)
    let looked = two.kept(app: "herdr")
    two.leave(app: "herdr", word: other, run: 2, at: now + second * 3)
    check(looked?.run == 1 && looked?.mustShow == text && two.back(app: "herdr", run: 1, at: now + second * 4, reported: now + second * 2, seen: true) == nil, "what was seen is the line before: the new one is not given back for it")
    two.drop(app: "herdr", run: 1)
    check(two.back(app: "herdr", run: 2, at: now + second * 9, reported: now + second * 8, seen: true)?.word.text == other.text, "nor forgotten because the one before was not seen")

    // Which place a line is looked for in, whatever is told of the apps in front while it is (live 2026-12-29: no line came back in Herdr, and nothing said why).
    var places = LeftPlaces<String>()
    places.leave(1, "herdr", at: now)
    check(places.comeBack(1) == .look("herdr"), "back: its place")
    check(places.comeBack(1) == .looking, "told twice that it is in front: the look goes on")
    places.leave(1, "another", at: now + second)
    check(places.comeBack(2) == .unknown && places.comeBack(1) == .look("herdr"), "TypeTune or a window of the system in front for a moment: looked for again, in the same place")
    places.ended(1)
    check(places.comeBack(1) == .unknown, "given back or refused: once")
    places.ended(1)
    places.leave(1, "new", at: now)
    places.leave(1, "newer", at: now + second)
    check(places.comeBack(1) == .look("newer"), "left again, for a panel and then for another app: where it was last")
    places.ended(1)
    places.leave(1, "old", at: now)
    places.expire(at: now + LeftLine.limit)
    check(places.comeBack(1) == .unknown, "kept no longer than the line")

    // Every refusal has its code.
    func refusal(run: Int = 3, seen: Bool = true, _ change: (inout LeftLine) -> Void = { _ in }) -> String? {
        var lines = LeftLine()
        lines.leave(app: "herdr", word: line, run: 3, at: now)
        change(&lines)
        return lines.refusal(app: "herdr", run: run, at: now + second * 6, reported: now + second * 5, seen: seen)
    }
    check(refusal() == nil, "nothing against it")
    check(refusal { $0.touch(app: "herdr", at: now + second) } == "back-key" && refusal { $0.touch(app: "chrome", at: now + second * 4.5) } == "back-key", "a key or a click")
    check(refusal(run: 4) == "back-key", "another line is kept by now")
    check(refusal(seen: false) == "back-text", "not seen")
    check(["back-key", "back-text", "back-place", "back-window", "back-silent", "back-pane", "back-unread", "back-again", "back-busy"].allSatisfy { WhyLog.knows($0) && !WhyLog.isNews(.refused($0)) }, "with words, and for the recording alone")

    // What the owner took back stays so in the line that is given back.
    var phrase = PhraseLine()
    _ = phrase.begin(key: "f", run: 1, line: "я думаю что он ", older: 0)
    phrase.stepped(line: "Я думаю, что он ", settled: 3)
    phrase.takenBack()
    _ = phrase.begin(key: "f", run: 1, line: "я думаю что он ", older: 0)
    check(phrase.returned(was: 0, run: 5) == nil, "the line of an earlier message is not this one")
    phrase = phrase.returned(was: 1, run: 5) ?? PhraseLine()
    let back = phrase.begin(key: "f", run: 5, line: "я думаю что он прав ", older: 0)
    check(back.locked == 4 && back.settled == 4, "the undone words are not opened again after ⌘Tab")
    // So do the signs inside it (review 52 №1): left and given back with ⌘Tab, and in any other way.
    func dash(_ own: inout OwnCommas, _ line: String, _ odd: Double, run: Int) -> String {
        guard let asked = OwnCommas.question(line) else { return line }
        let dash = asked.words.map { $0.lowercased() == "главное" ? odd : 0 }
        return own.apply(to: line, first: asked.first, odds: [.comma: dash.map { _ in 0 }, .dash: dash], terminal: false, key: "f", run: run, older: 0, final: false)
    }
    for tab in [true, false] {
        /// The line of run 3 left and given back as run 7.
        func away(_ own: OwnCommas) -> OwnCommas? {
            var lines = LeftLine()
            if tab { lines.tab(app: "herdr", word: line, run: 3, at: now) } else { lines.leave(app: "herdr", word: line, run: 3, at: now) }
            return lines.back(app: "herdr", run: 3, at: now + .seconds(20), reported: now + .seconds(20), seen: !tab).flatMap { own.returned(was: $0.run, run: 7) }
        }
        let how = tab ? "⌘Tab" : "no ⌘Tab", typed = "самое главное это результат ", ours = "самое главное — это результат "
        var own = OwnCommas()
        check(dash(&own, typed, 0.99, run: 3) == ours, "a dash of ours")
        var undone = own
        undone.takenBack()
        undone = away(undone) ?? OwnCommas()
        check(dash(&undone, typed + "и ", 0.99, run: 7) == typed + "и ", "\(how): taken back with ⌥Z, it does not come again")
        var twice = own
        for _ in 0..<2 { _ = dash(&twice, typed, 0.99, run: 3) }
        twice = away(twice) ?? OwnCommas()
        check(dash(&twice, typed + "и ", 0.99, run: 7) == typed + "и ", "\(how): removed twice")
        var wrong = away(own) ?? OwnCommas()
        check(dash(&wrong, ours + "и ", 0.05, run: 7) == typed + "и ", "\(how): a sign of ours is still ours to take away")
        check(own.returned(was: 2, run: 7) == nil, "the signs of an earlier message are not of this one")
    }
    let app = try String(contentsOfFile: "Sources/TypeTuneApp/SystemMode.swift", encoding: .utf8)
    check(app.contains("LeftTarget(target: target, phrase: phraseLine, signs: ownCommas, panel: panel)") && app.contains("if let signs = left.signs.returned(was: was, run: run) { self?.ownCommas = signs }"),
          "the app keeps them with the line it leaves")

    let words = PhraseFix.whole("ем", "ом", after: "как прошла встреча с врач")
    check(PhraseFix.replaced(in: words.old, by: words.new).map { $0.old + "→" + $0.new } == ["врачем→врачом"], "a refusal names whole words")

    // The phrase at its sign: only its own sentence, no sign of ours.
    let marks = PhraseFix.Allowed(marks: false)
    func ended(_ line: String, _ settled: Int, _ answer: String) -> String? {
        PhraseFix.job(line: line, settled: settled, final: true).flatMap { PhraseFix.apply(answer, to: $0, allowed: marks) }?.line
    }
    check(ended("я думаю что он прав", 0, "Я думаю, что он прав?") == "Я думаю, что он прав", "the model's «?» is not written")
    check(ended("я уже дома ты скоро", 0, "Я уже дома. Ты скоро?") == "Я уже дома ты скоро", "nor a stop between sentences")
    check(PhraseFix.job(line: "Я дома, все хорошо. а ты где", settled: 4, final: true)?.begun == "Я дома, все хорошо", "the sentence before is not opened again")
    // Not held (the model was busy): the sentence is finished at the space after its sign.
    check(PhraseFix.job(line: "я думаю что он прав. ", settled: 0)?.goal == 5, "with the sign no word is waited for")
    check(PhraseFix.job(line: "я думаю что он прав. а ты ", settled: 0)?.goal == 5, "nor later")
    check(PhraseFix.job(line: "я думаю что он прав ", settled: 0)?.goal == 3, "without it two are, as before")
    guard failed.isEmpty else { throw PhraseEndFailure(failed: failed) }
    return count
}

private struct PhraseEndFailure: Error { let failed: [String] }
