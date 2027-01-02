import Decisions
import Foundation
import Inference

/// The comma model on a queue of its own (decision 66): loaded at its first question, asked in the order of the words.
final class CommaEngine: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.typetune.workbench.commas", qos: .userInitiated)
    private var loaded: (folder: URL, model: CommaModel)?
    private var stopped = false

    func odds(folder: URL, words: [String]) async throws -> [OwnCommas.Mark: [Double]] {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                continuation.resume(with: Result {
                    guard !stopped else { throw CancellationError() }
                    if loaded?.folder != folder {
                        loaded = nil
                        loaded = (folder, try CommaModel(folder: folder))
                    }
                    guard let model = loaded?.model else { throw InferenceError.load }
                    do { return try model.odds(words) } catch InferenceError.evaluation {
                        // As in `PhraseEngine.letGo`.
                        loaded = nil
                        throw InferenceError.evaluation
                    }
                })
            }
        }
    }

    func shutdown() {
        queue.sync {
            stopped = true
            loaded = nil
        }
    }
}
