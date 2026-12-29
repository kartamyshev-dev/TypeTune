/// Before an undo: the field still ends with what the undo erases, at the caret.
///
/// В3 in Chromium (synthetic run 2026-12-16-1652): after Enter in a contenteditable the caret on the new empty line is
/// reported at the line break, not after it (caret 6, length 7 for «привет\n»; TextEdit and a textarea: 7 of 7). The
/// undo steps Left over the break first, so that reading is taken only where it cannot be the end of the first line: a
/// text ending with the break, the break right of the caret and last in the field, and the field exactly as long as the
/// Enter left it (a break that was there before, with Enter adding nothing, would put Left inside the word). Not where
/// the undo would erase its whole line: Chrome then keeps an empty-line break and the text gains a line break
/// (synthetic run 2026-12-16-1724, «ghbdtn\n\n»; with a word before ours on the line it came back exact).
public enum UndoField {
    /// - left: the field's text left of the caret; right: a few characters right of it, nil if not read.
    /// - caret, length: the caret's offset and the field's length (UTF-16).
    /// - count: the length the Enter left (counted by the caller), nil for other undos.
    public static func ends(with text: String, left: String, right: String?, caret: Int, length: Int, count: Int?,
                            chromium: Bool) -> Bool {
        if left.utf16.reversed().starts(with: text.utf16.reversed()) { return true }
        guard chromium, let count, length == count, caret + 1 == length, right == "\n", text.last == "\n" else {
            return false
        }
        let body = text.dropLast()
        return left.utf16.reversed().starts(with: body.utf16.reversed()) &&
            FieldEdit.currentLine(in: left).utf16.count > body.utf16.count
    }
}

/// В4 (third review): a ⌥Z swallowed for an undo, from its press until the undo is written or given up. Its
/// repeats and release are swallowed with it. A key pressed meanwhile cancels the undo and the ⌥Z goes out
/// before that key; a click drops it, nothing is sent and nothing undone; a failed check sends it after all.
public struct SwallowedKey<Event> {
    public enum Phase: Sendable, Equatable {
        /// The field is being checked; then the undo waits for Option to be released.
        case checking, waiting
        /// Pressed while the barrier held keys: swallowed, checked once they are out (`begin`).
        case queued
        /// The undo was written, or a click dropped the key: what is left of it is swallowed.
        case consumed
        /// The press was posted after all: what is left of it passes.
        case reposted
    }

    public enum Step {
        case pass, swallow
        /// Feed these into the barrier's queue, in order, and then the current event: it is queued behind them.
        case requeue([Event])
        /// Swallow the current event and post these, in order (the current one last).
        case post([Event])
    }

    public let code: UInt16
    public private(set) var phase: Phase = .checking
    public let down: Event
    private var up: Event?

    /// The undo waits for Option: posting is checked again this often, for `limit`, then the key goes out after all.
    public static var retry: Duration { .milliseconds(20) }
    public static var limit: Duration { .seconds(2) }
    /// A field check without an answer by then gives the key back.
    public static var checkLimit: Duration { .seconds(1) }

    public enum Write {
        case now
        case retry(Duration)
        /// Post these, the ⌥Z after all.
        case giveUp([Event])
        /// Not allowed in this field until `limit`: dropped, nothing sent, nothing undone.
        case drop
    }

    private var since: ContinuousClock.Instant
    private var verified: ContinuousClock.Instant?

    public init(down: Event, code: UInt16, at now: ContinuousClock.Instant, queued: Bool = false) {
        self.down = down
        self.code = code
        since = now
        if queued { phase = .queued }
    }

    /// The barrier is free: a queued key's field check starts now. `started` names it for its check timer.
    public mutating func begin(at now: ContinuousClock.Instant) {
        guard phase == .queued else { return }
        phase = .checking
        since = now
    }

    /// A queued key that has no undo at its turn: the key as typed, with its release if it came.
    public mutating func giveBack() -> [Event] {
        guard phase == .queued else { return [] }
        phase = .reposted
        return held()
    }

    /// Waiting for Option: write now, look again shortly, or give the key back after `limit`.
    /// - allowed: the main thread allows the field now (`KeyTap.holdAllowed`; review r4 №1). If not, look again as for
    ///   Option; still not allowed at `limit`, the key is dropped as at a field change, never posted as its character.
    public mutating func write(canPost: Bool, allowed: Bool = true, at now: ContinuousClock.Instant) -> Write {
        guard phase == .waiting else { return .giveUp([]) }
        if now - (verified ?? since) >= Self.limit {
            guard allowed else {
                fieldChanged()
                return .drop
            }
            return .giveUp(gaveUp())
        }
        return canPost && allowed ? .now : .retry(Self.retry)
    }

    /// The key is swallowed and its undo not settled: queued, checked or waiting for Option.
    public var isPending: Bool { phase == .queued || phase == .checking || phase == .waiting }

    /// When this key was swallowed: names it for its check timer.
    public var started: ContinuousClock.Instant { since }

    public enum Expiry {
        case none
        /// The typed text changed meanwhile (a reset, an edit of ours): dropped, nothing sent, nothing undone.
        case dropped
        /// The check did not answer in time: post these, the key as typed.
        case post([Event])
    }

    /// The check timer of the key swallowed at `started` fired (review T1.2 №6: a timer left by an earlier ⌥Z must not
    /// touch a newer one). `sameText`: no reset or edit of ours since the check began.
    public mutating func expire(started: ContinuousClock.Instant, sameText: Bool, at now: ContinuousClock.Instant)
        -> Expiry {
        guard phase == .checking, started == since else { return .none }
        guard sameText else {
            fieldChanged()
            return .dropped
        }
        return expireCheck(at: now).map { .post($0) } ?? .none
    }

    /// Still checked after `checkLimit`: the key goes out as typed.
    public mutating func expireCheck(at now: ContinuousClock.Instant) -> [Event]? {
        guard phase == .checking, now - since >= Self.checkLimit else { return nil }
        return checked(false, at: now)
    }

    /// Another field: never posted there later; nothing sent, nothing undone.
    public mutating func fieldChanged() { click() }

    /// A key event from the user while this key is swallowed. Flags changes pass.
    /// - allowed: the main thread allows the field now (`KeyTap.holdAllowed`). If not, a panel or an owner we cannot
    ///   read is over it (review stage 2, remainder): the ⌥Z is dropped, never sent into it, and only the key goes out.
    public mutating func key(_ event: Event, kind: KeyEventKind, code: UInt16, isRepeat: Bool,
                             allowed: Bool = true) -> Step {
        let own = code == self.code
        if own, kind == .keyUp || isRepeat && kind == .keyDown {
            if phase == .reposted { return .pass }
            if kind == .keyUp, phase != .consumed { up = event }
            return .swallow
        }
        guard kind == .keyDown, phase == .checking || phase == .waiting || phase == .queued else { return .pass }
        guard allowed else {
            let queued = phase == .queued
            phase = .consumed
            return queued ? .pass : .post([event])
        }
        if phase == .queued {
            // Keys are still held ahead of it: the ⌥Z goes back behind them, ahead of this key; no undo.
            phase = .reposted
            return .requeue(held())
        }
        let events = held() + [event]
        phase = .reposted
        return .post(events)
    }

    public mutating func click() {
        if phase == .checking || phase == .waiting || phase == .queued { phase = .consumed }
    }

    /// The field check: passed, the undo waits for Option; failed, the key is posted after all.
    public mutating func checked(_ ok: Bool, at now: ContinuousClock.Instant) -> [Event] {
        guard phase == .checking else { return [] }
        if ok {
            phase = .waiting
            verified = now
            return []
        }
        phase = .reposted
        return held()
    }

    public mutating func wrote() {
        if phase == .waiting { phase = .consumed }
    }

    /// The undo could not be written (Option held too long, posting not allowed): the key after all.
    public mutating func gaveUp() -> [Event] {
        guard phase == .waiting else { return [] }
        phase = .reposted
        return held()
    }

    private func held() -> [Event] { [down] + (up.map { [$0] } ?? []) }
}
