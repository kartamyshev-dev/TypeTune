import Decisions
import Foundation
import Inference
import OSLog

package struct WorkbenchAnswer: Sendable {
    package let text: String
    package let message: String
    package let source: String
    package let milliseconds: Double
}

/// All access to the native model, including teardown, runs on this private queue.
///
/// T6.3: what runs on it is chosen by `ModelQueue` (decision 52: layout in a hold, early switch, commas, typos, «?»,
/// continuations). A more important request stops the running one (checked between the model's batches); the one that gave
/// way is run again from the start when it is its turn, while its answer is still of use, so a typo or a «?» is not lost.
/// With the queue off (`modelQueue.v1`, the default) a request goes the way of build 29: straight on this queue in the order of
/// arrival, no arbiter (`withModelDirect`).
final class WorkbenchModel: @unchecked Sendable {
    private let queue: DispatchQueue
    private var loaded: (url: URL, model: LocalModel)?
    private var stopped = false
    private let ranked = OSAllocatedUnfairLock(initialState: false)
    private let arbiter: ModelArbiter
    /// Lines of a typo batch in one decode while the queue is on (see `typoScores`).
    private static let typoRows = 8

    /// Only continuations are asked of it (`LocalModel.held`).
    private let keepsPrompt: Bool

    init(keepsPrompt: Bool = false) {
        self.keepsPrompt = keepsPrompt
        let queue = DispatchQueue(label: "dev.typetune.workbench.model", qos: .userInitiated)
        self.queue = queue
        arbiter = ModelArbiter { entry in queue.async(execute: entry.run) }
    }

    /// T6.3 (`modelQueue.v1`): off, every request has the same rank and goes in the order of arrival.
    func setRanked(_ value: Bool) { ranked.withLock { $0 = value } }

    func analyze(model url: URL, options: LayoutOptions, kind: ModelRequestKind) async throws -> (LayoutDecision, Double) {
        try await withModel(url, kind: kind) { model, check in
            try model.rank(options, checkCancellation: check)
        }
    }

    /// `automatic` (the old path's punctuation after a sentence sign) is a suggestion, the last rank; asked in the window it is not.
    func punctuation(model url: URL, input: SignEdits, automatic: Bool) async throws -> (SignEdits.Change?, Double) {
        try await withModel(url, kind: automatic ? .continuation : .layout) { model, check in
            let ranking = try model.rank(input, checkCancellation: check)
            return automatic ? ranking?.suggested : ranking?.preview
        }
    }

    /// T8.3: a phrase with the probability of each word, for `CompletionGate`.
    func phrase(model url: URL, prompt: String, trigger: CompletionTrigger, maxWords: Int,
                stopBelow: Double) async throws -> ([GeneratedWord], Double) {
        // T8.3: a phrase is a suggestion, the last rank (T6.3).
        try await withModel(url, kind: .continuation) { model, check in
            try model.phrase(prompt: prompt, trigger: trigger, maxWords: maxWords, stopBelow: stopBelow,
                             checkCancellation: check)
        }
    }

    /// G9: the gaps of one boundary in one call, two lines each, without the final "\n" (G8 `score-open`). No new
    /// gap is started after `until`: the scores of the gaps started before it, in order.
    func commaScores(model url: URL, pairs: [[String]], until: ContinuousClock.Instant?,
                     kind: ModelRequestKind) async throws -> ([[Double]], Double) {
        try await withModel(url, kind: kind) { model, check in
            var scores: [[Double]] = []
            for pair in pairs {
                if let until, ContinuousClock.now >= until { break }
                scores.append(try model.scores(pair, closed: false, checkCancellation: check))
            }
            return scores
        }
    }

    /// T3.1, T3.2: the scores of whole lines in the app's frame (`closed`, a finished word) or of an unfinished line.
    func lineScores(model url: URL, lines: [String], closed: Bool, kind: ModelRequestKind) async throws -> ([Double], Double) {
        try await withModel(url, kind: kind) { model, check in
            try model.scores(lines, closed: closed, checkCancellation: check)
        }
    }

    /// T6.2: the original line and each candidate of one word, with the next word to the right, in one comparison with
    /// the closed frame as the harness scores R1 (`ortho.py lines`). T7.1: the two lines of a «?» (`kind`).
    func typoScores(model url: URL, lines: [String], kind: ModelRequestKind) async throws -> ([Double], Double) {
        // T6.3: with the queue on, the 16-line batch is decoded in parts of `typoRows` lines and the cancellation is looked at between
        // them, so a layout in a hold waits for one part (about 45 ms), not for the whole batch (about 130 ms). Measured on 756 jobs of
        // the dev fixtures: no best candidate and no decision of `Candidates.choose` changed, the scores moved by 0.014 at most (the
        // threshold is 0.05), the batch takes 4 % longer (`benchmarks/t63`). Off: build 29's single call.
        // A batch put back after a yield goes on from the next part (`progress`), it does not start over.
        let queued = ranked.withLock { $0 }
        let rows = queued ? Self.typoRows : nil
        let progress = queued ? LocalModel.ScoreProgress() : nil
        return try await withModel(url, kind: kind, scope: lines.first ?? "") { model, check in
            try model.scores(lines, closed: true, maxRows: rows, progress: progress, checkCancellation: check)
        }
    }

    func warmUp(model url: URL) async throws -> Double {
        try await withModel(url, kind: .layout) { model, _ in try model.warmUp() }.1
    }

    /// `scope`: what the request is about (a typo's line); requests of the same kind and scope replace each other.
    private func withModel<Value: Sendable>(
        _ url: URL, kind: ModelRequestKind, scope: String = "",
        predict: @escaping @Sendable (LocalModel, () throws -> Void) throws -> Value
    ) async throws -> (Value, Double) {
        guard ranked.withLock({ $0 }) else { return try await withModelDirect(url, predict: predict) }
        return try await arbiter.request(kind: kind, scope: scope, useful: kind.usefulFor) { [self] entry in
            guard !stopped else { throw CancellationError() }
            let start = DispatchTime.now()
            if loaded?.url != url {
                loaded = nil
                loaded = (url, try LocalModel(url: url, keepsPrompt: keepsPrompt))
            }
            guard let model = loaded?.model else { throw InferenceError.load }
            let prediction = try predict(model, entry.check)
            // A finished answer is kept even if a more important request asked to stop meanwhile (review Д3-2).
            try entry.checkTask()
            return (prediction, Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6)
        }
    }

    // A dispatch queue doesn't inherit cancellation from the calling Swift task.
    private final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        func cancel() { lock.withLock { cancelled = true } }
        func check() throws {
            if lock.withLock({ cancelled }) { throw CancellationError() }
        }
    }

    /// Build 29's path, unchanged: the request is put on the model's queue at once and runs in the order of arrival.
    private func withModelDirect<Value: Sendable>(
        _ url: URL, predict: @escaping @Sendable (LocalModel, () throws -> Void) throws -> Value
    ) async throws -> (Value, Double) {
        let cancellation = Cancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    continuation.resume(with: Result {
                        try cancellation.check()
                        guard !stopped else { throw CancellationError() }
                        let start = DispatchTime.now()
                        if loaded?.url != url {
                            loaded = nil
                            loaded = (url, try LocalModel(url: url, keepsPrompt: keepsPrompt))
                        }
                        guard let model = loaded?.model else { throw InferenceError.load }
                        let prediction = try predict(model, cancellation.check)
                        try cancellation.check()
                        return (prediction, Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6)
                    })
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    // Metal must release the context before its global device destructors run.
    func unload() { queue.async { [self] in loaded = nil } }

    func shutdown() {
        queue.sync {
            stopped = true
            loaded = nil
        }
    }
}
