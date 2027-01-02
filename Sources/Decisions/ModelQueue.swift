import Foundation

/// T6.3 (decision 52): what asks the one model. The order is the plan's: the layout in a hold, then the early switch,
/// then commas, then typos, then continuations. A «?» being scored (T7.1) is a typo-like background job and sits
/// between typos and continuations.
public enum ModelRequestKind: Int, Sendable, Comparable, CaseIterable {
    case continuation, question, typo, comma, early, layout

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    /// A request that gave way is put back and run later. Early decisions and continuations are about the very latest
    /// letters: after a newer request they are stale, so they are dropped (and said to be).
    var retriedAfterYield: Bool {
        switch self {
        case .layout, .typo, .comma, .question: true
        case .early, .continuation: false
        }
    }

    /// How long (seconds) an answer of this kind is of use after it was asked: later the text it was about has moved on
    /// (a fix retypes everything typed since, and an edit is at most `TypedWord.limit` characters), and it is dropped.
    public var usefulFor: Double {
        switch self {
        case .layout: 5
        case .early: 1
        case .comma, .typo, .question: 3
        case .continuation: 2
        }
    }

    /// For the log: codes only, never text.
    public var code: String {
        switch self {
        case .layout: "layout"
        case .early: "early"
        case .comma: "comma"
        case .typo: "typo"
        case .question: "question"
        case .continuation: "continuation"
        }
    }

    /// A newer request of this kind makes any older one of it, in any scope, stale: letters typed since, gaps found
    /// again at the next space, a newer sentence. Typos are per word (`scope`): the next word's typo does not replace it.
    var newestWins: Bool {
        switch self {
        case .early, .comma, .continuation, .question: true
        case .typo, .layout: false
        }
    }
}

/// One ask for the model. `scope` names what it is about (the word and field for a typo, the field for the rest);
/// `deadline` is when its answer is of no use any more, in the seconds of the caller's clock.
public struct ModelRequest: Sendable, Equatable {
    public let id: Int
    public let kind: ModelRequestKind
    public let scope: String
    public let deadline: Double

    public init(id: Int, kind: ModelRequestKind, scope: String, deadline: Double) {
        (self.id, self.kind, self.scope, self.deadline) = (id, kind, scope, deadline)
    }
}

/// T6.3: the policy of the one model queue, as a state machine without clock, tasks or model. The caller runs the
/// requests, tells the queue what happened (`finished`, `yielded`) and does what it answers:
/// - `.start(id)`: run it now;
/// - `.cancel(id)`: ask the running request to stop; when it has, call `yielded(id)`;
/// - `.drop(id, why)`: it will never run: log the reason (`DropReason`), never lose it silently.
/// A less important request gives way and is run again later (while its `deadline` allows), it is not lost.
public struct ModelQueue: Sendable {
    public enum Action: Sendable, Equatable {
        case start(Int)
        case cancel(Int)
        case drop(Int, DropReason)
    }

    public enum DropReason: Sendable, Equatable {
        /// A newer request of the same kind (and scope) replaced it.
        case superseded
        /// It gave way to a more important request and is about the latest letters: not repeated.
        case preempted
        /// Its deadline passed while it waited.
        case expired
        /// It gave way `maxYields` times.
        case starved
        /// The owner asked to forget it (the field changed).
        case withdrawn
    }

    /// How many times one request may give way before it is dropped. Under fast typing the layout of a held space and the commas
    /// of the one before come at every space, and a typo job (100-300 ms of the model) is pushed aside by each of them; it is
    /// put back and goes on in the next quiet moment. A request is not kept past its `deadline` in any case.
    public static let maxYields = 8

    private struct Slot: Sendable {
        var request: ModelRequest
        let order: Int
        var yields = 0
        var withdrawn = false
    }

    /// How the queue treats the low ranks; the defaults are the plan's order (decision 52).
    public struct Options: Sendable, Equatable {
        /// A new early decision stops a running typo, «?» or comma batch. Off (the default), it waits for it as in code 29 and goes
        /// first when it ends; only a continuation gives way to it. A batch cannot be stopped inside a decode, so stopping it gains
        /// nothing, and the early decision of one letter has about 100 ms before the next letter cancels it: the restarts of the
        /// stopped batch and the extra hops took the completed early decisions from 53 to 21–36 per 100 words (`benchmarks/t63`).
        public var earlyPreemptsWork = false
        public init() {}
    }

    private let options: Options
    private var current: Slot?
    private var cancelling = false
    private var queued: [Slot] = []
    private var counter = 0

    public init(options: Options = Options()) { self.options = options }

    public var running: ModelRequest? { current?.request }
    /// In the order they will run.
    public var waiting: [ModelRequest] { queued.sorted(by: Self.before).map(\.request) }

    private static func before(_ a: Slot, _ b: Slot) -> Bool {
        a.request.kind != b.request.kind ? a.request.kind > b.request.kind : a.order < b.order
    }

    public mutating func submit(_ request: ModelRequest, now: Double) -> [Action] {
        var actions = expire(now)
        // The same thing asked again: the older one is stale.
        let same: (ModelRequest) -> Bool = {
            $0.kind == request.kind && ($0.kind.newestWins || $0.scope == request.scope)
        }
        if request.kind != .layout {
            for slot in queued where same(slot.request) { actions.append(.drop(slot.request.id, .superseded)) }
            queued.removeAll { same($0.request) }
        }
        counter += 1
        queued.append(Slot(request: request, order: counter))
        if let running = current {
            if !cancelling, preempts(request.kind, running.request.kind) || (request.kind == running.request.kind && request.kind != .layout && same(running.request)) {
                cancelling = true
                actions.append(.cancel(running.request.id))
            }
            return actions
        }
        return actions + startNext()
    }

    private func preempts(_ incoming: ModelRequestKind, _ running: ModelRequestKind) -> Bool {
        guard incoming > running else { return false }
        return options.earlyPreemptsWork || incoming != .early || running == .continuation
    }

    /// The running request ended by itself.
    public mutating func finished(_ id: Int, now: Double) -> [Action] {
        guard current?.request.id == id else { return [] }
        current = nil
        cancelling = false
        return expire(now) + startNext()
    }

    /// The running request stopped after `.cancel`. It goes back to the queue if it is to be retried.
    public mutating func yielded(_ id: Int, now: Double) -> [Action] {
        guard var slot = current, slot.request.id == id else { return [] }
        current = nil
        cancelling = false
        var actions: [Action] = []
        let replaced = queued.contains {
            $0.request.kind == slot.request.kind && (slot.request.kind.newestWins || slot.request.kind != .layout && $0.request.scope == slot.request.scope)
        }
        if slot.withdrawn {
            actions.append(.drop(id, .withdrawn))
        } else if replaced {
            actions.append(.drop(id, .superseded))
        } else if !slot.request.kind.retriedAfterYield {
            actions.append(.drop(id, .preempted))
        } else {
            slot.yields += 1
            if slot.yields > Self.maxYields {
                actions.append(.drop(id, .starved))
            } else {
                queued.append(slot)
            }
        }
        return actions + expire(now) + startNext()
    }

    /// The caller no longer wants this request (the field changed, the window moved).
    public mutating func withdraw(_ id: Int) -> [Action] {
        if let index = queued.firstIndex(where: { $0.request.id == id }) {
            queued.remove(at: index)
            return [.drop(id, .withdrawn)]
        }
        guard current?.request.id == id else { return [] }
        current?.withdrawn = true
        guard !cancelling else { return [] }
        cancelling = true
        return [.cancel(id)]
    }

    private mutating func expire(_ now: Double) -> [Action] {
        let late = queued.filter { $0.request.deadline < now }.sorted(by: Self.before)
        queued.removeAll { $0.request.deadline < now }
        return late.map { .drop($0.request.id, .expired) }
    }

    private mutating func startNext() -> [Action] {
        guard let next = queued.min(by: Self.before) else { return [] }
        queued.removeAll { $0.request.id == next.request.id }
        current = next
        return [.start(next.request.id)]
    }

    /// T6.3, the shared left context: the part of `previous` that `next` repeats, cut after the last space of the common
    /// text, so a model that keeps the KV cache of a prefix reuses whole words only. In characters.
    public static func sharedPrefix(_ previous: String, _ next: String) -> Int {
        var common = 0
        var lastSpace = 0
        for (a, b) in zip(previous, next) {
            guard a == b else { break }
            common += 1
            if a == " " { lastSpace = common }
        }
        // A last word that one text ends or cuts may continue differently: only words with their space are shared.
        if common == previous.count, common == next.count { return common }
        return lastSpace
    }
}

extension ModelQueue.DropReason {
    /// For the log: codes only.
    public var code: String {
        switch self {
        case .superseded: "superseded"
        case .preempted: "preempted"
        case .expired: "expired"
        case .starved: "starved"
        case .withdrawn: "withdrawn"
        }
    }
}
