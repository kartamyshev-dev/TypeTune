import AppKit
import Decisions
import os

/// T6.2: the macOS spell checker as the source of spelling candidates (`Candidates.generate`, DECISIONS 43).
/// `NSSpellChecker` is not documented as thread-safe (the harness's `systemSpeller()` is main-thread only), and about a
/// thousand checks per word (47 ms at p50, 130 ms at p95 in the T6.1 report) in one piece on the main thread would delay
/// the decision of a held space. So the generator runs on its own queue and every check is a separate hop to the main
/// queue: the checker is touched only on the main thread, for one call (microseconds; a `guesses` call a few ms) at a
/// time, and the main queue serves anything else between two calls. A cancelled job stops at its next check. The calls
/// are those of `ModelBench`'s `systemSpeller()`, so the candidates equal the harness's.
@MainActor
final class TypoSpeller {
    private final class Job: @unchecked Sendable {
        private let state = OSAllocatedUnfairLock(initialState: (cancelled: false, missing: false))
        var stopped: Bool { state.withLock { $0.cancelled || $0.missing } }
        var missingDictionary: Bool { state.withLock { $0.missing } }
        func cancel() { state.withLock { $0.cancelled = true } }
        func missing() { state.withLock { $0.missing = true } }
    }

    private let queue = DispatchQueue(label: "dev.typetune.typo.speller", qos: .utility)
    private let tag = NSSpellChecker.uniqueSpellDocumentTag()
    private let forms: WordForms?

    /// - forms: the app's Russian word forms (build 35), asked before the system's dictionary and without a hop to the main thread.
    init(forms: WordForms?) { self.forms = forms }

    private static var cachedLanguages: [String]?
    private static func languages(_ checker: NSSpellChecker) -> [String] {
        if let cachedLanguages { return cachedLanguages }
        let found = checker.availableLanguages
        cachedLanguages = found
        return found
    }

    /// Nil: cancelled, no dictionary of the word's language, or not a word to fix.
    func generate(head: String) async -> Candidates.Result? {
        let job = Job(), tag = tag, forms = forms
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async {
                    let system = Self.speller(job: job, tag: tag)
                    let result = Candidates.generate(head: head, speller: forms?.extending(system) ?? system)
                    continuation.resume(returning: job.stopped ? nil : result)
                }
            }
        } onCancel: {
            job.cancel()
        }
    }

    /// Each call hops to the main thread; after a cancel or a missing dictionary every answer is "no" at once.
    nonisolated private static func speller(job: Job, tag: Int) -> Speller {
        Speller(isWord: { word, language in
            guard !job.stopped else { return false }
            return DispatchQueue.main.sync {
                MainActor.assumeIsolated {
                    let checker = NSSpellChecker.shared
                    guard TypoFix.hasDictionary(language: language, available: languages(checker)) else {
                        job.missing()
                        return false
                    }
                    return checker.checkSpelling(of: word, startingAt: 0, language: language.rawValue, wrap: false,
                                                 inSpellDocumentWithTag: tag, wordCount: nil).location == NSNotFound
                }
            }
        }, guesses: { word, language in
            guard !job.stopped else { return [] }
            return DispatchQueue.main.sync {
                MainActor.assumeIsolated {
                    let checker = NSSpellChecker.shared
                    let range = NSRange(location: 0, length: (word as NSString).length)
                    var result = checker.guesses(forWordRange: range, in: word, language: language.rawValue,
                                                 inSpellDocumentWithTag: tag) ?? []
                    if let fix = checker.correction(forWordRange: range, in: word, language: language.rawValue,
                                                    inSpellDocumentWithTag: tag), !result.contains(fix) {
                        result.insert(fix, at: 0)
                    }
                    return result
                }
            }
        })
    }
}
