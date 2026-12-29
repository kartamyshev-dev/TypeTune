import Decisions
import Foundation

private struct OfferFromKeyFailure: Error { let failed: [String] }

/// Decision 70: when a key asks for a suggestion, what stops the question, and what becomes of an answer that came after more letters.
func checkOfferFromKey() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    typealias Typed = OfferFromKey.Typed
    let phrase = "мы завтра едем смотреть дом"
    /// The line after its first `n` characters: every one was a key.
    func at(_ n: Int, _ text: String? = nil, run: Int = 1) -> Typed { Typed(TypedTail(String((text ?? phrase).prefix(n)), run: run), keys: n) }
    /// Typed up to `n` in a line the poll has looked at, and asked about.
    func asking(_ n: Int) -> OfferFromKey {
        var offer = OfferFromKey()
        _ = (offer.looked(at(n - 1).tail), offer.typed(at(n - 1), recent: true))
        check(offer.typed(at(n), recent: true) && offer.asks(at(n)), "the letter \(n) asks")
        return offer
    }

    // «мы завтра едем смо»: the answer is for «смо».
    var offer = asking(18)
    check(offer.answer("треть дом", now: at(18)) == .show("треть дом"), "the answer for the text as it is")

    offer = asking(18)
    check(!offer.pressed(letter: true) && !offer.typed(at(19), recent: true), "a letter does not stop the question, nor ask another one beside it")
    check(offer.answer("треть дом", now: at(19)) == .show("реть дом"), "the letter typed meanwhile is the one offered: the rest is shown")
    offer = asking(18)
    _ = (offer.pressed(letter: true), offer.typed(at(19, "мы завтра едем смоч"), recent: true))
    check(offer.answer("треть дом", now: at(19, "мы завтра едем смоч")) == .again, "another letter: not shown, asked about the text as it is now")
    offer = asking(18)
    for n in 19...21 { _ = (offer.pressed(letter: true), offer.typed(at(n), recent: true)) }
    check(offer.answer("треть", now: at(21)) == .again, "two letters are left of it: not worth a card")
    offer = asking(18)
    _ = (offer.pressed(letter: true), offer.typed(at(19), recent: true))
    check(offer.answer(nil, now: at(19)) == .again, "nothing for the text before: asked about the text as it is now")
    offer = asking(18)
    check(offer.answer(nil, now: at(18)) == .nothing && !offer.looked(at(18).tail), "nothing for this text: it is not asked about again")
    offer = asking(18)
    check(offer.answer("треть дом", now: nil) == .nothing, "a key is on its way: the text is not known")
    offer = asking(18)
    check(offer.answer("треть дом", now: at(18, run: 2)) == .nothing, "another line")

    check(CompletionUserSettings.pause(owner: nil, fromKey: true) == 20 && CompletionUserSettings.pause(owner: nil, fromKey: false) == 120, "the pause, and the one of build 51 with the switch off")
    check(CompletionUserSettings.pause(owner: 200, fromKey: true) == 200 && CompletionUserSettings.pause(owner: 0, fromKey: false) == 0, "the owner's own pause comes first")
    check(CompletionUserSettings.pause(owner: nil, fromKey: true, missed: true) == 120 && CompletionUserSettings.pause(owner: 40, fromKey: true, missed: true) == 40, "after a wrong one the pause of build 51, or the owner's")

    offer = asking(18)
    offer.over()
    check(offer.typed(at(19), recent: true), "a question that was refused before the model (one word, a password asked for) does not keep the next letter from asking")

    // What stops it: a space and a sign are held for a correction, a Backspace changes the text.
    offer = asking(18)
    check(offer.pressed(letter: false) && offer.answer("треть дом", now: at(18)) == .nothing, "a space, a sign, a Backspace, a click: the question is taken back")
    check(!offer.typed(at(17), recent: true), "erasing asks nothing")
    offer = asking(18)
    check(!offer.typed(at(18), recent: true) && !offer.looked(at(18).tail), "the same text again is no question")
    _ = offer.answer("треть дом", now: at(18))
    check(!offer.asks(at(18)), "nor after its answer")

    // A correction of ours wrote the text anew.
    offer = asking(18)
    check(offer.typed(Typed(TypedTail("мы завтра идём смо", run: 1), keys: 18), recent: true, edited: true), "a corrected text is asked about")
    offer = asking(18)
    check(offer.typed(Typed(TypedTail("Мы завтра едем смот", run: 1), keys: 19), recent: true, edited: true) && offer.answer("реть", now: at(19)) == .nothing, "and the question about the text before is over")

    // The first letters of a line come before the poll has looked at it: whose field it is, nobody knows yet.
    offer = OfferFromKey()
    _ = offer.typed(at(1), recent: false)
    check(!offer.typed(at(2), recent: false), "a line nobody looked at asks nothing")
    check(offer.looked(at(2).tail) && !offer.looked(at(2).tail), "it is asked about once, at the look")
    offer = OfferFromKey()
    _ = (offer.typed(at(1), recent: false), offer.typed(at(2), recent: false), offer.pressed(letter: false))
    check(!offer.looked(at(3).tail), "a space was pressed before the look: its correction goes first")

    // Herdr: a click led to another pane. The look at the empty line there forgets no conversation, the one at its first letters does (`HerdrScreen.refresh`): they wait for it.
    offer = asking(18)
    _ = (offer.pressed(letter: false), offer.looked(TypedTail("", run: 2)), offer.typed(at(1, "почему", run: 2), recent: true))
    check(!offer.typed(at(2, "почему", run: 2), recent: true), "an empty line the poll looked at gives no key the right to ask")
    check(offer.looked(at(2, "почему", run: 2).tail), "the look at its letters asks")
    check(offer.typed(at(3, "почему", run: 2), recent: true), "and the keys after it")

    // «смо⌫о»: what was right to offer the first time is right the second.
    offer = asking(18)
    _ = (offer.answer("треть дом", now: at(18)), offer.pressed(letter: false), offer.typed(at(17), recent: true), offer.pressed(letter: true))
    check(offer.typed(at(18), recent: true) && offer.asks(at(18)), "a letter erased and typed again is asked about again")

    // Not to flicker: one that was wrong in this word waits for a pause as before, not for 20 ms.
    offer = asking(18)
    _ = (offer.answer("треть дом", now: at(18)), offer.missed(), offer.typed(at(19, "мы завтра едем смочь это"), recent: true))
    check(offer.hasMissed, "another letter was typed than the one offered")
    _ = offer.typed(at(20, "мы завтра едем смочь это"), recent: true)
    check(offer.hasMissed, "the word goes on")
    _ = (offer.pressed(letter: false), offer.typed(at(21, "мы завтра едем смочь это"), recent: true))
    check(!offer.hasMissed, "the next word is asked about at once")
    for next in [at(17), at(1, "да", run: 2)] {
        offer = asking(18)
        _ = (offer.answer("треть дом", now: at(18)), offer.missed(), offer.typed(at(19, "мы завтра едем смочь"), recent: true), offer.typed(next, recent: true))
        check(!offer.hasMissed, "erased, or another line: not that word any more")
    }

    // A suggestion taken with the right ⌥ is not typing, the letter after it is.
    offer = asking(18)
    _ = offer.answer("треть дом", now: at(18))
    offer.note(Typed(TypedTail(phrase, run: 1), keys: 18))
    check(offer.typed(Typed(TypedTail(phrase + "а", run: 1), keys: 19), recent: true), "the letter after a suggestion that was taken")

    // Past the end the tap keeps of a line, letters are told by the keys: «ааа…» looks the same after any of them.
    let long = String(repeating: "а", count: 260)
    offer = OfferFromKey()
    _ = (offer.typed(at(229, long), recent: true), offer.typed(at(230, long), recent: true), offer.asks(at(230, long)))
    _ = (offer.pressed(letter: true), offer.pressed(letter: true))
    check(offer.answer("аааааа", now: at(232, long)) == .show("аааа"), "two letters after two keys")

    // « и » typed fast behind a slow word: the second space is held while «и» comes through. A card made for «… и» then would be written after a space it does not know.
    var held = KeysUnderWay()
    held.pressed(passed: false, idle: true)
    held.pressed(passed: false, idle: false)
    held.pressed(passed: false, idle: false)
    held.came()
    held.came()
    check(held.count == 1, "the first space and the letter came, the second space did not: \(held.count)")
    held.came()
    check(held.count == 0, "nothing is under way")
    held.pressed(passed: true, idle: true)
    check(held.count == 0, "a key nothing held")
    held.pressed(passed: false, idle: true)
    held.pressed(passed: false, idle: true)
    check(held.count == 1, "a held key that never came (dropped with its window) is forgotten at the next one")

    // The owner's earlier lines beside the typed text: chosen for the words that stand there, not for the first two letters of the line.
    let history = ["договор с клиентом подписан вчера", "сборка прошла без ошибок", "клиенту отправил счёт за декабрь"]
    var kept = KeptExamples()
    var seen: [String: [String]] = [:]
    let sentence = "проверь договор и сборку"
    for n in 1...sentence.count { let left = String(sentence.prefix(n)); seen[left] = kept.examples(history: history, field: left) }
    check(seen["пр"] == [], "nothing fits two letters")
    check(seen["проверь договор "] == [history[0]], "a word typed out finds its line: \(seen["проверь договор "] ?? [])")
    check(kept.examples(history: [], field: sentence + "х") == seen[sentence], "within a word they stay, and nothing is searched for")
    let line = String(repeating: "слово ", count: 40)
    check(kept.examples(history: history, field: String((line + "договор ").suffix(200))) == [history[0]] && kept.examples(history: history, field: String((line + "договор на").suffix(200))) == [history[0]],
          "past the end the tap keeps of a line too")
    _ = kept.examples(history: history, field: "клиенту")
    check(kept.examples(history: history, field: "сборка") == [history[1]], "the first word of another line is another word")
    _ = kept.examples(history: history, field: sentence)
    kept.forget()
    check(kept.examples(history: ["сборку проверь ещё раз"], field: sentence + "х") == ["сборку проверь ещё раз"], "another field, or the history cleared: searched for again")

    // Wiring that no rule can hold: read in the source.
    let root = FileManager.default.currentDirectoryPath + "/Sources/TypeTuneApp/"
    func source(_ name: String) -> String { (try? String(contentsOfFile: root + name, encoding: .utf8)) ?? "" }
    func inOrder(_ text: String, _ parts: String...) -> Bool {
        var rest = text[...]
        for part in parts {
            guard let found = rest.range(of: part) else { return false }
            rest = rest[found.upperBound...]
        }
        return true
    }
    let controller = source("Continuation/ContinuationController.swift"), tap = source("KeyTap.swift"), mode = source("SystemMode.swift")
    check(inOrder(controller, "func generate(for position", "let sequence = hook.sequence", "if fromKey, typedNow?() == nil { return", "FieldPosition.focused(policy)", "func produce("),
          "where the field is read no question begins under a held space or sign")
    check(inOrder(controller, "private var looked:", "didSet { if looked == nil { screenRead = nil } }"), "the text of a terminal is not kept once it is left")
    check(inOrder(controller, "private struct ScreenRead", "lazy var talk", "func generateTerminal(", "screenRead?.talk"), "it is read through for the conversation once, not at every letter")
    check(inOrder(controller, "func reset(", "kept.forget()", "func changed("), "another line or field: the examples too")
    check(inOrder(tap, "if !commaKey(key) {", "underWay.pressed(passed: false, idle: false)", "return false", "run(.user(key))"), "a ⌥Z kept for an undo is under way until it is given back")
    check(inOrder(mode, "func tick(notified: Bool)", "keys?.setFrontApp(app?.bundleIdentifier)", "PollCadence.lightLook("), "the tap hears at every look which app is in front")
    check(inOrder(tap, "func setFrontApp(", "continuation?.setFront(bundle)") && inOrder(tap, "let bundle = app?.bundleIdentifier ??", "self?.setFrontApp(bundle)", "if bundle.map(HostFieldPolicy.permitsKeys) == false") && tap.components(separatedBy: "continuation?.setShut(").count == 5, "and the card hears it, and of a secret field")
    check(inOrder(tap, "func takeContinuation(", "guard barrier.isIdle, KeystrokeWriter.canPost else {", "later(", "mayTouchContinuation("), "the right ⌘ while a key is held waits for it, the card stays")
    check(inOrder(mode, "func lookAtOpening(run: Int)", "guard layoutFixes || keyCommas || tailOn", "HerdrScreen.field()"), "the agent's field is not read for corrections that are all switched off")
    if !failed.isEmpty { throw OfferFromKeyFailure(failed: failed) }
    return count
}
