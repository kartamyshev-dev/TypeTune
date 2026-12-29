/// Decision 61: the line the owner left for another app. He looks something up there and comes back to finish the message; before, the first half
/// of it was forgotten then, and it was sent with neither its commas nor its corrections. In memory only, one line for an app, for `limit`.
///
/// It is given back only if nothing can have moved the caret or changed the text meanwhile, in the same window and element. Left with ⌘Tab: he comes back with ⌘Tab too, not
/// with a click, and nothing was typed since that ⌘Tab in any app. In any other way (a gesture, a window of the system): no key and no click in that app, none anywhere just before
/// it came back, and the line is seen on the screen, whole, right before the caret. Otherwise it is dropped for good: a line given to another window, or without a key
/// typed since, would make an edit erase the wrong letters (review of build 41).
public struct LeftLine: Sendable {
    public static let limit: Duration = .seconds(300)
    /// Until the activation is reported the app in front is still told to be the one before, so that a key typed right after the way back, or the click that made it, cannot be laid
    /// at any app's door. The screen shows such a key late (over 1 s from a server, once), so that nothing may come this long before the report.
    static let quiet: Duration = .seconds(1)
    private var lines: [String: (word: TypedWord, run: Int, at: ContinuousClock.Instant, tab: Bool)] = [:]
    /// The last click or key since the last ⌘Tab.
    private var touched: ContinuousClock.Instant?

    public init() {}

    /// ⌘Tab, with what was typed in the app it leaves.
    /// - run: the count of resets it was typed in (`PhraseLine`).
    /// - secret: typed where it must not be kept.
    public mutating func tab(app: String?, word: TypedWord, run: Int = 0, secret: Bool = false, at now: ContinuousClock.Instant) {
        touched = nil
        keep(app, word, run, secret, now, tab: true)
    }

    /// Another app or a panel has the keys, with no ⌘Tab: it is noticed after the fact.
    public mutating func leave(app: String?, word: TypedWord, run: Int = 0, secret: Bool = false, at now: ContinuousClock.Instant) {
        keep(app, word, run, secret, now, tab: false)
    }

    /// Whether the line has only what was typed into the app.
    /// - dropped: it was found that some of it may have gone elsewhere; clean: up to how many of the user's keys it did not (`ForeignWatch.Look`); keys: how many there are now.
    public static func isWhole(dropped: Bool, clean: Int?, keys: Int) -> Bool { !dropped || clean == keys }

    private mutating func keep(_ app: String?, _ word: TypedWord, _ run: Int, _ secret: Bool, _ now: ContinuousClock.Instant, tab: Bool) {
        expire(at: now)
        guard let app, !secret, !word.partial, !word.history.isEmpty || !word.keys.isEmpty else { return }
        lines[app] = (word, run, now, tab)
    }

    /// Any other key or a click: what stands before the caret of the app in front is not known any more.
    public mutating func touch(app: String?, at now: ContinuousClock.Instant = .now) {
        touched = now
        if let app { lines[app] = nil }
    }

    /// The app is in front again, but not as it was left, or that cannot be seen.
    /// - run: the line it is said of; nil: any.
    public mutating func drop(app: String, run: Int? = nil) { if run == nil || lines[app]?.run == run { lines[app] = nil } }

    /// The app is told to be in front: a key or a click just before may have been its own, and the next ⌘Tab forgets that there was one.
    public mutating func reported(app: String, at now: ContinuousClock.Instant) {
        if let line = lines[app], line.tab, refusal(app: app, run: line.run, at: now, reported: now, seen: true) != nil { lines[app] = nil }
    }

    /// The line that is kept for the app: which one it is (`run`), and what must stand on the screen right before the caret for it to be given back; nil: it needs no look.
    public func kept(app: String) -> (run: Int, mustShow: String?)? {
        lines[app].map { ($0.run, $0.tab && touched == nil ? nil : $0.word.history + $0.word.text) }
    }

    /// The app is in front again, in the same window and element.
    /// - run: the line it is said of (`kept`); reported: when that was told; seen: it stands on the screen.
    public mutating func back(app: String, run: Int = 0, at now: ContinuousClock.Instant, reported: ContinuousClock.Instant? = nil, seen: Bool = false) -> (word: TypedWord, run: Int)? {
        expire(at: now)
        guard let line = lines[app], line.run == run else { return nil }
        defer { lines[app] = nil }
        return refusal(app: app, run: run, at: now, reported: reported, seen: seen) == nil ? (line.word, line.run) : nil
    }

    /// Why the line is not given back (a code of `WhyLog`); nil: it is.
    public func refusal(app: String, run: Int, at now: ContinuousClock.Instant, reported: ContinuousClock.Instant?, seen: Bool) -> String? {
        // A key or a click there takes it away, and so does its time.
        guard let line = lines[app], line.run == run, now - line.at < Self.limit else { return "back-key" }
        guard !line.tab || touched != nil else { return nil }
        // What was typed before it was left is in the line.
        guard let reported, touched.map({ !line.tab && $0 <= line.at || $0 + Self.quiet <= reported }) ?? true else { return "back-key" }
        return seen ? nil : "back-text"
    }

    public mutating func expire(at now: ContinuousClock.Instant) { lines = lines.filter { now - $0.value.at < Self.limit } }
    public var isEmpty: Bool { lines.isEmpty }
}

/// Where the keys went when an app was left, by its process, for its line (`LeftLine`). A place is kept until its line is given back or refused: macOS may tell twice that an app is in
/// front, and another one (TypeTune itself, a window of the system) may be there for a moment while the line is looked for.
public struct LeftPlaces<Place> {
    public enum Back { case look(Place), looking, unknown }
    private var places: [Int32: (place: Place, at: ContinuousClock.Instant)] = [:]
    /// The app whose line is being looked for.
    private var looking: Int32?

    public init() {}

    public mutating func leave(_ pid: Int32, _ place: Place, at now: ContinuousClock.Instant) {
        // Left before its line was found: that is still the line.
        if looking == pid { looking = nil } else { places[pid] = (place, now) }
    }

    /// The app is in front. `look`: its line is to be looked for there, `ended` afterwards; `looking`: it is already.
    public mutating func comeBack(_ pid: Int32) -> Back {
        if looking == pid { return .looking }
        looking = places[pid] == nil ? nil : pid
        return places[pid].map { .look($0.place) } ?? .unknown
    }

    /// The line was given back or refused.
    public mutating func ended(_ pid: Int32) {
        places[pid] = nil
        if looking == pid { looking = nil }
    }

    public mutating func expire(at now: ContinuousClock.Instant) { places = places.filter { now - $0.value.at < LeftLine.limit } }

    public subscript(pid: Int32) -> Place? {
        get { places[pid]?.place }
        set { if let newValue { places[pid]?.place = newValue } }
    }
}

extension LeftPlaces.Back: Equatable where Place: Equatable {}
