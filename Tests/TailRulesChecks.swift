import Decisions
import Foundation

/// T7.2 (capital after `.?!`), T7.3 (dash, «ёлочки», ellipsis) and T7.1 (the «.» → «?» job): the rules on the line typed so
/// far, which ends with the space just delivered. Only the word that ended at this space is looked at.
func checkTailRules() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    /// The line after the rules, nil if they leave it alone.
    func fixed(_ line: String, capitals: Bool = true, typography: Bool = true) -> String? {
        guard let change = TailRules.change(left: line, capitals: capitals, typography: typography) else { return nil }
        let characters = Array(line)
        let start = characters.count - 1 - change.old.count
        guard start >= 0, String(characters[start..<(characters.count - 1)]) == change.old else { return "BAD RANGE" }
        return String(characters[..<start]) + change.new + " "
    }

    // T7.2: the first letter of the next word after a sentence sign and a space.
    check(fixed("привет. как ") == "привет. Как ", "capital after a dot")
    check(fixed("привет. как дела ") == nil, "only the word that ended at this space")
    check(fixed("Это он? да ") == "Это он? Да ", "capital after ?")
    check(fixed("Ура! мы ") == "Ура! Мы ", "capital after !")
    check(fixed("Ура?! мы ") == "Ура?! Мы ", "capital after ?!")
    check(fixed("привет. «как ") == "привет. «Как ", "capital after an opening guillemet")
    check(fixed("привет. как ", capitals: false) == nil, "capitals off")
    check(fixed("привет, как ") == nil, "no capital after a comma")
    check(fixed("как ") == nil, "no capital at the start of the line")
    check(fixed("привет. Как ") == nil, "already a capital")
    check(fixed("он сказал: привет. iPhone ") == nil, "a word with a capital inside is left")
    check(fixed("Ну... и ") == nil, "no capital after an ellipsis")
    check(fixed("Ну… и ") == nil, "no capital after …")
    check(fixed("Мы пришли. я ") == "Мы пришли. Я ", "a one-letter word")
    check(fixed("hello. how ") == "hello. How ", "capital in English")
    // Exceptions.
    for abbreviation in ["т.е.", "т.к.", "т.п.", "т.д.", "др.", "г.", "гг.", "руб.", "коп.", "тыс.", "млн.", "см.", "ул.", "им.",
                         "напр.", "т.н.", "н.э.", "и.о.", "e.g.", "i.e.", "etc.", "vs.", "Mr.", "Dr.", "стр.", "рис."] {
        check(fixed("Это \(abbreviation) так ") == nil, "no capital after \(abbreviation)")
    }
    check(fixed("А. С. Пушкин ") == nil, "initials")
    check(fixed("Поэт А. пушкин ") == nil, "an initial before a name")
    check(fixed("Глава 1. введение ") == nil, "a numbered item")
    check(fixed("Это было в 2020. потом ") == nil, "a number before the dot")
    check(fixed("Зайди на example.com. потом ") == nil, "a site before the dot")
    check(fixed("Пиши на a@b.ru. потом ") == nil, "a mail address")
    check(fixed("Открой https://x.ru/a. потом ") == nil, "a link")
    check(fixed("Запусти make.sh. потом ") == nil, "a file name")
    check(fixed("Сначала. https://x.ru ") == nil, "a link as the next word")
    check(fixed("Сначала. user@x.ru ") == nil, "a mail address as the next word")
    check(fixed("Сначала. snake_case ") == nil, "code as the next word")
    check(fixed("Сначала. x.y ") == nil, "a dotted word as the next word")
    check(fixed("Сначала. 5 ") == nil, "a number as the next word")
    check(fixed("— Привет! — сказал ") == nil, "a dash in a dialogue")
    check(fixed("Привет. как,") == nil, "no space delivered: nothing")

    // T7.3: ` - ` between Russian words becomes ` — `.
    check(fixed("Москва - столица ") == "Москва — столица ", "dash between Russian words")
    check(fixed("Москва - столица ", typography: false) == nil, "typography off")
    check(fixed("Он - врач, ") == "Он — врач, ", "a comma after the right word")
    check(fixed("Он - врач,") == nil, "no space delivered: nothing")
    check(fixed("Я - студент ") == "Я — студент ", "a one-letter word before the dash")
    check(fixed("Это - он! ") == "Это — он! ", "a sign after the right word")
    check(fixed("Мне кто - то ") == nil, "кто - то is left to the model")
    check(fixed("Когда - нибудь ") == nil, "нибудь")
    check(fixed("Что - либо ") == nil, "либо")
    check(fixed("Он - таки ") == nil, "таки")
    check(fixed("Кое - что ") == nil, "кое - что")
    check(fixed("Из - за ") == nil, "из - за")
    check(fixed("Говори по - русски ") == nil, "по - русски")
    check(fixed("Бежал еле - еле ") == nil && fixed("Чуть - чуть ") == nil, "a doubled word is a hyphenated word")
    check(fixed("5 - 3 ") == nil, "numbers")
    check(fixed("Москва - 5 ") == nil, "a number to the right")
    check(fixed("hello - world ") == nil, "English words")
    check(fixed("Москва -столица ") == nil, "no space after the hyphen")
    check(fixed("Москва  - столица ") == nil, "two spaces")
    check(fixed("- столица ") == nil, "a list item")
    check(fixed("Москва — столица ") == nil, "already a dash")
    check(fixed("Москва - столица России ") == nil, "only when the right word just ended")

    // «ёлочки»: a pair of straight quotes in a line with Russian text.
    check(fixed("Он сказал \"привет\" ") == "Он сказал «привет» ", "quotes around a word")
    check(fixed("Он сказал \"привет мир\" ") == "Он сказал «привет мир» ", "quotes around two words")
    check(fixed("Он сказал \"привет\", ") == "Он сказал «привет», ", "a comma after the closing quote")
    check(fixed("Он сказал \"привет\", и ") == nil, "the comma word is not the last one")
    check(fixed("Вот \"это\", а ") == nil, "the pair ended earlier")
    check(fixed("\"Привет\" ") == "«Привет» ", "quotes at the start of the line")
    check(fixed("Вот (\"это\") ") == "Вот («это») ", "quotes in brackets")
    check(fixed("Он сказал \"привет\" ", typography: false) == nil, "typography off")
    check(fixed("He said \"hello\" ") == nil, "English text keeps its quotes")
    check(fixed("Он сказал \"привет ") == nil, "an unclosed quote")
    check(fixed("Он \"сказал\" \"привет\" ") == "Он \"сказал\" «привет» ", "only the pair that just closed")
    check(fixed("Он сказал \"\" ") == nil, "empty quotes")
    check(fixed("Он написал a\"b\" ") == nil, "a quote glued to a word is not an opening one")
    check(fixed("Набери \"ls -la\" ") == "Набери «ls -la» ", "a command in quotes is still a quotation")
    let long = "Он сказал \"" + String(repeating: "слово ", count: 12) + "конец\" "
    check(fixed(long) == nil, "a quotation longer than one edit is left")

    // The ellipsis.
    check(fixed("Ну... ") == "Ну… ", "three dots at the end of a word")
    check(fixed("Ну... ", typography: false) == nil, "typography off")
    check(fixed("...и ") == "…и ", "three dots at the start of a word")
    check(fixed("Что...? ") == "Что…? ", "a sign after")
    check(fixed("Ну.... ") == nil, "four dots are left")
    check(fixed("Ну.. ") == nil, "two dots are left")
    check(fixed("../src ") == nil, "a path")
    check(fixed("a...b ") == nil, "dots inside a word")
    check(fixed("https://x.ru/a... ") == nil, "a link")
    check(fixed("Ну... ", capitals: false) == "Ну… ", "capitals off does not stop typography")

    // The change.
    let change = TailRules.change(left: "привет. как ", capitals: true, typography: true)
    check(change?.old == "как" && change?.new == "Как", "the change covers the first changed letter to the end of the word")
    let dash = TailRules.change(left: "Москва - столица ", capitals: true, typography: true)
    check(dash?.old == "- столица" && dash?.new == "— столица", "the dash change")
    check(change?.pair != dash?.pair, "the pair names the rule and the place")

    // T7.1: the sentence the model scores, only the last one, as the harness's typed_dot.
    let job = QuestionMark.job(left: "Привет. Как дела. ")
    check(job?.lines == ["Как дела.", "Как дела?"], "the last sentence with a dot and with a question mark")
    check(job?.change.old == "." && job?.change.new == "?", "the dot is replaced")
    check(QuestionMark.job(left: "Как дела, друг. ")?.lines.first == "Как дела, друг.", "commas stay as typed")
    check(QuestionMark.job(left: "Первая строка\nкак дела. ")?.lines.first == "как дела.", "only the current line")
    check(QuestionMark.job(left: "Как дела.") == nil, "no space delivered")
    check(QuestionMark.job(left: "Ну... ") == nil, "an ellipsis is not a question")
    check(QuestionMark.job(left: "Как дела? ") == nil, "no dot, no job")
    check(QuestionMark.job(left: "How are you. ") == nil, "Russian only: the measure is Russian (T7.1 report)")
    check(QuestionMark.job(left: "Привет, 5. ") == nil, "a number before the dot")
    check(QuestionMark.job(left: "Это т.д. ") == nil, "an abbreviation")
    check(QuestionMark.job(left: "Я был там с А. ") == nil, "an initial")
    check(QuestionMark.job(left: "Пиши на a@b.ru. ") == nil, "an address")
    check(QuestionMark.job(left: "Открой x.ru. ") == nil, "a site")
    check(QuestionMark.job(left: "Запусти make.sh. ") == nil, "a file")
    check(QuestionMark.job(left: "Кто. ")?.lines == ["Кто.", "Кто?"], "one word")
    check(QuestionMark.job(left: String(repeating: "слово ", count: 40) + "конец. ") == nil, "a very long sentence")
    check(QuestionMark.threshold == 1, "t2 = 1 (build 34, open part of T7.1, Qwen 0.8B)")
    check(QuestionMark.replaces(scores: [-3.0, -1.9]), "S? clearly above S. replaces")
    check(!QuestionMark.replaces(scores: [-5.294, -5.284]), "a lead of 0.01 keeps the dot («проверь … что нет … запретов.»)")
    check(!QuestionMark.replaces(scores: [-2.0, -2.0]), "equal scores keep the dot (strictly above t2)")
    check(!QuestionMark.replaces(scores: [-2.0, -3.0]), "S? below S. keeps the dot")
    check(!QuestionMark.replaces(scores: [-2.0]), "no answer, no replacement")

    // The undo of any of them is the typo undo (⌥Z): the old letters come back over the new.
    if let change, let place = CommaPlace(typo: change, right: "", typed: "привет. как ", dropped: 0, place: "f|как"),
       let written = CommaPlace.edit([place], typed: "привет. как ", dropped: 0) {
        check(written.edit.deleteCount == 4 && written.edit.text == "Как ", "the edit erases from the changed letter")
        check(written.replace?.index == 8 && written.replace?.count == 3 && written.replace?.text == "Как", "the history follows")
        if let undo = CommaUndo(typo: place, edit: written.edit, at: .now) {
            let back = undo.edit(typed: "привет. Как ")
            check(back?.text == "как " && back?.deleteCount == 4, "⌥Z puts the old letters back")
        } else { check(false, "an undo is armed") }
    } else { check(false, "a place for the change") }

    // T5.2: a word of the personal dictionary keeps its first letter; the rest of the line is still fixed.
    let keepsMac: (String) -> Bool = { $0 == "макбук" }
    check(TailRules.change(left: "Привет. макбук ", capitals: true, typography: true, keepsAsTyped: keepsMac) == nil,
          "a personal word is not capitalised")
    check(TailRules.change(left: "Привет. макбук ", capitals: true, typography: true) != nil, "without the dictionary it is")
    check(TailRules.change(left: "Привет. как ", capitals: true, typography: true, keepsAsTyped: keepsMac) != nil,
          "other words are capitalised")

    // Round 2 (merge with 28): the memory of refusals, the power class, and one ⌥Z for one edit.
    let ctxA = TailRules.change(left: "привет. как ", capitals: true, typography: true)
    let ctxB = TailRules.change(left: "пока. как ", capitals: true, typography: true)
    check(ctxA != nil && ctxB != nil && ctxA?.pair != ctxB?.pair, "the pair names the place: the same word after another one is another place")
    check(ctxA?.pair == TailRules.change(left: "Привет. как ", capitals: true, typography: true)?.pair, "the pair ignores case")
    var refusals = TypoRefusals()
    if let ctxA, let ctxB {
        check(refusals.admits(ctxA.pair), "nothing refused yet")
        refusals.refuse(places: [TypoRefusals.place(pair: ctxA.pair)])
        check(!refusals.admits(ctxA.pair) && refusals.admits(ctxB.pair), "an undone capital is not made again there, but is elsewhere")
    }
    if let ctxA {
        let here = TailRules.scoped(pair: ctxA.pair, field: "f1"), there = TailRules.scoped(pair: ctxA.pair, field: "f2")
        refusals.refuse(places: [TypoRefusals.place(pair: here)])
        check(!refusals.admits(here) && refusals.admits(there) && TailRules.isTail(pair: here), "a refusal holds in its own field only")
    }
    check(TailRules.scoped(pair: "приет→привет", field: "f1") == "приет→привет", "a typo pair is not scoped")
    let qa = QuestionMark.job(left: "Как дела. "), qb = QuestionMark.job(left: "Где ты был. ")
    check(qa != nil && qb != nil && qa?.change.pair != qb?.change.pair, "the «?» pair names the sentence")
    check(TailRules.isTail(pair: ctxA?.pair ?? "") && TailRules.isTail(pair: qa?.change.pair ?? "") && !TailRules.isTail(pair: "а→б"),
          "a tail pair is told from a typo pair")
    check(TailRules.feature(ofPair: ctxA?.pair ?? "") == .rules && TailRules.feature(ofPair: qa?.change.pair ?? "") == .question &&
          TailRules.feature(ofPair: "приет→привет") == .typos, "the power class by the pair")
    let calm = PowerPolicy(lowPower: false, thermal: .nominal), saving = PowerPolicy(lowPower: true, thermal: .nominal)
    let hot = PowerPolicy(lowPower: false, thermal: .serious)
    func gate(_ power: PowerPolicy, _ feature: PowerPolicy.Feature, bundle: String? = "com.apple.TextEdit") -> String? {
        TypoFix.skip(enabled: true, power: power, feature: feature, pause: PausePolicy(), exclusions: AppExclusions(stored: nil),
                     bundle: bundle, at: Date())
    }
    check(gate(saving, .rules) == nil && gate(hot, .rules) == nil, "the rules work in Low Power Mode and on a hot Mac")
    check(gate(saving, .question) == "power" && gate(hot, .question) == "power" && gate(calm, .question) == nil, "«?» is paused with the models")
    check(gate(saving, .typos) == "power", "typos are paused")
    check(gate(calm, .rules, bundle: "com.microsoft.VSCode") == nil, "tail fixes in a code editor (decision 54)")
    check(gate(calm, .question, bundle: "com.apple.Terminal") == nil, "tail fixes in a terminal (decision 54)")
    var paused = PausePolicy()
    paused.pause(.hour, at: Date(), calendar: Calendar(identifier: .gregorian), timeZone: TimeZone(identifier: "America/Los_Angeles")!)
    check(TypoFix.skip(enabled: true, power: calm, feature: .rules, pause: paused, exclusions: AppExclusions(stored: nil),
                       bundle: "com.apple.TextEdit", at: Date()) == "pause", "a pause stops the rules")
    check(TypoFix.skip(enabled: true, power: calm, feature: .rules, pause: PausePolicy(), exclusions: AppExclusions(stored: ["com.apple.TextEdit"]),
                       bundle: "com.apple.TextEdit", at: Date()) == "excluded", "an excluded app gets no tail fix")
    // One ⌥Z, one edit: an open comma undo holds back the invisible fix of an earlier word, not the visible one at the caret.
    let now = ContinuousClock.now
    let commaUndo = CommaUndo(edit: KeystrokeEdit(deleteCount: 6, text: ", что ", layout: nil)!, indices: [2], places: ["p"], at: now)!
    check(TypoFix.blocksWrite(undo: nil, zPending: true, pair: ctxA?.pair ?? "", at: now), "a ⌥Z waiting holds back a capital too")
    check(TypoFix.blocksWrite(undo: commaUndo, pair: "приет→привет", at: now), "a comma undo holds back a typo fix")
    // Review r3 №2 (T5.2): only a typo's word is learned on undo, never the name of a tail fix.
    check(TypoRefusals.originals(in: [TypoRefusals.place(pair: ctxA?.pair ?? ""), TypoRefusals.place(pair: qa?.change.pair ?? "")]).isEmpty,
          "an undone capital or «?» teaches the dictionary nothing")
    check(TypoRefusals.originals(in: [TypoRefusals.place(pair: "привте→привет")]) == ["привте"], "an undone typo still does")
    // The language of the rules: Russian text only for the dash and the «ёлочки», a capital and «…» in any language.
    check(fixed("wait... ") == "wait… " && fixed("hello. how ") == "hello. How ", "ellipsis and capital are not Russian-only")
    check(fixed("hello - world ") == nil && fixed("He said \"hello\" ") == nil, "dash and quotes are not made in English")
    check(!TypoFix.blocksWrite(undo: commaUndo, pair: ctxA?.pair ?? "", at: now), "a comma undo does not hold back a capital")
    check(!TypoFix.blocksWrite(undo: commaUndo, pair: qa?.change.pair ?? "", at: now), "a comma undo does not hold back «?»")

    // Round 3 (review 30): units, search fields, a layout undo, a typo of the same space.
    for unit in ["кг.", "км.", "мм.", "мг.", "мл.", "мес.", "нед.", "просп.", "тов.", "св."] {
        check(fixed("Купи пять \(unit) картошки ") == nil, "no capital after \(unit)")
    }
    check(TailRules.isSearch(role: "AXTextField", subrole: "AXSearchField", roleDescription: nil), "a search field by its subrole")
    check(TailRules.isSearch(role: "AXTextField", subrole: nil, roleDescription: "search text field"), "a search field by its description")
    check(TailRules.isSearch(role: "AXTextField", subrole: nil, roleDescription: "Поле поиска"), "a Russian search field")
    check(TailRules.isSearch(role: "AXComboBox", subrole: nil, roleDescription: "combo box"), "a combo box (address bars)")
    check(!TailRules.isSearch(role: "AXTextArea", subrole: nil, roleDescription: "text area") &&
          !TailRules.isSearch(role: "AXTextField", subrole: "AXStandardTextField", roleDescription: "text field"), "an ordinary field")
    // The typo of the same space goes first; the tail waits for its result, by the key of its own space (merge review 29 №1).
    var outcome = TypoOutcome()
    let at0 = ContinuousClock.now, at1 = at0 + .milliseconds(1), at2 = at0 + .milliseconds(2)
    let fix = TypoOutcome.Write(old: "привте", new: "привет", right: " как")
    check(outcome.resolution(at: at0) == .free, "no typo job: the tail is free")
    outcome.begin(at0)
    check(outcome.resolution(at: at0) == .wait && outcome.resolution(at: at1) == .free, "a running job: wait, for its own space only")
    var skipped = outcome
    skipped.finish(at0)
    check(skipped.resolution(at: at0) == .free, "a job that found nothing: free")
    outcome.hand(at0, fix)
    check(outcome.resolution(at: at0) == .wait, "handed over: wait for the result")
    // The next space starts its own job: the first one is not forgotten.
    outcome.begin(at1)
    check(outcome.resolution(at: at0) == .wait && outcome.resolution(at: at1) == .wait, "the next space does not wipe the waiting one")
    outcome.begin(at2)
    outcome.finish(at1)
    check(outcome.resolution(at: at0) == .wait && outcome.resolution(at: at1) == .free, "each space has its own answer")
    var notWritten = outcome, written = outcome
    notWritten.result(at0, posted: false)
    written.result(at0, posted: true)
    check(notWritten.resolution(at: at0) == .free, "the typo was not written: the tail is written as it was")
    check(written.resolution(at: at0) == .written, "the typo was written: the tail of that space is not")
    written.finish(at0)
    check(written.resolution(at: at0) == .written, "a finished job keeps its written fix")
    var late = TypoOutcome()
    late.begin(at0)
    late.result(at0, posted: true)
    check(late.resolution(at: at0) == .wait, "a result nobody handed over changes nothing")
    // The tap's one pending write: a tail fix never pushes out a typo waiting there.
    check(!TypoFix.mayReplacePending(existing: "приет→привет", new: ctxA?.pair), "a tail fix does not displace a waiting typo")
    check(!TypoFix.mayReplacePending(existing: "приет→привет", new: qa?.change.pair), "«?» does not displace a waiting typo")
    check(TypoFix.mayReplacePending(existing: "приет→привет", new: "привте→привет"), "a newer typo does")
    check(TypoFix.mayReplacePending(existing: nil, new: ctxA?.pair) && TypoFix.mayReplacePending(existing: ctxA?.pair, new: qa?.change.pair),
          "commas and tail fixes are replaced as before")
    check(TypoFix.mayReplacePending(existing: ctxA?.pair, new: "приет→привет"), "a typo displaces a waiting tail fix")
    check(TypoFix.blocksWrite(undo: nil, layoutUndo: true, pair: ctxA?.pair ?? "", at: now), "no tail fix over an armed layout undo")
    check(TypoFix.blocksWrite(undo: nil, layoutUndo: true, pair: qa?.change.pair ?? "", at: now), "no «?» over an armed layout undo")
    check(!TypoFix.blocksWrite(undo: nil, layoutUndo: true, pair: "приет→привет", at: now), "a typo fix clears the layout undo as before (stage 6)")
    check(!TypoFix.blocksWrite(undo: nil, layoutUndo: false, pair: ctxA?.pair ?? "", at: now), "no layout undo: the tail fix may be written")
    // Decision 48 «just now»: the layout undo holds back a tail fix only at the space where the word was switched; at a later
    // space the fix is written and the undo is cleared (`layout undo cleared why=tail`).
    // typed: «привет. » (7) + the switched word «привет » (7) = 14; the undo covers the switched word and what came after.
    check(TypoFix.layoutUndoCovers(index: 7, typedCount: 14, correctedCount: 7, deliveredCount: 0), "the same space: the switched word is the tail fix's word")
    check(TypoFix.layoutUndoCovers(index: 7, typedCount: 17, correctedCount: 7, deliveredCount: 3), "the same space, keys typed meanwhile")
    check(!TypoFix.layoutUndoCovers(index: 14, typedCount: 24, correctedCount: 7, deliveredCount: 10), "a later space: the next word is past the switched one")
    check(!TypoFix.layoutUndoCovers(index: 21, typedCount: 28, correctedCount: 7, deliveredCount: 14), "a later sentence")
    check(TypoFix.layoutUndoCovers(index: 3, typedCount: 24, correctedCount: 7, deliveredCount: 10), "a fix that reaches back into the switched word")
    check(!TypoFix.layoutUndoOpen(until: now - .seconds(1), at: now) && TypoFix.layoutUndoOpen(until: now + .seconds(5), at: now) &&
          !TypoFix.layoutUndoOpen(until: nil, at: now), "a layout undo past its time blocks nothing")
    check(TypoFix.skipLabel(pair: ctxA?.pair ?? "") == "tail" && TypoFix.skipLabel(pair: "приет→привет") == "typo", "the log tells a tail skip from a typo skip")

    if !failed.isEmpty { throw NSError(domain: "TailRulesChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: failed.joined(separator: "; ")]) }
    return count
}
