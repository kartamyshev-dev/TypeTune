/// T2.3 (upstream-ideas п. 3): how often `SystemMode` polls the focused field. Every 180 ms while typing, about
/// once a second idle, not at all while the screen is locked, the display sleeps or another user's session is active.
///
/// Typing lasts `hot` after the last key down, or while work is in flight (a held boundary, a model request, a live
/// panel; the caller passes it as `busy`): the waits counted from a tick keep their 180 ms steps. The first key after
/// idle re-arms the timer at once (`keyDown` returns true). After a stop the poll resumes idle until a key: keys from
/// before it do not count.
public struct PollCadence: Sendable {
    public enum Mode: Sendable, Equatable {
        /// `deepIdle`: 30 s and more without a key (T9.2): the poll is a safety net then, the notifications and the first key
        /// do the work.
        case typing, idle, deepIdle, stopped

        /// The timer period; none when stopped.
        public var interval: Duration? {
            switch self {
            case .typing: .milliseconds(FieldCadence.pollMilliseconds)
            case .idle: .seconds(1)
            case .deepIdle: .seconds(5)
            case .stopped: nil
            }
        }

        /// `Timer.tolerance`: tight while typing, loose idle so the system can coalesce wakeups.
        public var tolerance: Duration {
            switch self {
            case .typing: .milliseconds(25)
            case .deepIdle: .seconds(1)
            default: .milliseconds(250)
            }
        }

        /// No key for a while: `idle` or `deepIdle`. A key re-arms the timer at once from either.
        public var isIdle: Bool { self == .idle || self == .deepIdle }
    }

    /// `com.apple.screenIsLocked` / `…Unlocked`, `NSWorkspace.screensDidSleep` / `…Wake`,
    /// `NSWorkspace.sessionDidResignActive` / `…BecomeActive`.
    public enum Event: Sendable { case screenLocked, screenUnlocked, displaySlept, displayWoke, sessionResigned, sessionActivated }

    /// Whether the tap may be told that holds and edits are allowed (T9.2): the field is ours and the poll is not deep idle (the
    /// first key after a deep idle wakes it, and the tap is told only after that look).
    public static func holdPermitted(owned: Bool, mode: Mode) -> Bool { owned && mode != .deepIdle }

    /// In deep idle the tap assumes a secret field until the poll has looked again (review T9.2 №4).
    public static func secretAssumed(mode: Mode) -> Bool { mode == .deepIdle }

    /// What the tap knows about a secret field. The real answer (a password-like field found by the poll) blocks continuation keys
    /// and holds and also keeps the typed piece out of the history; the assumption of deep idle only blocks (review T9.2 Δ1: a message
    /// typed after a pause is history unless the field is secret).
    public struct SecretView: Sendable, Equatable {
        public var real = false
        public var assumed = false
        /// A password window of macOS or a password manager has the keys (`ForeignFocus.isPasswordWindow`): as `real`, and the piece is not recorded at all.
        public var window = false
        public init(real: Bool = false, assumed: Bool = false, window: Bool = false) { (self.real, self.assumed, self.window) = (real, assumed, window) }
        public var blocks: Bool { real || assumed || window }
        public var marksHistory: Bool { real || window }
    }

    /// A tick in deep idle that no AX notification asked for, with the same app in front as at the last full look, reads nothing
    /// from other apps (T9.2): the tap was told "no holds, secret assumed" and stays so until a key wakes a full look.
    public static func lightLook(mode: Mode, notified: Bool, frontChanged: Bool) -> Bool {
        mode == .deepIdle && !notified && !frontChanged
    }

    public static let hot: Duration = .seconds(2)
    /// How long without a key before the poll slows down (T9.2).
    public static let deepAfter: Duration = .seconds(30)

    private var lastKey: ContinuousClock.Instant?
    /// Where the quiet counts from while there is no key: the start, or the last resume after a stop.
    private var quietSince = ContinuousClock.now
    private var locked = false
    private var asleep = false
    private var away = false
    private var counted: UInt32?

    public init() {}

    private var stopped: Bool { locked || asleep || away }

    public func mode(at now: ContinuousClock.Instant, busy: Bool = false) -> Mode {
        if stopped { return .stopped }
        if busy { return .typing }
        guard let lastKey, now - lastKey < Self.hot else {
            return now - (lastKey ?? quietSince) >= Self.deepAfter ? .deepIdle : .idle
        }
        return .typing
    }

    /// A key down. True when the timer must be re-armed now: the poll was idle. While stopped nothing changes.
    @discardableResult
    public mutating func keyDown(at time: ContinuousClock.Instant) -> Bool {
        guard !stopped else { return false }
        let idle = mode(at: time).isIdle
        lastKey = time
        return idle
    }

    /// The system's key-down count, read by a tick: a change since the last read is a key (the user's or ours) and
    /// counts as one. The first read, and the first after a stop, only sets the count. True when the poll was idle.
    @discardableResult
    public mutating func observe(keys: UInt32, at time: ContinuousClock.Instant) -> Bool {
        let before = counted
        counted = keys
        guard !stopped, let before, before != keys else { return false }
        return keyDown(at: time)
    }

    /// The real state of the system, read by the caller when the poll is stopped and a key, a click or a new app in front
    /// shows that someone uses the Mac: a lost unlock or wake notification (they are not delivered if the app was
    /// not running, or the screen saver took them) must not stop the poll for good. True when the poll stopped or resumed.
    @discardableResult
    public mutating func reconcile(locked: Bool, asleep: Bool, away: Bool) -> Bool {
        let before = stopped
        self.locked = locked
        self.asleep = asleep
        self.away = away
        if stopped { lastKey = nil }
        if stopped != before { counted = nil; quietSince = .now }
        return stopped != before
    }

    /// A system event. True when the poll stopped or resumed: the timer must be invalidated or armed.
    @discardableResult
    public mutating func handle(_ event: Event) -> Bool {
        let before = stopped
        switch event {
        case .screenLocked: locked = true
        case .screenUnlocked: locked = false
        case .displaySlept: asleep = true
        case .displayWoke: asleep = false
        case .sessionResigned: away = true
        case .sessionActivated: away = false
        }
        if stopped { lastKey = nil }
        if stopped != before { counted = nil; quietSince = .now }
        return stopped != before
    }
}
