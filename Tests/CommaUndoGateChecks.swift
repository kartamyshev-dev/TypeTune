import Decisions

/// Session 17: ⌥Z while the barrier holds keys (`g9-undo-fast`), the reasons a ⌥Z is not taken or an undo is gone
/// (the log), and the review remainder: a ⌥Z released into a field we no longer own.
func checkCommaUndoGate() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    let now = ContinuousClock.now
    typealias Gate = CommaUndoGate

    func verdict(kind: KeyEventKind = .keyDown, code: UInt16 = 6, modifiers: KeyModifiers = [.option],
                 isRepeat: Bool = false, hasUndo: Bool = true, windowOpen: Bool = true, barrierIdle: Bool = true,
                 editsAllowed: Bool = true, secure: Bool = false, canCheck: Bool = true) -> Gate.Verdict {
        Gate.verdict(kind: kind, code: code, modifiers: modifiers, isRepeat: isRepeat, hasUndo: hasUndo,
                     windowOpen: windowOpen, barrierIdle: barrierIdle, editsAllowed: editsAllowed, secure: secure,
                     canCheck: canCheck)
    }
    check(verdict() == .take, "an armed undo, a free barrier: taken")
    check(verdict(barrierIdle: false) == .later, "an armed undo while keys are held: taken once the barrier is free")
    check(verdict(hasUndo: false) == .skip(.notArmed), "nothing to undo: skipped, not-armed")
    check(verdict(hasUndo: false, barrierIdle: false) == .skip(.notArmed), "nothing to undo while held: not-armed")
    check(verdict(windowOpen: false) == .skip(.window), "the 10 s are over: window")
    check(verdict(editsAllowed: false) == .skip(.editsOff), "edits not allowed: edits-off")
    check(verdict(secure: true) == .skip(.secure), "Secure Input: secure")
    check(verdict(canCheck: false) == .skip(.noCheck), "no field check wired: no-check")
    check(verdict(barrierIdle: false, secure: true) == .skip(.secure), "Secure Input while held: skipped now, not queued")
    check(verdict(hasUndo: false, windowOpen: false, secure: true) == .skip(.notArmed), "the first reason wins")
    check(verdict(kind: .keyUp) == .ignore && verdict(kind: .flagsChanged) == .ignore, "only a key press is judged")
    check(verdict(isRepeat: true) == .ignore, "a repeat is not judged")
    check(verdict(code: 7) == .ignore, "another key")
    check(verdict(modifiers: [.option, .shift]) == .ignore && verdict(modifiers: [.option, .command]) == .ignore &&
          verdict(modifiers: [.option, .control]) == .ignore && verdict(modifiers: []) == .ignore,
          "Option exactly: the others are no undo and no log")
    check(verdict(modifiers: [.option, .capsLock]) == .take && verdict(modifiers: [.option, .function]) == .take,
          "Caps Lock and fn do not matter")
    check(Set(Gate.Skip.allCases.map(\.rawValue)).count == Gate.Skip.allCases.count &&
          Gate.Skip.allCases.map(\.rawValue) == ["not-armed", "window", "edits-off", "secure", "no-check", "no-edit"],
          "the skip reasons as logged")

    // Why an armed undo is gone.
    check(Gate.Cleared.reset(.click).why == "click" && Gate.Cleared.reset(.focus).why == "focus" &&
          Gate.Cleared.reset(.navigation).why == "navigation" && Gate.Cleared.reset(.line).why == "line" &&
          Gate.Cleared.reset(.shortcut).why == "shortcut" && Gate.Cleared.reset(.secure).why == "secure",
          "a reset gives its own reason")
    check([Gate.Cleared.replaced, .command, .commasOff, .fieldEdit, .erased, .edited, .stopped, .used, .typedOver]
        .map(\.why) == ["replaced", "command", "commas-off", "field-edit", "erased", "edited", "stop", "used",
                        "typed-over"], "the other reasons as logged")

    // The ⌥Z that arrives while the barrier holds keys waits behind them.
    typealias Key = SwallowedKey<Int>
    func requeued(_ step: Key.Step) -> [Int]? { if case .requeue(let events) = step { events } else { nil } }
    func posted(_ step: Key.Step) -> [Int]? { if case .post(let events) = step { events } else { nil } }
    func swallowed(_ step: Key.Step) -> Bool { if case .swallow = step { true } else { false } }
    func passed(_ step: Key.Step) -> Bool { if case .pass = step { true } else { false } }
    var queued = Key(down: 1, code: 6, at: now, queued: true)
    check(queued.phase == .queued, "a ⌥Z behind held keys is queued, not checked")
    check(swallowed(queued.key(2, kind: .keyDown, code: 6, isRepeat: true)), "its repeat is swallowed")
    check(passed(queued.key(3, kind: .flagsChanged, code: 58, isRepeat: false)), "Option released passes")
    check(swallowed(queued.key(4, kind: .keyUp, code: 6, isRepeat: false)), "its release is swallowed")
    check(queued.checked(true, at: now).isEmpty && queued.phase == .queued, "no verdict before its turn")
    check(queued.expireCheck(at: now + .seconds(5)) == nil, "no check timer before its turn")
    check(queued.write(canPost: true, at: now).isGiveUpEmpty, "nothing to write before its turn")
    var later = queued
    check(requeued(later.key(5, kind: .keyDown, code: 0, isRepeat: false)) == [1, 4] && later.phase == .reposted,
          "a key behind it while held: the ⌥Z and its release go back into the queue, ahead of that key")
    check(passed(later.key(6, kind: .keyUp, code: 0, isRepeat: false)), "the rest passes as usual")
    var plain = Key(down: 1, code: 6, at: now, queued: true)
    check(requeued(plain.key(5, kind: .keyDown, code: 0, isRepeat: false)) == [1], "without a release seen: the press alone")
    var turn = Key(down: 1, code: 6, at: now, queued: true)
    _ = turn.key(4, kind: .keyUp, code: 6, isRepeat: false)
    turn.begin(at: now + .milliseconds(60))
    check(turn.phase == .checking && turn.started == now + .milliseconds(60), "its turn: the check starts, its timer is named")
    check(posted(turn.key(5, kind: .keyDown, code: 0, isRepeat: false)) == [1, 4, 5], "a key during its check: as before")
    check(turn.checked(true, at: now).isEmpty && turn.phase == .reposted, "a late verdict changes nothing")
    var started = Key(down: 1, code: 6, at: now)
    started.begin(at: now + .seconds(1))
    check(started.phase == .checking && started.started == now, "begin only moves a queued key")
    var clicked = Key(down: 1, code: 6, at: now, queued: true)
    clicked.click()
    check(clicked.phase == .consumed && swallowed(clicked.key(4, kind: .keyUp, code: 6, isRepeat: false)),
          "a click while queued: nothing sent, nothing undone")
    var moved = Key(down: 1, code: 6, at: now, queued: true)
    moved.fieldChanged()
    check(moved.phase == .consumed, "another field while queued: dropped")
    var nothing = Key(down: 1, code: 6, at: now, queued: true)
    _ = nothing.key(4, kind: .keyUp, code: 6, isRepeat: false)
    check(nothing.giveBack() == [1, 4] && nothing.phase == .reposted, "no undo at its turn: the ⌥Z as typed, with its release")
    check(nothing.giveBack().isEmpty, "given back once")
    var checking = Key(down: 1, code: 6, at: now)
    check(checking.giveBack().isEmpty && checking.phase == .checking, "only a queued key is given back this way")

    // Review remainder (stage 2): a key while the field is no longer allowed (a panel opened on top). The ⌥Z is dropped,
    // only the key goes out; the ⌥Z's release stays swallowed.
    var hostile = Key(down: 1, code: 6, at: now)
    check(posted(hostile.key(5, kind: .keyDown, code: 0, isRepeat: false, allowed: false)) == [5] &&
          hostile.phase == .consumed, "field not allowed, during the check: the key alone")
    check(swallowed(hostile.key(4, kind: .keyUp, code: 6, isRepeat: false)), "the ⌥Z's release stays swallowed")
    var waiting = Key(down: 1, code: 6, at: now)
    _ = waiting.checked(true, at: now)
    check(posted(waiting.key(5, kind: .keyDown, code: 0, isRepeat: false, allowed: false)) == [5] &&
          waiting.phase == .consumed, "field not allowed, while waiting for Option: the key alone")
    var hostileQueued = Key(down: 1, code: 6, at: now, queued: true)
    check(passed(hostileQueued.key(5, kind: .keyDown, code: 0, isRepeat: false, allowed: false)) &&
          hostileQueued.phase == .consumed, "field not allowed, while queued: dropped, the key goes its way")
    var allowed = Key(down: 1, code: 6, at: now)
    check(posted(allowed.key(5, kind: .keyDown, code: 0, isRepeat: false, allowed: true)) == [1, 5],
          "allowed: the ⌥Z goes out first, as before")

    // The order through the barrier: the held space, then the ⌥Z behind it, then the key after the ⌥Z.
    typealias Barrier = EditBarrier<Int>
    var barrier = Barrier()
    let space = Barrier.Key(event: 10, kind: .keyDown, code: 49, modifiers: [], isRepeat: false)
    _ = barrier.handle(.user(space), at: now) { $0.code == 49 }
    check(!barrier.isIdle, "the space is held")
    let option = verdict(barrierIdle: barrier.isIdle)
    check(option == .later, "⌥Z at that moment: later")
    let after = Barrier.Key(event: 12, kind: .keyDown, code: 0, modifiers: [], isRepeat: false)
    let z = Barrier.Key(event: 11, kind: .keyDown, code: 6, modifiers: [.option], isRepeat: false)
    // The key after the ⌥Z cancels the undo: the ⌥Z is queued, then the key, behind the held space.
    _ = barrier.handle(.user(z), at: now) { _ in false }
    _ = barrier.handle(.user(after), at: now) { _ in false }
    var order: [Int] = []
    func record(_ outputs: [Barrier.Output]) -> UInt32? {
        for output in outputs {
            switch output {
            case .replay(let key, let id), .retype(let key, let id), .release(let key, let id):
                order.append(key.event)
                return id
            default:
                break
            }
        }
        return nil
    }
    var id = record(barrier.handle(.decision(1, nil), at: now) { _ in false })
    while let current = id { id = record(barrier.handle(.replayed(current), at: now) { _ in false }) }
    check(order == [10, 11, 12] && barrier.isIdle, "held keys leave in the order they came")

    if !failed.isEmpty { throw CommaUndoGateFailure(failed: failed) }
    return count
}

private struct CommaUndoGateFailure: Error { let failed: [String] }

private extension SwallowedKey.Write {
    var isGiveUpEmpty: Bool { if case .giveUp(let events) = self { events.isEmpty } else { false } }
}
