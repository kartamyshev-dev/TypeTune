import AppKit
import Decisions

/// The macOS spell checker as a source of variants (DECISIONS 43). Call only on the main thread.
func systemSpeller() -> Speller {
    let tag = MainActor.assumeIsolated { NSSpellChecker.uniqueSpellDocumentTag() }
    return Speller(isWord: { word, language in
        MainActor.assumeIsolated {
            NSSpellChecker.shared.checkSpelling(of: word, startingAt: 0, language: language.rawValue, wrap: false,
                                                inSpellDocumentWithTag: tag, wordCount: nil).location == NSNotFound
        }
    }, guesses: { word, language in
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
    })
}
