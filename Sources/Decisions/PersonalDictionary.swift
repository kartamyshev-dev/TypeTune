import Foundation

/// Where history and the personal dictionary are kept (T5.1, T5.2). Under `TYPETUNE_SANDBOX` (set by
/// `scripts/app-check.sh`) nothing of the owner's is touched: no keychain item, no file in the home directory, no
/// word in the macOS dictionary. An empty `TYPETUNE_SANDBOX` means a sandbox was asked for with no directory: nothing
/// is kept at all. The caller passes `ProcessInfo.processInfo.environment`.
public enum PersonalStorage: Sendable, Equatable {
    /// History: the owner's file, the key in the login keychain.
    case owner(file: URL)
    /// History: a file in the sandbox, the key only in memory. Dictionary: a word file in the sandbox.
    case sandbox(file: URL)
    /// Dictionary: the macOS user dictionary (`NSSpellChecker`).
    case system
    /// Nothing is kept.
    case none

    public static func history(environment: [String: String], home: URL) -> PersonalStorage {
        guard environment["TYPETUNE_SANDBOX"] != nil else {
            let file = SealedHistoryFile.location(environment: [:], home: home)
            return file.map { .owner(file: $0) } ?? .none
        }
        return SealedHistoryFile.location(environment: environment, home: home).map { .sandbox(file: $0) } ?? .none
    }

    /// The list of words TypeTune learned (`TrackingDictionary`): a plain file, as the words themselves are plain in the
    /// macOS dictionary. Beside the history file for the owner, in the sandbox under `TYPETUNE_SANDBOX`.
    public static func learnedList(environment: [String: String], home: URL) -> URL? {
        guard let history = SealedHistoryFile.location(environment: environment, home: home) else { return nil }
        return history.deletingLastPathComponent().appendingPathComponent("LearnedWords.txt")
    }

    /// The words kept as typed, with signs in them (`TrackingDictionary`): beside the history file, or in the sandbox.
    public static func typedList(environment: [String: String], home: URL) -> URL? {
        guard let history = SealedHistoryFile.location(environment: environment, home: home) else { return nil }
        return history.deletingLastPathComponent().appendingPathComponent("TypedWords.txt")
    }

    /// Words whose fix was undone once (`UndoLessons`): beside the history file, or in the sandbox.
    public static func undoneList(environment: [String: String], home: URL) -> URL? {
        guard let history = SealedHistoryFile.location(environment: environment, home: home) else { return nil }
        return history.deletingLastPathComponent().appendingPathComponent("UndoneWords.txt")
    }

    public static func dictionary(environment: [String: String]) -> PersonalStorage {
        guard let sandbox = environment["TYPETUNE_SANDBOX"] else { return .system }
        guard !sandbox.isEmpty else { return .none }
        return .sandbox(file: URL(fileURLWithPath: sandbox, isDirectory: true)
            .appendingPathComponent(FilePersonalDictionary.fileName))
    }
}

/// A word as the personal dictionary keeps it: letters, with a hyphen or an apostrophe inside, 2 to 40 characters,
/// lowercased. Sentence signs and quotes at the ends are dropped. Digits and mixed tokens are never words.
public enum PersonalWord {
    public static let maximumLength = 40

    /// A word as TypeTune's own list keeps it when the dictionary cannot (`isPlain` false): the text as typed, trimmed and
    /// lowercased, 2 to 64 characters, no space inside.
    public static func exact(_ text: String) -> String? {
        let word = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard (2...64).contains(word.count), !word.contains(where: \.isWhitespace) else { return nil }
        return word
    }

    /// The dictionary keeps this very word: normalizing changes nothing but case. A word with signs in it or at its
    /// ends (`ye;yj`, `[jhjij`) is not: it would be rejected, or kept as a stump of itself.
    public static func isPlain(_ text: String) -> Bool {
        guard let word = normalized(text) else { return false }
        return word == text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static func normalized(_ text: String) -> String? {
        let edge = CharacterSet.letters.union(.decimalDigits).inverted
        let word = text.trimmingCharacters(in: edge).lowercased()
        guard (2...maximumLength).contains(word.count) else { return nil }
        guard word.allSatisfy({ $0.isLetter || $0 == "-" || $0 == "'" || $0 == "’" }) else { return nil }
        return word
    }
}

/// T5.2: words the owner keeps as typed (decision 52). A word of it is never corrected by layout, and the typo path
/// (stage 6) takes `isKnown` as its `(String) -> Bool`. The implementations differ in where words live: the macOS
/// dictionary (`NSSpellChecker`, in the app) or a file (`FilePersonalDictionary`, the sandbox).
public protocol PersonalDictionary: AnyObject, Sendable {
    func contains(_ word: String) -> Bool
    /// True when the word was new. A text that is not a word is refused.
    @discardableResult func learn(_ word: String) -> Bool
    /// True when the word was there and is removed.
    @discardableResult func unlearn(_ word: String) -> Bool
}

public extension PersonalDictionary {
    /// For the typo path: a closure that holds the dictionary, safe to call from any thread the implementation allows.
    var isKnown: @Sendable (String) -> Bool { { [self] word in contains(word) } }
}

/// The «Личный словарь» switch (`personalDictionary.v1`): off, nothing is known and nothing is learned.
public final class GatedDictionary: PersonalDictionary {
    private let base: PersonalDictionary
    private let enabled: @Sendable () -> Bool

    public init(_ base: PersonalDictionary, enabled: @escaping @Sendable () -> Bool) {
        self.base = base
        self.enabled = enabled
    }

    public func contains(_ word: String) -> Bool { enabled() && base.contains(word) }
    @discardableResult public func learn(_ word: String) -> Bool { enabled() && base.learn(word) }
    /// Forgetting works with the switch off too.
    @discardableResult public func unlearn(_ word: String) -> Bool { base.unlearn(word) }
}

/// Keeps a list of the words TypeTune itself added to `base`, so that «Забыть выученные слова» removes those and never
/// a word the owner had before (`learn` is false for a word already there, and such a word is not listed).
///
/// A word the dictionary cannot keep as it is typed (letters on sign keys: ж `;`, х `[`, э `'`, б `,`, ю `.`, ъ `]`, ё
/// `` ` ``; `PersonalWord.isPlain` false) goes only to `typed`, TypeTune's own list of exact words; `base` (the macOS
/// dictionary) never gets it, nor a stump of it. The list of learned words is written before `base` learns a word, so a
/// word in `base` is never missing from it.
public final class TrackingDictionary: PersonalDictionary {
    private let base: PersonalDictionary
    private let learned: FilePersonalDictionary
    private let typed: FilePersonalDictionary

    public init(_ base: PersonalDictionary, learned: FilePersonalDictionary, typed: FilePersonalDictionary) {
        self.base = base
        self.learned = learned
        self.typed = typed
    }

    /// The word as typed may carry a sign (`ghbdtn,`, `kubectl.`): `base` normalizes it itself, `typed` keeps exact words.
    public func contains(_ word: String) -> Bool { base.contains(word) || typed.contains(word) }

    @discardableResult public func learn(_ word: String) -> Bool {
        guard PersonalWord.isPlain(word) else { return typed.learn(word) }
        guard let plain = PersonalWord.normalized(word), !base.contains(plain) else { return false }
        guard learned.learn(plain) || learned.contains(plain) else { return false }
        guard base.learn(plain) else {
            learned.unlearn(plain)
            return false
        }
        return true
    }

    @discardableResult public func unlearn(_ word: String) -> Bool {
        guard PersonalWord.isPlain(word) else { return typed.unlearn(word) }
        learned.unlearn(word)
        return base.unlearn(word)
    }

    /// The words TypeTune learned, and those it keeps as typed with signs in them.
    public var learnedWords: [String] { learned.words + typed.words }

    /// Removes every listed word from `base`, and empties both lists. The count of words removed from `base`.
    @discardableResult public func forgetAll() -> Int {
        var count = 0
        for word in learned.clear() where base.unlearn(word) { count += 1 }
        typed.clear()
        return count
    }
}

/// A dictionary in a text file, one word per line, 0600. Read again when the file changes, so a synthetic run can clear
/// it from outside between scenarios. Used under `TYPETUNE_SANDBOX` instead of the macOS dictionary.
public final class FilePersonalDictionary: PersonalDictionary, @unchecked Sendable {
    public static let fileName = "PersonalDictionary.txt"
    public let url: URL
    private let exact: Bool
    private let onFailure: (@Sendable (String) -> Void)?
    private let lock = NSLock()
    private var cache: Set<String> = []

    /// - exact: words as typed (`PersonalWord.exact`), for TypeTune's own list; else dictionary words (`normalized`).
    /// - onFailure: a reason code when the file could not be written (never a word).
    public init(url: URL, exact: Bool = false, onFailure: (@Sendable (String) -> Void)? = nil) {
        self.url = url
        self.exact = exact
        self.onFailure = onFailure
    }

    private func key(_ word: String) -> String? { exact ? PersonalWord.exact(word) : PersonalWord.normalized(word) }

    /// The words, sorted.
    public var words: [String] {
        lock.lock(); defer { lock.unlock() }
        return (load() ?? cache).sorted()
    }

    /// Removes every word in one write; the words that were there. A file that cannot be read is left alone.
    @discardableResult
    public func clear() -> [String] {
        lock.lock(); defer { lock.unlock() }
        guard let current = load(), !current.isEmpty else { return [] }
        return store([]) ? current.sorted() : []
    }

    public func contains(_ word: String) -> Bool {
        guard let word = key(word) else { return false }
        lock.lock(); defer { lock.unlock() }
        return (load() ?? cache).contains(word)
    }

    /// False when the word is known already, or when the file could not be written (reported).
    @discardableResult
    public func learn(_ word: String) -> Bool {
        guard let word = key(word) else { return false }
        lock.lock(); defer { lock.unlock() }
        guard var current = load() else { return false }
        guard current.insert(word).inserted else { return false }
        return store(current)
    }

    @discardableResult
    public func unlearn(_ word: String) -> Bool {
        guard let word = key(word) else { return false }
        lock.lock(); defer { lock.unlock() }
        guard var current = load() else { return false }
        guard current.remove(word) != nil else { return false }
        return store(current)
    }

    /// Written whole to a 0600 temporary file in the same directory and renamed over the old one.
    private func store(_ current: Set<String>) -> Bool {
        let directory = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            onFailure?("directory \((error as NSError).code)")
            return false
        }
        let data = Data((current.sorted().joined(separator: "\n") + "\n").utf8)
        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            onFailure?("open errno=\(errno)")
            return false
        }
        var renamed = false
        defer { if !renamed { unlink(temporary.path) } }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
        } catch {
            onFailure?("write \((error as NSError).code)")
            return false
        }
        guard rename(temporary.path, url.path) == 0 else {
            onFailure?("rename errno=\(errno)")
            return false
        }
        renamed = true
        cache = current
        return true
    }

    /// The file is the truth: no file, no words. A file that exists and cannot be read is nil (reported): it is never
    /// written over, and the last words read stand for it.
    private func load() -> Set<String>? {
        guard FileManager.default.fileExists(atPath: url.path) else { cache = []; return [] }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            onFailure?("read")
            return nil
        }
        cache = Set(text.split(whereSeparator: \.isNewline).map(String.init))
        return cache
    }
}

/// Words of the field being typed in, kept only while it lasts: they are never learned (decision 52). Built from the
/// typed history of the field (`TypedWord.history`), which a click, another field or another app clears.
public struct FieldWords: Sendable, Equatable {
    private let words: Set<String>

    public init(typed: String) {
        words = Set(typed.split(whereSeparator: { !$0.isLetter && $0 != "-" && $0 != "'" })
            .compactMap { PersonalWord.normalized(String($0)) })
    }

    public func contains(_ word: String) -> Bool {
        PersonalWord.normalized(word).map(words.contains) ?? false
    }
}

public enum PersonalWordPolicy {
    /// Whether a layout edit of `word` is held back: only a word of the dictionary. Words that stood in the field before
    /// are not (`FieldWords` is for the typo path): a miss on one word (the first word after a click, a late reply)
    /// must not keep the next one from being corrected.
    public static func keepsAsTyped(_ word: String, in dictionary: PersonalDictionary) -> Bool {
        !word.isEmpty && dictionary.contains(word)
    }

    /// Whether the text an undo took back (`original`, which for a pair is «first second») is the edit the main thread
    /// knows (`edited`, the word its decision was for): the same word, or the last word of a pair.
    public static func sameEdit(undone original: String, edited: String) -> Bool {
        guard !edited.isEmpty else { return false }
        return original == edited || original.hasSuffix(" " + edited)
    }

    /// The word learned when an undo ends: the one the tap undid, never the last edit the main thread knows of.
    public static func learnedOnUndo(restored: Bool, original: String?) -> String? {
        restored ? original : nil
    }

    /// History teaches a word only if what the word reads as in the other layout is no word the system knows: `ghbdtn`
    /// is «привет» typed in the wrong layout, and learning it would stop the correction everywhere.
    public static func learnsFromHistory(_ word: String, translation: (String) -> String?,
                                         systemKnows: (String) -> Bool) -> Bool {
        guard let other = translation(word) else { return true }
        return !systemKnows(other)
    }
}

/// Build 34: what an undone fix teaches. One undo used to put the word into the personal dictionary for good, and a word typed in the
/// wrong layout («vyt» for «мне») was then never corrected again. The first undo is only an undo; the second one of the same word
/// says the word is the owner's. A layout slip is never learned.
public struct UndoLessons: Sendable {
    /// Words undone once: a file, so that the second undo counts after a restart too.
    private let undone: FilePersonalDictionary

    public init(undone: FilePersonalDictionary) { self.undone = undone }

    /// Whether the word of this undo goes into the dictionary now.
    public func learns(_ word: String, translation: (String) -> String?, systemKnows: (String) -> Bool) -> Bool {
        let word = PersonalWord.normalized(word) ?? word.lowercased()
        guard !Self.isSlip(word, translation: translation, systemKnows: systemKnows) else { return false }
        if undone.contains(word) { return true }
        undone.learn(word)
        return false
    }

    /// «Забыть выученные слова».
    public func forget() { undone.clear() }

    /// Not a word itself, and its keys are a word in the other layout.
    static func isSlip(_ word: String, translation: (String) -> String?, systemKnows: (String) -> Bool) -> Bool {
        guard !systemKnows(word), let other = translation(word) else { return false }
        return systemKnows(other)
    }

    /// Forgets the slips earlier builds learned at one undo. The system's spelling takes a learned word for a word, so each is unlearned first
    /// and put back if it is no slip.
    public static func forgetSlips(of dictionary: TrackingDictionary, translation: (String) -> String?, systemKnows: (String) -> Bool) {
        for word in dictionary.learnedWords where translation(word).map(systemKnows) == true {
            guard dictionary.unlearn(word), !isSlip(word, translation: translation, systemKnows: systemKnows) else { continue }
            dictionary.learn(word)
        }
    }
}

/// The words of a history scan, asked of the system one small step at a time (the main thread is never held long).
public struct WordLearner {
    public enum Verdict: Sendable, Equatable {
        /// The word was taken.
        case learned
        /// Already in the dictionary (or learning is off): asked again at a later scan.
        case known
        /// Refused (the system knows it, it is a layout slip, it could not be kept): not asked again in this process.
        case rejected
    }

    public private(set) var queue: [String]
    public private(set) var remaining: Int
    public private(set) var rejected: Set<String>

    /// - rejected: words refused by earlier scans of this process; they leave the queue at once.
    public init(queue: [String], limit: Int, rejected: Set<String> = []) {
        self.queue = queue.filter { !rejected.contains($0) }
        remaining = limit
        self.rejected = rejected
    }

    public var isDone: Bool { queue.isEmpty || remaining <= 0 }

    /// Takes words from the queue while `isOver` is false; `accept` judges and learns one and says whether it did.
    /// Returns the words learned in this step.
    public mutating func step(isOver: () -> Bool, accept: (String) -> Verdict) -> Int {
        var learned = 0
        while !isDone, !isOver() {
            let word = queue.removeFirst()
            switch accept(word) {
            case .learned:
                learned += 1
                remaining -= 1
            case .known: break
            case .rejected: rejected.insert(word)
            }
        }
        return learned
    }
}

public enum PersonalWordSelection {
    /// The cheap part of `fromHistory`: words typed on `minimumDays` days and more, most days first. Which are learned
    /// already is the learner's step to ask (`WordLearner`), a few words at a time.
    public static func candidates(days: [String: Int], minimumDays: Int) -> [String] {
        var found: [(word: String, days: Int)] = []
        for (text, count) in days where count >= minimumDays {
            guard let word = PersonalWord.normalized(text), PersonalWord.isPlain(text) else { continue }
            found.append((word, count))
        }
        found.sort { $0.days != $1.days ? $0.days > $1.days : $0.word < $1.word }
        return found.map { $0.word }
    }

    /// Words typed on `minimumDays` different days (`TypingHistory.wordDays`) that the system does not know and that
    /// are not learned yet: the dictionary takes them. Sorted. History keeps what was left uncorrected.
    public static func fromHistory(days: [String: Int], minimumDays: Int, systemKnows: (String) -> Bool,
                                   learned: (String) -> Bool) -> [String] {
        days.filter { $0.value >= minimumDays }.keys.compactMap(PersonalWord.normalized)
            .filter { !systemKnows($0) && !learned($0) }.sorted()
    }
}
