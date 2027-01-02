import Decisions

private struct HoldFailure: Error { let rule: String }

/// Decision 53: a key held by the barrier is never delivered into a window that took the focus after it was pressed.
/// The barrier is driven by hand: events are numbered in the order they reach it; `trace` names what it asked for.
private struct Rig {
    typealias Barrier = EditBarrier<Int>
    var barrier = Barrier(holdLimit: .milliseconds(150), returnLimit: .milliseconds(400), stepLimit: .milliseconds(250))
    var now = ContinuousClock.now
    var count = 0
    var trace: [String] = []
    var generation: UInt32 = 0

    static let space: UInt16 = 49, enter: UInt16 = 36, x: UInt16 = 7, z: UInt16 = 6, tab: UInt16 = 48

    /// A boundary: space or Enter alone.
    func decides(_ key: Barrier.Key) -> Bool {
        key.kind == .keyDown && !key.isRepeat && (key.code == Self.space || key.code == Self.enter) && key.modifiers.isEmpty
    }

    /// Feeds an input and settles the posted events: each one passes the tap at once, so the next may follow.
    mutating func feed(_ input: Barrier.Input) {
        var pending = [input]
        let decide = self
        while !pending.isEmpty {
            let outputs = barrier.handle(pending.removeFirst(), at: now) { decide.decides($0) }
            for output in outputs {
                switch output {
                case .pass: trace.append("pass")
                case .hold: trace.append("hold")
                case .discard: trace.append("discard")
                case .decide(let tag): generation = tag; trace.append("decide")
                case .verify(let tag): generation = tag; trace.append("verify")
                case .edit: trace.append("edit")
                case .switchLayout: trace.append("switch")
                case .replay(let key, let id), .retype(let key, let id), .release(let key, let id):
                    trace.append("post\(key.event)")
                    pending.append(.replayed(id))
                case .dropped(let n): trace.append("drop\(n)")
                case .end(let reason): trace.append("end:\(reason.rawValue)")
                }
            }
        }
    }

    mutating func raw(_ input: Barrier.Input) -> [Barrier.Output] {
        let decide = self
        return barrier.handle(input, at: now) { decide.decides($0) }
    }

    mutating func event(_ kind: KeyEventKind, _ code: UInt16, _ modifiers: KeyModifiers = [], repeating: Bool = false) {
        let key = Barrier.Key(event: count, kind: kind, code: code, modifiers: modifiers, isRepeat: repeating)
        count += 1
        feed(.user(key))
    }

    mutating func down(_ code: UInt16, _ modifiers: KeyModifiers = []) { event(.keyDown, code, modifiers) }
    mutating func up(_ code: UInt16, _ modifiers: KeyModifiers = []) { event(.keyUp, code, modifiers) }
    mutating func advance(_ ms: Int) { now = now.advanced(by: .milliseconds(ms)) }

    /// Everything after the last `mark`.
    mutating func take() -> [String] { defer { trace = [] }; return trace }
}

private func expect(_ actual: [String], _ expected: [String], _ rule: String) throws {
    guard actual == expected else { throw HoldFailure(rule: "\(rule): \(actual) != \(expected)") }
}

func checkHoldGuard() throws -> String {
    // Control: the window did not change, the decision keeps the text: everything goes out, in order.
    var rig = Rig()
    rig.down(Rig.space); rig.down(Rig.x); rig.up(Rig.space); rig.up(Rig.x)
    _ = rig.take()
    rig.feed(.decision(rig.generation, nil))
    try expect(rig.take(), ["end:keep", "post0", "post1", "post2", "post3"], "no move: nothing is lost")
    guard rig.barrier.isIdle else { throw HoldFailure(rule: "no move: barrier not idle") }

    // The window changed while the boundary and the next key are held: both presses and their releases are dropped.
    rig = Rig()
    rig.down(Rig.space); rig.down(Rig.x); rig.up(Rig.space); rig.up(Rig.x)
    _ = rig.take()
    rig.feed(.interrupt(.moved))
    try expect(rig.take(), ["drop2", "end:interrupted"], "moved: held presses dropped, none posted")
    guard rig.barrier.isIdle else { throw HoldFailure(rule: "moved: barrier not idle") }
    // The decision that arrives later is for a barrier that ended.
    rig.feed(.decision(rig.generation, nil))
    try expect(rig.take(), [], "moved: a late decision does nothing")

    // The releases of dropped keys that arrive after are swallowed, once; the next press of the key passes.
    rig = Rig()
    rig.down(Rig.space); rig.down(Rig.x)
    rig.feed(.interrupt(.moved)); _ = rig.take()
    rig.up(Rig.space); rig.up(Rig.x)
    try expect(rig.take(), ["discard", "discard"], "moved: late key ups of dropped keys are swallowed")
    rig.down(Rig.x); rig.up(Rig.x)
    try expect(rig.take(), ["pass", "pass"], "moved: the key typed again is not swallowed")

    // Keys typed after the change was seen are delivered as usual; the key already posted keeps its release.
    rig = Rig()
    rig.down(Rig.space); rig.down(Rig.x); rig.up(Rig.space); rig.up(Rig.x)
    _ = rig.take()
    // The decision keeps the text; its first held key is posted and not yet back at the tap.
    let outputs = rig.raw(.decision(rig.generation, nil))
    guard outputs.contains(where: { if case .release(let key, _) = $0 { key.event == 0 } else { false } }),
          let id = outputs.compactMap({ output -> UInt32? in if case .release(_, let id) = output { id } else { nil } }).first
    else { throw HoldFailure(rule: "flushing: the first key is not posted") }
    rig.feed(.interrupt(.moved))
    try expect(rig.take(), ["drop1"], "moved while flushing: queued x dropped")
    rig.down(Rig.x + 1)   // typed after the change
    rig.feed(.replayed(id))
    try expect(rig.take(), ["hold", "post2", "post4"], "moved while flushing: the key already posted keeps its release, the new key goes out")
    guard rig.barrier.isIdle else { throw HoldFailure(rule: "flushing: barrier not idle") }

    // Enter is held up to 400 ms and dropped like a space when the window changed within that time.
    rig = Rig()
    rig.down(Rig.enter); rig.up(Rig.enter)
    _ = rig.take()
    rig.advance(300)
    rig.feed(.tick)
    try expect(rig.take(), [], "enter: still held at 300 ms")
    rig.feed(.interrupt(.moved))
    try expect(rig.take(), ["drop1", "end:interrupted"], "enter: dropped, not released into the new window")
    rig = Rig()
    rig.down(Rig.enter); rig.up(Rig.enter)
    _ = rig.take()
    rig.advance(401)
    rig.feed(.tick)
    try expect(rig.take(), ["end:deadline", "post0", "post1"], "enter: no move, released at its limit")

    // A click in the queue: keys before it went out before it (the old window); a change seen while it still waits
    // drops the keys before it, and the keys after it stay.
    rig = Rig()
    rig.down(Rig.space); rig.down(Rig.x)
    rig.event(.mouse, 0)
    rig.down(Rig.x + 1)
    _ = rig.take()
    rig.feed(.decision(rig.generation, nil))
    try expect(rig.take(), ["end:keep", "post0", "post1", "post2", "post3"], "click: keys go out before the click")
    rig = Rig()
    rig.down(Rig.space); rig.down(Rig.x)
    rig.event(.mouse, 0)
    rig.down(Rig.x + 1)
    _ = rig.take()
    rig.feed(.interrupt(.moved))
    try expect(rig.take(), ["drop2", "end:interrupted", "post2", "post3"], "click: keys before the click dropped, after it kept")

    // A command key in the queue is the owner's own switch (⌘Tab): it and what follows are never dropped.
    rig = Rig()
    rig.down(Rig.space); rig.down(Rig.tab, .command); rig.down(Rig.x)
    _ = rig.take()
    rig.feed(.interrupt(.moved))
    try expect(rig.take(), ["drop1", "end:interrupted", "post1", "post2"], "command: the switch and the keys after it stay")

    // ⌥Z that reached the queue before the change is dropped with its release; a plain key typed before too.
    rig = Rig()
    rig.down(Rig.space); rig.down(Rig.z, .option); rig.up(Rig.z, .option)
    _ = rig.take()
    rig.feed(.interrupt(.moved))
    try expect(rig.take(), ["drop2", "end:interrupted"], "option-Z in the queue: dropped")

    // Nothing held: nothing to drop.
    rig = Rig()
    rig.feed(.interrupt(.moved))
    try expect(rig.take(), [], "idle: moved does nothing")
    rig.down(Rig.x); rig.up(Rig.x)
    try expect(rig.take(), ["pass", "pass"], "idle: keys pass")

    // A change while our edit is being written: the edit events pass, then the held keys before the change are dropped.
    rig = Rig()
    rig.down(Rig.space); rig.down(Rig.x)
    _ = rig.take()
    let edit = KeystrokeEdit(deleteCount: 1, text: "a", layout: nil)!
    rig.feed(.decision(rig.generation, edit))
    _ = rig.take()
    rig.feed(.interrupt(.moved))
    for _ in 0..<edit.eventCount { rig.feed(.own(rig.generation)) }
    try expect(rig.take(), ["drop2", "end:interrupted"], "editing: held keys dropped after the edit passed")
    // Unknown is no change (coordinator'"'"'s rule): keys typed over unknown looks end the history, but nothing is dropped.
    var watch = ForeignWatch()
    _ = watch.look(.frontmost, keys: 0, resets: 0)
    _ = watch.look(.unknown, keys: 1, resets: 0)
    _ = watch.look(.unknown, keys: 3, resets: 0)
    let blind = watch.look(.frontmost, keys: 5, resets: 0)
    guard blind.endsHistory, blind.moved, !blind.changed else { throw HoldFailure(rule: "unknown looks counted as a change") }
    let seen = watch.look(.foreign(owner: "x"), keys: 5, resets: 0)
    guard seen.changed else { throw HoldFailure(rule: "a read change is not seen") }
    let same = watch.look(.foreign(owner: "x"), keys: 6, resets: 0)
    guard !same.changed else { throw HoldFailure(rule: "the same owner is a change") }
    return "окно сменилось: удержанные до смены клавиши не уходят в новое, после смены и без смены идут как обычно"
}


/// The review of decision 53 (s6on28-rev4, findings 1-4): pairs of presses and releases, the owner's own switch, the
/// window and not the element, the time left for the last look.
func checkHoldGuardReview() throws -> String {
    func releaseID(_ outputs: [Rig.Barrier.Output]) -> UInt32? {
        outputs.compactMap { output -> UInt32? in if case .release(_, let id) = output { id } else if case .replay(_, let id) = output { id } else { nil } }.first
    }
    // №2: the same key before and after a click: the release of the press typed after the click stays.
    var rig = Rig()
    rig.down(Rig.space); rig.down(Rig.x); rig.up(Rig.x)
    rig.event(.mouse, 0)
    rig.down(Rig.x); rig.up(Rig.x)
    _ = rig.take()
    rig.feed(.interrupt(.moved))
    try expect(rig.take(), ["drop2", "end:interrupted", "post3", "post4", "post5"], "same code: the pair after the click is whole")

    // №2: an auto-repeated key held in the queue goes with its release.
    rig = Rig()
    rig.down(Rig.space); rig.down(Rig.x)
    rig.event(.keyDown, Rig.x, repeating: true); rig.event(.keyDown, Rig.x, repeating: true); rig.up(Rig.x)
    _ = rig.take()
    rig.feed(.interrupt(.moved))
    try expect(rig.take(), ["drop4", "end:interrupted"], "repeat: presses and the release dropped together")

    // №2: a press that went out before the hold (only its repeats are in the queue) keeps its release.
    rig = Rig()
    rig.down(Rig.space)
    rig.event(.keyDown, Rig.x, repeating: true)
    _ = rig.take()
    rig.feed(.interrupt(.moved))
    try expect(rig.take(), ["drop2", "end:interrupted"], "outside press: the repeat is dropped")
    rig.up(Rig.x)
    try expect(rig.take(), ["pass"], "outside press: its release is not swallowed")

    // №2: repeats of a dropped key after the drop are swallowed up to its release; a new press passes.
    rig = Rig()
    rig.down(Rig.space); rig.down(Rig.x)
    rig.feed(.interrupt(.moved)); _ = rig.take()
    rig.event(.keyDown, Rig.x, repeating: true)
    rig.up(Rig.x)
    rig.down(Rig.x)
    try expect(rig.take(), ["discard", "discard", "pass"], "repeat after the drop: swallowed with the release, the new press passes")

    // №2: a press already posted keeps its release though the same key is dropped again.
    rig = Rig()
    rig.down(Rig.space); rig.down(Rig.x); rig.up(Rig.x); rig.down(Rig.x); rig.up(Rig.x)
    _ = rig.take()
    var outputs = rig.raw(.decision(rig.generation, nil))
    guard let first = releaseID(outputs) else { throw HoldFailure(rule: "no first release") }
    outputs = rig.raw(.replayed(first))
    guard let second = releaseID(outputs) else { throw HoldFailure(rule: "no second release") }
    rig.feed(.interrupt(.moved))
    try expect(rig.take(), ["drop1"], "posted press: the second pair is dropped")
    rig.feed(.replayed(second))
    try expect(rig.take(), ["post2"], "posted press: its release (event 2) goes out, the dropped pair does not")

    // №3: a click that is still queued did not cause the activation: the keys before it are dropped.
    rig = Rig()
    rig.down(Rig.space); rig.event(.mouse, 0); rig.down(Rig.x)
    _ = rig.take()
    rig.feed(.interrupt(.activated))
    try expect(rig.take(), ["drop1", "end:interrupted", "post1", "post2"], "queued click: activation is not its effect")

    // №3: a click delivered a moment ago explains the activation (the keys are those typed after it); later it does not.
    rig = Rig()
    rig.event(.mouse, 0)
    rig.advance(100)
    rig.down(Rig.space); rig.down(Rig.x)
    _ = rig.take()
    rig.advance(50)
    rig.feed(.interrupt(.activated))
    try expect(rig.take(), ["end:interrupted", "post1", "post2"], "click 150 ms ago: activation is its effect")
    rig = Rig()
    rig.event(.mouse, 0)
    rig.advance(100)
    rig.down(Rig.enter); rig.up(Rig.enter)
    _ = rig.take()
    rig.advance(300)
    rig.feed(.interrupt(.activated))
    try expect(rig.take(), ["drop1", "end:interrupted"], "click 400 ms ago: activation is a stranger's")

    // №3: the click counts from its delivery, not from its arrival.
    rig = Rig()
    rig.down(Rig.enter); rig.event(.mouse, 0)
    _ = rig.take()
    rig.advance(300)
    rig.feed(.decision(rig.generation, nil))
    try expect(rig.take(), ["end:keep", "post0", "post1"], "queued click released at 300 ms")
    rig.advance(20)
    rig.down(Rig.space); rig.down(Rig.x)
    _ = rig.take()
    rig.advance(100)
    rig.feed(.interrupt(.activated))
    try expect(rig.take(), ["end:interrupted", "post2", "post3"], "delivered 120 ms ago, arrived 420 ms ago: activation is its effect")

    // №3: only keys that switch windows or apps count: ⌘V does not shield and is dropped with what was typed before.
    rig = Rig()
    rig.down(Rig.space); rig.down(9, .command); rig.down(Rig.x)
    _ = rig.take()
    rig.feed(.interrupt(.moved))
    try expect(rig.take(), ["drop3", "end:interrupted"], "⌘V is not a switch")
    rig = Rig()
    rig.down(Rig.space); rig.down(Rig.tab, .control); rig.down(Rig.x)
    _ = rig.take()
    rig.feed(.interrupt(.moved))
    try expect(rig.take(), ["drop1", "end:interrupted", "post1", "post2"], "⌃Tab is a switch")

    // №1: a changed element in the same window is no window change.
    var watch = FocusWatch<Int>()
    _ = watch.moved(to: FocusTarget(pid: 5, window: 1, element: 10), same: { $0 == $1 })
    guard watch.moved(to: FocusTarget(pid: 5, window: 1, element: 11), same: { $0 == $1 }), !watch.windowMoved else {
        throw HoldFailure(rule: "an element of the same window counted as a window")
    }
    guard watch.moved(to: FocusTarget(pid: 5, window: 2, element: 12), same: { $0 == $1 }), watch.windowMoved else {
        throw HoldFailure(rule: "another window not counted as a window")
    }

    // №4: the last look keeps to the time that is left.
    let began = ContinuousClock.now
    guard FinalLook.limit(began: began, budget: .milliseconds(150), now: began.advanced(by: .milliseconds(50))) == .milliseconds(60),
          FinalLook.limit(began: began, budget: .milliseconds(150), now: began.advanced(by: .milliseconds(120))) == .milliseconds(20),
          FinalLook.limit(began: began, budget: .milliseconds(150), now: began.advanced(by: .milliseconds(145))) == nil,
          FinalLook.limit(began: began, budget: .milliseconds(400), now: began.advanced(by: .milliseconds(10))) == .milliseconds(60)
    else { throw HoldFailure(rule: "the last look does not keep to the budget") }
    return "пары нажатий и отпусканий, активация после клика по доставке, окно а не элемент, бюджет последнего взгляда"
}
