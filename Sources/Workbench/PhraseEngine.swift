import Foundation
import Inference
import os

/// Decision 59: the phrase model on a queue of its own, beside the one that decides the layout. One request at a time; a cancelled one
/// stops at the next word of the answer.
final class PhraseEngine: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.typetune.workbench.phrase", qos: .userInitiated)
    private var loaded: (url: URL, model: PhraseModel)?
    private var stopped = false

    func complete(model url: URL, prompt: String) async throws -> (String, Double) {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    continuation.resume(with: Result {
                        let check = { if cancelled.withLock({ $0 }) { throw CancellationError() } }
                        guard !stopped else { throw CancellationError() }
                        try check()
                        let start = DispatchTime.now()
                        if loaded?.url != url {
                            loaded = nil
                            loaded = (url, try PhraseModel(url: url))
                        }
                        guard let model = loaded?.model else { throw InferenceError.load }
                        let text = try letGo { try model.complete(prompt, checkCancellation: check) }
                        return (text, Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6)
                    })
                }
            }
        } onCancel: { cancelled.withLock { $0 = true } }
    }

    /// After one failed computation Metal refuses every next one until its context is made anew (llama.cpp b13335, ggml-metal-context.m): the model goes, the next
    /// request loads it again.
    private func letGo<Value>(_ compute: () throws -> Value) throws -> Value {
        do { return try compute() } catch InferenceError.evaluation {
            loaded = nil
            throw InferenceError.evaluation
        }
    }

    func unload() { queue.async { [self] in loaded = nil } }

    func shutdown() {
        queue.sync {
            stopped = true
            loaded = nil
        }
    }
}
