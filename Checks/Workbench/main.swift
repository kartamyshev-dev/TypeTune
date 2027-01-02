import AppKit
import Foundation
import Workbench
import Decisions
import Inference

struct Failure: Error { let name: String }

func systemKnows(_ word: String) -> Bool {
    guard let language = [LayoutSource.ru, .en].first(where: { BoundaryWord.script(word, $0) }) else { return false }
    return NSSpellChecker.shared.checkSpelling(of: word, startingAt: 0, language: language.rawValue, wrap: false, inSpellDocumentWithTag: 0,
                                               wordCount: nil).location == NSNotFound
}

/// Build 35, `WorkbenchChecks MODEL enter`: the typo step of a held Enter with the real model, the real word forms and the system's dictionary,
/// in the order of `SystemMode.decideEnter`; no window, no keys. The time is what a message would wait.
@MainActor
func exerciseEnter(_ file: URL) async throws {
    let session = WorkbenchSession()
    defer { session.shutdown() }
    session.selectModel(file)
    _ = try await session.warmUp()
    guard let forms = WordForms(contentsOf: URL(fileURLWithPath: "Words/ru.bin")) else { throw Failure(name: "Words/ru.bin") }
    var failed: [String] = []
    for (typed, wanted) in [
        ("Изучи проблему и преложи решение.", "Изучи проблему и предложи решение."),
        ("то ставит запятые, то нет, то переключает раскадку", "то ставит запятые, то нет, то переключает раскладку"),
        ("до мини пк пррброшен туннель", "до мини пк проброшен туннель"),
        ("Я думаю что надо обсудть другой вариант", "Я думаю, что надо обсудить другой вариант"),
        ("запусти деплйо", "запусти деплой"),
        ("обнови нейронку и пофикси баг", "обнови нейронку и пофикси баг"),
        ("спроси у соннета", "спроси у соннета"), ("ну это ваще норм", "ну это ваще норм"),
        ("Привет, как дела у тебя", "Привет, как дела у тебя"), ("запусти kubectl apply", "запусти kubectl apply")
    ] {
        let start = ContinuousClock.now
        let jobs = EnterTypo.jobs(text: typed, wholeStart: true, forms: forms, common: systemKnows, keeps: systemKnows, decided: { _ in false })
        var scores: [[Double]?] = []
        for job in jobs { scores.append(try await session.typoScores(job.lines, enter: true)) }
        let corrected = EnterTypo.apply(jobs, scores: scores, to: typed) { _ in true }.text
        let afterTypos = (ContinuousClock.now - start) / .milliseconds(1)
        let gaps = Array(TypingComma.sentence(left: corrected, end: .enter) { _ in false }.reversed())
        let margins = try await session.commaScores(gaps.map(\.lines), until: start + .milliseconds(jobs.isEmpty ? 250 : 520), enter: true) ?? []
        let chosen = zip(gaps, margins).filter { $0.0.decide($0.1) }.map(\.0)
        let final = TypingComma.edit(chosen).map { String(corrected.dropLast($0.deleteCount)) + $0.text } ?? corrected
        let edit = EnterTypo.edit(from: typed, to: final, layout: nil)
        let written = edit.map { String(typed.dropLast($0.deleteCount)) + $0.text } ?? typed
        let total = (ContinuousClock.now - start) / .milliseconds(1)
        print("\(written == wanted ? "ok  " : "FAIL") \(Int(afterTypos)) + \(Int(total - afterTypos)) мс, слов проверено \(jobs.count): \(typed) → \(written)")
        if written != wanted { failed.append(typed) }
    }
    guard failed.isEmpty else { throw Failure(name: "Enter: \(failed)") }
}

@MainActor
func exercise(_ file: URL) async throws {
    let session = WorkbenchSession()
    defer { session.shutdown() }
    var checks = 0
    func expect(_ value: Bool, _ label: String) throws {
        guard value else { throw Failure(name: label) }
        checks += 1
    }
    func waitForAnswer() async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(45))
        while session.isChecking && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try expect(!session.isChecking && session.failure == nil, "inference")
    }
    func check(_ text: String, _ source: String) async throws {
        session.edit(text, source: source)
        session.check()
        try await waitForAnswer()
    }
    try expect(!session.canCheck, "no model")
    let sentence = SignEdits(text: "Я знаю что он придёт.", trigger: .command)
    let unavailable = try await session.punctuation(sentence)
    try expect(unavailable == nil, "no external punctuation without model")
    session.findModels(in: file.deletingLastPathComponent())
    try expect(session.model != nil && session.canCheck, "discover local models")
    session.selectModel(file)
    func automatic(_ text: String) async throws {
        session.typed(text, automaticCorrections: true, automaticPunctuation: true)
        try await Task.sleep(for: .milliseconds(650))
        try await waitForAnswer()
    }
    session.edit("ghbdtn", source: "en")
    try await automatic("ghbdtn ")
    try expect(session.text == "привет " && session.source == "ru" && session.canUndo &&
               session.answer == nil, "automatic single word, preserve separator")
    session.undo()
    try expect(session.text == "ghbdtn " && session.source == "en" && !session.canUndo, "undo automatic word")
    session.edit("Я знаю что он придёт", source: "ru")
    try await automatic("Я знаю что он придёт. ")
    try expect(session.text == "Я знаю, что он придёт. " && session.canUndo &&
               session.answer == nil, "automatic punctuation keeps the separator")
    session.undo()
    try expect(session.text == "Я знаю что он придёт. " && session.source == "ru" &&
               !session.canUndo, "undo automatic punctuation")
    try await automatic("Я знаю что он придёт.")
    try expect(session.text == "Я знаю что он придёт." && !session.canUndo && session.answer == nil,
               "removing the separator must not reapply an undone comma")
    session.edit("Привет Анна", source: "ru")
    session.typed("Привет Анна!", automaticPunctuation: true)
    try await Task.sleep(for: .milliseconds(200))
    try expect(!session.isChecking && session.text == "Привет Анна!", "wait for the sentence pause")
    try await Task.sleep(for: .milliseconds(450))
    try await waitForAnswer()
    try expect(session.text == "Привет, Анна!" && session.canUndo, "automatic punctuation without separator")
    session.undo()
    try await automatic("Привет Анна! ")
    try expect(session.text == "Привет Анна! " && !session.canUndo, "space after undo keeps original punctuation")
    let weak = SignEdits(text: "Знаешь где лежат ключи?", trigger: .sentence)
    try expect(try await session.punctuation(weak, automatic: true) == nil,
               "weak punctuation cannot be applied automatically")
    try expect(try await session.punctuation(weak)?.after == "Знаешь, где лежат ключи?",
               "manual punctuation retains weak preview")
    try expect(try await session.punctuation(sentence, automatic: true)?.after == "Я знаю, что он придёт.",
               "strong punctuation can be applied automatically")
    session.edit("Я отпарвлю", source: "ru")
    try await automatic("Я отпарвлю ")
    try expect(session.text == "Я отправлю " && session.source == "ru" && session.canUndo, "automatic typo")
    session.undo()
    try expect(session.text == "Я отпарвлю " && !session.canUndo, "undo automatic typo")
    session.edit("ghbdtn vbh", source: "en")
    try await automatic("ghbdtn vbh ")
    try expect(session.text == "ghbdtn vbh " && session.answer?.text == "привет мир " && !session.canUndo,
               "phrase still needs confirmation")
    session.edit("Привет Анна", source: "ru")
    session.typed("Привет Анна!", automaticPunctuation: true)
    session.typed("Привет Анна! И", automaticPunctuation: true)
    try await Task.sleep(for: .milliseconds(650))
    try expect(!session.isChecking && !session.canUndo && session.text == "Привет Анна! И",
               "new input cancels automatic punctuation")
    try await automatic("Привет Анна!")
    try expect(!session.canUndo && session.answer == nil && session.text == "Привет Анна!",
               "deleting a suffix cannot trigger an edit of old punctuation")
    session.edit("Привет Анна", source: "ru")
    session.typed("Привет Анна!", automaticPunctuation: true)
    session.pause(.hour)
    session.resume()
    try await Task.sleep(for: .milliseconds(650))
    try expect(!session.isChecking && !session.canUndo && session.text == "Привет Анна!",
               "pause cancels pending automatic punctuation")
    let original = "Привет Анна я отправлю отчёт"
    let punctuated = "Привет, Анна, я отправлю отчёт."
    session.edit(original, source: "ru")
    session.checkPunctuation()
    try await waitForAnswer()
    try expect(session.text == original && session.answer?.text == punctuated &&
               session.answer?.source == "ru", "punctuation preview only")
    session.accept()
    try expect(session.canUndo && session.text == punctuated && session.source == "ru", "accept all signs")
    let external = try await session.punctuation(sentence)
    try expect(external?.before == sentence.text && external?.after == "Я знаю, что он придёт." &&
               session.canUndo && session.text == punctuated && session.answer == nil,
               "external punctuation preserves workbench text and undo")
    session.undo()
    try expect(!session.canUndo && session.text == original && session.source == "ru", "undo all signs")
    session.edit("Я знаю что он придёт.", source: "en")
    session.checkPunctuation()
    try await waitForAnswer()
    try expect(session.answer?.text == "Я знаю, что он придёт." &&
               session.answer?.source == "en", "punctuation keeps the selected source")
    session.typed("Я знаю что он придёт. Но")
    session.accept()
    try expect(session.text == "Я знаю что он придёт. Но" && session.answer == nil &&
               !session.canUndo, "discard stale punctuation")
    session.edit(original, source: "ru")
    session.checkPunctuation()
    session.typed("Письмо на user@example.org")
    session.checkPunctuation()
    try expect(!session.isChecking && session.answer?.text == session.text &&
               session.answer?.milliseconds == 0, "protected punctuation bypasses model")
    session.edit("ghbdtn", source: "en")
    let systemWord = try LayoutInput(text: "Это дело моих her", source: .en, physical: "рук")
    let switchWord = try await session.suggestion(LayoutOptions(last: systemWord))
    try expect(switchWord?.alternate == "рук" && session.text == "ghbdtn" && session.answer == nil, "independent external suggestion")
    session.pause(.hour)
    let paused = try await session.suggestion(LayoutOptions(last: systemWord))
    try expect(paused == nil, "cannot request a system suggestion on pause")
    let pausedSigns = try await session.punctuation(sentence)
    try expect(pausedSigns == nil, "no external punctuation on pause")
    try expect(!session.canCheck, "paused")
    session.resume()
    session.switcher = "Test switcher"
    let conflict = try await session.punctuation(sentence)
    session.switcher = nil
    try expect(conflict == nil, "no external punctuation while another switcher is active")
    let guarded = try await session.punctuation(SignEdits(text: "Письмо на user@example.org", trigger: .command))
    try expect(guarded == nil, "external punctuation skips protected input")
    let cancellation = Task { try await session.punctuation(sentence) }
    cancellation.cancel()
    do {
        _ = try await cancellation.value
        throw Failure(name: "external punctuation ignored cancellation")
    } catch is CancellationError {
        try expect(session.text == "ghbdtn" && session.answer == nil, "cancelled external punctuation")
    }
    session.check()
    session.edit("Другой текст", source: "ru")
    try expect(session.answer == nil && !session.isChecking, "cancel")
    try await check("ghbdtn ", "en")
    try expect(session.answer?.text == "привет " && session.text == "ghbdtn ", "preview")
    session.accept()
    try expect(session.text == "привет " && session.source == "ru" && session.canUndo, "accept")
    session.typed("привет ")
    try expect(session.canUndo && !session.isChecking, "binding echo preserves undo")
    session.pause(.hour)
    session.undo()
    try expect(session.canUndo && session.text == "привет ", "pause blocks changes")
    session.resume()
    session.undo()
    try expect(session.text == "ghbdtn " && session.source == "en" && !session.canUndo, "undo")
    try await check("I saw her", "en")
    try expect(session.answer?.text == session.text, "keep")
    try await check("Это дело моих her", "en")
    try expect(session.answer?.text == "Это дело моих рук", "context")
    session.invalidate()
    session.accept()
    try expect(session.text == "Это дело моих her", "rejection")
    try await check("руддщ", "ru")
    try expect(session.answer?.text == "hello", "reverse")
    session.edit("Другая строка", source: "ru")
    session.accept()
    try expect(session.text == "Другая строка", "stale")
    session.edit("", source: "en")
    session.typed("ghbdtn ")
    session.typed("ghbdtn v")
    try await Task.sleep(for: .milliseconds(260))
    try expect(session.answer == nil && session.text == "ghbdtn v", "new typing wins")
    session.typed("ghbdtn ")
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while session.answer == nil && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    try expect(session.answer?.text == "привет " && session.text == "ghbdtn ", "automatic preview on boundary")
    try await check("ghbdtn vbh ", "en")
    try expect(session.answer?.text == "привет мир " && session.text == "ghbdtn vbh ", "pair preview")
    session.accept()
    try expect(session.text == "привет мир " && session.source == "en" && session.canUndo, "one edit, same source")
    session.undo()
    try expect(session.text == "ghbdtn vbh " && session.source == "en" && !session.canUndo, "undo pair")
    try await check("руддщ цщкдв ", "ru")
    try expect(session.answer?.text == "hello world " && session.answer?.source == "ru", "reverse phrase")
    for (sample, source, expected) in [("GitHub ghbdtn ", "en", "GitHub привет "),
                                       ("hello world ", "en", "hello world "),
                                       ("привет мир ", "ru", "привет мир "),
                                       ("ghbdtn GitHub ", "en", "ghbdtn GitHub ")] {
        try await check(sample, source)
        try expect(session.answer?.text == expected, "protected context: " + sample)
    }
    session.edit("ghbdtn ", source: "en")
    session.check()
    await Task.yield()
    session.typed("ghbdtn v")
    session.typed("ghbdtn vbh ")
    let end = ContinuousClock.now.advanced(by: .seconds(5))
    while session.answer == nil && ContinuousClock.now < end {
        try await Task.sleep(for: .milliseconds(5))
    }
    try expect(session.answer?.text == "привет мир " && session.text == "ghbdtn vbh " &&
               session.source == "en", "discard stale first-word reply")
    session.edit("ghbdtn vbh ", source: "ru")
    session.accept()
    try expect(session.text == "ghbdtn vbh " && session.source == "ru", "manual source change invalidates phrase")
    try await check("Я отпарвлю ", "ru")
    try expect(session.answer?.text == "Я отправлю " && session.source == "ru" &&
               session.text == "Я отпарвлю ", "spelling preview")
    for (sample, source, expected, target) in [
        ("Я отпарвлю ", "ru", "Я отправлю ", "ru"),
        ("Где мой билт ", "ru", "Где мой билет ", "ru"),
        ("Подпиши этот ljrvtyn ", "en", "Подпиши этот документ ", "ru"),
        ("Отпарвлю ", "ru", "Отправлю ", "ru"),
        ("ghbtdn ", "en", "привет ", "ru"),
        ("cfgcb,j ", "en", "спасибо ", "ru"),
        ("h,fjnf ", "en", "работа ", "ru"),
        ("wrold  ", "en", "world  ", "en"),
        ("приввет ", "ru", "привет ", "ru"),
        ("helo  ", "en", "hello  ", "en"),
        ("ghbddtn ", "en", "привет ", "ru"),
        ("рудщ ", "ru", "hello ", "en")
    ] {
        try await check(sample, source)
        try expect(session.answer?.text == expected && session.answer?.source == target &&
                   session.text == sample && session.source == source, "one preview: " + sample)
        guard let language = LayoutSource(rawValue: source), let answer = session.answer else {
            throw Failure(name: "no answer for spelling case")
        }
        let last = try LayoutInput(text: sample, source: language)
        let system = try await session.suggestion(LayoutOptions(last: last).includingSpelling())
        try expect(system?.replacingWord(in: sample) == expected &&
                   system?.changesSource == (source != target), "external spelling: " + sample)
        print("Исправление " + sample + "→ " + expected + "за " + String(Int(answer.milliseconds)) + " мс")
        session.accept()
        try expect(session.text == expected && session.source == target && session.canUndo, "one accept: " + sample)
        session.undo()
        try expect(session.text == sample && session.source == source && !session.canUndo, "one undo: " + sample)
    }
    for sample in ["GitHub", "HTTP", "https://example.org/ghbtdn", "user@example.org", "foo_bar", "hello world", "hello", "letter"] {
        try await check(sample, "en")
        try expect(session.answer?.text == sample, "protected word: " + sample)
    }
    print("Сценарии окна с моделью: \(checks)")
}
/// Decision 59: `WorkbenchChecks PHRASE_MODEL phrases SET.jsonl OUT.jsonl`: each phrase of the set ("typed") goes the app's way: word by
/// word, a step of `PhraseFix` after every space, the end at the owner's sign, which he types himself (decision 61): it is taken from "clean". A word that exists stays
/// (`SystemMode.phraseKeeps`). OUT: {"id", "out", "enter"} with the time of the end in ms.
func followPhrases(_ file: URL, set: String, out: String) throws {
    let model = try PhraseModel(url: file)
    guard let forms = WordForms(contentsOf: URL(fileURLWithPath: "Words/ru.bin")) else { throw Failure(name: "Words/ru.bin") }
    let allowed = PhraseFix.Allowed(marks: false)
    func keeps(_ old: String, _ new: String) -> Bool {
        PhraseFix.isAnotherWord(old, new) { forms.contains($0) || systemKnows($0) } || old.split(separator: " ").contains { forms.isOwn(String($0)) }
    }
    var lines: [String] = [], steps: [Double] = [], ends: [Double] = []
    func ask(_ job: PhraseFix.Job) throws -> (String, Double) {
        let start = ContinuousClock.now
        let answer = try model.complete(job.prompt)
        return (answer, (ContinuousClock.now - start) / .milliseconds(1))
    }
    _ = try model.complete(PhraseFix.prompt(text: "привет", begun: ""))
    for row in try String(contentsOfFile: set, encoding: .utf8).split(separator: "\n") {
        guard let item = try JSONSerialization.jsonObject(with: Data(row.utf8)) as? [String: Any], let id = item["id"] as? String,
              let typed = item["typed"] as? String, let clean = item["clean"] as? String else { throw Failure(name: "row") }
        var line = "", settled = 0
        let words = typed.split(separator: " ")
        for (index, word) in words.enumerated() {
            line += word
            guard index < words.count - 1 else { break }
            line += " "
            guard let job = PhraseFix.job(line: line, settled: settled) else { continue }
            let (answer, ms) = try ask(job)
            steps.append(ms)
            if let step = PhraseFix.apply(answer, to: job, allowed: allowed, keeps: keeps) {
                // As the app writes it: through the edit, not the new line itself.
                if let found = PhraseFix.change(from: line, to: step.line) {
                    let tail = found.change.old + found.right + " "
                    guard line.hasSuffix(tail), line.dropLast(tail.count) + found.change.new + found.right + " " == step.line else { throw Failure(name: "edit of a step") }
                } else if step.line != line { throw Failure(name: "a step without an edit") }
                (line, settled) = step
            }
        }
        var enter = 0.0
        if let job = PhraseFix.job(line: line, settled: settled, final: true) {
            let (answer, ms) = try ask(job)
            (enter, line) = (ms, PhraseFix.apply(answer, to: job, allowed: allowed, keeps: keeps)?.line ?? line)
        }
        line += String(clean.reversed().prefix { PhraseEnd.signs.contains($0) }.reversed())
        ends.append(enter)
        lines.append(String(decoding: try JSONSerialization.data(withJSONObject: ["id": id, "out": line, "enter": enter]), as: UTF8.self))
    }
    try lines.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
    func report(_ name: String, _ values: [Double]) {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return }
        print("\(name): \(sorted.count), p50 \(Int(sorted[sorted.count / 2])) p95 \(Int(sorted[sorted.count * 95 / 100])) max \(Int(sorted.last!)) мс")
    }
    report("Шаг за набором", steps)
    report("Конец фразы", ends)
}

/// `WorkbenchChecks broken`, no model needed: a phrase model and a comma model of the right size and name that do not load. What does without them must take the work
/// (`ModelHealth`), and a file found damaged is removed.
@MainActor
func exerciseBroken() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("TypeTuneChecks-broken-\(UUID().uuidString)")
    let commas = root.appendingPathComponent("commas")
    try FileManager.default.createDirectory(at: commas, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = ModelStore(root: root), file = store.url(for: ModelCatalog.phrase)
    for (url, size) in [(file, UInt64(ModelCatalog.phrase.size)), (commas.appendingPathComponent("model.gguf"), 1024)] {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        // Sparse: it takes no room on the disk.
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: size)
        try handle.close()
    }
    let session = WorkbenchSession()
    defer { session.shutdown() }
    session.useStore(store, defaults: nil)
    session.findModels(in: root.appendingPathComponent("none"))
    func expect(_ value: Bool, _ name: String) throws { if !value { throw Failure(name: name) } }
    try expect(session.phraseModel == file && session.phraseWorks && session.commaWorks && !session.phraseFailed, "both are found and trusted")
    let answer = try? await session.phraseAnswer(PhraseFix.prompt(text: "привет", begun: ""))
    try expect(answer == nil && !session.phraseWorks && session.phraseFailed, "a phrase model that does not load is left alone, and the panel is told")
    let odds = await session.commaOdds(["думаю", "что"])
    try expect(odds == nil && !session.commaWorks, "so is the comma model")
    session.checkPhraseFile()
    while session.isImporting { try await Task.sleep(for: .milliseconds(50)) }
    try expect(!FileManager.default.fileExists(atPath: file.path) && session.phraseModel == nil && !session.phraseFailed, "a damaged file is removed, to be downloaded again")
    print("Модель, которая не загружается: 4")
}

do {
    if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "broken" {
        try await exerciseBroken()
        exit(0)
    }
    if CommandLine.arguments.count == 5, CommandLine.arguments[2] == "phrases" {
        try followPhrases(URL(fileURLWithPath: CommandLine.arguments[1]), set: CommandLine.arguments[3], out: CommandLine.arguments[4])
        exit(0)
    }
    guard (2...3).contains(CommandLine.arguments.count) else { throw Failure(name: "Нужен файл GGUF") }
    let file = URL(fileURLWithPath: CommandLine.arguments[1])
    if CommandLine.arguments.last == "enter" { try await exerciseEnter(file) } else { try await exercise(file) }
} catch {
    print("Ошибка проверки: \(error)")
    exit(1)
}
