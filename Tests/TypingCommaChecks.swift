import Decisions
import Foundation

private struct TypingCommaFailure: Error { let failed: [String] }

/// G9, first part: a comma while typing, decided after the space at k = 2 (G8).
func checkTypingComma() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }

    // The gap after w(n-2), the line up to w(n) without and with the comma, the tail to the caret.
    let gap = TypingComma(left: "Я думаю что он ", lag: 2)
    check(gap?.lines == ["Я думаю что он", "Я думаю, что он"], "lines without and with the comma")
    check(gap?.prefix == "Я думаю" && gap?.tail == " что он " && gap?.language == .ru, "prefix, tail, language")
    check(gap?.lag == 2, "k = 2")
    check(TypingComma(left: "Мы пошли домой потому что устали ", lag: 3)?.lines.last == "Мы пошли домой, потому что устали",
          "k = 3 for a gap that could not be written")
    check(TypingComma(left: "First line\nI think that we ", lag: 2)?.lines == ["I think that we", "I think, that we"],
          "current line only, English")
    // Threshold frozen in G8 (0.8B, no final "\\n", k = 2, P ≥ 0.98): ru Δ ≥ 0.5, en Δ > 0.
    check(!TypingComma.decide(delta: 0.49, language: .ru) && TypingComma.decide(delta: 0.5, language: .ru), "ru Δ ≥ 0.5")
    check(!TypingComma.decide(delta: 0, language: .en) && TypingComma.decide(delta: 0.01, language: .en), "en Δ > 0")
    check(gap.map { $0.decide([-10, -9.4]) && !$0.decide([-10, -9.7]) } == true, "Δ from the two scores")

    // Refusals: the user's own sign, too few words, spaces, mentions, links, digits, code, mixed alphabets.
    for left in ["Я думаю, что он ", "Я думаю — что он ", "думаю что ", "Я думаю что он", "Я думаю что он  ",
                 "Я думаю  что он ", "Привет @anna как дела ", "Привет anna@mail.ru как дела ", "Смотри site.ru как надо ",
                 "Я купил 3 яблока ", "Вызови foo() потом bar ", "Запусти git_push потом ",
                 "Я думаю что\tон "] {
        check(TypingComma(left: left, lag: 2) == nil, "no gap: \(left.debugDescription)")
    }
    check(TypingComma(left: "Она сказала что-то и ушла ", lag: 2) != nil, "a hyphen inside a word is a word")
    // Build 34: only the words at the gap must be plain; the text after them is typed back as it was, whatever ordinary signs it has.
    check(TypingComma(left: "Он ставит запятые то нет, ", lag: 2)?.lines == ["Он ставит запятые то нет,", "Он ставит запятые, то нет,"],
          "the owner's own comma after the next word («запятые то нет,»)")
    for rest in ["что 0.8B ", "что v0.1.7 ", "что 2он ", "что «это» ", "что (да) ", "что 30% ", "что нет: "] {
        check(TypingComma(left: "Я думаю " + rest, lag: 2)?.prefix == "Я думаю", "a gap before: \(rest)")
    }
    for rest in ["что @anna ", "что foo() ", "что git_push ", "что ~/src ", "что --force ", "что a=b ", "что `x` ", "что все. ", "3 яблока "] {
        check(TypingComma(left: "Я думаю " + rest, lag: 2) == nil, "no gap before code, an address, a number or a sentence end: \(rest)")
    }
    check(TypingComma(left: "Я открыл GitHub и создал ", lag: 2)?.language == .ru, "English terms in a Russian line")

    // Review of build 34: a pair that is not two plain words does not hide the gaps left of it, at a space or at Enter.
    for word in ["0.8B", "«привет»", "v0.1.7", "(да)", "2"] {
        let left = "Я думаю что \(word) работает"
        check(TypingComma.sentence(left: left, end: .enter) { _ in false }.map(\.prefix).contains("Я думаю"), "at Enter before «что \(word)»")
        check(TypingComma.candidates(left: left + " ") { _ in false }.map(\.prefix).contains("Я думаю"), "at a space before «что \(word)»")
    }
    check(TypingComma.sentence(left: "Проверь дополнительно что нет 3 ошибок", end: .enter) { _ in false }.map(\.prefix).contains("Проверь дополнительно"),
          "over a number to a gap further left")
    check(TypingComma.sentence(left: "Я думаю что их 5", end: .enter) { _ in false }.map(\.prefix).contains("Я думаю"), "a sentence that ends with a number")
    check(TypingComma.sentence(left: "Он ставит запятые то нет, то да", end: .enter) { _ in false }.map(\.prefix).contains("Он ставит запятые"),
          "over the owner's own comma at Enter")
    for code in ["вот--так", "вариант--", "решение:-D", "ок;-)да", "site.ru", "main.py", "print(x)", "(c)", "(tm)", "(c),", "ок:)", ":smile:", "a/b"] {
        check(!TypingComma.candidates(left: "Я думаю что \(code) тут ") { _ in false }.map(\.prefix).contains("Я думаю"), "not over \(code)")
    }
    check(TypingComma(left: "Я думаю ,что он ", lag: 2) == nil, "a comma typed on the wrong side of the space is not doubled")

    // Candidates: k = 2 always; k = 3 only for a gap not decided before (its comma could not be written).
    let left = "Я знаю что он придёт "
    // No limit on k: every gap with two words or more to its right not decided yet, the oldest first.
    let all = TypingComma.candidates(left: left) { _ in false }
    check(all.map(\.lag) == [4, 3, 2] && all.map(\.prefix) == ["Я", "Я знаю", "Я знаю что"],
          "every undecided gap, the oldest first")
    check(TypingComma.candidates(left: left) { $0 == "Я знаю" }.map(\.lag) == [4, 2], "a decided gap is skipped")
    check(TypingComma.candidates(left: left) { _ in true }.isEmpty, "nothing when all were decided")
    check(TypingComma.candidates(left: "Привет @anna как дела у тебя ") { _ in false }.map(\.prefix) ==
          ["Привет @anna как", "Привет @anna как дела"], "not across a word that is not plain")

    // A place in the typed text, not a ready tail: written later, after keys typed meanwhile (no pause needed).
    let second = TypingComma(left: left, lag: 3)!
    let place = CommaPlace(gap: second, typed: left, dropped: 0, place: "f|Я знаю")
    check(place?.anchor == 6 && place?.tail == " что он придёт ", "the place: after the word, in the typed text")
    check(CommaPlace(gap: second, typed: "он придёт ", dropped: 0, place: "f") == nil,
          "only inside the typed text: the tail must have been typed")
    let later = place.flatMap { CommaPlace.edit([$0], typed: left + "и ск", dropped: 0) }
    check(later?.edit == KeystrokeEdit(deleteCount: 19, text: ", что он придёт и ск", layout: nil) && later?.indices == [6],
          "written later: the keys typed since are erased and typed back")
    check(place.flatMap { CommaPlace.edit([$0], typed: String(left.dropFirst()) + "и", dropped: 1) }?.edit.deleteCount == 16,
          "the history dropped its first characters meanwhile")
    check(place.flatMap { CommaPlace.edit([$0], typed: "Я знаю что ог придёт и", dropped: 0) } == nil,
          "the text after the place changed: nothing written")
    check(place.flatMap { CommaPlace.edit([$0], typed: left + String(repeating: "а", count: 50), dropped: 0) } == nil,
          "too long to write in one edit")
    let both = [3, 2].compactMap { TypingComma(left: left, lag: $0) }.compactMap { CommaPlace(gap: $0, typed: left, dropped: 0, place: "f|" + $0.prefix) }
    check(CommaPlace.edit(both, typed: left + "и", dropped: 0)?.edit ==
          KeystrokeEdit(deleteCount: 16, text: ", что, он придёт и", layout: nil), "two places in one edit")

    // Typed text: a place keeps its position when the history drops its first characters; our comma keeps the
    // current word's keys for the layout decision at the next space.
    var typed = TypedWord()
    for character in String(repeating: "а ", count: 2012) {
        typed.keyDown(code: character == " " ? 49 : 3, character: character, modifiers: [])
    }
    check(typed.history.count == TypedWord.historyLimit && typed.dropped == 4024 - TypedWord.historyLimit,
          "dropped characters are counted")
    var current = TypedWord()
    for (character, code) in zip("он пр", [38, 16, 49, 5, 4] as [UInt16]) {
        current.keyDown(code: code, character: character, modifiers: [])
    }
    check(current.insert(",", at: 0) == false && current.insert(",", at: 2) && current.history == "он, " &&
          current.text == "пр", "a comma in the history keeps the current word")

    // К1 for commas: keys typed meanwhile are fine, a reset or an edit of ours is not.
    var request = TapStamp()
    request.delivered()
    var moved = request
    moved.delivered()
    check(moved.sameText(as: request), "keys typed since the request")
    moved.reset()
    check(!moved.sameText(as: request), "a click or another reset since")
    var edited = request
    edited.edited()
    check(!edited.sameText(as: request), "our edit since")

    // The edit: erase the tail from the first comma and type it back with the commas.
    guard all.count == 3 else {
        check(false, "three gaps to work with")
        throw TypingCommaFailure(failed: failed)
    }
    check(TypingComma.edit([all[2]]) == KeystrokeEdit(deleteCount: 11, text: ", он придёт ", layout: nil),
          "one comma")
    check(TypingComma.edit(Array(all.suffix(2))) == KeystrokeEdit(deleteCount: 15, text: ", что, он придёт ", layout: nil),
          "two commas at once")


    check(TypingComma.edit([]) == nil, "no comma, no edit")



    // G8, open part, Qwen 0.8B without the final "\\n", k = 2, Russian: the same lines give the same counts.
    let phrases = try String(contentsOfFile: "fixtures/punctuation-gaps-dev.jsonl", encoding: .utf8)
        .split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    var scores: [String: [Double]] = [:]
    for line in try String(contentsOfFile: "fixtures/comma-scores-dev.jsonl", encoding: .utf8)
        .split(separator: "\n") {
        guard let row = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let id = row["id"] as? String, let values = row["scores"] as? [Double] else { continue }
        scores[id] = values
    }
    var counts: [String: [Int]] = ["ru>0": [0, 0, 0], "ru≥0.5": [0, 0, 0], "en>0": [0, 0, 0]]
    var mismatched = 0, badLines = 0, badLanguage = 0
    for phrase in phrases {
        guard let id = phrase["id"] as? String, let text = phrase["text"] as? String, let lang = phrase["lang"] as? String,
              phrase["kind"] as? String != "fragment" else { continue }
        var body = text
        while let last = body.last, ".?!".contains(last) { body.removeLast() }
        let raw = body.split(separator: " ").map(String.init)
        let words = raw.map { $0.hasSuffix(",") ? String($0.dropLast()) : $0 }
        let commas = Set(raw.indices.filter { raw[$0].hasSuffix(",") })
        for gapIndex in 0..<max(0, words.count - 2) {
            let n = gapIndex + 3
            let typed = (0..<n).map { words[$0] + (commas.contains($0) && $0 < gapIndex ? "," : "") }.joined(separator: " ")
            guard let comma = TypingComma(left: typed + " ", lag: 2), let s = scores["\(id):\(gapIndex):2"] else {
                mismatched += 1
                continue
            }
            // data.py `render(words[:n], left)` and `render(words[:n], left | {g})`.
            let withComma = (0..<n).map { words[$0] + (commas.contains($0) && $0 < gapIndex || $0 == gapIndex ? "," : "") }
                .joined(separator: " ")
            if comma.lines != [typed, withComma] { badLines += 1 }
            if comma.language.rawValue != lang { badLanguage += 1 }
            let gold = commas.contains(gapIndex)
            let delta = s[1] - s[0]
            for (key, insert) in [("\(lang)>0", delta > 0), ("ru≥0.5", lang == "ru" && comma.decide(s))]
            where counts[key] != nil && (key != "ru≥0.5" || lang == "ru") {
                if insert && gold { counts[key]![0] += 1 } else if insert { counts[key]![1] += 1 } else if gold { counts[key]![2] += 1 }
            }
        }
    }
    print("  G8 open, k = 2: ru Δ>0 \(counts["ru>0"]!), ru Δ≥0.5 \(counts["ru≥0.5"]!), en Δ>0 \(counts["en>0"]!), no gap \(mismatched)")
    check(mismatched == 0, "every G8 gap at k = 2 is a gap here")
    check(badLines == 0, "the same two lines as G8 (\(badLines) differ)")
    check(badLanguage == 0, "the fixture's language (\(badLanguage) differ)")
    check(counts["ru>0"] == [128, 4, 16] && counts["ru≥0.5"] == [125, 1, 19], "G8 counts: 128/4/16 and 125/1/19")
    if !failed.isEmpty { throw TypingCommaFailure(failed: failed) }
    return count
}

/// Decision 50: commas in the last words when the sentence is finished, by `.?!` then a space, or by Enter.
func checkSentenceComma() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    // The sign: decided at the space after it; the whole sentence without the sign, the tail with it.
    let sign = TypingComma.sentence(left: "Ок. Да конечно. ", end: .sign) { _ in false }
    check(sign.map(\.lines) == [["Да конечно", "Да, конечно"]], "the last gap of the sentence after the sign")
    check(sign.first?.tail == " конечно. " && sign.first?.prefix == "Ок. Да" && sign.first?.lag == 1, "tail with the sign")
    check(sign.first.map { TypingComma.edit([$0]) } == KeystrokeEdit(deleteCount: 10, text: ", конечно. ", layout: nil),
          "the sign is typed back after the comma")
    for end in ["?", "!"] {
        check(TypingComma.sentence(left: "Привет Маша\(end) ", end: .sign) { _ in false }.count == 1, "the sign \(end)")
    }
    check(TypingComma.sentence(left: "Да конечно ", end: .sign) { _ in false }.isEmpty, "no sign, no sentence end")
    check(TypingComma.sentence(left: "Смотри т.е. ", end: .sign) { _ in false }.isEmpty, "an abbreviation in the tail")
    // Enter: the line up to the caret; every gap not decided before, each at its own k.
    let enter = TypingComma.sentence(left: "Я думаю что он придёт", end: .enter) { $0 == "Я думаю" || $0 == "Я" }
    check(enter.map(\.lag) == [2, 1] && enter.map(\.prefix) == ["Я думаю что", "Я думаю что он"], "undecided gaps at k = 2 and 1")
    check(enter.last?.lines == ["Я думаю что он придёт", "Я думаю что он, придёт"] && enter.last?.tail == " придёт",
          "the whole sentence, the tail up to the caret")
    check(TypingComma.sentence(left: "Привет @anna как дела", end: .enter) { _ in false }.map(\.prefix) == ["Привет @anna как"],
          "only gaps whose tail is plain words")
    let signed = TypingComma.sentence(left: "Да конечно.", end: .enter) { _ in false }
    check(signed.map(\.tail) == [" конечно."] && signed.first?.lines == ["Да конечно", "Да, конечно"],
          "Enter right after the sign: the sign stays in the tail, out of the lines")
    check(TypingComma.sentence(left: "Ну да конечно... ", end: .sign) { _ in false }.isEmpty, "an ellipsis is not an end")
    let long = TypingComma.sentence(left: "Мы думали что он придёт когда закончит работу", end: .enter) { _ in false }
    check(long.map(\.lag) == [7, 6, 5, 4, 3, 2, 1], "every undecided gap of the sentence")
    // The same threshold at k = 1 (the last gap of a sentence): Δ ≥ 0.5 in Russian, Δ > 0 in English.
    check(signed.first.map { !$0.decide([-10, -9.7]) && $0.decide([-10, -9.5]) } == true, "k = 1: Δ ≥ 0.5 in Russian")
    check(TypingComma.sentence(left: "Yes of course.", end: .enter) { _ in false }.first.map { $0.decide([-10, -9.9]) } == true,
          "k = 1: Δ > 0 in English")
    // Enter: the layout edit first, then the commas found in the corrected text, as one edit.
    let layout = KeystrokeEdit(deleteCount: 5, text: "ёж", layout: "ru")
    check(TypingComma.merge(layout: layout, commas: KeystrokeEdit(deleteCount: 5, text: ", a ёж", layout: nil)) ==
          KeystrokeEdit(deleteCount: 8, text: ", a ёж", layout: "ru"), "layout and commas in one edit")
    check(TypingComma.merge(layout: layout, commas: nil) == layout &&
          TypingComma.merge(layout: nil, commas: KeystrokeEdit(deleteCount: 2, text: ", a", layout: nil)) ==
          KeystrokeEdit(deleteCount: 2, text: ", a", layout: nil), "either alone")
    check(TypingComma.merge(layout: layout, commas: KeystrokeEdit(deleteCount: 2, text: ", a", layout: nil)) == nil,
          "commas that do not end with the corrected word")
    if !failed.isEmpty { throw TypingCommaFailure(failed: failed) }
    return count
}

/// Decision 49 (⌥Z undoes our last comma edit) and the places where commas are not written again.
func checkCommaUndo() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    let now = ContinuousClock.now
    let written = KeystrokeEdit(deleteCount: 15, text: ", что, он придёт ", layout: nil)!
    var undo = CommaUndo(edit: written, indices: [7, 11], places: ["f|Я знаю", "f|Я знаю что"], at: now)
    check(undo?.distances == [17, 12], "our commas as distances from the end")
    check(undo?.edit(typed: "Я знаю, что, он придёт ") == KeystrokeEdit(deleteCount: 17, text: " что он придёт ", layout: nil),
          "undo erases from our first comma and types it back without our commas")
    check(undo?.delivered(.typed) == true && undo?.delivered(.boundary) == true, "keys typed after the comma")
    check(undo?.edit(typed: "Я знаю, что, он придёт и ") ==
          KeystrokeEdit(deleteCount: 19, text: " что он придёт и ", layout: nil), "the keys typed after it are typed back")
    check(undo?.edit(typed: "Я знаю что, он придёт и ") == nil, "no undo where the field lost our comma")
    // Review of build 34: ⌥Z takes back our comma only, never one the owner typed.
    let ownerTyped = "Он ставит запятые то нет, "
    if let gap = TypingComma(left: ownerTyped, lag: 2), let place = CommaPlace(gap: gap, typed: ownerTyped, dropped: 0, place: "f"),
       let made = CommaPlace.edit([place], typed: ownerTyped, dropped: 0),
       let back = CommaUndo(edit: made.edit, indices: made.indices, places: ["f"], at: now)?.edit(typed: "Он ставит запятые, то нет, ") {
        check(made.edit.text == ", то нет, " && back.text == " то нет, " && back.deleteCount == 10, "the owner's comma stays: \(back.text)")
    } else { check(false, "our comma before the owner's can be written and undone") }
    var erased = CommaUndo(edit: written, indices: [7, 11], places: [], at: now)
    check(erased?.delivered(.typed) == true && erased?.delivered(.erased) == true &&
          erased?.edit(typed: "Я знаю, что, он придёт ") == KeystrokeEdit(deleteCount: 17, text: " что он придёт ", layout: nil),
          "a key typed and erased")
    check(undo?.edited(deleteCount: 2, inserted: 2) == true && undo?.edited(deleteCount: 19, inserted: 19) == false,
          "our later edit moves the commas; one that reaches them ends the undo")
    for reason: TypedWord.Reset in [.click, .navigation, .shortcut, .line, .focus, .emptyBackspace] {
        var copy = undo
        check(copy?.delivered(.reset(reason)) == false, "ends on \(reason.rawValue)")
    }
    check(undo?.swallows(code: 6, modifiers: .option, at: now) == true &&
          undo?.swallows(code: 6, modifiers: [.option, .capsLock], at: now) == true, "⌥Z is swallowed")
    for modifiers: KeyModifiers in [[], .shift, [.option, .shift], [.option, .command], [.option, .control]] {
        check(undo?.swallows(code: 6, modifiers: modifiers, at: now) == false, "passes \(modifiers.rawValue)+Z")
    }
    check(undo?.swallows(code: 7, modifiers: .option, at: now) == false, "⌥X passes")
    check(undo?.swallows(code: 6, modifiers: .option, at: now + .seconds(10)) == false, "not after 10 s")
    check(CommaUndo(edit: KeystrokeEdit(deleteCount: 3, text: " он ", layout: nil)!, indices: [], places: [], at: now) == nil,
          "nothing to undo without a comma")

    // Places: decided in this run, refused for good after an erase or an undo, our commas per line.
    var ledger = CommaLedger()
    ledger.sync(line: 1, run: 1)
    check(ledger.admits("f|Я знаю"), "a new place")
    ledger.decide(["f|Я"])
    check(!ledger.admits("f|Я") && ledger.skips("f|Я"), "decided in this run")
    ledger.sync(line: 1, run: 2)
    check(ledger.admits("f|Я"), "decided again after a reset of the typed text")
    // Build 34: a near miss after two words is asked once more when the sentence is finished; a clear no and a second no are final.
    ledger.decide(["f|Проверь дополнительно"], margins: [0.497])
    ledger.decide(["f|Проверь"], margins: [-7])
    check(ledger.skips("f|Проверь дополнительно") && ledger.skips("f|Проверь"), "while typing neither is asked again")
    check(!ledger.skips("f|Проверь дополнительно", finished: true) && ledger.admits("f|Проверь дополнительно", finished: true) &&
          ledger.skips("f|Проверь", finished: true), "at the end of the sentence only the near miss is")
    ledger.decide(["f|Проверь дополнительно"], margins: [0.9], finished: true)
    check(ledger.skips("f|Проверь дополнительно", finished: true), "once")
    let near = TypingComma(left: "Проверь дополнительно что нет ", lag: 2)!
    check(!near.decide([-10.553, -10.056]) && !near.decide([-39.3, -38.4], again: true) && near.decide([-39.332, -37.149], again: true),
          "the second answer needs a clear lead (Δ ≥ 1)")
    ledger.wrote(["f|Я знаю"], next: [["что", "он"]])
    check(ledger.skips("f|Я знаю"), "our comma is a decided gap")
    ledger.sync(line: 1, run: 3)
    check(!ledger.admits("f|Я знаю", next: ["что", "он"]), "the gap without our comma, the same words after it: the owner erased it")
    ledger.sync(line: 2, run: 4)
    check(ledger.admits("f|Я знаю", next: ["что", "он"]) && ledger.admits("g|Я знаю"), "that was about this line, not about every message")
    // Review of build 34: a line reworded after our comma is a new question, and the next message too.
    ledger.wrote(["f|Я думаю"], next: [["что", "он"]])
    ledger.sync(line: 2, run: 5)
    check(ledger.admits("f|Я думаю", next: ["что", "она"]), "other words after the gap: asked again")
    ledger.wrote(["t|Да"], next: [["конечно"]])
    ledger.sync(line: 3, run: 6)
    check(ledger.admits("t|Да", next: ["конечно"]), "the next message in the same field is decided anew")
    ledger.wrote(["t|Да"], next: [["конечно"]])
    ledger.refuse(["t|Да"])
    ledger.sync(line: 4, run: 7)
    check(!ledger.admits("t|Да", next: ["конечно"]) && ledger.admits("t|Да", next: ["правда"]),
          "never again after ⌥Z before the same words; before others it is another place")
    check(TypingComma(left: "Я думаю, наверное что «Он» ", lag: 2)?.next == ["что", "он"], "the words after a gap, without signs and case")
    // A fix after a word (capital, «?») the owner took back by hand is not made again in this line.
    var tails = MadeTails()
    tails.sync(run: 1)
    check(tails.allows("q|как дела"), "nothing made yet")
    tails.made("q|как дела")
    check(!tails.allows("q|как дела") && tails.allows("q|где ты"), "made once: the owner's version stays")
    tails.sync(run: 2)
    check(tails.allows("q|как дела"), "the next line is another text")

    // Enter waits longer than a space (owner: up to 400 ms); late, it goes out as typed.
    typealias Barrier = EditBarrier<Int>
    let enter = Barrier.Key(event: 1, kind: .keyDown, code: 36, modifiers: [], isRepeat: false)
    let space = Barrier.Key(event: 2, kind: .keyDown, code: 49, modifiers: [], isRepeat: false)
    let returnLimit: Duration = .milliseconds(400)
    var barrier = Barrier(holdLimit: .milliseconds(150), returnLimit: returnLimit, stepLimit: .milliseconds(250))
    var out = barrier.handle(.user(enter), at: now) { _ in true }
    var generation: UInt32?
    for output in out { if case .decide(let g) = output { generation = g } }
    check(generation != nil && barrier.deadline == now + returnLimit, "Enter is held until its own deadline")
    out = barrier.handle(.tick, at: now + .milliseconds(200)) { _ in true }
    check(out.isEmpty && !barrier.isIdle, "still held after the space deadline")
    let edit = KeystrokeEdit(deleteCount: 1, text: "x", layout: nil)!
    out = barrier.handle(.decision(generation ?? 0, edit), at: now + .milliseconds(300)) { _ in true }
    check(out.contains { if case .edit = $0 { true } else { false } }, "the edit before Enter")
    var released: [Int] = []
    for _ in 0..<edit.eventCount {
        for output in barrier.handle(.own(generation ?? 0), at: now + .milliseconds(310), decides: { _ in true }) {
            if case .release(let key, _) = output { released.append(key.event) }
        }
    }
    check(released == [1], "Enter released after the edit")
    var late = Barrier(holdLimit: .milliseconds(150), returnLimit: returnLimit, stepLimit: .milliseconds(250))
    out = late.handle(.user(enter), at: now) { _ in true }
    var lateGeneration: UInt32 = 0
    for output in out { if case .decide(let g) = output { lateGeneration = g } }
    out = late.handle(.tick, at: now + returnLimit) { _ in true }
    check(out.contains { if case .release(let key, _) = $0 { key.event == 1 } else { false } } &&
          out.contains { if case .end(.deadline) = $0 { true } else { false } }, "late: Enter goes out as typed")
    out = late.handle(.decision(lateGeneration, edit), at: now + returnLimit + .milliseconds(1)) { _ in true }
    check(!out.contains { if case .edit = $0 { true } else { false } }, "a late edit is dropped")
    var spaces = Barrier(holdLimit: .milliseconds(150), returnLimit: returnLimit, stepLimit: .milliseconds(250))
    _ = spaces.handle(.user(space), at: now) { _ in true }
    check(spaces.deadline == now + .milliseconds(150), "a space keeps its 150 ms")
    if !failed.isEmpty { throw TypingCommaFailure(failed: failed) }
    return count
}

/// Session 17 (T1.1): what a comma decision reads at its space. Synthetic run 2026-12-16-1640: `comma skip=field` right
/// after the space in Chrome (`g9-dot` at 80 ms lost «Да, конечно»), and `field-text` once the keys held behind the
/// space were released and shown before the field was read.
func checkCommaField() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    let now = ContinuousClock.now
    func at(_ ms: Int) -> ContinuousClock.Instant { now + .milliseconds(ms) }

    var late = CommaField(typed: "конечно. ", at: now)
    check(late.next(.missing, at: at(0)) == .again, "no field for a moment right after the space: read again")
    check(late.next(.text("Да конечно."), at: at(10)) == .again, "the space not shown yet: read again")
    check(late.next(.text("Да конечно. "), at: at(20)) == .text("Да конечно. "), "then the field's text")

    var typedOn = CommaField(typed: "у ", at: now)
    check(typedOn.next(.text("Привет как дела у те"), at: at(0)) == .text("Привет как дела у "),
          "keys typed after the space already shown: the text up to the space")
    check(CommaField.left("Привет как дела у те", ending: "у ") == "Привет как дела у ", "cut at the space")
    check(CommaField.left("Well the ", ending: "teh ") == nil && CommaField.left("Well the we", ending: "teh ") == nil,
          "autocorrect changed the word: no text")
    check(CommaField.left("дела у тебя ", ending: "у ") == nil, "a second space belongs to the next decision")
    check(CommaField.left("дела ут", ending: "у ") == nil, "the space must be there")

    var gone = CommaField(typed: "у ", at: now)
    check(gone.next(.missing, at: at(0)) == .again && gone.next(.missing, at: at(60)) == .skip("no-field"),
          "no field within 60 ms: skipped, with its own reason")
    var wrong = CommaField(typed: "teh ", at: now)
    check(wrong.next(.text("Well the "), at: at(0)) == .again && wrong.next(.text("Well the "), at: at(61)) == .skip("field-text"),
          "the field never shows the typed word: skipped")
    var terminal = CommaField(typed: "у ", at: now)
    check(terminal.next(.unreadable, at: at(0)) == .unreadable, "a terminal: the typed history at once")
    guard failed.isEmpty else { throw TypingCommaFailure(failed: failed) }
    return count
}
