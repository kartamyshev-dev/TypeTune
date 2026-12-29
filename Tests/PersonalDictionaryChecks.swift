import Decisions
import Foundation

/// T5.1/T5.2: where history and the personal dictionary live (the owner's home, a sandbox, nowhere), the words of the
/// personal dictionary, words of the current field, and the words history adds after 3 days. Files go only to a new
/// directory in `FileManager.temporaryDirectory`. All assertions run; failures are listed.
func checkPersonalDictionary() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("TypeTuneChecks-dictionary-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    let home = URL(fileURLWithPath: "/Users/owner")

    // Storage: the sandbox never reaches the owner's keychain or files.
    check(PersonalStorage.history(environment: [:], home: home)
        == .owner(file: home.appendingPathComponent("Library/Application Support/TypeTune/TypingHistory.sealed")),
        "no sandbox: the owner's file and keychain")
    check(PersonalStorage.history(environment: ["TYPETUNE_SANDBOX": "/tmp/box"], home: home)
        == .sandbox(file: URL(fileURLWithPath: "/tmp/box/TypingHistory.sealed")), "a sandbox: its own file, key in memory")
    check(PersonalStorage.history(environment: ["TYPETUNE_SANDBOX": ""], home: home) == .none, "an empty sandbox: none")
    check(PersonalStorage.dictionary(environment: [:]) == .system, "no sandbox: the macOS dictionary")
    check(PersonalStorage.dictionary(environment: ["TYPETUNE_SANDBOX": "/tmp/box"])
        == .sandbox(file: URL(fileURLWithPath: "/tmp/box/PersonalDictionary.txt")), "a sandbox: a file in it")
    check(PersonalStorage.dictionary(environment: ["TYPETUNE_SANDBOX": ""]) == .none, "an empty sandbox: no dictionary")

    // Words.
    check(PersonalWord.normalized("Ghbdtn,") == "ghbdtn", "punctuation trimmed, lowercased")
    check(PersonalWord.normalized("«Привет»") == "привет", "quotes trimmed")
    check(PersonalWord.normalized("a") == nil, "one letter is not a word")
    check(PersonalWord.normalized("12345") == nil, "digits are not a word")
    check(PersonalWord.normalized("two words") == nil, "a space is not a word")
    check(PersonalWord.normalized("a1b2c3") == nil, "a mixed token is not a word")
    check(PersonalWord.normalized(String(repeating: "я", count: 41)) == nil, "too long")
    check(PersonalWord.normalized("из-за") == "из-за", "a hyphen stays inside")

    // The file dictionary.
    let url = root.appendingPathComponent("PersonalDictionary.txt")
    let dictionary = FilePersonalDictionary(url: url)
    check(!dictionary.contains("ghbdtn"), "empty at first")
    check(dictionary.learn("Ghbdtn"), "learn returns true for a new word")
    check(dictionary.contains("ghbdtn") && dictionary.contains("GHBDTN"), "case does not matter")
    check(!dictionary.learn("ghbdtn"), "learn returns false for a known word")
    check(!dictionary.learn("1234"), "a non-word is not learned")
    check(FilePersonalDictionary(url: url).contains("ghbdtn"), "another instance reads the file")
    check(((try? fm.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int) == 0o600, "the file is 0600")
    try fm.removeItem(at: url)
    check(!dictionary.contains("ghbdtn"), "a removed file forgets: the driver clears it between runs")

    // The closure for the typo path.
    dictionary.learn("кубернетес")
    let known = dictionary.isKnown
    check(known("Кубернетес") && !known("привет"), "isKnown is the closure (String) -> Bool")

    // The switch.
    nonisolated(unsafe) var on = true
    let gated = GatedDictionary(dictionary) { on }
    check(gated.contains("кубернетес"), "switched on: words are known")
    on = false
    check(!gated.contains("кубернетес") && !gated.isKnown("кубернетес"), "switched off: nothing is known")
    check(!gated.learn("новое"), "switched off: nothing is learned")
    check(!dictionary.contains("новое"), "switched off: the base is untouched")
    on = true

    // Words of the current field: only for the time the field lasts.
    let field = FieldWords(typed: "Мы запускаем kubectl и kubectl снова. Привет, мир! ")
    check(field.contains("kubectl") && field.contains("Привет") && field.contains("мир"), "words typed in the field")
    check(!field.contains("ghbdtn"), "other words are not known")
    check(!field.contains("и"), "one-letter words are not kept")
    check(!FieldWords(typed: "").contains("мир"), "an empty field knows nothing")

    // From history: 3 days and more, not known to the system, not learned yet.
    let days = ["kubectl": 3, "привет": 9, "ghbdtn": 2, "новослов": 5, "12ab": 4, "я": 7, "слово": 3]
    let learned = PersonalWordSelection.fromHistory(days: days, minimumDays: 3,
                                                     systemKnows: { $0 == "привет" || $0 == "слово" },
                                                     learned: { $0 == "новослов" })
    check(learned == ["kubectl"], "3 days, unknown to the system, not yet learned: \(learned)")
    check(PersonalWordSelection.fromHistory(days: ["abc": 3], minimumDays: 3, systemKnows: { _ in false },
                                            learned: { _ in false }) == ["abc"], "three letters pass")
    check(PersonalWordSelection.fromHistory(days: [:], minimumDays: 3, systemKnows: { _ in false },
                                            learned: { _ in false }).isEmpty, "no words: nothing")

    // Review 1: a word is kept as typed only by the dictionary. A word that stood in the field before, left as typed by
    // a miss (first word after a click, a late reply), is corrected the next time.
    let kept = FilePersonalDictionary(url: root.appendingPathComponent("Kept.txt"))
    check(!PersonalWordPolicy.keepsAsTyped("ghbdtn", in: kept), "a repeated word that was not corrected is corrected")
    kept.learn("ghbdtn")
    check(PersonalWordPolicy.keepsAsTyped("ghbdtn", in: kept), "a learned word stays as typed")
    check(!PersonalWordPolicy.keepsAsTyped("", in: kept), "no word, nothing kept")

    // Review 2: the word learned at an undo is the one the tap undid, not the last edit the main thread knows.
    check(PersonalWordPolicy.learnedOnUndo(restored: true, original: "ghbdtn") == "ghbdtn", "the undone word")
    check(PersonalWordPolicy.learnedOnUndo(restored: false, original: "ghbdtn") == nil, "an undo that failed teaches nothing")
    check(PersonalWordPolicy.learnedOnUndo(restored: true, original: nil) == nil, "an undo of no word teaches nothing")

    // Review 4: a word whose other layout is a word the system knows is a layout slip, not a new word.
    let systemWords: (String) -> Bool = { $0 == "привет" }
    check(!PersonalWordPolicy.learnsFromHistory("ghbdtn", translation: { $0 == "ghbdtn" ? "привет" : nil }, systemKnows: systemWords),
          "ghbdtn typed on three days is a slip: not learned")
    check(PersonalWordPolicy.learnsFromHistory("kubectl", translation: { _ in "лгиусеу" }, systemKnows: systemWords),
          "a word whose translation is no word is learned")
    check(PersonalWordPolicy.learnsFromHistory("kubectl", translation: { _ in nil }, systemKnows: systemWords),
          "no translation: learned")

    // Build 34: one undo is not a verdict on the word for good («vyt» and «kjuby» were never «мне» and «логин» again). The second undo
    // of the same word teaches it, a word typed in the wrong layout never does.
    let readings = ["vyt": "мне", "kjuby": "логин", "то": "nj", "her": "рук", "kubectl": "лгиусед"]
    let real: Set<String> = ["мне", "логин", "то", "her", "рук"]
    let undoneFile = root.appendingPathComponent("UndoneWords.txt")
    func undo(_ word: String) -> Bool { UndoLessons(undone: FilePersonalDictionary(url: undoneFile, exact: true)).learns(word, translation: { readings[$0] }, systemKnows: real.contains) }
    check(!undo("vyt") && !undo("vyt") && !undo("vyt"), "a layout slip is never learned")
    check(!undo("то") && undo("То"), "a real word is learned at the second undo, whatever its case, after a restart too")
    check(!undo("her") && undo("her"), "a real word whose other reading is a word too is learned")
    check(!undo("kubectl") && undo("kubectl,"), "a name is learned; the sign after it does not count")
    // The system's spelling takes every learned word for a word (checked on macOS 27.3: `vyt` learned → known), so a slip is told only after it
    // is unlearned; a word that is no slip is put back.
    let systemWords34 = FilePersonalDictionary(url: root.appendingPathComponent("System34.txt"))
    let earlier = TrackingDictionary(systemWords34, learned: FilePersonalDictionary(url: root.appendingPathComponent("Learned34.txt")),
                                     typed: FilePersonalDictionary(url: root.appendingPathComponent("Typed34.txt"), exact: true))
    for word in ["vyt", "kjuby", "то", "kubectl"] { earlier.learn(word) }
    UndoLessons.forgetSlips(of: earlier, translation: { readings[$0] }, systemKnows: { real.contains($0) || systemWords34.contains($0) })
    check(!earlier.contains("vyt") && !earlier.contains("kjuby"), "slips learned by earlier builds are forgotten at the start")
    check(earlier.contains("то") && earlier.contains("kubectl") && earlier.learnedWords == ["kubectl", "то"], "the owner's words stay: \(earlier.learnedWords)")

    // Review 3: the system's spelling is asked a few words at a time; the cheap filters come first.
    let queue = PersonalWordSelection.candidates(days: ["a1": 9, "bb": 3, "cc": 5, "dd": 2, "ee": 4, "ff": 3],
                                                 minimumDays: 3)
    check(queue == ["cc", "ee", "bb", "ff"], "days first, most days first; learned words are the learner's step: \(queue)")
    var learner = WordLearner(queue: (1...80).map { "слово\($0)" }.map { String($0) }, limit: 50)
    nonisolated(unsafe) var asked = 0
    nonisolated(unsafe) var turns = 0
    let first = learner.step(isOver: { turns += 1; return turns > 3 }) { _ in asked += 1; return .learned }
    check(first == 3 && asked == 3 && learner.queue.count == 77, "a step stops when the budget is over: \(first)")
    var total = first
    var guardCount = 0
    while !learner.isDone, guardCount < 100 {
        guardCount += 1
        total += learner.step(isOver: { false }) { _ in .learned }
    }
    check(total == 50 && learner.isDone, "at most 50 learned: \(total)")
    var rejecting = WordLearner(queue: ["aa", "bb", "cc"], limit: 50)
    check(rejecting.step(isOver: { false }) { $0 == "bb" ? .learned : $0 == "aa" ? .known : .rejected } == 1
          && rejecting.isDone, "a refused word is passed over")
    check(rejecting.rejected == ["cc"], "only a rejected word is remembered, not a known one: \(rejecting.rejected)")
    let again = WordLearner(queue: ["aa", "cc", "dd"], limit: 50, rejected: rejecting.rejected)
    check(again.queue == ["aa", "dd"], "a rejected word is not asked again: \(again.queue)")

    // Review 5: what TypeTune learned is listed and can be forgotten; words the owner had stay.
    let base = FilePersonalDictionary(url: root.appendingPathComponent("Base.txt"))
    let list = FilePersonalDictionary(url: root.appendingPathComponent("LearnedWords.txt"))
    base.learn("ownerword")
    let typedList = FilePersonalDictionary(url: root.appendingPathComponent("TypedWords.txt"), exact: true)
    let tracking = TrackingDictionary(base, learned: list, typed: typedList)
    check(tracking.learn("ghbdtn") && tracking.learn("kubectl"), "learned through the list")
    check(!tracking.learn("ownerword"), "a word the owner had is not learned again")
    check(Set(list.words) == ["ghbdtn", "kubectl"], "the list has what TypeTune learned: \(list.words)")
    check(tracking.forgetAll() == 2, "forgetAll counts the words forgotten")
    check(!base.contains("ghbdtn") && !base.contains("kubectl") && base.contains("ownerword"), "only learned words are removed")
    check(list.words.isEmpty, "the list is empty afterwards")
    check(!base.unlearn("nothing"), "unlearn of an unknown word is false")
    check(PersonalStorage.learnedList(environment: [:], home: home)
        == home.appendingPathComponent("Library/Application Support/TypeTune/LearnedWords.txt"), "the owner's list beside history")
    check(PersonalStorage.learnedList(environment: ["TYPETUNE_SANDBOX": "/tmp/box"], home: home)
        == URL(fileURLWithPath: "/tmp/box/LearnedWords.txt"), "a sandbox list in the sandbox")
    check(PersonalStorage.learnedList(environment: ["TYPETUNE_SANDBOX": ""], home: home) == nil, "an empty sandbox: no list")

    // Round 2, 2: a word with letters on sign keys (ж on `;`, х on `[`) is kept as typed, in TypeTune's own list only.
    final class Recorder: PersonalDictionary, @unchecked Sendable {
        nonisolated(unsafe) var learnedWords: [String] = []
        func contains(_ word: String) -> Bool { false }
        func learn(_ word: String) -> Bool { learnedWords.append(word); return true }
        func unlearn(_ word: String) -> Bool { false }
    }
    let recorder = Recorder()
    let typed = FilePersonalDictionary(url: root.appendingPathComponent("Typed2.txt"), exact: true)
    let signs = TrackingDictionary(recorder, learned: FilePersonalDictionary(url: root.appendingPathComponent("L2.txt")),
                                   typed: typed)
    check(signs.learn("ye;yj") && signs.learn("[jhjij"), "words with sign keys are learned as typed")
    check(signs.contains("ye;yj") && signs.contains("YE;YJ") && signs.contains("[jhjij"), "kept by the exact word")
    check(!signs.contains("jhjij") && !signs.contains("ye"), "no stump of such a word is kept")
    check(recorder.learnedWords.isEmpty, "nothing of them goes to the system dictionary: \(recorder.learnedWords)")
    check(!signs.learn("ye;yj"), "the same word is not new twice")
    check(signs.learn("ghbdtn") && recorder.learnedWords == ["ghbdtn"], "a plain word goes to the system dictionary")
    check(signs.forgetAll() == 0 && !signs.contains("ye;yj"), "forgetting empties the typed list too")
    check(typed.words.isEmpty, "the typed list is empty afterwards")
    check(PersonalStorage.typedList(environment: ["TYPETUNE_SANDBOX": "/tmp/box"], home: home)
        == URL(fileURLWithPath: "/tmp/box/TypedWords.txt"), "a sandbox typed list in the sandbox")

    // Round 2, 8: the list is written before the dictionary; a failed write is reported and refuses the word.
    final class Order: PersonalDictionary, @unchecked Sendable {
        nonisolated(unsafe) var listedAtLearn: [String] = []
        let list: FilePersonalDictionary
        init(_ list: FilePersonalDictionary) { self.list = list }
        func contains(_ word: String) -> Bool { false }
        func learn(_ word: String) -> Bool { listedAtLearn = list.words; return true }
        func unlearn(_ word: String) -> Bool { false }
    }
    let listing = FilePersonalDictionary(url: root.appendingPathComponent("L3.txt"))
    let order = Order(listing)
    _ = TrackingDictionary(order, learned: listing, typed: typed).learn("ghbdtn")
    check(order.listedAtLearn == ["ghbdtn"], "the word is on the list before the dictionary has it: \(order.listedAtLearn)")
    nonisolated(unsafe) var reported: [String] = []
    let broken = FilePersonalDictionary(url: root.appendingPathComponent("no/such/dir/file.txt").deletingLastPathComponent()
        .appendingPathComponent("x"), onFailure: { reported.append($0) })
    try Data("file".utf8).write(to: root.appendingPathComponent("blocker"))
    let blocked = FilePersonalDictionary(url: root.appendingPathComponent("blocker/List.txt"), onFailure: { reported.append($0) })
    check(!blocked.learn("ghbdtn") && !reported.isEmpty, "a write that fails is reported and the word is not taken")
    check(!reported.joined().contains("ghbdtn"), "the report has no word")
    _ = broken
    let failing = FilePersonalDictionary(url: root.appendingPathComponent("blocker/L4.txt"))
    let guarded = Recorder()
    check(!TrackingDictionary(guarded, learned: failing, typed: typed).learn("ghbdtn") && guarded.learnedWords.isEmpty,
          "a word that cannot be listed is not learned")

    // Round 3, 1: a word of the dictionary is protected with the sign it is typed with (`ghbdtn,`, `kubectl.`).
    let signed = TrackingDictionary(FilePersonalDictionary(url: root.appendingPathComponent("Base3.txt")),
                                    learned: FilePersonalDictionary(url: root.appendingPathComponent("L5.txt")),
                                    typed: FilePersonalDictionary(url: root.appendingPathComponent("T5.txt"), exact: true))
    signed.learn("ghbdtn")
    check(signed.contains("ghbdtn,") && signed.contains("ghbdtn") && !signed.contains("ghbdtn;x"),
          "the learned ghbdtn also holds at ghbdtn,")
    signed.learn("kubectl")
    check(signed.contains("kubectl.") && signed.contains("[kubectl"), "a sign before or after: the word is found")

    // Round 3, 5: the undone text may be a pair («yt pyf.»); the edit the main thread knows names its second word.
    check(PersonalWordPolicy.sameEdit(undone: "ghbdtn", edited: "ghbdtn"), "the same word")
    check(PersonalWordPolicy.sameEdit(undone: "yt pyf.", edited: "pyf."), "a pair ends with the edited word")
    check(!PersonalWordPolicy.sameEdit(undone: "ghbdtn", edited: "dtn"), "a tail of a word is not the word")
    check(!PersonalWordPolicy.sameEdit(undone: "yt pyf.", edited: "yt"), "the first word of a pair is not the edit")
    check(!PersonalWordPolicy.sameEdit(undone: "ghbdtn", edited: ""), "no edit")

    // Round 3, 6: an unreadable file is not overwritten; forgetting writes each file once.
    let unreadable = root.appendingPathComponent("Unreadable.txt")
    try fm.createDirectory(at: unreadable, withIntermediateDirectories: true)
    nonisolated(unsafe) var reasons: [String] = []
    let stuck = FilePersonalDictionary(url: unreadable, onFailure: { reasons.append($0) })
    check(!stuck.learn("ghbdtn") && !stuck.unlearn("ghbdtn"), "a file that cannot be read takes no word")
    var isDirectory: ObjCBool = false
    check(fm.fileExists(atPath: unreadable.path, isDirectory: &isDirectory) && isDirectory.boolValue,
          "and is left as it was")
    check(reasons.contains { $0.hasPrefix("read") }, "the read error is reported: \(reasons)")
    let many = FilePersonalDictionary(url: root.appendingPathComponent("Many.txt"))
    for word in ["aa", "bb", "cc"] { many.learn(word) }
    check(many.clear() == ["aa", "bb", "cc"] && many.words.isEmpty, "clear empties the file at once and says what was in it")
    check(many.clear().isEmpty, "clearing an empty file writes nothing")

    // Review 10: an unreadable history file is moved aside, once, not overwritten silently.
    let directory = root.appendingPathComponent("Quarantine", isDirectory: true)
    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    let sealedFile = SealedHistoryFile(url: directory.appendingPathComponent(SealedHistoryFile.fileName))
    try Data("old1".utf8).write(to: sealedFile.url)
    try sealedFile.quarantine()
    check(!fm.fileExists(atPath: sealedFile.url.path) && fm.fileExists(atPath: sealedFile.url.path + ".bak"), "moved to .bak")
    try Data("old2".utf8).write(to: sealedFile.url)
    try sealedFile.quarantine()
    check((try? Data(contentsOf: URL(fileURLWithPath: sealedFile.url.path + ".bak"))) == Data("old2".utf8), "one copy: the newer replaces")
    try sealedFile.erase()
    check(!fm.fileExists(atPath: sealedFile.url.path + ".bak"), "«Очистить историю» removes the copy too")
    try sealedFile.quarantine()

    if !failed.isEmpty { throw PersonalDictionaryFailure(failed: failed) }
    return count
}

private struct PersonalDictionaryFailure: Error { let failed: [String] }
