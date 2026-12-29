import Decisions

private struct ReviewT12Failure: Error { let failed: [String] }

/// Session 17, findings of the independent review T1.2 (`benchmarks/input/g9-commas-session17/review-T1.2.md`).
func checkReviewT12() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    let now = ContinuousClock.now
    func at(_ ms: Int) -> ContinuousClock.Instant { now + .milliseconds(ms) }

    // №1. Enter in a readable field: commas only on a field that shows what was typed before the Enter.
    check(EnterField.tail("Да конечно") == "конечно" && EnterField.tail("Ну. Да конечно. ") == "конечно. " &&
          EnterField.tail("first\nДа ") == "Да " && EnterField.tail("") == "",
          "the typed line's last word and what follows it")
    var late = EnterField(typed: "да конечно", at: now)
    check(late.next(.text("да конеч"), at: at(0)) == .again, "the last keys not shown yet (Chromium): read again")
    check(late.next(.text("да конечно"), at: at(10)) == .text("да конечно"), "then the field's text")
    var never = EnterField(typed: "да конечно", at: now)
    check(never.next(.text("да конеч"), at: at(0)) == .again &&
          never.next(.text("да конеч"), at: at(61)) == .skip("field-text"), "never shown: no edit at this Enter")
    var sign = EnterField(typed: "Да конечно.", at: now)
    check(sign.next(.text("Ну. Да конечно."), at: at(0)) == .text("Ну. Да конечно."),
          "no word before the Enter: the end of the history")
    var nothing = EnterField(typed: "", at: now)
    check(nothing.next(.text("old text"), at: at(0)) == .text("old text"), "nothing typed since the reset: nothing to wait for")
    var terminal = EnterField(typed: "ghbdtn", at: now)
    check(terminal.next(.unreadable, at: at(0)) == .unreadable, "a terminal: the typed history")

    // №2. A plain word is in one alphabet: a word read with a stale layout table is not one.
    check(TypingComma(left: "Я думаю Пithub прав ", lag: 2) == nil, "no gap across a word in two alphabets")
    check(TypingComma(left: "Я думаю GitHub прав ", lag: 2) != nil, "an English word in a Russian line still is plain")

    // №3. Documents what KeyTap relies on: the barrier becomes idle when its last held key passes the tap, with no
    // output of its own. A comma waiting for the barrier is written then (KeyTap, after `.replayed`).
    var barrier = EditBarrier<Int>(holdLimit: .seconds(1000))
    let space = EditBarrier<Int>.Key(event: 1, kind: .keyDown, code: 49, modifiers: [], isRepeat: false)
    let held = barrier.handle(.user(space), at: now) { _ in true }
    var generation: UInt32?
    for output in held { if case .decide(let g) = output { generation = g } }
    let released = generation.map { g in barrier.handle(.decision(g, nil), at: now) { _ in false } } ?? []
    var releasedID: UInt32?
    var ended = false
    for output in released {
        if case .end(.keep) = output { ended = true }
        if case .release(_, let id) = output { releasedID = id }
    }
    check(ended && releasedID != nil && released.count == 2 && !barrier.isIdle,
          "a kept decision ends the barrier and releases the space; not idle until it passes the tap")
    let passed = releasedID.map { id in barrier.handle(.replayed(id), at: now) { _ in false } }
    check(passed?.isEmpty == true && barrier.isIdle, "its echo makes the barrier idle, with no output")

    // №5. A late answer for an earlier hold does not take the next hold's check.
    var verify = HeldCheck<String>()
    verify.start("first")
    verify.holding(1)
    verify.start("second")
    verify.holding(2)
    check(verify.answer(1) == nil && verify.payload == "second", "a late answer for hold 1 leaves hold 2's check")
    check(verify.answer(2) == "second" && verify.payload == nil, "hold 2's own answer takes it")

    // №6. The 1 s check timer of an earlier ⌥Z leaves a newer one alone.
    var newer = SwallowedKey(down: 2, code: 6, at: at(500))
    var untouched = false
    if case .none = newer.expire(started: now, sameText: false, at: at(1000)) { untouched = newer.phase == .checking }
    check(untouched, "an earlier key's timer does not drop a newer ⌥Z")
    var given: [Int]?
    if case .post(let events) = newer.expire(started: at(500), sameText: true, at: at(1500)) { given = events }
    check(given == [2], "its own timer gives it back as typed")
    var changed = SwallowedKey(down: 3, code: 6, at: now)
    var dropped = false
    if case .dropped = changed.expire(started: now, sameText: false, at: at(1000)) { dropped = changed.phase == .consumed }
    check(dropped, "its own timer after a reset drops it: nothing sent, nothing undone")

    // №7. Two commas of one edit with a full history: both at their places, the history trimmed once.
    var word = TypedWord()
    for _ in 0..<810 {
        for (code, character) in zip([UInt16(0), 11, 8, 2], "abcd") {
            word.keyDown(code: code, character: character, modifiers: [])
        }
        word.keyDown(code: 49, character: " ", modifiers: [])
    }
    let before = Array(word.history)
    let dropped0 = word.dropped
    var expected = before
    expected.insert(",", at: 200)
    expected.insert(",", at: 100)
    check(before.count == TypedWord.historyLimit && word.insert(",", at: [100, 200]) &&
          word.history == String(expected.suffix(TypedWord.historyLimit)) && word.dropped == dropped0 + 2,
          "two commas at a full history: both at their places")
    check(!word.insert(",", at: [100, 4100]) && word.history == String(expected.suffix(TypedWord.historyLimit)),
          "one place outside the history: nothing inserted")

    // №8. A window change the tap has already reset at (a click, a shortcut, an app activation) is not reset late.
    var watch = FocusWatch<Int>()
    check(!watch.moved(to: FocusTarget(pid: 7, window: 1, element: 10), same: ==, switches: 4), "the first look")
    check(!watch.moved(to: FocusTarget(pid: 7, window: 2, element: 20), same: ==, switches: 5),
          "a click or a shortcut since the last look ended the history already")
    check(watch.last?.window == 2, "the new window is watched")
    check(watch.moved(to: FocusTarget(pid: 7, window: 3, element: 30), same: ==, switches: 5),
          "no reset by the tap since the last look: the late reset")
    guard failed.isEmpty else { throw ReviewT12Failure(failed: failed) }
    return count
}
