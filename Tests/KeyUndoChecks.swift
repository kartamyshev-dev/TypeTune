import Decisions

private struct KeyUndoFailure: Error { let failed: [String] }

/// В3: undo of our edit at Enter in a document; В4: a ⌥Z swallowed for an undo while it is checked.
func checkKeyUndo() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    let now = ContinuousClock.now

    // В3: step over the line break (Left), erase what we wrote, type the original, step back (Right), switch back.
    let arrows = KeystrokeEdit(deleteCount: 6, text: "ghbdtn", layout: "en", skip: 1)
    check(arrows?.skip == 1 && arrows?.eventCount == 2 * (6 + 1 + 2), "arrows are events of the edit")
    check(KeystrokeEdit(deleteCount: 1, text: "", layout: nil, skip: 5) == nil, "a short step only")
    // В4: the ⌥Z is swallowed while its undo is checked.
    typealias Key = SwallowedKey<Int>
    func posted(_ step: Key.Step) -> [Int]? { if case .post(let events) = step { events } else { nil } }
    func swallowed(_ step: Key.Step) -> Bool { if case .swallow = step { true } else { false } }
    func passed(_ step: Key.Step) -> Bool { if case .pass = step { true } else { false } }
    var z = Key(down: 1, code: 6, at: now)
    check(swallowed(z.key(2, kind: .keyDown, code: 6, isRepeat: true)), "its repeats are swallowed")
    check(passed(z.key(3, kind: .flagsChanged, code: 58, isRepeat: false)), "Option released passes")
    check(swallowed(z.key(4, kind: .keyUp, code: 6, isRepeat: false)), "its release is swallowed")
    check(posted(z.key(5, kind: .keyDown, code: 0, isRepeat: false)) == [1, 4, 5] && z.phase == .reposted,
          "a key during the check: no undo, the ⌥Z goes out first, then the key")
    check(z.checked(true, at: now).isEmpty && z.phase == .reposted, "a late verdict changes nothing")
    var early = Key(down: 1, code: 6, at: now)
    check(posted(early.key(5, kind: .keyDown, code: 0, isRepeat: false)) == [1, 5], "before its release too")
    check(passed(early.key(4, kind: .keyUp, code: 6, isRepeat: false)), "then its release follows as usual")
    var clicked = Key(down: 1, code: 6, at: now)
    clicked.click()
    check(clicked.phase == .consumed && clicked.checked(false, at: now).isEmpty, "a click: nothing sent, nothing undone")
    check(swallowed(clicked.key(4, kind: .keyUp, code: 6, isRepeat: false)), "its release still swallowed")
    var failedCheck = Key(down: 1, code: 6, at: now)
    _ = failedCheck.key(4, kind: .keyUp, code: 6, isRepeat: false)
    check(failedCheck.checked(false, at: now) == [1, 4] && failedCheck.phase == .reposted, "a failed check: the ⌥Z after all")
    var verified = Key(down: 1, code: 6, at: now)
    check(verified.checked(true, at: now).isEmpty && verified.phase == .waiting, "verified: the undo waits for Option")
    check(posted(verified.key(5, kind: .keyDown, code: 7, isRepeat: false)) == [1, 5], "a key while waiting")
    var written = Key(down: 1, code: 6, at: now)
    _ = written.checked(true, at: now)
    written.wrote()
    check(written.phase == .consumed && passed(written.key(5, kind: .keyDown, code: 0, isRepeat: false)),
          "after the undo keys pass")
    var late = Key(down: 1, code: 6, at: now)
    _ = late.checked(true, at: now)
    check(late.gaveUp() == [1] && late.phase == .reposted, "Option held too long: the ⌥Z after all")
    // В4 after the synthetic run: the write waits for Option, retried every 20 ms for 2 s, then the ⌥Z after all; a
    // check without an answer for 1 s gives it back; another field drops it.
    var retry = Key(down: 1, code: 6, at: now)
    _ = retry.key(4, kind: .keyUp, code: 6, isRepeat: false)
    check(retry.expireCheck(at: now + .milliseconds(900)) == nil, "the check may take its time")
    _ = retry.checked(true, at: now + .milliseconds(10))
    func write(_ step: Key.Write) -> String {
        switch step {
        case .now: "now"
        case .retry(let delay): "retry \(delay)"
        case .giveUp(let events): "give up \(events)"
        case .drop: "drop"
        }
    }
    check(write(retry.write(canPost: false, at: now + .milliseconds(30))) == "retry \(Key.retry)",
          "Option still shown: again in 20 ms")
    check(write(retry.write(canPost: true, at: now + .milliseconds(50))) == "now", "then written")
    check(write(retry.write(canPost: false, at: now + .milliseconds(10) + Key.limit)) == "give up [1, 4]" &&
          retry.phase == .reposted, "2 s: the ⌥Z after all")
    // Review r4 №1: the main thread does not allow the field now (`holdAllowed`: one tick with an owner it could not
    // read, a panel over the app). The undo waits as for Option; still not allowed at 2 s, the ⌥Z is dropped as at a
    // field change: nothing sent, nothing undone. Never typed as its character.
    var offField = Key(down: 1, code: 6, at: now)
    _ = offField.key(4, kind: .keyUp, code: 6, isRepeat: false)
    _ = offField.checked(true, at: now + .milliseconds(10))
    check(write(offField.write(canPost: true, allowed: false, at: now + .milliseconds(30))) == "retry \(Key.retry)",
          "the field not allowed: again in 20 ms, not the ⌥Z")
    check(write(offField.write(canPost: true, allowed: true, at: now + .milliseconds(200))) == "now",
          "allowed again: written")
    var neverAllowed = Key(down: 1, code: 6, at: now)
    _ = neverAllowed.key(4, kind: .keyUp, code: 6, isRepeat: false)
    _ = neverAllowed.checked(true, at: now + .milliseconds(10))
    check(write(neverAllowed.write(canPost: true, allowed: false, at: now + .milliseconds(10) + Key.limit)) == "drop" &&
          neverAllowed.phase == .consumed, "not allowed for 2 s: dropped, nothing sent, nothing undone")
    check(swallowed(neverAllowed.key(4, kind: .keyUp, code: 6, isRepeat: false)), "its release is still swallowed")
    var blocked = Key(down: 1, code: 6, at: now)
    _ = blocked.checked(true, at: now)
    check(write(blocked.write(canPost: false, allowed: true, at: now + Key.limit)) == "give up [1]",
          "allowed but Option still shown at 2 s: the ⌥Z after all, as before")
    var silent = Key(down: 1, code: 6, at: now)
    check(silent.expireCheck(at: now + Key.checkLimit) == [1] && silent.phase == .reposted, "no answer in 1 s")
    var moved = Key(down: 1, code: 6, at: now)
    moved.fieldChanged()
    check(moved.phase == .consumed && moved.checked(true, at: now).isEmpty && moved.expireCheck(at: now + .seconds(5)) == nil,
          "another field: dropped, nothing sent, nothing undone")
    // The coordinator after the redesign: in a readable field a comma is written as an undo is: the barrier holds new
    // keys, the field confirms it ends with exactly the text the edit erases, then the edit. macOS autocorrect may
    // change a word on the space without our keys: then nothing is written and the keys go out as typed.
    check(!CommaPlace.fieldAgrees(left: "Well the weather is", typed: "Well teh weather is", deleteCount: 15),
          "autocorrect changed a word in the tail: no comma")
    check(CommaPlace.fieldAgrees(left: "Well teh weather is", typed: "Well teh weather is", deleteCount: 15) &&
          CommaPlace.fieldAgrees(left: "Old text. Well teh weather is", typed: "Well teh weather is", deleteCount: 15),
          "the field ends with the erased text")
    check(!CommaPlace.fieldAgrees(left: "is", typed: "Well teh weather is", deleteCount: 15), "a field shorter than the edit")
    typealias Barrier = EditBarrier<Int>
    let typedKey = Barrier.Key(event: 7, kind: .keyDown, code: 0, modifiers: [], isRepeat: false)
    let comma = KeystrokeEdit(deleteCount: 3, text: ", ab", layout: nil)!
    for agreed in [false, true] {
        var barrier = Barrier(holdLimit: .milliseconds(150), stepLimit: .milliseconds(250))
        var generation: UInt32?
        for output in barrier.handle(.hold, at: now, decides: { _ in false }) {
            if case .verify(let g) = output { generation = g }
        }
        check(generation != nil && !barrier.isIdle, "held for the field check (\(agreed))")
        let held = barrier.handle(.user(typedKey), at: now + .milliseconds(5)) { _ in false }
        check(held.contains { if case .hold = $0 { true } else { false } }, "a key during the check waits (\(agreed))")
        var outputs = barrier.handle(.decision(generation ?? 0, agreed ? comma : nil), at: now + .milliseconds(30)) { _ in false }
        let edited = outputs.contains { if case .edit = $0 { true } else { false } }
        if edited {
            for _ in 0..<comma.eventCount {
                outputs += barrier.handle(.own(generation ?? 0), at: now + .milliseconds(31)) { _ in false }
            }
        }
        let released = outputs.contains { if case .release(let key, _) = $0 { key.event == 7 } else { false } }
        check(edited == agreed && released, agreed ? "confirmed: the comma, then the key" : "not confirmed: no edit, the key as typed")
    }
    var silentField = Barrier(holdLimit: .milliseconds(150), stepLimit: .milliseconds(250))
    _ = silentField.handle(.hold, at: now) { _ in false }
    _ = silentField.handle(.user(typedKey), at: now + .milliseconds(5)) { _ in false }
    let expired = silentField.handle(.tick, at: now + .milliseconds(150)) { _ in false }
    check(expired.contains { if case .release(let key, _) = $0 { key.event == 7 } else { false } } &&
          !expired.contains { if case .edit = $0 { true } else { false } }, "no answer from the field: the key as typed")
    if !failed.isEmpty { throw KeyUndoFailure(failed: failed) }
    return count
}

/// Session 17 (T1.1), В3 in Chromium: synthetic run 2026-12-16-1652 (temporary log, lengths only). After Enter in a
/// contenteditable the caret on the new empty line is reported at the line break: caret 6, length 7, the break last;
/// TextEdit and a textarea report it after the break (7 of 7). The undo after Enter must work there too, and only there.
func checkEnterUndoField() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    func ends(_ text: String, left: String, right: String?, caret: Int, length: Int, count: Int?, chromium: Bool) -> Bool {
        UndoField.ends(with: text, left: left, right: right, caret: caret, length: length, count: count, chromium: chromium)
    }
    check(ends("привет\n", left: "привет\n", right: "", caret: 7, length: 7, count: 7, chromium: false),
          "TextEdit: the caret after the break")
    check(ends("привет\n", left: "привет\n", right: "", caret: 7, length: 7, count: 7, chromium: true),
          "a Chrome textarea: the same")
    check(ends("привет\n", left: "Ну привет", right: "\n", caret: 9, length: 10, count: 10, chromium: true),
          "a Chrome contenteditable: the caret reported at the break, the break last, the length the Enter left")
    check(ends(", конечно\n", left: "Да, конечно", right: "\n", caret: 11, length: 12, count: 12, chromium: true),
          "the same with our comma")
    check(!ends("привет\n", left: "привет", right: "\n", caret: 6, length: 7, count: 8, chromium: true),
          "a break that was there before (Enter added nothing): no undo, Left would land inside the word")
    check(!ends("привет\n", left: "привет", right: "\n", caret: 6, length: 7, count: nil, chromium: true),
          "length unknown: no undo")
    check(!ends("привет\n", left: "привет", right: "\nмир", caret: 6, length: 10, count: 10, chromium: true),
          "text after the break: the caret may be at the end of the line")
    check(!ends("привет\n", left: "привет", right: "\n", caret: 6, length: 7, count: 7, chromium: false),
          "only Chromium reports the caret at the break")
    check(!ends("привет\n", left: "привет", right: nil, caret: 6, length: 7, count: 7, chromium: true),
          "the break not read: no undo")
    check(!ends("привет\n", left: "прив", right: "\n", caret: 4, length: 5, count: 5, chromium: true),
          "the field must end with what we wrote")
    check(!ends("привет ", left: "привет", right: "\n", caret: 6, length: 7, count: 7, chromium: true),
          "the caret at a break counts only for a text that ends with one")
    // Synthetic run 2026-12-16-1724: erasing the whole first line left Chrome's empty-line break behind ("ghbdtn\n\n",
    // `g9-enter-undo`); with a word before ours on the line the text came back exact (`g9-enter-undo-line`).
    check(!ends("привет\n", left: "привет", right: "\n", caret: 6, length: 7, count: 7, chromium: true),
          "the undo would empty the line: no undo there")
    check(!ends("привет\n", left: "Первая\nпривет", right: "\n", caret: 13, length: 14, count: 14, chromium: true),
          "nor on a later line it would empty")
    guard failed.isEmpty else { throw KeyUndoFailure(failed: failed) }
    return count
}
