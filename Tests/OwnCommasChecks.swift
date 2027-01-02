import Decisions
import Foundation

private struct OwnCommasFailure: Error { let failed: [String] }

/// Decision 66: commas put and taken back as the words come, and the pieces the comma model reads.
func checkOwnCommas() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    /// - odds: by the word after which the comma would stand; the others 0.
    /// - dash, colon: the same for them; both nil: they are switched off.
    func step(_ own: inout OwnCommas, _ line: String, _ odds: [String: Double], dash: [String: Double]? = nil, colon: [String: Double]? = nil,
              terminal: Bool = false, older: Int = 0, final: Bool = false, run: Int = 0, reopened: Int = 0, moved: Bool = false) -> String {
        guard let asked = OwnCommas.question(line) else { return line }
        func all(_ odds: [String: Double]) -> [Double] { asked.words.map { odds[$0.lowercased()] ?? 0 } }
        var signs = [OwnCommas.Mark.comma: all(odds)]
        if dash != nil || colon != nil { (signs[.dash], signs[.colon]) = (all(dash ?? [:]), all(colon ?? [:])) }
        return own.apply(to: line, first: asked.first, odds: signs, terminal: terminal, key: "k", run: run, reopened: reopened, moved: moved, older: older, final: final)
    }
    var own = OwnCommas()
    check(step(&own, "думаю что ", ["думаю": 0.95]) == "думаю, что ", "as soon as the next word is there")
    check(step(&own, "думаю, что он ", ["думаю": 0.6]) == "думаю, что он ", "it does not come and go")
    check(step(&own, "думаю, что он придет ", ["думаю": 0.1]) == "думаю что он придет ", "taken back when the words that came speak against it")
    own = OwnCommas()
    check(step(&own, "логи сейчас ", ["логи": 0.8]) == "логи сейчас ", "one word after it: the model must be sure")
    check(step(&own, "логи сейчас пишет ", ["логи": 0.75]) == "логи, сейчас пишет ", "two words: less so")
    own = OwnCommas()
    check(step(&own, "логи, сейчас приложение ", ["логи": 0.01]) == "логи, сейчас приложение ", "the owner's comma stays")
    own = OwnCommas()
    check(step(&own, "купи хлеб молоко", ["хлеб": 0.55], final: true) == "купи хлеб, молоко", "at the sign no more words are waited for")
    check(step(&own, "купи хлеб молоко ", ["хлеб": 0.55]) == "купи хлеб молоко ", "before it they are")
    own = OwnCommas()
    _ = step(&own, "думаю что он ", ["думаю": 0.99])
    check(step(&own, "думаю что он ", ["думаю": 0.99]) == "думаю, что он ", "typed again without it: put once more")
    check(step(&own, "думаю что он ", ["думаю": 0.99]) == "думаю что он ", "removed twice: the owner does not want it")
    check(step(&own, "думаю что он ", ["думаю": 0.99], run: 1) == "думаю, что он ", "a new line")
    own = OwnCommas()
    _ = step(&own, "думаю что он ", ["думаю": 0.99])
    own.takenBack()
    check(step(&own, "думаю что он ", ["думаю": 0.99]) == "думаю что он ", "after ⌥Z the line stays")
    check(step(&own, "думаю что он знает где ", ["думаю": 0.99, "знает": 0.99]) == "думаю что он знает, где ", "and goes on after it")
    own = OwnCommas()
    check(step(&own, "Старое слово думаю что ", ["слово": 0.99, "думаю": 0.99], older: 2) == "Старое слово, думаю, что " || step(&own, "Старое слово думаю что ", ["слово": 0.99, "думаю": 0.99], older: 3) == "Старое слово думаю что ", "words before the click are not touched")
    // Review 46 №1: he went back and typed the comma himself; the words were joined before ours.
    own = OwnCommas()
    _ = step(&own, "думаю что он ", ["думаю": 0.99])
    check(step(&own, "думаю, что он придет ", ["думаю": 0.01], reopened: 1) == "думаю, что он придет ", "typed by the owner in the same place: his")
    own = OwnCommas()
    _ = step(&own, "на счет денег думаю что ", ["думаю": 0.99])
    check(step(&own, "Насчет денег, думаю, что он ", ["денег": 0.01, "думаю": 0.01], moved: true) == "Насчет денег, думаю, что он ", "the places moved: nothing is taken back")
    do {
        // Review 2027-01-01 №7: a long line is read by its last 512 characters. The places go with the words: ours is still ours, the owner's comma at its old number stays.
        var mine = OwnCommas()
        let head = "альфа бета гамма дельта эпсилон " + String(repeating: "слово ", count: 62), ends = "ну если он успеет пусть например позвонит "
        let whole = step(&mine, head + ends, ["успеет": 0.99])
        check(whole == head + "ну если он успеет, пусть например позвонит ", "ours is put: \(whole.suffix(45))")
        let cut = String(whole.dropFirst("альфа бе".count)).replacingOccurrences(of: "например", with: "например,")
        check(step(&mine, cut, ["успеет": 0.5, "например": 0.1]) == cut, "the line has lost its front: the owner's comma stays")
        check(step(&mine, cut, ["успеет": 0.01, "например": 0.01]) == cut.replacingOccurrences(of: "успеет,", with: "успеет"), "and ours is still taken back")
        mine = OwnCommas()
        _ = step(&mine, head + ends, ["успеет": 0.99])
        let other = "совсем другой длинный текст тут " + String(repeating: "строка ", count: 60) + "ну если он успеет, пусть придет "
        check(step(&mine, other, ["успеет": 0.01]) == other, "another text in its place: its comma is the owner's")
    }
    // №2: a gap too far back is left.
    own = OwnCommas()
    let long = "думаю что " + String(repeating: "слово ", count: 40)
    check(step(&own, long, ["думаю": 0.99]) == long, "too far back to be written")
    own = OwnCommas()
    check(step(&own, "Я понял. думаю что ", ["понял": 0.99, "думаю": 0.95]) == "Я понял. думаю, что ", "only the last sentence, its sign stays")
    check(OwnCommas.question("привет ") == nil && OwnCommas.question("Да. привет ") == nil, "one word: nothing to ask")

    // Why a comma the model thought of is not there.
    func why(_ own: inout OwnCommas, _ line: String, _ odds: [String: Double], dash: [String: Double]? = nil, terminal: Bool = false) -> [String] {
        guard let asked = OwnCommas.question(line) else { return ["?"] }
        func all(_ odds: [String: Double]) -> [Double] { asked.words.map { odds[$0.lowercased()] ?? 0 } }
        var codes: [String] = [], signs = [OwnCommas.Mark.comma: all(odds)]
        if let dash { signs[.dash] = all(dash) }
        _ = own.apply(to: line, first: asked.first, odds: signs, terminal: terminal, key: "k", run: 0, older: 0, final: false, skipped: { codes.append($0) })
        return codes
    }
    own = OwnCommas()
    check(why(&own, "думаю что ", ["думаю": 0.95]).isEmpty && why(&own, "думаю, что он ", [:]).isEmpty, "put, or never thought of")
    own = OwnCommas()
    check(why(&own, "купи хлеб молоко сыр ", ["хлеб": 0.5, "купи": 0.4, "молоко": 0.4]) == ["comma-doubt"], "not sure enough, said once")
    own = OwnCommas()
    check(why(&own, long, ["думаю": 0.99]) == ["comma-far"] && why(&own, long + "слово ", ["думаю": 0.99]).isEmpty, "too far back, said once a line")
    own = OwnCommas()
    for _ in 0..<2 { _ = step(&own, "думаю что он ", ["думаю": 0.99]); _ = step(&own, "думаю что он ", [:]) }
    check(why(&own, "думаю что он ", ["думаю": 0.99]) == ["comma-removed"], "the owner took it away twice")

    // Decision 69: a dash and a colon, by the same model.
    own = OwnCommas()
    check(step(&own, "решение вообще ", [:], dash: ["решение": 0.99]) == "решение вообще ", "a dash is not put with one word after it")
    check(step(&own, "решение вообще убрать ", [:], dash: ["решение": 0.92]) == "решение — вообще убрать ", "with two it is, with a space on both sides")
    check(step(&own, "решение — вообще убрать кнопку ", [:], dash: ["решение": 0.25]) == "решение — вообще убрать кнопку ", "it does not come and go")
    check(step(&own, "решение — вообще убрать кнопку совсем ", [:], dash: ["решение": 0.1]) == "решение вообще убрать кнопку совсем ", "taken back with its space")
    // The model's own answers to this phrase: a comma is likely until «и» comes.
    own = OwnCommas()
    check(step(&own, "две вещи ссылку ", ["вещи": 0.9], colon: [:]) == "две вещи, ссылку ", "a comma first")
    check(step(&own, "две вещи, ссылку на макет ", ["вещи": 0.45], colon: ["вещи": 0.5]) == "две вещи, ссылку на макет ", "a sign of ours gives way only to one likelier by 0.3")
    check(step(&own, "две вещи, ссылку на макет и ", ["вещи": 0.05], dash: ["вещи": 0.26], colon: ["вещи": 0.65]) == "две вещи: ссылку на макет и ", "one place, one sign")
    check(step(&own, "две вещи: ссылку на макет и номер ", [:], dash: ["вещи": 0.6], colon: ["вещи": 0.35]) == "две вещи: ссылку на макет и номер ", "not by 0.25")
    check(step(&own, "две вещи: ссылку на макет и номер задачи ", [:], dash: ["вещи": 0.6], colon: ["вещи": 0.25]) == "две вещи — ссылку на макет и номер задачи ", "a colon becomes a dash")
    check(step(&own, "две вещи — ссылку на макет и номер задачи и ", ["вещи": 0.95], dash: [:]) == "две вещи, ссылку на макет и номер задачи и ", "a dash becomes a comma, its space goes too")
    own = OwnCommas()
    _ = step(&own, "две вещи ссылку ", ["вещи": 0.95], dash: [:])
    check(!own.isMarked(run: 0), "a comma of ours is no such sign")
    _ = step(&own, "две вещи, ссылку на макет ", [:], colon: ["вещи": 0.95])
    check(own.isMarked(run: 0) && !own.isMarked(run: 1), "a colon of ours stands in the line: the word after it gets no capital (`PhraseFix.Allowed`)")
    _ = step(&own, "две вещи: ссылку на макет и ", [:], colon: ["вещи": 0.95], reopened: 1, moved: true)
    check(own.isMarked(run: 0), "also when it is not ours to take away any more")
    _ = step(&own, "три дела сегодня ", [:], colon: [:], run: 1)
    check(!own.isMarked(run: 1), "a new line")
    // The owner's signs, whatever the model says of the place.
    for line in ["решение - вообще убрать кнопку ", "решение — вообще убрать кнопку ", "решение, вообще убрать кнопку ", "решение: вообще убрать кнопку ", "решение; вообще убрать кнопку ",
                 "«решение» вообще убрать кнопку ", "решение (вообще убрать кнопку) "] {
        for sure in [0.0, 0.99] {
            own = OwnCommas()
            check(step(&own, line, ["решение": 0.99 - sure], dash: ["решение": sure], colon: [:]) == line, "the owner's sign stays: " + line)
        }
    }
    own = OwnCommas()
    _ = step(&own, "решение вообще убрать ", [:], dash: ["решение": 0.95])
    check(step(&own, "решение: вообще убрать кнопку ", [:], dash: ["решение": 0.95]) == "решение: вообще убрать кнопку ", "he put another sign in place of ours: his")
    check(step(&own, "решение: вообще убрать кнопку совсем ", ["решение": 0.95], dash: [:]) == "решение: вообще убрать кнопку совсем ", "and it stays his")
    // Twice removed, ⌥Z, the switch.
    own = OwnCommas()
    _ = step(&own, "решение вообще убрать ", [:], dash: ["решение": 0.95])
    check(step(&own, "решение вообще убрать ", [:], dash: ["решение": 0.95]) == "решение — вообще убрать ", "a dash removed once: put once more")
    check(step(&own, "решение вообще убрать ", [:], dash: ["решение": 0.95]) == "решение вообще убрать ", "removed twice: the owner does not want it")
    check(step(&own, "решение вообще убрать ", ["решение": 0.95], dash: [:]) == "решение вообще убрать ", "nor another sign there")
    own = OwnCommas()
    _ = step(&own, "решение вообще убрать ", [:], dash: ["решение": 0.95])
    own.takenBack()
    check(step(&own, "решение вообще убрать кнопку ", [:], dash: ["решение": 0.95]) == "решение вообще убрать кнопку ", "after ⌥Z no dash comes back")
    own = OwnCommas()
    _ = step(&own, "решение вообще убрать ", [:], dash: ["решение": 0.95])
    check(step(&own, "решение — вообще убрать кнопку ", ["решение": 0.95]) == "решение — вообще убрать кнопку ", "switched off: what stands stays")
    own = OwnCommas()
    check(step(&own, "лучшее решение тишина", [:], dash: ["решение": 0.55], final: true) == "лучшее решение — тишина", "at the owner's sign no more words are waited for")
    own = OwnCommas()
    check(step(&own, "старое решение вообще убрать ", [:], dash: ["решение": 0.95], older: 2) == "старое решение вообще убрать ", "words before the click are not touched")
    // Written and taken back by the tap as any correction of the phrase: exactly the line, with the keys typed since.
    func written(_ edit: KeystrokeEdit?, over text: String) -> String { edit.map { String(text.dropLast($0.deleteCount)) + $0.text } ?? "nil" }
    for (was, now) in [("лучшее решение вообще убрать ", "лучшее решение — вообще убрать "), ("Две вещи, ссылку на макет и ", "Две вещи: ссылку на макет и "),
                       ("решение — вообще убрать кнопку ", "решение вообще убрать кнопку "), ("решение, вообще убрать кнопку ", "решение — вообще убрать кнопку "),
                       ("я думаю лучшее решение вообще убрать ", "Я думаю, лучшее решение — вообще убрать ")] {
        for later in ["", "эт", "эту к"] {
            guard let found = PhraseFix.change(from: was, to: now), let place = CommaPlace(typo: found.change, right: found.right, typed: was, dropped: 0, place: "p"),
                  let write = CommaPlace.edit([place], typed: was + later, dropped: 0), let undo = CommaUndo(typo: place, edit: write.edit, at: .now) else {
                check(false, "no edit: \(was)→\(now)")
                continue
            }
            check(written(write.edit, over: was + later) == now + later, "written: \(now)")
            check(written(undo.edit(typed: now + later), over: now + later) == was + later, "⌥Z: \(was)")
            check(PhraseFix.replaced(in: found.change.old, by: found.change.new).isEmpty && TypoRefusals.originals(in: undo.places).isEmpty, "⌥Z of a sign teaches no word: \(now)")
        }
    }
    // Build 50: no fragment of an edit but a lone space begins with a space. A dash at every place of a fragment, in the edit, in its ⌥Z and in the edit at the owner's sign.
    func whole(_ edit: KeystrokeEdit?, _ want: String, over text: String) -> Bool {
        guard let edit else { return false }
        return written(edit, over: text) == want && edit.fragments.joined() == edit.text && edit.fragments.allSatisfy { $0 == " " || $0.first != " " && $0.utf16.count <= KeystrokeEdit.fragmentLimit }
    }
    for shift in 1...KeystrokeEdit.fragmentLimit {
        let head = String(repeating: "а", count: shift), was = "\(head) решение, вообще убрать эту кнопку совсем ", now = "А\(head.dropFirst()) решение — вообще убрать эту кнопку — совсем "
        guard let found = PhraseFix.change(from: was, to: now), let place = CommaPlace(typo: found.change, right: found.right, typed: was, dropped: 0, place: "p"),
              let write = CommaPlace.edit([place], typed: was, dropped: 0), let undo = CommaUndo(typo: place, edit: write.edit, at: .now) else {
            check(false, "no edit at \(shift)")
            continue
        }
        check(whole(write.edit, now, over: was) && whole(undo.edit(typed: now), was, over: now), "a dash at \(shift) of a fragment: \(write.edit.fragments)")
        // At the sign the edit begins at the first changed character: « — » in place of «,».
        let sign = EnterTypo.edit(from: "\(head) решение, вообще", to: "\(head) решение — вообще", layout: nil, limit: KeystrokeEdit.phraseLimit)
        check(sign?.fragments == [" ", "— вообще"] && whole(sign, "\(head) решение — вообще", over: "\(head) решение, вообще"), "at the owner's sign: \(sign?.fragments ?? [])")
        guard let sign, let back = CommaUndo(folded: ", вообще", new: sign.text, pair: "p", edit: sign, at: .now) else { check(false, "no ⌥Z at the sign"); continue }
        check(whole(back.edit(typed: "\(head) решение — вообще"), "\(head) решение, вообще", over: "\(head) решение — вообще"), "⌥Z at the sign")
    }
    // Where neither may stand, however sure the model is; a comma is decided as before.
    /// The line with a sign at every gap where it is allowed.
    func everywhere(_ mark: OwnCommas.Mark, _ line: String, terminal: Bool = false) -> String {
        guard let asked = OwnCommas.question(line) else { return line }
        var own = OwnCommas(), odds = [OwnCommas.Mark: [Double]]()
        for each in OwnCommas.Mark.allCases { odds[each] = asked.words.map { _ in each == mark ? 0.99 : 0 } }
        return own.apply(to: line, first: asked.first, odds: odds, terminal: terminal, key: "k", run: 0, older: 0, final: true)
    }
    for (line, dashed) in [("кто то звонил", "кто то — звонил"), ("Из за дождя", "Из за — дождя"), ("говорит по русски", "говорит — по русски"), ("я всё таки", "я — всё таки"),
                           ("кое что новое", "кое что — новое"), ("во первых долго", "во первых — долго"), ("скажи ка", "скажи ка"), ("что нибудь", "что нибудь"),
                           ("еле еле успел", "еле еле — успел")] {
        check(everywhere(.dash, line) == dashed, "no dash inside a hyphenated word: " + line)
        check(everywhere(.colon, line) == dashed.replacingOccurrences(of: " —", with: ":"), "nor a colon: " + line)
        check(everywhere(.comma, line) == line.replacingOccurrences(of: " ", with: ", "), "a comma is decided as before: " + line)
    }
    // (line, in a field, in a terminal)
    for (line, field, terminal) in [("сделай git push origin main и напиши", "сделай — git push origin main — и — напиши", "сделай git push origin main и — напиши"),
                                    ("поменяй порт 8080 на 3000", "поменяй — порт — 8080 — на — 3000", "поменяй — порт 8080 на 3000"),
                                    ("cd Документы отчёты", "cd Документы — отчёты", "cd Документы — отчёты"),
                                    ("имя: сервер", "имя: сервер", "имя: сервер"), ("созвон в 10:30", "созвон — в 10:30", "созвон — в 10:30"), ("созвон 10 30", "созвон — 10 30", "созвон 10 30"),
                                    ("открой src/Панель сейчас", "открой src/Панель сейчас", "открой src/Панель сейчас"), ("положи в ~/Документы отчёт", "положи — в ~/Документы отчёт", "положи — в ~/Документы отчёт"),
                                    ("скрипт --порог 0.3 потом", "скрипт --порог 0.3 — потом", "скрипт --порог 0.3 потом"), ("ключ=значение потом", "ключ=значение потом", "ключ=значение потом"),
                                    ("напиши на почта@сайт.рф сегодня", "напиши на почта@сайт.рф сегодня", "напиши на почта@сайт.рф сегодня")] {
        check(everywhere(.dash, line) == field, "a field: \(line): \(everywhere(.dash, line))")
        check(everywhere(.dash, line, terminal: true) == terminal, "a terminal: \(line): \(everywhere(.dash, line, terminal: true))")
    }

    // Why a dash or a colon the model thought of is not there: codes of their own, a comma's are as they were.
    func whyNot(_ line: String, _ dash: [String: Double], _ odds: [String: Double] = [:], terminal: Bool = false) -> [String] {
        var own = OwnCommas()
        return why(&own, line, odds, dash: dash, terminal: terminal)
    }
    check(whyNot("решение вообще убрать ", ["решение": 0.95]).isEmpty && whyNot("решение вообще убрать ", ["решение": 0.1]).isEmpty, "put, or never thought of")
    check(whyNot("решение вообще убрать ", ["решение": 0.6, "вообще": 0.6]) == ["mark-doubt"], "not sure enough, said once")
    check(whyNot("решение вообще убрать ", ["решение": 0.4], ["решение": 0.4]) == ["comma-doubt", "mark-doubt"], "neither a comma nor a dash")
    check(whyNot("кто то звонил вчера ", ["кто": 0.95]) == ["mark-hyphen"], "inside a hyphenated word")
    check(whyNot("сделай git push потом ", ["git": 0.95]) == ["mark-latin"] && whyNot("поставь docker на сервер ", ["поставь": 0.95], terminal: true) == ["mark-latin"], "between Latin words, in a terminal at one")
    check(whyNot("открой src/Панель сейчас же потом ", ["панель": 0.95]) == ["mark-code"], "at a path")
    check(whyNot(long, ["думаю": 0.99]) == ["mark-far"] && whyNot("кто то " + long, ["кто": 0.99]).isEmpty, "too far back; where it may not stand, nothing is missed")
    own = OwnCommas()
    check(why(&own, long, [:], dash: ["думаю": 0.99]) == ["mark-far"] && why(&own, long + "слово ", [:], dash: ["думаю": 0.99]).isEmpty, "said once a line")
    own = OwnCommas()
    for _ in 0..<2 { _ = step(&own, "решение вообще убрать ", [:], dash: ["решение": 0.95]); _ = step(&own, "решение вообще убрать ", [:], dash: [:]) }
    check(why(&own, "решение вообще убрать ", [:], dash: ["решение": 0.95]) == ["mark-removed"], "the owner took it away twice")
    own = OwnCommas()
    _ = step(&own, "две вещи ссылку ", ["вещи": 0.9], dash: [:])
    check(why(&own, "две вещи, ссылку на макет ", ["вещи": 0.45], dash: ["вещи": 0.5]) == ["mark-close"], "our comma stays: a dash is not likelier by enough")
    let told = ["mark-doubt", "mark-hyphen", "mark-latin", "mark-code", "mark-far", "mark-removed", "mark-close"]
    check(told.allSatisfy(WhyLog.knows), "every code has words")
    check(told.filter { WhyLog.isNews(.refused($0)) } == ["mark-far"], "no sign needed is no news; one too far back is, as for a comma")
    var log = WhyLog()
    log.add(.mark, .refused("mark-far"), app: "Herdr", at: .distantPast)
    check(log.entries.map(\.text) == ["тире или двоеточие: место слишком далеко от курсора"], "not called a comma: \(log.entries.map(\.text))")

    // The labels of RUPunct big, as in its `labels.txt`.
    let labels = ["PERIOD", "COMMA", "QUESTION", "TIRE", "VOSKL", "DVOETOCHIE", "PERIODCOMMA", "DEFIS", "QUESTIONVOSKL", "MNOGOTOCHIE", "O"]
    let read = labels.map { label in Set(["UPPER_", "LOWER_", "UPPER_TOTAL_"].map { OwnCommas.Mark(label: $0 + label) }) }
    check(read == [[.comma], [.comma], [nil], [.dash], [nil], [.colon], [.comma], [nil], [nil], [nil], [nil]], "which sign a label of the model means")

    // Source invariants of the app (run from the repository root): it cannot be run here.
    let app = try String(contentsOfFile: "Sources/TypeTuneApp/SystemMode.swift", encoding: .utf8), panel = try String(contentsOfFile: "Sources/TypeTuneApp/Interface/Panel.swift", encoding: .utf8)
    check(app.contains("keyMarks = UserDefaults.standard.object(forKey: \"keyMarks.v1\") as? Bool ?? true"), "the dash and the colon have a switch, on")
    check(app.contains("odds: odds.filter { keyMarks || $0.key == .comma }"), "switched off, the commas alone are left")
    check(app.contains("(allowed.dashes, allowed.marked) = (keyMarks && phraseAllowed.commas && session.commaWorks, ownCommas.isMarked(run: run))"), "the phrase model is told of the signs")
    check(app.contains("terminal: front.map(HostFieldPolicy.isTerminal) ?? true"), "an app that is not known is as strict as a terminal")
    check(app.contains("if HostFieldPolicy.isCodeHost(bundle) { return \"code-host\" }"), "no phrase, so no sign, in a code editor")
    let rows = panel.components(separatedBy: "SettingSwitch(id: \"").dropFirst().map { $0.prefix { $0 != "\"" } }
    check(rows.firstIndex(of: "Тире и двоеточие") == rows.firstIndex(of: "Запятые").map { $0 + 1 }, "its switch is next to the commas")

    let pieces = WordPiece(vocabulary: ["[PAD]", "[UNK]", "[CLS]", "[SEP]", "-", "при", "##вет", "привет", "й", "##й", "ёлк", "##а", "15"].joined(separator: "\n"))
    check(pieces?.pieces("Привет") == [7] && pieces?.pieces("привета") == [7, 11] && pieces?.pieces("Ёлка") == [10, 11], "the longest piece first, «ё» stays")
    check(pieces?.pieces("привет-15") == [7, 4, 12] && pieces?.pieces("щ") == [1], "a hyphen apart; an unknown word is one mark")
    check(WordPiece(vocabulary: "а\nб") == nil, "not a vocabulary")
    if !failed.isEmpty { throw OwnCommasFailure(failed: failed) }
    return count
}
