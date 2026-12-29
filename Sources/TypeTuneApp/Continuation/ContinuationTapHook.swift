// The part of continuations that lives on the key tap's thread (T8.2). The tap asks it about one key at a time and it
// answers at once: take the key (and what to write in its place) or let it go to the app. It never reads AX and never
// waits for the main thread; the main thread shows the suggestion and tells the hook what is on the screen
// (`present`, `hide`). Keys are the machine's (`ContinuationKeyMachine`), written for T8.2 and checked on its own.
import CoreGraphics
import Foundation
import os

final class ContinuationTapHook: @unchecked Sendable {
    enum Change: Equatable, Sendable {
        /// Letters typed from the suggestion: what is left of it (the window follows).
        case shortened(String)
        /// A key (or a click, a field change) ended it.
        case hidden
        /// The right ⌘ or ⌥ pressed alone: `text` was written; `remaining` is what stays on the screen.
        case accepted(text: String, remaining: String)
        /// Esc.
        case dismissed
    }

    /// How a suggestion on the screen ended.
    enum Ending: Sendable { case taken, typed, other, away, esc, hidden }

    enum Verdict: Equatable { case pass, consume }

    private struct State {
        var machine = ContinuationKeyMachine()
        /// Key codes whose press we took: their repeats and their release are taken too.
        var taken: Set<Int> = []
        /// Review №2: counts every key the tap hands to `press` and every `reset`; a suggestion made for the field as it was
        /// before such a key is not armed (`present(ifSequence:)`).
        var sequence = 0
        /// Review №3: counts the changes of `remaining` the hook itself made (a matching letter, a word).
        var mutations = 0
        var ending: Ending?
        var took = false
        /// The app the suggestion belongs to, the one the tap has in front, and whether the field there is a secret one: a suggestion that could not be taken is not armed, and one that no
        /// longer can be is over at once. The window is only up for an armed one, so that a card on the screen can always be taken.
        var bundle: String?
        var front: String?
        var shut = false

        func fits(_ bundle: String?) -> Bool { !shut && (bundle == nil || bundle == front) }

        /// True: it was on the screen.
        mutating func end(_ how: Ending) -> Bool {
            guard machine.visible else { return false }
            ending = how
            machine.reset()
            sequence &+= 1
            return true
        }
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    /// Called on the tap thread; must only hop to the main thread. Set before the tap starts.
    var onChange: (@Sendable (Change) -> Void)?

    // MARK: Main thread

    /// Arms the hook for `text`. false (nothing armed): a key came since `sequence` was read, so the field is not as the
    /// suggestion was made for (review №2), or it is for another app than the one in front.
    @discardableResult
    func present(text: String, host: ContinuationHost, yielding: Bool = false,
                 bundle: String? = nil, ifSequence expected: Int? = nil) -> Bool {
        let (armed, was) = state.withLock { state -> (Bool, Bool) in
            if expected.map({ $0 != state.sequence }) ?? false || !state.fits(bundle) { return (false, state.end(.hidden)) }
            state.machine.present(text: text, host: host, yielding: yielding)
            (state.ending, state.took) = (nil, false)
            state.mutations += 1
            state.bundle = bundle
            return (true, false)
        }
        if was { onChange?(.hidden) }
        return armed
    }

    /// How the last suggestion ended, nil while it stands, and whether a part of it was taken.
    var ended: (how: Ending?, took: Bool) { state.withLock { ($0.ending, $0.took) } }

    var sequence: Int { state.withLock { $0.sequence } }
    var mutations: Int { state.withLock { $0.mutations } }

    var current: (remaining: String, visible: Bool) { state.withLock { ($0.machine.remaining, $0.machine.visible) } }

    /// The app in front, as the tap has it.
    func setFront(_ bundle: String?) { set { $0.front = bundle } }
    /// The field looks like a secret one: no key is taken there.
    func setShut(_ value: Bool) { set { $0.shut = value } }

    private func set(_ change: @Sendable (inout State) -> Void) {
        let was = state.withLock { state -> Bool in
            change(&state)
            return !state.fits(state.bundle) && state.end(.away)
        }
        if was { onChange?(.hidden) }
    }

    // MARK: Any thread

    /// A click, another field or app, a disabled tap, the switch off: nothing is on the screen any more.
    func reset(_ how: Ending = .away) {
        let was = state.withLock { state -> Bool in
            let visible = state.machine.visible
            if visible { state.ending = how }
            state.machine.reset()
            state.sequence &+= 1
            return visible
        }
        if was { onChange?(.hidden) }
    }

    // MARK: Tap thread

    /// Decision 63: the next word, or `all`. `insert` writes the text into the field and tells whether it was posted; it runs on this thread, so nothing typed
    /// afterwards can come ahead of it.
    func take(all: Bool, insert: (String) -> Bool) {
        // `insert` is called under the lock on purpose: nothing else may change the machine between the decision and the
        // write. The lock is this class's own and nothing inside `insert` waits for the main thread.
        let change = state.withLockUnchecked { state -> Change? in
            guard let text = state.machine.take(all: all) else { return nil }
            state.sequence &+= 1
            guard insert(text) else {
                state.ending = .hidden
                state.machine.reset()
                return .hidden
            }
            state.mutations += 1
            state.took = true
            if !state.machine.visible { state.ending = .taken }
            return .accepted(text: text, remaining: state.machine.remaining)
        }
        if let change { onChange?(change) }
    }

    func press(code: Int, characters: String, flags: ContinuationModifiers, isRepeat: Bool) -> Verdict {
        let (verdict, change) = state.withLock { state -> (Verdict, Change?) in
            state.sequence &+= 1
            if isRepeat, state.taken.contains(code) { return (.consume, nil) }
            state.taken.remove(code)
            guard state.machine.visible else { return (.pass, nil) }
            let before = state.machine.remaining
            let outcome = state.machine.handle(ContinuationKeyEvent(keyCode: code, characters: characters, flags: flags,
                                                                    isRepeat: isRepeat))
            switch outcome.disposition {
            case .consume:
                state.taken.insert(code)
                state.ending = .esc
                return (.consume, .dismissed)
            case .pass:
                if !outcome.visible {
                    state.ending = Self.ending(code: code, characters: characters, flags: flags, left: before)
                    return (.pass, .hidden)
                }
                if outcome.remaining != before { state.mutations += 1 }
                return (.pass, outcome.remaining != before ? .shortened(outcome.remaining) : nil)
            }
        }
        if let change { onChange?(change) }
        return verdict
    }

    /// What a key that ended the suggestion and went to the app says of it.
    private static func ending(code: Int, characters: String, flags: ContinuationModifiers, left: String) -> Ending {
        if code == ContinuationKeyMachine.escape { return .esc }
        guard flags.isDisjoint(with: [.control, .command]) else { return .away }
        if ContinuationKeyMachine.dropping(characters, from: left)?.isEmpty == true { return .typed }
        let types = characters.unicodeScalars.first.map { $0.value >= 32 && $0.value != 127 && !(0xF700...0xF8FF).contains($0.value) } ?? false
        return types || code == 51 ? .other : .away
    }

    /// The release of a key whose press we took.
    func release(code: Int) -> Verdict {
        state.withLock { $0.taken.remove(code) != nil } ? .consume : .pass
    }

    static func flags(_ flags: CGEventFlags) -> ContinuationModifiers {
        var result: ContinuationModifiers = []
        if flags.contains(.maskShift) { result.insert(.shift) }
        if flags.contains(.maskControl) { result.insert(.control) }
        if flags.contains(.maskAlternate) { result.insert(.option) }
        if flags.contains(.maskCommand) { result.insert(.command) }
        if flags.contains(.maskSecondaryFn) { result.insert(.function) }
        return result
    }
}
