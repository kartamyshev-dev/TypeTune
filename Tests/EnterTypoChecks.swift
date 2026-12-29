import Decisions
import Foundation

private struct EnterTypoFailure: Error { let failed: [String] }

/// Build 35: the last words of a message are checked at Enter.
func checkEnterTypo() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    guard let forms = WordForms(contentsOf: URL(fileURLWithPath: "Words/ru.bin")) else { throw EnterTypoFailure(failed: ["no Words/ru.bin"]) }
    func jobs(_ text: String, whole: Bool = true, keeps: (String) -> Bool = { _ in false }, decided: (String) -> Bool = { _ in false }) -> [EnterTypo.Job] {
        EnterTypo.jobs(text: text, wholeStart: whole, forms: forms, common: common, keeps: keeps, decided: decided)
    }
    let common: (String) -> Bool = { $0 != "приброшен" }
    /// The model's answer for the checks: `wanted` wins by 12, everything else loses.
    func scores(_ job: EnterTypo.Job, _ wanted: String) -> [Double] { job.lines.map { $0.contains(wanted) ? -8 : -20 } }

    let owner = "Обсуди задачу и преложи решение."
    let found = jobs(owner)
    check(found.count == 1 && found[0].lines[0] == owner && found[0].lines.contains("Обсуди задачу и предложи решение."), "the word before the last, with the last to its right")
    let fixed = EnterTypo.apply(found, scores: found.map { scores($0, "предложи") }, to: owner) { _ in true }
    check(fixed.text == "Обсуди задачу и предложи решение." && fixed.pairs == ["преложи→предложи"], "corrected: \(fixed)")
    check(EnterTypo.edit(from: owner, to: fixed.text, layout: nil) == KeystrokeEdit(deleteCount: 13, text: "дложи решение.", layout: nil),
          "one edit from the first difference to the caret")
    // The last word, with and without a sign.
    for (typed, right) in [("кнопка меняет раскадку", "кнопка меняет раскладку"), ("кнопка меняет раскадку.", "кнопка меняет раскладку.")] {
        let job = jobs(typed)
        check(job.count == 1 && EnterTypo.apply(job, scores: job.map { scores($0, "раскладку") }, to: typed) { _ in true }.text == right, "the last word: \(typed)")
    }
    // A word only the big dictionary has needs a clearly longer lead: 18.7 against 15.4 (0.8B, 2026-12-27) is not enough.
    let rare = jobs("до сервера пррброшен туннель")
    let near = rare.map { job in job.lines.map { $0.contains("приброшен") ? -5.3 : $0.contains("проброшен") ? -8.6 : -27 } }
    check(EnterTypo.apply(rare, scores: near, to: "до сервера пррброшен туннель") { _ in true }.text == "до сервера проброшен туннель", "the usual word wins over a rare one")
    // Two in one message.
    let two = "до сервера пррброшен тунель"
    let both = jobs(two)
    check(both.count == 2, "both unknown words")
    if both.count == 2 {
        let done = EnterTypo.apply(both, scores: [scores(both[0], "туннель"), scores(both[1], "проброшен")], to: two) { _ in true }
        check(done.text == "до сервера проброшен туннель", "both corrected: \(done.text)")
        check(EnterTypo.apply(both, scores: [nil, scores(both[1], "проброшен")], to: two) { _ in true }.text == "до сервера проброшен тунель", "one not scored in time stays")
    }
    let weak = jobs(owner)
    check(EnterTypo.apply(weak, scores: weak.map { job in job.lines.map { $0.contains("предложи") ? -14 : -20 } }, to: owner) { _ in true }.text == owner,
          "a lead that is enough while typing is not at Enter")
    for word in ["пофикси", "спарси", "зарефактори", "запушь", "смержи", "задеплой", "закоммить", "залогинься", "загугли"] {
        check(jobs("\(word) это").isEmpty && jobs("потом \(word)").isEmpty, "a request stays a request: \(word)")
    }
    check(jobs("встреча в 12:30, преложи тему").count == 1, "a time is ordinary text")
    check(jobs("обнови нейронку").isEmpty && jobs("спроси у соннета").isEmpty && jobs("надо смержить ветку").isEmpty, "work talk is known")
    // Nothing to wait for.
    check(jobs("Привет, как дела у тебя").isEmpty && jobs("новый промпт для агента").isEmpty, "known words: no job")
    check(jobs("запусти kubectl apply").isEmpty && jobs("смотри ghbdtn").isEmpty && jobs("версия 0.8В").isEmpty && jobs("АБВ ГДЕ").isEmpty, "Latin, numbers, capitals")
    check(jobs("преложи", whole: false).isEmpty && !jobs("преложи").isEmpty, "the first token of an unknown start may be the end of a word")
    check(jobs(owner, keeps: { $0 == "преложи" }).isEmpty, "a word of the owner's")
    check(jobs(owner, decided: { $0 == "Обсуди задачу и преложи" }).isEmpty, "decided while typing")
    check(EnterTypo.apply(found, scores: found.map { scores($0, "предложи") }, to: owner) { _ in false }.text == owner, "a fix undone before")
    check(EnterTypo.apply(found, scores: found.map { $0.lines.map { _ in -10 } }, to: owner) { _ in true }.text == owner, "the model does not prefer another word")
    let first = "первая строка\nпреложи"
    let second = jobs(first)
    check(EnterTypo.apply(second, scores: second.map { scores($0, "предложи") }, to: first) { _ in true }.text == "первая строка\nпредложи", "only the current line")
    check(jobs("преложи " + String(repeating: "слово ", count: 12) + "да").isEmpty, "too far left for one edit")
    // Review of build 35. Telegram turns `--` and `:-)` into one symbol while they are typed: an edit that erases over them would be one key
    // short and spoil the text. Nothing left of such a sign is touched; what is right of it still is.
    for text in ["Изучи и преложи вариант -- срочно", "Изучи и преложи решение :-)", "преложи вариант ;-) быстро", "преложи вариант << тут", "преложи так... вот", "Изучи и преложи вариант--срочно", "преложи вариант--"] {
        check(jobs(text).isEmpty, "not over a sign an app may replace: \(text)")
    }
    check(jobs("Вариант -- и преложи").count == 1, "right of it: yes")
    // A word split by a space: the join takes both halves, the fix of the left half must not be applied as well.
    let split = "проверь настр ойки"
    let halves = jobs(split)
    check(halves.count == 2, "both halves are unknown")
    if halves.count == 2 {
        let joined = EnterTypo.apply(halves, scores: [scores(halves[0], "настройки"), halves[1].lines.indices.map { $0 == 1 ? -1 : -20 }], to: split) { _ in true }
        check(EnterTypo.apply([halves[1]], scores: [halves[1].lines.indices.map { $0 == 1 ? -1 : -20 }], to: split) { _ in true }.text != split,
              "the left half alone could be corrected too")
        check(joined.text == "проверь настройки", "joined once: \(joined.text)")
    }
    // The first token of an unknown start may be the end of a word: no join reaches into it.
    let blind = "не навижу"
    let reach = jobs(blind, whole: false)
    check(EnterTypo.apply(reach, scores: reach.map { scores($0, "ненавижу") }, to: blind) { _ in true }.text == blind, "no join into a cut first token")
    check(jobs("это дааа").isEmpty && jobs("ну щас").isEmpty && jobs("вот кек").isEmpty, "stretched and very short words are left alone at Enter")
    // The memory of an undone fix does not depend on the sign after the word.
    var refusals = TypoRefusals()
    if let undone = TypoFix.change(head: "кнопка меняет раскадку", candidate: "кнопка меняет раскладку"),
       let signed = TypoFix.change(head: "кнопка меняет раскадку.", candidate: "кнопка меняет раскладку.") {
        refusals.refuse(places: [TypoRefusals.place(pair: undone.pair)])
        check(undone.pair == "раскадку→раскладку" && !refusals.admits(signed.pair), "undone while typing, refused at the end of a message: \(signed.pair)")
    } else { check(false, "two changes") }
    // The whole Enter in the order of `decideEnter`: layout, typos, commas; the one edit gives exactly the final text.
    let typed = "Я думаю что надо преложить ghbdtn"
    let layoutEdit = KeystrokeEdit(deleteCount: 6, text: "привет", layout: "ru")!
    let switched = String(typed.dropLast(layoutEdit.deleteCount)) + layoutEdit.text
    let last = jobs(switched)
    let corrected = EnterTypo.apply(last, scores: last.map { scores($0, "предложить") }, to: switched) { _ in true }.text
    let gaps = TypingComma.sentence(left: corrected, end: .enter) { _ in false }.filter { $0.prefix == "Я думаю" }
    if let commaEdit = TypingComma.edit(gaps) {
        let final = String(corrected.dropLast(commaEdit.deleteCount)) + commaEdit.text
        let one = EnterTypo.edit(from: typed, to: final, layout: layoutEdit.layout)
        check(final == "Я думаю, что надо предложить привет" && one.map { String(typed.dropLast($0.deleteCount)) + $0.text } == final && one?.layout == "ru",
              "layout, typo and comma in one edit: \(final)")
    } else { check(false, "a comma gap in the corrected text") }
    // Layout, typos and commas become one edit.
    check(EnterTypo.edit(from: "Я думаю что ghbdtn", to: "Я думаю, что привет", layout: "ru") ==
          KeystrokeEdit(deleteCount: 11, text: ", что привет", layout: "ru"), "all of it in one edit")
    check(EnterTypo.edit(from: "да", to: "да", layout: nil) == nil, "no difference, no edit")
    if !failed.isEmpty { throw EnterTypoFailure(failed: failed) }
    return count
}
