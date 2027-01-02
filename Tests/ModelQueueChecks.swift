import Decisions
import Foundation

private struct ModelQueueFailure: Error { let failed: [String] }

/// T6.3: the policy of the one model queue and the merge of edits that touch the same words. Pure logic, stand-in
/// time (seconds); no model, no keys. All assertions run; failures are listed.
func checkModelQueue() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    func request(_ id: Int, _ kind: ModelRequestKind, scope: String = "f", until: Double = 100) -> ModelRequest {
        ModelRequest(id: id, kind: kind, scope: scope, deadline: until)
    }

    // Plan, «Архитектурные решения»: layout in a hold > early switch > commas > typos > continuations.
    check(ModelRequestKind.layout > .early && ModelRequestKind.early > .comma && ModelRequestKind.comma > .typo &&
          ModelRequestKind.typo > .continuation, "the plan's order")
    check(ModelRequestKind.question < ModelRequestKind.typo && ModelRequestKind.question > .continuation,
          "a question mark sits between typos and continuations")

    // Idle: start at once.
    var queue = ModelQueue()
    check(queue.submit(request(1, .typo), now: 0) == [.start(1)], "idle queue starts the request")
    check(queue.running?.id == 1, "running")

    // A held space asks while a typo is scored: the typo yields and is run again later, not lost.
    check(queue.submit(request(2, .layout), now: 1) == [.cancel(1)], "layout preempts a typo")
    check(queue.yielded(1, now: 1.01) == [.start(2)], "layout starts when the typo gave way")
    check(queue.waiting.map(\.id) == [1], "the typo waits")
    check(queue.finished(2, now: 1.1) == [.start(1)], "the typo is run again after the layout")
    check(queue.finished(1, now: 1.2) == [] && queue.running == nil, "idle again")

    // Lower or equal rank never preempts.
    queue = ModelQueue()
    _ = queue.submit(request(1, .comma), now: 0)
    check(queue.submit(request(2, .typo), now: 0) == [] && queue.submit(request(3, .continuation), now: 0) == [],
          "lower ranks wait")
    check(queue.finished(1, now: 0.1) == [.start(2)], "typo before continuation")

    // Order of the waiting: rank first, then arrival.
    queue = ModelQueue()
    _ = queue.submit(request(1, .layout), now: 0)
    _ = queue.submit(request(2, .continuation), now: 0)
    _ = queue.submit(request(3, .typo, scope: "a"), now: 0)
    _ = queue.submit(request(4, .typo, scope: "b"), now: 0)
    _ = queue.submit(request(5, .comma), now: 0)
    var order: [Int] = []
    var next = queue.finished(1, now: 0.1)
    while case .start(let id)? = next.first {
        order.append(id)
        next = queue.finished(id, now: 0.2)
    }
    check(order == [5, 3, 4, 2], "comma, typos in arrival order, continuation")

    // Two typos of different words are both kept (a typo is not lost to the next word's job).
    queue = ModelQueue()
    _ = queue.submit(request(1, .typo, scope: "f|привте"), now: 0)
    check(queue.submit(request(2, .typo, scope: "f|мрия"), now: 0.1) == [], "no cancel for the next typo")
    check(queue.finished(1, now: 0.2) == [.start(2)], "both typos are scored")
    // The same word asked again replaces the waiting one.
    queue = ModelQueue()
    _ = queue.submit(request(1, .layout), now: 0)
    _ = queue.submit(request(2, .typo, scope: "w"), now: 0)
    check(queue.submit(request(3, .typo, scope: "w"), now: 0.1) == [.drop(2, .superseded)], "same word: newest request wins")
    check(queue.waiting.map(\.id) == [3], "one left")
    // Nor is the running one run again before the request that replaced it.
    queue = ModelQueue()
    _ = queue.submit(request(1, .typo, scope: "w"), now: 0)
    check(queue.submit(request(2, .typo, scope: "w"), now: 0.1) == [.cancel(1)] && queue.yielded(1, now: 0.2) == [.drop(1, .superseded), .start(2)], "a running request for the same word is stale too")

    // A request that waited past its deadline is dropped and reported, never silently.
    queue = ModelQueue()
    _ = queue.submit(request(1, .layout), now: 0)
    _ = queue.submit(request(2, .typo, scope: "w", until: 1.0), now: 0)
    _ = queue.submit(request(3, .continuation, until: 5.0), now: 0)
    check(queue.finished(1, now: 2.0) == [.drop(2, .expired), .start(3)], "expired typo is reported, the rest goes on")

    // Early switch and continuations: a newer one makes the older stale.
    queue = ModelQueue()
    _ = queue.submit(request(1, .early), now: 0)
    check(queue.submit(request(2, .early), now: 0.05) == [.cancel(1)], "new letter: running early is cancelled")
    check(queue.yielded(1, now: 0.06) == [.drop(1, .superseded), .start(2)], "old early is dropped, new one starts")
    check(queue.submit(request(3, .layout), now: 0.1) == [.cancel(2)], "layout takes over from early")
    check(queue.yielded(2, now: 0.11) == [.drop(2, .preempted), .start(3)], "the early decision is not repeated")
    queue = ModelQueue()
    _ = queue.submit(request(1, .layout), now: 0)
    _ = queue.submit(request(2, .continuation), now: 0)
    check(queue.submit(request(3, .continuation), now: 0.1) == [.drop(2, .superseded)], "newest continuation wins")

    // Commas: preempted, retried; a newer comma request covers the older.
    queue = ModelQueue()
    _ = queue.submit(request(1, .comma), now: 0)
    check(queue.submit(request(2, .layout), now: 0.1) == [.cancel(1)], "layout preempts commas")
    check(queue.yielded(1, now: 0.11) == [.start(2)] && queue.waiting.map(\.id) == [1], "comma waits")
    check(queue.submit(request(3, .comma), now: 0.2) == [.drop(1, .superseded)], "next space's commas cover the waiting ones")

    // Layout in a hold is never preempted nor replaced.
    queue = ModelQueue()
    _ = queue.submit(request(1, .layout, scope: "a"), now: 0)
    check(queue.submit(request(2, .layout, scope: "b"), now: 0) == [], "second hold waits")
    check(queue.finished(1, now: 0.1) == [.start(2)], "holds in order")

    // A request yielding again and again is dropped with its own reason (starvation).
    queue = ModelQueue()
    _ = queue.submit(request(1, .typo, scope: "w"), now: 0)
    var outcomes: [[ModelQueue.Action]] = []
    for round in 0..<ModelQueue.maxYields + 1 {
        let layoutID = 10 + round
        let t = Double(round)
        check(queue.submit(request(layoutID, .layout, scope: "s\(round)"), now: t) == [.cancel(1)], "round \(round): cancel")
        outcomes.append(queue.yielded(1, now: t + 0.01))
        if round < ModelQueue.maxYields { _ = queue.finished(layoutID, now: t + 0.02) }
    }
    check(outcomes.dropLast().allSatisfy { $0.count == 1 } && outcomes.last == [.drop(1, .starved), .start(10 + ModelQueue.maxYields)],
          "a typo is pushed aside maxYields times, then dropped with its own reason")

    // The owner left the field: withdrawn, not retried.
    queue = ModelQueue()
    _ = queue.submit(request(1, .typo), now: 0)
    _ = queue.submit(request(2, .continuation), now: 0)
    check(queue.withdraw(2) == [.drop(2, .withdrawn)], "waiting request withdrawn")
    check(queue.withdraw(1) == [.cancel(1)], "running request is cancelled")
    check(queue.yielded(1, now: 0.1) == [.drop(1, .withdrawn)], "and not put back")
    check(queue.withdraw(99) == [], "unknown id")
    check(queue.finished(99, now: 0) == [] && queue.yielded(99, now: 0) == [], "unknown ids are ignored")

    // The shared left context (KV cache of the prefix): the length of the part that is the same up to a word end.
    check(ModelQueue.sharedPrefix("Привет как дела ", "Привет как ды ") == 11, "common words")
    check(ModelQueue.sharedPrefix("Привет как", "Привет как дела") == 7, "a cut word is not shared")
    check(ModelQueue.sharedPrefix("Привет как ", "Привет как дела") == 11, "a whole word with its space")
    check(ModelQueue.sharedPrefix("abc", "xyz") == 0 && ModelQueue.sharedPrefix("", "x") == 0, "nothing in common")
    check(ModelQueue.sharedPrefix("a b ", "a b ") == 4, "same text")

    // One edit for the same words (EditMerge). Layout + capital at one space: «ghbdtn» after «привет.» is switched and capitalised
    // in the same edit; the fold keeps the edit as long as it was, so the layout undo (decision 48) is the same.
    let keepAll: (String) -> Bool = { _ in false }
    let switched = KeystrokeEdit(deleteCount: 6, text: "привет", layout: "ru")!
    let capital = EditMerge.layoutTail(after: switched, left: "Я сказал привет. ghbdtn", capitals: true, typography: true,
                                       keepsAsTyped: keepAll)
    check(capital?.old == "привет" && capital?.new == "Привет", "layout + capital: the capital of the switched word")
    let folded = capital.flatMap { EditMerge.fold($0, into: switched) }
    check(folded?.deleteCount == 6 && folded?.text == "Привет" && folded?.layout == "ru", "folded: same erase, capital in the text")
    check(EditMerge.layoutTail(after: switched, left: "Я сказал привет. ghbdtn", capitals: false, typography: false,
                               keepsAsTyped: keepAll) == nil, "both rules off: no tail fix")
    check(EditMerge.layoutTail(after: switched, left: "Я сказал привет. ghbdtn", capitals: true, typography: true,
                               keepsAsTyped: { $0 == "привет" }) == nil, "a word of the personal dictionary keeps its letter")
    check(EditMerge.layoutTail(after: switched, left: "Привет ghbdtn", capitals: true, typography: true, keepsAsTyped: keepAll) == nil,
          "no sentence end before: nothing to fold")
    let typed = KeystrokeEdit(deleteCount: 6, text: "привет", layout: nil)!
    check(EditMerge.layoutTail(after: typed, left: "Я сказал привет. ghbdtn", capitals: true, typography: true,
                               keepsAsTyped: keepAll) == nil, "only a layout edit takes a fold")
    // A dash reaches before the switched word: it does not lie inside the edit's text, so it is not folded.
    let dashEdit = KeystrokeEdit(deleteCount: 8, text: "столица", layout: "ru")!
    check(EditMerge.layoutTail(after: dashEdit, left: "Москва - cnjkbwf", capitals: true, typography: true,
                               keepsAsTyped: keepAll) == nil, "a fix outside the switched word is left to the tail path")
    // The tail path then finds nothing to do on the text the edit left (no second write).
    check(TailRules.change(left: "Я сказал привет. Привет ", capitals: true, typography: true) == nil,
          "after the fold the tail rules have nothing left at this space")

    // Typo + capital at one space (t7-typo-then-capital): one change from the typed text to the final one.
    let typo = TypoFix.change(head: "привте.", candidate: "привет.")!
    let found = EditMerge.typoTail(after: typo, right: " как", left: "привте. как ", capitals: true, typography: true,
                                   keepsAsTyped: keepAll)
    check(found?.merged.old == "те. как" && found?.merged.new == "ет. Как" && found?.merged.pair == "привте→привет",
          "typo + capital: one change")
    check(found?.tail.new == "Как", "the tail fix is kept for its refusal")
    if let found, let place = CommaPlace(typo: found.merged, right: "", typed: "привте. как ", dropped: 0, place: "f"),
       let write = CommaPlace.edit([place], typed: "привте. как ", dropped: 0) {
        let after = String("привте. как ".dropLast(write.edit.deleteCount)) + write.edit.text
        check(after == "привет. Как ", "one edit makes both")
        let history = write.replace
        check(history?.index == 4 && history?.count == 7 && history?.text == "ет. Как", "the history gets the final letters")
        if let undo = CommaUndo(typo: place, edit: write.edit, at: .now) {
            let back = undo.edit(typed: after)
            let restored = back.map { String(after.dropLast($0.deleteCount)) + $0.text }
            check(restored == "привте. как ", "one ⌥Z gives the typed letters back")
            check(undo.places == [TypoRefusals.place(pair: "привте→привет")], "the undo refuses the typo only (review T6.3 №5)")
        } else { check(false, "undo of the merged edit") }
    } else { check(false, "place and edit of the merged fix") }
    check(EditMerge.typoTail(after: typo, right: " как", left: "привте. как ", capitals: false, typography: false,
                             keepsAsTyped: keepAll) == nil, "rules off: typo alone")
    check(EditMerge.typoTail(after: typo, right: " как", left: "привте, как ", capitals: true, typography: true,
                             keepsAsTyped: keepAll) == nil, "no tail fix after the typo: typo alone")
    check(EditMerge.typoTail(after: typo, right: " как", left: "привте. дела ", capitals: true, typography: true,
                             keepsAsTyped: keepAll) == nil, "the typed text does not end with the fix's tail: no merge")

    // A fix waiting for the model is written after edits that began behind its place (T6.3), not after an earlier one.
    var own = OwnEdits()
    check(own.allBegan(atOrAfter: 20, since: 3, now: 3), "no edit since: kept")
    own.record(count: 4, start: 25)
    check(own.allBegan(atOrAfter: 20, since: 3, now: 4), "an edit behind the place")
    check(!own.allBegan(atOrAfter: 26, since: 3, now: 4), "an edit that began inside the place")
    check(!own.allBegan(atOrAfter: 20, since: 3, now: 5), "an edit the log does not know")
    own.record(count: 5, start: 12)
    check(!own.allBegan(atOrAfter: 20, since: 3, now: 5), "one edit began before the place")
    let afterFirst = own.allBegan(atOrAfter: 20, since: 4, now: 5)
    check(!afterFirst && own.allBegan(atOrAfter: 10, since: 4, now: 5), "only the edits since the stamp count")
    for index in 6..<20 { own.record(count: index, start: 100) }
    check(!own.allBegan(atOrAfter: 20, since: 3, now: 19), "an old edit left the log: not kept")


    // The ⌥Z of a capital folded into a layout edit: it takes the capital back and leaves the switched word.
    let foldEdit = KeystrokeEdit(deleteCount: 6, text: "Привет", layout: "ru")!
    if var folded = CommaUndo(folded: "привет", new: "Привет", pair: "q", edit: foldEdit, at: .now) {
        check(folded.isTypo && folded.places == [TypoRefusals.place(pair: "q")], "the capital's undo refuses the capital")
        _ = folded.delivered(.boundary)
        let back = folded.edit(typed: "Я сказал привет. Привет ")
        check(back.map { String("Я сказал привет. Привет ".dropLast($0.deleteCount)) + $0.text } == "Я сказал привет. привет ",
              "⌥Z gives the lower case back, the word stays switched")
    } else { check(false, "undo of a folded capital") }
    check(CommaUndo(folded: "x", new: "Y", pair: "q", edit: foldEdit, at: .now) == nil, "a change outside the edit's text has no undo")

    // The late write (T6.3): the tap's rule is a pure function. Red on code 29 (no late write there).
    var edits = OwnEdits()
    edits.record(count: 1, start: 30)
    func kept(sameText: Bool = false, allowed: Bool = true, readable: Bool = true, fix: Bool = true, resets: Bool = true,
              end: Int = 20, since: Int = 0, now: Int = 1) -> Bool {
        LateWrite.kept(sameText: sameText, allowed: allowed, readable: readable, isFix: fix, sameResets: resets, end: end,
                       log: edits, since: since, now: now)
    }
    check(kept(sameText: true, allowed: false, readable: false, fix: false, resets: false), "the same text is always kept")
    check(kept(), "an edit of ours behind the place: kept")
    check(!kept(allowed: false), "switch off: as on code 29")
    check(!kept(readable: false), "an unreadable field is never written late")
    check(!kept(fix: false), "commas are never written late")
    check(!kept(resets: false), "a click or a field change ends it")
    check(!kept(end: 31), "an edit that began inside the place")
    check(!kept(now: 2), "an edit the log does not know")
    edits.invalidateLast()
    check(!kept(), "the typed history was cut by that edit: nothing is kept")

    // Which undo holds a late write back (review T6.3 №1).
    let tailPair = "t7\u{1}cap\u{1}x\u{1}y"
    check(LateWrite.blocked(pair: tailPair, commaUndoOpen: true, anyUndoOpen: true, layoutUndoOpen: false) == "comma-undo",
          "a late capital or «?» does not take the open ⌥Z of a comma")
    check(LateWrite.blocked(pair: tailPair, commaUndoOpen: false, anyUndoOpen: true, layoutUndoOpen: false) == nil, "no undo open: written")
    check(LateWrite.blocked(pair: "привте→привет", commaUndoOpen: false, anyUndoOpen: true, layoutUndoOpen: true) == "layout-undo-late",
          "a late typo does not take the double-Shift undo of a later switch")
    check(LateWrite.blocked(pair: "привте→привет", commaUndoOpen: false, anyUndoOpen: true, layoutUndoOpen: false) == "undo-open-late",
          "a late typo does not take the ⌥Z of a newer capital or any other open undo (review Д2-2)")
    check(LateWrite.blocked(pair: "привте→привет", commaUndoOpen: false, anyUndoOpen: false, layoutUndoOpen: false) == nil,
          "nothing open: written")

    // The arbiter behind the model's queue, with a stand-in worker: ranks, yield and return, drop with a reason, withdrawal.
    final class Trace: @unchecked Sendable { var started: [Int] = [], failed: [Int] = [], time = 0.0 }
    let trace = Trace()
    let arbiter = ModelArbiter(clock: { trace.time }, start: { trace.started.append($0.id) })
    func entry(_ kind: ModelRequestKind) -> ModelEntry {
        let made = arbiter.makeEntry(kind: kind)
        made.fail = { [id = made.id] in trace.failed.append(id) }
        return made
    }
    let typoEntry = entry(.typo), layoutEntry = entry(.layout)
    arbiter.submit(typoEntry, scope: "w", useful: 3)
    check(trace.started == [typoEntry.id], "an idle model starts the request")
    arbiter.submit(layoutEntry, scope: "", useful: 5)
    check(typoEntry.stopRequested && trace.started == [typoEntry.id], "layout asks the typo to stop, and waits for it to stop")
    arbiter.ended(typoEntry, yielded: true)
    check(trace.started == [typoEntry.id, layoutEntry.id] && !typoEntry.stopRequested && trace.failed.isEmpty,
          "the typo gave way: the layout starts, the typo is kept")
    arbiter.ended(layoutEntry, yielded: false)
    check(trace.started.last == typoEntry.id && trace.started.count == 3, "the typo is run again after the layout")
    arbiter.ended(typoEntry, yielded: false)
    check(trace.failed.isEmpty, "nothing was lost")
    // A request that waited past its use is dropped and told so; a withdrawn one too.
    let busy = entry(.layout), late = entry(.typo), gone = entry(.question)
    arbiter.submit(busy, scope: "", useful: 5)
    arbiter.submit(late, scope: "a", useful: 1)
    arbiter.submit(gone, scope: "", useful: 3)
    arbiter.withdraw(gone.id)
    check(trace.failed == [gone.id], "withdrawn: answered at once")
    trace.time = 2
    arbiter.ended(busy, yielded: false)
    check(trace.failed == [gone.id, late.id], "expired while waiting: answered, not started")
    // The calling task was cancelled while the request ran: it is withdrawn and not put back.
    let running = entry(.typo)
    arbiter.submit(running, scope: "b", useful: 3)
    running.cancelTask()
    arbiter.withdraw(running.id)
    check(running.stopRequested && (try? running.check()) == nil, "a cancelled task stops the running request")
    arbiter.ended(running, yielded: true)
    check(trace.failed.last == running.id, "and it is not put back")


    // Early waits for a running typo batch, as in code 29 (review Д2-1: stopping it cost the early decisions); layout stops it.
    var waiting = ModelQueue()
    _ = waiting.submit(request(1, .typo, scope: "w"), now: 0)
    check(waiting.submit(request(2, .early), now: 0.01) == [], "early waits for a running typo batch")
    check(waiting.finished(1, now: 0.1) == [.start(2)], "and goes first after it")
    waiting = ModelQueue()
    _ = waiting.submit(request(1, .continuation), now: 0)
    check(waiting.submit(request(2, .early), now: 0.01) == [.cancel(1)], "early still stops a continuation")
    waiting = ModelQueue()
    _ = waiting.submit(request(1, .typo, scope: "w"), now: 0)
    check(waiting.submit(request(2, .layout), now: 0.01) == [.cancel(1)], "layout stops a typo")
    check(waiting.yielded(1, now: 0.02) == [.start(2)] && waiting.waiting.map(\.id) == [1], "and the typo is put back")
    var preempting = ModelQueue.Options()
    preempting.earlyPreemptsWork = true
    var eager = ModelQueue(options: preempting)
    _ = eager.submit(request(1, .typo, scope: "w"), now: 0)
    check(eager.submit(request(2, .early), now: 0.01) == [.cancel(1)], "the plan's strict order, as an option")


    guard failed.isEmpty else { throw ModelQueueFailure(failed: failed) }
    return count
}
