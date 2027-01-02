/// `mouse`: a button or drag event. While the barrier is busy it is held like a key, so a click never
/// overtakes typed keys and moves the caret under them.
public enum KeyEventKind: Sendable, Equatable { case keyDown, keyUp, flagsChanged, mouse }

/// Why a barrier stopped deciding. Reason codes only: safe to log.
public enum BarrierEnd: String, Sendable {
    case keep, edited, deadline, modifiers, interrupted, layoutFailed, stalled
}

public enum BarrierInterrupt: String, Sendable {
    case click, focus, secure, tap, source, foreign, target
    /// The window or the owner of the focus changed under held keys (decision 53).
    case moved
    /// Another application came to the front (its notification): the owner's own click or ⌘Tab may be the cause.
    case activated
}

/// Left×skip, Backspace×deleteCount, then the text in Unicode fragments, Right×skip, then an optional layout.
/// `skip` steps over a line break after the text (В3: undo after Enter in a document).
public struct KeystrokeEdit: Sendable, Equatable {
    public static let fragmentLimit = 20
    public let deleteCount: Int
    public let text: String
    public let layout: String?
    public let fragments: [String]
    public let skip: Int
    /// One key pressed and released.
    public enum Press: Sendable, Equatable { case left, backspace, text(String), right }
    /// The edit as it is typed: over what stands at the caret, the old text away, the new one, and back.
    public var presses: [Press] {
        Array(repeating: .left, count: skip) + Array(repeating: .backspace, count: deleteCount) + fragments.map(Press.text) + Array(repeating: .right, count: skip)
    }
    /// keyDown and keyUp for every press.
    public var eventCount: Int { 2 * presses.count }

    /// A phrase is corrected from its first changed word to the caret (`PhraseFix`): the most one edit may erase, however long the line is.
    public static let phraseLimit = 256

    public init?(deleteCount: Int, text: String, layout: String?, skip: Int = 0, limit: Int = TypedWord.limit) {
        guard (0...1).contains(skip) else { return nil }
        self.skip = skip
        guard (0...limit).contains(deleteCount), deleteCount > 0 || !text.isEmpty || layout != nil,
              text.count <= limit * 2,
              !text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { return nil }
        var fragments: [String] = []
        var current = ""
        for character in text {
            let units = character.utf16.count
            guard units <= Self.fragmentLimit else { return nil }
            while current.utf16.count + units > Self.fragmentLimit {
                // Before a key the cut moves left, to the last character that is none: it opens the next fragment.
                var cut = current.endIndex
                if Self.readsAsKey(character), let last = current.lastIndex(where: { !Self.readsAsKey($0) }), last > current.startIndex { cut = last }
                fragments.append(String(current[..<cut]))
                current = String(current[cut...])
            }
            if current.isEmpty, Self.readsAsKey(character) {
                // Nothing before it to open the fragment: a space goes alone, any other key is not posted.
                guard character == " " else { return nil }
                fragments.append(" ")
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { fragments.append(current) }
        self.deleteCount = deleteCount
        self.text = text
        self.layout = layout
        self.fragments = fragments
    }

    /// Herdr takes a text event for a pressed key by its first scalar, cut to 16 bits, and drops the text after it (gpui `parse_keystroke`,
    /// 0.1.21): a space, a control character, an arrow or a function key. No fragment longer than one space may open with one.
    private static func readsAsKey(_ character: Character) -> Bool {
        let unit = character.unicodeScalars.first.map { $0.value & 0xFFFF } ?? 0
        return [0x03, 0x09, 0x0D, 0x19, 0x1B, 0x20, 0x7F].contains(unit) || (0xF700...0xF747).contains(unit)
    }
}

/// What a field check under a `hold` is about, answered for its own hold only (review T1.2 №5: a late answer for an
/// earlier hold took the payload of the next one, which then waited out its deadline and lost its comma).
public struct HeldCheck<Payload> {
    public private(set) var payload: Payload?
    private var generation: UInt32?

    public init() {}

    /// A new check, before its hold starts.
    public mutating func start(_ payload: Payload) {
        self.payload = payload
        generation = nil
    }

    /// Its hold started: `EditBarrier.Output.verify(generation)`.
    public mutating func holding(_ generation: UInt32) { self.generation = generation }

    public mutating func cancel() {
        payload = nil
        generation = nil
    }

    /// The answer for the hold `generation`: the payload, if it is that hold's; it is then taken.
    public mutating func answer(_ generation: UInt32) -> Payload? {
        guard self.generation == generation, let payload else { return nil }
        cancel()
        return payload
    }
}

/// Holds the user's key events from a word boundary until its edit is written, then delivers
/// them in their original order. The caller owns the platform: it posts what the outputs say and
/// reports every posted event when it passes the tap. Held keys are posted one at a time, so a
/// boundary inside the held queue gets its own decision before anything after it is delivered.
///
/// The hold limit cancels an edit that is not decided in time. The step limit ends waits for
/// events the caller has already posted, and for a layout switch. Posted events and later user
/// events pass the tap in posting order, so nothing new is delivered until the queue is empty.
public struct EditBarrier<Event> {
    public struct Key {
        public var event: Event
        public let kind: KeyEventKind
        public let code: UInt16
        public let modifiers: KeyModifiers
        public let isRepeat: Bool
        /// When it reached the tap, for the log: a key held in the queue waits before its own decision.
        public let arrived: ContinuousClock.Instant?

        public init(event: Event, kind: KeyEventKind, code: UInt16, modifiers: KeyModifiers, isRepeat: Bool,
                    arrived: ContinuousClock.Instant? = nil) {
            self.event = event
            self.kind = kind
            self.code = code
            self.modifiers = modifiers
            self.isRepeat = isRepeat
            self.arrived = arrived
        }
    }

    public enum Input {
        /// A key event from the user at the tap.
        case user(Key)
        /// One of our edit events, tagged with its generation, passed the tap.
        case own(UInt32)
        /// A held event posted again, tagged with its id, passed the tap.
        case replayed(UInt32)
        /// The decision for a generation; nil keeps the text.
        case decision(UInt32, KeystrokeEdit?)
        /// Our edit without a boundary, such as an undo. Accepted only while idle and no command
        /// modifier is held; new keys are held until it is written, as after a decision.
        case command(KeystrokeEdit)
        /// The layout switch for a generation finished and was verified, or failed.
        case layout(UInt32, Bool)
        /// Our edit that the field must confirm first (a comma in a readable field): new keys are held until its
        /// `decision` comes, as after a boundary. Accepted only while idle and no command modifier is held.
        case hold
        case interrupt(BarrierInterrupt)
        case tick
    }

    public enum Output {
        /// Return the current user event from the tap.
        case pass
        /// Swallow the current user event; it is queued.
        case hold
        /// Ask for a decision on the word before the boundary just held.
        case decide(UInt32)
        /// Ask the field to confirm our edit (`hold`); answer with `decision`.
        case verify(UInt32)
        /// Post the edit events tagged with this generation.
        case edit(KeystrokeEdit, UInt32)
        case switchLayout(String, UInt32)
        /// Post the held key again, built from its key code in the current layout.
        case replay(Key, UInt32)
        /// Post the held sign as the character it was when the decision was asked for it: the edit has switched the layout, where its key may be another sign.
        case retype(Key, UInt32)
        /// Post the held key as it was typed.
        case release(Key, UInt32)
        case end(BarrierEnd)
        /// Key presses held before the window changed were dropped, not posted (decision 53).
        case dropped(Int)
        /// Swallow the current user event: the key it ends was dropped.
        case discard
    }

    private struct Held {
        var key: Key
        let id: UInt32
        let epoch: Int
        var decided = false
        /// Typed after the owner's own switch (a click, ⌘Tab) reached the barrier: its target is the new window.
        var shielded = false
    }

    private enum Phase {
        /// Own events still to pass the tap; an interrupted edit skips the layout switch.
        case idle, waiting, editing(Int, KeystrokeEdit, interrupted: Bool), switching, flushing(Held?)
    }

    public let holdLimit: Duration
    /// The sign that ends a phrase waits longer than a space (decision 61: the last words and the commas before them).
    public let returnLimit: Duration
    public let stepLimit: Duration
    public private(set) var deadline: ContinuousClock.Instant?
    private var phase = Phase.idle
    private var queue: [Held] = []
    private var generation: UInt32 = 0
    private var nextID: UInt32 = 0
    /// Layout switches made by this barrier; a held key from an earlier epoch is rebuilt.
    private var epoch = 0
    /// Modifiers from the latest user event, held or not.
    private var physical: KeyModifiers = []
    /// Decision 53: a click or a command key reached the barrier in this run; what is typed later is meant for where
    /// it leads (`Held.shielded`).
    private var switched = false
    /// Key codes whose press was dropped (`windowMoved`) and whose release has not come yet: it is swallowed.
    private var droppedDown: Set<UInt16> = []
    /// When the owner's own click or switching key was last delivered to the app (not when it reached the barrier).
    private var lastLeave: ContinuousClock.Instant?
    /// How long after its delivery an activation may be that event's effect (review of decision 53, №3).
    public static var leaveWindow: Duration { .milliseconds(250) }

    /// A click that passed while the barrier was idle (the tap lets it through without asking).
    public mutating func delivered(at now: ContinuousClock.Instant) { lastLeave = now }

    public init(holdLimit: Duration = .milliseconds(250), returnLimit: Duration? = nil,
                stepLimit: Duration = .milliseconds(250)) {
        self.holdLimit = holdLimit
        self.returnLimit = returnLimit ?? holdLimit
        self.stepLimit = stepLimit
    }

    public var isIdle: Bool {
        if case .idle = phase { return queue.isEmpty }
        return false
    }

    public var heldCount: Int { queue.count }

    /// `decides` tells whether a keyDown about to be delivered is a boundary that needs a decision.
    /// It is asked for live keys while idle and for held keys before they are posted again.
    public mutating func handle(_ input: Input, at now: ContinuousClock.Instant,
                                decides: (Key) -> Bool) -> [Output] {
        let outputs = expire(now, decides: decides)
        switch input {
        case .user(let key):
            // Flags on a keyUp are not trusted to describe the modifiers held now.
            if key.kind != .keyUp { physical = key.modifiers }
            if key.kind == .keyUp, droppedDown.remove(key.code) != nil { return outputs + [.discard] }
            if key.kind == .keyDown {
                // The rest of a run whose first press was dropped (an auto-repeat) is dropped with it.
                if key.isRepeat, droppedDown.contains(key.code) { return outputs + [.discard] }
                droppedDown.remove(key.code)
            }
            if case .idle = phase {
                if key.kind == .keyDown, !key.isRepeat, decides(key) {
                    switched = false
                    queue.append(Held(key: key, id: issue(), epoch: epoch, decided: true))
                    return outputs + [.hold] + wait(now, key)
                }
                if Self.leaves(key) { lastLeave = now }
                return outputs + [.pass]
            }
            // A release of a key whose press already reached the app cannot reorder text.
            if key.kind == .keyUp, !pending(key.code) { return outputs + [.pass] }
            if Self.leaves(key) { switched = true }
            queue.append(Held(key: key, id: issue(), epoch: epoch, shielded: switched))
            return outputs + [.hold]
        case .own(let tag):
            guard case .editing(let remaining, let edit, let interrupted) = phase, tag == generation else { return outputs }
            if remaining > 1 {
                phase = .editing(remaining - 1, edit, interrupted: interrupted)
                return outputs
            }
            if interrupted { return outputs + flush(.interrupted, now: now, decides: decides) }
            return outputs + written(edit, now: now, decides: decides)
        case .replayed(let id):
            guard case .flushing(let item?) = phase, item.id == id else { return outputs }
            phase = .flushing(nil)
            return outputs + next(now, decides: decides)
        case .decision(let tag, let edit):
            guard case .waiting = phase, tag == generation else { return outputs }
            guard let edit else { return outputs + flush(.keep, now: now, decides: decides) }
            // A command key the app already saw, or one pressed during the wait, would turn
            // Backspace into a different command.
            guard physical.isDisjoint(with: .shortcut) else {
                return outputs + flush(.modifiers, now: now, decides: decides)
            }
            guard edit.eventCount > 0 else { return outputs + written(edit, now: now, decides: decides) }
            phase = .editing(edit.eventCount, edit, interrupted: false)
            deadline = now + stepLimit
            return outputs + [.edit(edit, generation)]
        case .command(let edit):
            guard isIdle, physical.isDisjoint(with: .shortcut) else { return outputs }
            switched = false
            generation &+= 1
            // Decision 74: the layout alone has nothing to post; the keys typed meanwhile wait for it.
            guard edit.eventCount > 0 else { return outputs + written(edit, now: now, decides: decides) }
            phase = .editing(edit.eventCount, edit, interrupted: false)
            deadline = now + stepLimit
            return outputs + [.edit(edit, generation)]
        case .layout(let tag, let switched):
            guard case .switching = phase, tag == generation else { return outputs }
            if switched { epoch += 1 }
            return outputs + flush(switched ? .edited : .layoutFailed, now: now, decides: decides)
        case .interrupt(var reason):
            // An activation is the effect of the owner's own click or ⌘Tab only if that was delivered a moment ago;
            // one still waiting in the queue did not cause it.
            if reason == .activated {
                reason = lastLeave.map { now - $0 <= Self.leaveWindow } == true ? .focus : .moved
            }
            let dropped = reason == .moved ? dropBefore() : 0
            let outputs = dropped > 0 ? outputs + [.dropped(dropped)] : outputs
            switch phase {
            case .waiting, .switching: return outputs + flush(.interrupted, now: now, decides: decides)
            case .editing where reason == .tap:
                // Keys passed the disabled tap already; our posted edit stays ahead of what we post now.
                return outputs + flush(.interrupted, now: now, decides: decides)
            case .editing(let remaining, let edit, _):
                // The edit is already posted: let it pass the tap first, then release without a switch.
                phase = .editing(remaining, edit, interrupted: true)
                return outputs
            case .idle, .flushing: return outputs
            }
        case .hold:
            guard isIdle, physical.isDisjoint(with: .shortcut) else { return outputs }
            switched = false
            generation &+= 1
            phase = .waiting
            deadline = now + holdLimit
            return outputs + [.verify(generation)]
        case .tick:
            return outputs
        }
    }

    private mutating func issue() -> UInt32 {
        defer { nextID &+= 1 }
        return nextID
    }

    /// An event of the owner's own that leads to another window or app: a click, ⌘Tab, ⌘`, ⌘Space, ⌘H, ⌘M, ⌘W, ⌘Q,
    /// ⌃Tab. What follows it is typed for where it leads. Other ⌘ and ⌃ keys (⌘V) do not count.
    private static func leaves(_ key: Key) -> Bool {
        if key.kind == .mouse { return true }
        guard key.kind == .keyDown else { return false }
        if key.modifiers.contains(.command) { return [48, 50, 49, 4, 46, 13, 12].contains(key.code) }
        return key.modifiers.contains(.control) && key.code == 48
    }

    /// Decision 53: the window or the owner of the focus changed under the held keys. Every key press that was held
    /// before it is dropped with its release: unless the owner switched by hand after it (`Held.shielded`), or it is
    /// that switch itself, it would reach a window it was not typed for. Releases of modifiers and mouse events stay:
    /// the state of the keyboard and of the button must still add up. A press already posted keeps its release.
    /// - Returns: the number of key presses dropped.
    private struct Run { var downs: [Int] = []; var up: Int?; let inQueue: Bool; let code: UInt16 }

    private mutating func dropBefore() -> Int {
        // Runs: a press (with its auto-repeats) and its release, per key code, in queue order. A release is matched with
        // the run that is open for its code, never by the code alone: the same key before and after a click, and a
        // press already posted (its release has no run in the queue), keep their pairs.
        var runs: [Run] = []
        var open: [UInt16: Int] = [:]
        for (index, held) in queue.enumerated() {
            let key = held.key
            switch key.kind {
            case .keyDown:
                if key.isRepeat, let run = open[key.code] {
                    runs[run].downs.append(index)
                } else {
                    runs.append(Run(downs: [index], up: nil, inQueue: !key.isRepeat, code: key.code))
                    open[key.code] = runs.count - 1
                }
            case .keyUp:
                if let run = open.removeValue(forKey: key.code) { runs[run].up = index }
            default:
                break
            }
        }
        var gone = Set<Int>()
        var count = 0
        for run in runs {
            let stale = run.downs.filter { !queue[$0].shielded && !Self.leaves(queue[$0].key) }
            gone.formUnion(stale)
            count += stale.count
            // The release goes with its press only when every press of the run was dropped, and the first one was in the
            // queue (otherwise the app has that press, and its release must reach it).
            guard run.inQueue, stale.count == run.downs.count else { continue }
            if let up = run.up { gone.insert(up) } else { droppedDown.insert(run.code) }
        }
        guard !gone.isEmpty else { return 0 }
        queue = queue.enumerated().filter { !gone.contains($0.offset) }.map(\.element)
        return count
    }

    private func pending(_ code: UInt16) -> Bool {
        if case .flushing(let item?) = phase, item.key.kind != .mouse, item.key.code == code { return true }
        return queue.contains { $0.key.kind != .mouse && $0.key.code == code }
    }

    /// Stopping: every held event goes out now, in order, without further decisions or a layout switch.
    public mutating func drain() -> [Output] {
        guard !isIdle else { return [] }
        let posts = queue.map(post)
        queue = []
        droppedDown = []
        phase = .idle
        deadline = nil
        return [.end(.interrupted)] + posts
    }

    private mutating func wait(_ now: ContinuousClock.Instant, _ key: Key) -> [Output] {
        generation &+= 1
        phase = .waiting
        deadline = now + (key.code == 49 ? holdLimit : returnLimit)
        return [.decide(generation)]
    }

    private mutating func written(_ edit: KeystrokeEdit, now: ContinuousClock.Instant,
                                  decides: (Key) -> Bool) -> [Output] {
        guard let layout = edit.layout else { return flush(.edited, now: now, decides: decides) }
        phase = .switching
        deadline = now + stepLimit
        return [.switchLayout(layout, generation)]
    }

    private mutating func flush(_ reason: BarrierEnd, now: ContinuousClock.Instant,
                                decides: (Key) -> Bool) -> [Output] {
        phase = .flushing(nil)
        return [.end(reason)] + next(now, decides: decides)
    }

    private mutating func next(_ now: ContinuousClock.Instant, decides: (Key) -> Bool) -> [Output] {
        guard var head = queue.first else {
            phase = .idle
            deadline = nil
            return []
        }
        if head.key.kind == .keyDown, !head.key.isRepeat, !head.decided, decides(head.key) {
            queue[0].decided = true
            return wait(now, head.key)
        }
        queue.removeFirst()
        // The owner's sign (decision 61), not a space, which is one in every layout.
        let sign = head.decided && head.key.code != 49
        head.decided = true
        if Self.leaves(head.key) { lastLeave = now }
        phase = .flushing(head)
        deadline = now + stepLimit
        return [sign && head.epoch != epoch ? .retype(head.key, head.id) : post(head)]
    }

    private func post(_ held: Held) -> Output {
        held.epoch == epoch || held.key.kind == .mouse ? .release(held.key, held.id) : .replay(held.key, held.id)
    }

    private mutating func expire(_ now: ContinuousClock.Instant, decides: (Key) -> Bool) -> [Output] {
        guard let deadline, now >= deadline else { return [] }
        switch phase {
        case .idle:
            self.deadline = nil
            return []
        case .waiting:
            return flush(.deadline, now: now, decides: decides)
        case .editing, .switching:
            return flush(.stalled, now: now, decides: decides)
        case .flushing:
            // An echo did not come back in time, for example while the tap was disabled. Posting
            // the next held key after it keeps the order; new keys stay held behind the queue.
            phase = .flushing(nil)
            return next(now, decides: decides)
        }
    }
}
