/// T2.1 (upstream-ideas п. 1): Spotlight, Raycast, 1Password Quick Access and system dialogs own the focused element
/// while the app under them stays frontmost. Keys we post go to the focused element, so a held boundary would be
/// released into the panel and an edit typed there. Nothing is held or edited unless the system-wide focused element
/// belongs to the frontmost app; an owner that cannot be read counts as foreign.
///
/// Pure: the caller reads the owner's pid (`AXUIElementGetPid` of the system-wide `AXFocusedUIElement`) and the
/// frontmost app's pid. The owner's bundle id only names it in the log.
public enum ForeignFocus {
    public enum Verdict: Sendable, Equatable {
        /// The focused element is the frontmost app's: hold and edit as usual.
        case frontmost
        /// Another process owns the focused element (its bundle id, if known).
        case foreign(owner: String?)
        /// The owner or the frontmost app is not known.
        case unknown

        /// Only the frontmost app's own field is held and edited.
        public var allowsEdit: Bool { self == .frontmost }
    }

    /// Whether the typed text of the current piece of history is dropped (never recorded): it went to a foreign owner
    /// (Spotlight, Raycast, 1Password Quick Access), or the series of looks ended the history. One unknown look does not
    /// (Terminal often answers `-25212`).
    public static func dropsFragment(_ verdict: Verdict, endsHistory: Bool) -> Bool {
        if case .foreign = verdict { return true }
        return endsHistory
    }

    /// The owner of the focus for the log: a bundle id only (never text); this process is `self`.
    public static func logName(_ verdict: Verdict, front: String?, own: String?) -> String {
        switch verdict {
        case .frontmost: front ?? "frontmost?"
        case .foreign(let owner): owner.map { $0 == own ? "self" : $0 } ?? "foreign?"
        case .unknown: "unknown"
        }
    }

    public static func verdict(focusedPID: Int32?, focusedBundle: String?, frontmostPID: Int32?) -> Verdict {
        guard let focusedPID, let frontmostPID, focusedPID > 0, frontmostPID > 0 else { return .unknown }
        // By process only: a second process with the same bundle id owns another window.
        return focusedPID == frontmostPID ? .frontmost : .foreign(owner: focusedBundle)
    }

    /// The system-wide focused application's answer for its focused element.
    public enum ElementRead: Sendable, Equatable {
        /// An element, owned by this process: the application's own, or another process's inside it.
        case element(Int32)
        /// The application answered it has none (`kAXErrorNoValue`, the attribute unsupported).
        case none
        /// No answer: a timeout, an error.
        case failed
    }

    /// The pid `verdict` judges: the focused element's owner; for an application that answered it has no focused
    /// element, the application. A read that failed is no owner, except in a listed app whose text cannot be read
    /// (`unreadableHost`: terminals, Telegram Desktop), focused and frontmost: there the app is (review r3 №2; such apps
    /// may not answer for their element, and `unreadableAllowed` always tolerated it).
    public static func owner(application: Int32?, element: ElementRead, frontmost: Int32? = nil,
                             unreadableHost: Bool = false) -> Int32? {
        guard let application, application > 0 else { return nil }
        switch element {
        case .element(let pid): return pid > 0 ? pid : nil
        case .none: return application
        case .failed: return unreadableHost && frontmost == application ? application : nil
        }
    }

    /// The keys go to a window that asks for a password (`closed`: an app nothing of which may be read), in front or over the app in front. The focused
    /// application alone is enough: such a window may not answer for its element. So is the frontmost one: for a moment after it came to the front the system names
    /// the app before it as the focused one. Nil: that application was not read, so what was known stays.
    public static func isPasswordWindow(application: Int32?, element: ElementRead, frontmost: Int32?, closed: (Int32) -> Bool) -> Bool? {
        if let frontmost, closed(frontmost) { return true }
        guard let application, application > 0 else { return nil }
        if case .element(let pid) = element, pid > 0, pid != application, closed(pid) { return true }
        return closed(application)
    }
}

/// T2.1 wiring (`SystemMode`): the owner at the last look. Keys typed while a panel was over the app went to the
/// panel, yet the tap's typed history kept them, and the app's own window and element (`FocusWatch`) did not change.
/// So an owner that changed since the last known one, either way (a panel came or went), ends the typed history, late,
/// and nothing is decided or written on it until the next look; unless the tap reset the history by a key or a click
/// since that look (Esc, Enter or a click closing Spotlight; a shortcut opening it): it ended in time then, and the
/// first word typed after it is decided (as `FocusWatch` with review T1.2 №8).
///
/// An owner that cannot be read is closed (no hold, no decision). Keys typed over two or more unknown looks in a row
/// may have gone to an owner that could not be read (a panel whose process did not answer in time): then the next
/// known look ends the history, whatever the resets. One unknown look is one slow read (review r3 №1: the first read
/// of a newly focused process took 52-58 ms); with no keys it is no move either (the read fails while an app launches
/// or opens or closes a window: app-check 2026-12-16-2014, 129 spans, none while typing).
public struct ForeignWatch: Sendable {
    public struct Look: Sendable, Equatable {
        /// A space may be held now (the tick's `allowHold`).
        public let holds: Bool
        /// A decision or a write may go on now.
        public let decides: Bool
        /// The owner changed since the last known look, or keys were typed while it could not be read.
        public let moved: Bool
        /// The caller ends the typed history, late.
        public let endsHistory: Bool
        /// The owner read now is another than the last one read: seen, not guessed from keys typed over unknown looks.
        public let changed: Bool
        /// The user's keys up to the last look that saw the app in front have them; more of them by now may have gone elsewhere. Nil: the last known owner was another, or none.
        public var clean: Int?
    }

    /// Unknown looks in a row that make keys typed over them count.
    public static let blindLooks = 2

    /// The last owner that could be read.
    public private(set) var last: ForeignFocus.Verdict?
    /// The user's key count and the tap's reset count at that look (at the first look, if none could be read yet), and
    /// the unknown looks in a row since.
    private var counted: Int?
    private var reset: UInt32?
    private var blind = 0
    /// When the first unknown look of the open series was made (`isBlind`).
    private var blindSince: ContinuousClock.Instant?

    public init() {}

    /// - keys: the user's key downs the tap received (`KeyTap.heard.user`, not our own edits), read before the owner;
    ///   nil if unknown, which after unknown looks counts as typed.
    /// - resets: the tap's resets by a key or a click (`KeyTap.heard.resets`); nil if unknown, which counts as none.
    /// - read: false if no read was made (`busy`: the earlier read still runs; `budget`): closed, and not an unknown
    ///   look of its own (review r4 №2).
    public mutating func look(_ verdict: ForeignFocus.Verdict, keys: Int? = nil, resets: UInt32? = nil,
                              read: Bool = true, at now: ContinuousClock.Instant = .now) -> Look {
        guard read else { return Look(holds: false, decides: false, moved: false, endsHistory: false, changed: false) }
        let clean = last == .frontmost ? counted : nil
        guard verdict != .unknown else {
            if last == nil && blind == 0 {
                counted = keys
                reset = resets
            }
            if blind == 0 { blindSince = now }
            blind += 1
            return Look(holds: false, decides: false, moved: false, endsHistory: false, changed: false, clean: clean)
        }
        let typedBlind = blind >= Self.blindLooks && (keys == nil || keys != counted)
        let changed = last.map { $0 != verdict } ?? false
        let resetInTime = resets != nil && reset != nil && resets != reset
        let ends = typedBlind || changed && !resetInTime
        last = verdict
        counted = keys
        reset = resets
        blind = 0
        blindSince = nil
        return Look(holds: verdict.allowsEdit, decides: verdict.allowsEdit && !ends, moved: changed || typedBlind,
                    endsHistory: ends, changed: changed, clean: clean)
    }

    /// How long an open series keeps the poll at the typing period: a known look follows within 180 ms of an app that
    /// answers at all, and the series counts from its second look (360 ms). 2 s is the period `PollCadence.hot` keeps
    /// after a key. An app that always answers unknown (Terminal `-25212`, no AX) must not hold 180 ms for good.
    public static let blindBusy: Duration = .seconds(2)

    /// A series of unknown looks is open and young (`blindBusy`): the last read could not be told. The poll stays at the
    /// typing period (180 ms) then (`PollCadence.mode(busy:)`), so the next known look comes before new keys.
    public func isBlind(at now: ContinuousClock.Instant = .now) -> Bool {
        guard blind > 0, let blindSince else { return false }
        return now - blindSince < Self.blindBusy
    }

    /// A new tap: its first look is no move.
    public mutating func forget() {
        last = nil
        counted = nil
        reset = nil
        blind = 0
        blindSince = nil
    }
}

/// T2.1 in the log (review r3 №1, №2), without text or app names: how long owner reads took, by bucket, and why an
/// owner could not be read. A line when that reason changes, and a summary every `every` reads.
public struct OwnerReadLog: Sendable {
    public static let every = 100
    /// Bucket bounds, ms: below 1, 5, 20, 60, and 60 or more.
    public static let bounds: [Double] = [1, 5, 20, 60]
    private var buckets = [Int](repeating: 0, count: 5)
    private var reasons: [String: Int] = [:]
    private var reads = 0
    private var lastReason: String?

    public init() {}

    /// - unknown: a reason code when the owner was not read (`timeout`, `busy`, `app:<AXError>`), nil when it was.
    /// - Returns: lines to log, without the caller's prefix.
    public mutating func record(ms: Double, unknown reason: String?) -> [String] {
        var lines: [String] = []
        if let reason, reason != lastReason { lines.append("unknown why=\(reason)") }
        lastReason = reason
        reads += 1
        buckets[Self.bounds.firstIndex { ms < $0 } ?? Self.bounds.count] += 1
        if let reason { reasons[reason, default: 0] += 1 }
        guard reads >= Self.every else { return lines }
        let unknown = reasons.isEmpty ? "0" :
            reasons.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: ",")
        lines.append("reads n=\(reads) lt1=\(buckets[0]) lt5=\(buckets[1]) lt20=\(buckets[2]) lt60=\(buckets[3]) " +
                     "ge60=\(buckets[4]) unknown=\(unknown)")
        reads = 0
        buckets = [Int](repeating: 0, count: 5)
        reasons = [:]
        return lines
    }
}

/// Decision 53: the last look at the owner before a decision lets the held keys go keeps to the time that is left.
public enum FinalLook {
    public static let cap: Duration = .milliseconds(60)
    /// Left for the decision's own end of the hold, and the smallest look worth starting.
    public static let reserve: Duration = .milliseconds(10), floor: Duration = .milliseconds(5)
    public static func limit(began: ContinuousClock.Instant, budget: Duration, now: ContinuousClock.Instant) -> Duration? {
        let left = budget - (now - began) - reserve
        return left >= floor ? min(cap, left) : nil
    }
}
