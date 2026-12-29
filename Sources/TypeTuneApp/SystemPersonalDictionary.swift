import AppKit
import Decisions
import Foundation

/// T5.2: the personal dictionary in the macOS user dictionary (`NSSpellChecker.learnWord` and `hasLearnedWord`,
/// decision 52): what TypeTune learns, the owner can also see and remove in the system's spelling. Words are kept
/// lowercased. `NSSpellChecker` is for the main thread: from another thread `contains` answers from the words this
/// object has seen on the main thread, and `learn` does nothing. Never used under `TYPETUNE_SANDBOX` (the sandbox gets
/// `FilePersonalDictionary`), so synthetic runs never write the owner's dictionary.
final class SystemPersonalDictionary: PersonalDictionary, @unchecked Sendable {
    private let lock = NSLock()
    private var seen: Set<String> = []
    /// Words the system answered it has not learned, until `absentUntil`: a space is held while this is asked, and
    /// `hasLearnedWord` costs about 80 µs. Forgotten for a word at our own learn and unlearn; a word the owner adds in
    /// the system's own spelling meanwhile is found within `absentTime`.
    private var absent: Set<String> = []
    private var absentUntil: ContinuousClock.Instant = .now
    private static let absentTime: Duration = .seconds(30)
    private static let absentLimit = 5_000

    func contains(_ word: String) -> Bool {
        guard let word = PersonalWord.normalized(word) else { return false }
        lock.lock()
        let known = seen.contains(word)
        lock.unlock()
        if known { return true }
        guard Thread.isMainThread else { return false }
        lock.lock()
        if ContinuousClock.now > absentUntil { absent = []; absentUntil = .now + Self.absentTime }
        let missing = absent.contains(word)
        lock.unlock()
        if missing { return false }
        guard NSSpellChecker.shared.hasLearnedWord(word) else {
            lock.lock()
            if absent.count >= Self.absentLimit { absent = [] }
            absent.insert(word)
            lock.unlock()
            return false
        }
        lock.lock(); seen.insert(word); lock.unlock()
        return true
    }

    @discardableResult
    func learn(_ word: String) -> Bool {
        guard let word = PersonalWord.normalized(word), Thread.isMainThread, !contains(word) else { return false }
        NSSpellChecker.shared.learnWord(word)
        lock.lock(); seen.insert(word); absent.remove(word); lock.unlock()
        return true
    }

    @discardableResult
    func unlearn(_ word: String) -> Bool {
        guard let word = PersonalWord.normalized(word), Thread.isMainThread, NSSpellChecker.shared.hasLearnedWord(word)
        else { return false }
        NSSpellChecker.shared.unlearnWord(word)
        lock.lock(); seen.remove(word); absent.insert(word); lock.unlock()
        return true
    }

    /// Whether the system's spelling in Russian or English takes the word: a word it does not take is a candidate for
    /// the dictionary (`PersonalWordSelection`). Main thread.
    /// Asked in the language of its letters only: the English checker takes any Cyrillic text for correct (checked on macOS 27.3: «преложи»
    /// ru no, en yes), so that every Russian typo was "known" and no Latin name was ever learned.
    static func systemKnows(_ word: String) -> Bool {
        guard let language = [LayoutSource.ru, .en].first(where: { BoundaryWord.script(word, $0) }) else { return false }
        return NSSpellChecker.shared.checkSpelling(of: word, startingAt: 0, language: language.rawValue, wrap: false, inSpellDocumentWithTag: 0,
                                                   wordCount: nil).location == NSNotFound
    }
}

/// No dictionary: an empty sandbox name asked for no storage at all.
final class EmptyPersonalDictionary: PersonalDictionary, @unchecked Sendable {
    func contains(_ word: String) -> Bool { false }
    func learn(_ word: String) -> Bool { false }
    func unlearn(_ word: String) -> Bool { false }
}
