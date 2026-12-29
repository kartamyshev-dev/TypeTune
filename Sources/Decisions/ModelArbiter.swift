import Foundation
import OSLog

/// One ask for the model, from its call to its answer (`WorkbenchModel.withModel`).
public final class ModelEntry: @unchecked Sendable {
    public let id: Int
    public let kind: ModelRequestKind
    /// Set before `ModelArbiter.submit`: what runs on the model's queue, and what answers a request that will never run.
    public var run: @Sendable () -> Void = {}
    public var fail: @Sendable () -> Void = {}
    var submittedAt = 0.0, startedAt = 0.0
    private let lock = NSLock()
    private var task = false
    private var stop = false

    init(id: Int, kind: ModelRequestKind) { (self.id, self.kind) = (id, kind) }

    /// The calling task was cancelled (a dispatch queue doesn't inherit it).
    public func cancelTask() { lock.withLock { task = true } }
    /// The queue asked the running request to stop (a more important one, or the owner's withdrawal).
    func requestStop() { lock.withLock { stop = true } }
    func clearStop() { lock.withLock { stop = false } }
    public var taskCancelled: Bool { lock.withLock { task } }
    public var stopRequested: Bool { lock.withLock { stop } }
    /// The request is over: its closures hold it back otherwise.
    public func release() { (run, fail) = ({}, {}) }
    /// Between the model's batches.
    public func check() throws {
        if lock.withLock({ task || stop }) { throw CancellationError() }
    }
    public func checkTask() throws {
        if taskCancelled { throw CancellationError() }
    }
}

/// T6.3: `ModelQueue` behind a lock and the requests it knows. It only decides; `start` hands a request to the model's queue.
public final class ModelArbiter: @unchecked Sendable {
    private let lock = NSLock()
    private var queue = ModelQueue()
    private var entries: [Int: ModelEntry] = [:]
    private var counter = 0
    private let start: (ModelEntry) -> Void
    private let clock: () -> Double
    /// The owner's cancellations are taken off the task's own thread here (see `request`).
    private let control = DispatchQueue(label: "dev.typetune.workbench.model.control", qos: .userInitiated)
    private static let log = Logger(subsystem: "dev.typetune.workbench", category: "ModelQueue")
    /// For the stress check only (a debug build; a release build has a constant false): answer under the lock and take the lock in the cancellation handler, as the first three rounds
    /// did. That pair is what Swift forbids (a handler that takes a lock while code holding it cancels or resumes: deadlock).
    #if DEBUG
    public var legacyLocking = false
    #else
    private let legacyLocking = false
    #endif

    public init(options: ModelQueue.Options = ModelQueue.Options(),
                clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }, start: @escaping (ModelEntry) -> Void) {
        (self.start, self.clock) = (start, clock)
        queue = ModelQueue(options: options)
    }

    public func makeEntry(kind: ModelRequestKind) -> ModelEntry {
        lock.withLock {
            counter += 1
            return ModelEntry(id: counter, kind: kind)
        }
    }

    /// `scope` names what the request is about (only typos of different words are kept apart); never logged.
    public func submit(_ entry: ModelEntry, scope: String, useful: Double) {
        locked {
            entries[entry.id] = entry
            entry.submittedAt = clock()
            let request = ModelRequest(id: entry.id, kind: entry.kind, scope: scope, deadline: clock() + useful)
            return effects(queue.submit(request, now: clock()))
        }
    }

    /// The request ended on the model's queue. `yielded`: it stopped because it was asked to; the queue puts it back or drops
    /// it with a reason.
    public func ended(_ entry: ModelEntry, yielded: Bool) {
        locked {
            if yielded {
                entry.clearStop()
                Self.log.debug("queue yield kind=\(entry.kind.code, privacy: .public) ran_ms=\(Self.ms(self.clock() - entry.startedAt), privacy: .public)")
                return effects(queue.yielded(entry.id, now: clock()))
            }
            Self.log.debug("queue end kind=\(entry.kind.code, privacy: .public) ran_ms=\(Self.ms(self.clock() - entry.startedAt), privacy: .public)")
            entries[entry.id] = nil
            entry.release()
            return effects(queue.finished(entry.id, now: clock()))
        }
    }

    public func withdraw(_ id: Int) {
        locked { effects(queue.withdraw(id)) }
    }

    /// The state change happens under the lock; what it asks of the outside (start a request, answer a dropped one) is done after
    /// the lock is let go. Answering resumes a continuation, which may need the task's own locks, and a task being cancelled holds
    /// them while its handler asks for this one.
    private func locked(_ change: () -> [() -> Void]) {
        if legacyLocking {
            lock.withLock { change().forEach { $0() } }
        } else {
            lock.withLock(change).forEach { $0() }
        }
    }

    private func effects(_ actions: [ModelQueue.Action]) -> [() -> Void] {
        var after: [() -> Void] = []
        for action in actions {
            switch action {
            case .start(let id):
                if let entry = entries[id] {
                    entry.startedAt = clock()
                    Self.log.debug("queue start kind=\(entry.kind.code, privacy: .public) waited_ms=\(Self.ms(entry.startedAt - entry.submittedAt), privacy: .public)")
                    after.append { [start] in start(entry) }
                }
            case .cancel(let id):
                entries[id]?.requestStop()
            case .drop(let id, let why):
                guard let entry = entries.removeValue(forKey: id) else { continue }
                Self.log.debug("queue drop kind=\(entry.kind.code, privacy: .public) why=\(why.code, privacy: .public)")
                after.append {
                    entry.fail()
                    entry.release()
                }
            }
        }
        return after
    }

    /// Asks `work` of the model's queue, in its turn, and waits for the answer. `work` runs where `start` puts it, possibly more than once
    /// (a request that gave way is run again from the start); it checks `entry.check()` between its batches and throws
    /// `CancellationError` when it is asked to stop. Cancelling the calling task withdraws the request.
    public func request<Value: Sendable>(kind: ModelRequestKind, scope: String, useful: Double,
                                         work: @escaping @Sendable (ModelEntry) throws -> Value) async throws -> Value {
        let entry = makeEntry(kind: kind)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Value, Error>) in
                let answer = Answer(continuation)
                entry.fail = { answer.resume(with: .failure(CancellationError())) }
                entry.run = { [self] in
                    let outcome = Result<Value, Error> {
                        try entry.check()
                        return try work(entry)
                    }
                    // Stopped because the queue asked: it is put back or dropped there; the caller goes on waiting.
                    if case .failure(let error) = outcome, error is CancellationError, entry.stopRequested {
                        ended(entry, yielded: true)
                    } else {
                        ended(entry, yielded: false)
                        answer.resume(with: outcome)
                    }
                }
                guard !entry.taskCancelled else {
                    entry.fail()
                    return entry.release()
                }
                submit(entry, scope: scope, useful: useful)
            }
        } onCancel: {
            // The handler may run while the task's own locks are held: it only sets a flag (the running request sees it at its
            // next check) and leaves the queue's bookkeeping to the control queue, never to this thread.
            entry.cancelTask()
            if legacyLocking { withdraw(entry.id) } else { control.async { [self] in withdraw(entry.id) } }
        }
    }

    private static func ms(_ seconds: Double) -> Int { Int(seconds * 1000) }
}

/// Resumes a continuation once, whoever comes first.
private final class Answer<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    init(_ continuation: CheckedContinuation<Value, Error>) { self.continuation = continuation }
    func resume(with result: Result<Value, Error>) {
        let pending = lock.withLock { () -> CheckedContinuation<Value, Error>? in
            defer { continuation = nil }
            return continuation
        }
        pending?.resume(with: result)
    }
}
