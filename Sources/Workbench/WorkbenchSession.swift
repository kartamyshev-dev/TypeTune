import Combine
import Decisions
import Foundation
import Inference
import OSLog

/// T9.1: where a model's download is.
package enum ModelDownload: Equatable {
    case running(received: Int64, total: Int64)
    case verifying
    case failed(String)
}

@MainActor
package final class WorkbenchSession: ObservableObject {
    package static let characterLimit = 512
    @Published package var switcher: String?
    /// T4.2: the pause and its end (`PausePolicy`); `isPaused` follows it and is what the rest of the app observes.
    @Published package private(set) var pause = PausePolicy()
    @Published package private(set) var isPaused = false
    @Published package private(set) var model: URL?
    @Published package private(set) var localModels: [URL] = []
    /// Decision 59: the phrase model's file, nil while it is not installed.
    @Published package private(set) var phraseModel: URL?
    /// Decision 66: the folder of the comma model, put there by hand; nil: the phrase model sets the commas.
    package private(set) var commaModel: URL?
    /// A model that failed (`ModelHealth`): `phraseFailed` tells the panel.
    @Published package private(set) var phraseFailed = false
    private var phraseHealth = ModelHealth(), commaHealth = ModelHealth()
    /// Installed and not failed a moment ago.
    package var phraseWorks: Bool { phraseModel != nil && !phraseHealth.isDown() }
    package var commaWorks: Bool { commaModel != nil && !commaHealth.isDown() }
    /// T9.1: the folder of downloaded models (nil: none, as in the checks), downloads in progress or failed, a note.
    @Published package private(set) var store: ModelStore?
    @Published package private(set) var downloads: [String: ModelDownload] = [:]
    @Published package private(set) var modelNote: String?
    @Published package private(set) var isImporting = false
    package var downloader: ModelDownloader = URLSessionModelDownloader()
    private var defaults: UserDefaults?
    private var developmentDirectory: URL?
    private var installs: [String: Task<Void, Never>] = [:]
    @Published package private(set) var text = "ghbdtn"
    @Published package private(set) var source = "en"
    @Published package private(set) var answer: WorkbenchAnswer?
    @Published package private(set) var failure: String?
    @Published package private(set) var canUndo = false
    @Published private var request: Task<Void, Never>?
    private var debounce: Task<Void, Never>?

    private var edits = EditSession()
    private var justUndone = false
    private var revision = 0
    private let engine = WorkbenchModel()
    private let phrases = PhraseEngine()
    private let commaEngine = CommaEngine()

    private var pauseTimer: Task<Void, Never>?
    /// T2.3: every call that reaches the model, by kind and origin, counts only (no text), to count calls per word.
    private let calls = Logger(subsystem: "dev.typetune.workbench", category: "ModelCalls")

    package init() {
        // A pause outlives a restart; one that ended while TypeTune was off is cleared now.
        pause = PausePolicy(stored: UserDefaults.standard.object(forKey: PausePolicy.key))
        if !expirePause() { sync(at: Date()) }
    }
    package var isChecking: Bool { request != nil }
    package var canCheck: Bool {
        model != nil && !isPaused && !isChecking && text.count <= Self.characterLimit &&
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !text.contains(where: \.isNewline)
    }

    private var snapshot: EditSnapshot {
        EditSnapshot(field: "workbench", revision: revision, text: text,
                     selection: NSRange(location: text.utf16.count, length: 0),
                     source: source, paused: isPaused)
    }

    /// «Пауза»: for 15 minutes, an hour or until tomorrow. It ends by itself (`expirePause`).
    package func pause(_ choice: PausePolicy.Choice, now: Date = Date()) {
        invalidate()
        pause.pause(choice, at: now, calendar: .current, timeZone: .current)
        sync(at: now)
    }

    /// «Снять паузу».
    package func resume() {
        invalidate()
        pause.resume()
        sync(at: Date())
    }

    /// Clears a pause that has ended; called by the timer and by the field poll's tick. True when it did.
    @discardableResult
    package func expirePause(at now: Date = Date()) -> Bool {
        // Read first: a mutating call on a @Published property fires `objectWillChange` even when nothing changes, and the
        // field poll calls this on every tick (T2.3: that alone redrew the window and the menu every tick).
        guard pause.until != nil, !pause.isPaused(at: now) else { return false }
        _ = pause.expire(at: now)
        sync(at: now)
        return true
    }

    /// «Пауза до 17:45», «Пауза до завтра»; nil when not paused.
    package func pauseLine(at now: Date = Date()) -> String? {
        pause.menuLine(at: now, calendar: .current, timeZone: .current)
    }

    /// Stores the pause, mirrors it in `isPaused` and keeps the timer for its end.
    private func sync(at now: Date) {
        if let stored = pause.stored { UserDefaults.standard.set(stored, forKey: PausePolicy.key) }
        else { UserDefaults.standard.removeObject(forKey: PausePolicy.key) }
        let paused = pause.isPaused(at: now)
        if isPaused != paused { isPaused = paused }
        pauseTimer?.cancel()
        pauseTimer = nil
        guard paused else { return }
        // At most a minute at a time: the clock may be set, and a sleeping Mac wakes late.
        pauseTimer = Task { [weak self] in
            while !Task.isCancelled, let left = self?.pause.remaining(at: Date()) {
                try? await Task.sleep(for: .seconds(min(left, 60) + 0.05))
            }
            guard !Task.isCancelled else { return }
            self?.expirePause()
        }
    }

    package func selectModel(_ url: URL) {
        invalidate()
        model = url
    }

    /// T9.1: the store and where the owner's choice is kept. Without a store, `findModels` looks only in its folder, as
    /// before. `defaults` nil: the choice is neither read nor kept (a synthetic run must not read the owner's).
    package func useStore(_ store: ModelStore?, defaults: UserDefaults?) {
        self.store = store
        self.defaults = defaults
    }

    /// T9.1: the first start with an empty store copies one model from `development` into it, hash checked. Blocks for
    /// the copy and the hash (about a second for 0.8B); call it before `findModels`. Returns the model it copied.
    @discardableResult
    package func migrateModels(from development: URL) -> ModelSpec? {
        guard let store else { return nil }
        var stored: String?
        if let defaults, case .catalog(let id) = ModelChoice.remembered(in: defaults) { stored = id }
        do {
            return try ModelImport.migrate(into: store, development: development, specs: ModelCatalog.all, stored: stored,
                                           preferred: ModelCatalog.preferred)
        } catch {
            modelNote = "Не удалось перенести модель в хранилище: \(error.localizedDescription)"
            return nil
        }
    }

    package func findModels(in directory: URL) {
        developmentDirectory = directory
        guard let store else {
            localModels = ["0.8B", "2B"].map {
                directory.appendingPathComponent("Qwen3.5-\($0)-Base.i1-Q4_K_M.gguf")
            }.filter { FileManager.default.isReadableFile(atPath: $0.path) }
            if model == nil, let first = localModels.first { selectModel(first) }
            return
        }
        let phrase = store.resolve(ModelCatalog.phrase, development: directory)?.url
        if phraseModel != phrase { phraseModel = phrase }
        commaModel = [store.root, directory].map { $0.appendingPathComponent("commas", isDirectory: true) }
            .first { FileManager.default.isReadableFile(atPath: $0.appendingPathComponent("model.gguf").path) }
        if phrase == nil { phrases.unload() }
        let sources = ModelCatalog.all.compactMap { spec in store.resolve(spec, development: directory).map { (spec, $0.url) } }
        localModels = sources.map(\.1)
        guard model == nil else { return }
        let remembered = defaults.map { ModelChoice.remembered(in: $0) } ?? .none
        if case .file(let url) = remembered, url.pathExtension.lowercased() == "gguf",
           FileManager.default.isReadableFile(atPath: url.path) {
            selectModel(url)
            return
        }
        var stored: String?
        if case .catalog(let id) = remembered { stored = id }
        if let spec = ModelChoice.pick(stored: stored, available: sources.map(\.0), preferred: ModelCatalog.preferred),
           let url = sources.first(where: { $0.0 == spec })?.1 {
            selectModel(url)
        }
    }

    /// The owner's command to use this model: used now and remembered. `selectModel` stays for the checks and the driver.
    package func choose(_ url: URL) {
        selectModel(url)
        if let defaults { ModelChoice.remember(url, specs: ModelCatalog.all, known: localModels, in: defaults) }
    }

    package func url(of spec: ModelSpec) -> URL? { localModels.first { $0.lastPathComponent == spec.fileName } }

    /// T9.1: «Загрузить»: downloads the pinned file, checks its SHA-256 and only then gives it its name.
    package func download(_ spec: ModelSpec) {
        guard let store, installs[spec.id] == nil, !isImporting else { return }
        modelNote = nil
        downloads[spec.id] = .running(received: 0, total: spec.size)
        let downloader = self.downloader
        installs[spec.id] = Task { [weak self] in
            do {
                _ = try await ModelInstaller.install(spec, into: store, downloader: downloader) { state in
                    Task { @MainActor in self?.apply(state, of: spec) }
                }
                self?.endInstall(spec, failure: nil)
            } catch {
                self?.endInstall(spec, failure: Task.isCancelled || error is CancellationError ? nil : Self.message(for: error))
            }
        }
    }

    package func cancelDownload(_ spec: ModelSpec) { installs[spec.id]?.cancel() }

    private func apply(_ state: ModelInstaller.State, of spec: ModelSpec) {
        guard installs[spec.id] != nil else { return }
        switch state {
        case .downloading(let received, let total): downloads[spec.id] = .running(received: received, total: total)
        case .verifying: downloads[spec.id] = .verifying
        case .ready: break
        }
    }

    private func endInstall(_ spec: ModelSpec, failure: String?) {
        installs[spec.id] = nil
        downloads[spec.id] = failure.map { .failed($0) }
        if failure == nil { refreshModels() }
    }

    private static func message(for error: Error) -> String {
        if let failure = error as? ModelInstaller.Failure {
            switch failure {
            case .hashMismatch: return "Файл не совпал с контрольной суммой SHA-256 и удалён. Модель не установлена."
            case .cannotCreateFolder: return "Не удалось создать папку моделей."
            }
        }
        if let status = error as? URLSessionModelDownloader.BadStatus { return "Сервер ответил кодом \(status.code). Модель не установлена." }
        return "Загрузка прервана: \(error.localizedDescription). Начатое сохранено, повторная команда продолжит."
    }

    private func refreshModels() {
        findModels(in: developmentDirectory ?? URL(fileURLWithPath: "/nonexistent", isDirectory: true))
    }

    /// T9.1: «Установить из файла…»: a file that is one of the catalog's models by size and SHA-256 is copied into the
    /// store; any other file is refused with a message (a file of their own is chosen with «Другой файл…»).
    package func installFile(_ file: URL) {
        guard let store, !isImporting else { return }
        // Both write `<name>.part`.
        guard installs.isEmpty else { return modelNote = "Сначала дождитесь конца загрузки или отмените её." }
        isImporting = true
        modelNote = nil
        Task { [weak self] in
            let result: Result<ModelSpec?, Error> = await Task.detached {
                Result {
                    guard let spec = ModelImport.identify(file, in: ModelCatalog.all + [ModelCatalog.phrase]) else { return nil }
                    _ = try ModelImport.install(spec, from: file, into: store)
                    return spec
                }
            }.value
            guard let self else { return }
            isImporting = false
            switch result {
            case .success(let spec?): modelNote = "Модель \(spec.id) установлена в хранилище."; refreshModels()
            case .success(nil): modelNote = "Файл не совпал по размеру и SHA-256 ни с одной моделью каталога. Не установлен."
            case .failure(let error): modelNote = "Не удалось установить: \(error.localizedDescription)"
            }
        }
    }

    package func typed(_ value: String, automaticCorrections: Bool = false, automaticPunctuation: Bool = false) {
        guard !text.utf16.elementsEqual(value.utf16) else { return }
        // Deleting a suffix can expose an old boundary. It was not just typed.
        let appended = value.utf16.starts(with: text.utf16)
        let sameAfterUndo = justUndone && ((text + " ").utf16.elementsEqual(value.utf16) ||
                                           (value + " ").utf16.elementsEqual(text.utf16))
        edit(value, source: source)
        justUndone = sameAfterUndo
        guard canCheck, !sameAfterUndo else { return }
        let end = value.dropLast(value.last == " " ? 1 : 0).last
        let sentence = automaticPunctuation && appended && end.map { ".?!".contains($0) } == true
        guard sentence || value.last == " " else { return }
        debounce = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(sentence ? 550 : 150)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.debounce = nil
            if sentence { self?.checkPunctuation(automatic: true) }
            else { self?.check(automatic: automaticCorrections && appended) }
        }
    }

    package func edit(_ text: String, source: String) {
        invalidate()
        edits.invalidate()
        justUndone = false
        revision += 1
        self.text = text
        self.source = source
        canUndo = false
    }

    package func invalidate() {
        debounce?.cancel()
        debounce = nil
        request?.cancel()
        request = nil
        answer = nil
        failure = nil
        edits.dismiss()
    }

    package func shutdown() {
        invalidate()
        engine.shutdown()
        phrases.shutdown()
        commaEngine.shutdown()
    }

    /// Decision 59: the end of the corrected phrase for a prompt of `PhraseFix`, or nil while paused or without the model.
    package func phraseAnswer(_ prompt: String) async throws -> (text: String, ms: Double)? {
        try Task.checkCancellation()
        guard !isPaused, switcher == nil, let phraseModel else { return nil }
        calls.debug("model call=phrase-fix")
        let (text, ms): (String, Double)
        do { (text, ms) = try await phrases.complete(model: phraseModel, prompt: prompt) } catch {
            if Self.isFailure(error) { (phraseFailed, _) = (true, phraseHealth.failed()) }
            throw error
        }
        phraseHealth.answered()
        if phraseFailed { phraseFailed = false }
        try Task.checkCancellation()
        guard !isPaused, switcher == nil else { return nil }
        return (text, ms)
    }

    /// Decision 66: for every word, how likely a comma, a dash and a colon stand after it; nil while paused or without the model.
    package func commaOdds(_ words: [String]) async -> [OwnCommas.Mark: [Double]]? {
        guard !isPaused, switcher == nil, let commaModel else { return nil }
        calls.debug("model call=commas")
        do {
            let odds = try await commaEngine.odds(folder: commaModel, words: words)
            commaHealth.answered()
            return odds
        } catch {
            if Self.isFailure(error) { commaHealth.failed() }
            return nil
        }
    }

    /// The model itself failed: not a request called off, nor a line too long for it.
    private static func isFailure(_ error: Error) -> Bool {
        switch error as? InferenceError {
        case .load, .evaluation: true
        case .tokenization, nil: false
        }
    }

    /// «Проверить файл»: a file of the right size may still be damaged (`ModelStore.status` looks at the size alone). Its hash is read, and a damaged one is removed, so
    /// that it can be downloaded again.
    package func checkPhraseFile() {
        guard let store, !isImporting, store.status(ModelCatalog.phrase) == .ready else { return }
        isImporting = true
        modelNote = "Проверяется файл модели."
        Task { [weak self] in
            let whole = await Task.detached { store.verify(ModelCatalog.phrase) }.value
            guard let self else { return }
            isImporting = false
            modelNote = whole ? "Файл модели цел." : "Файл модели повреждён и удалён. Загрузите его заново."
            if !whole { try? FileManager.default.removeItem(at: store.url(for: ModelCatalog.phrase)) }
            (phraseHealth, phraseFailed) = (ModelHealth(), false)
            refreshModels()
        }
    }

    package func suggestion(_ options: LayoutOptions) async throws -> LayoutInput? {
        try await decision(options)?.selected
    }

    /// - origin: `boundary` (a held space or Enter, `BoundaryDecision`) or `tick` (the field poll's request).
    package func decision(_ options: LayoutOptions, origin: String = "tick") async throws -> LayoutDecision? {
        try Task.checkCancellation()
        guard !isPaused, switcher == nil, let model else { return nil }
        calls.debug("model call=decision origin=\(origin, privacy: .public) lines=\(options.lines.count, privacy: .public)")
        // T6.3: the layout in a hold has the model first; the field poll's request is a suggestion (the last rank).
        let (prediction, _) = try await engine.analyze(model: model, options: options,
                                                       kind: origin == "boundary" ? .layout : .continuation)
        try Task.checkCancellation()
        guard !isPaused, switcher == nil, model == self.model else { return nil }
        return prediction
    }

    /// G9: scores without and with the comma for each gap, the first ones only past `until`. A word boundary's
    /// decision cancels it.
    /// `enter`: at a held Enter (the hold waits for the answer, so it has the layout's rank); otherwise after a space.
    package func commaScores(_ pairs: [[String]], until: ContinuousClock.Instant? = nil,
                             enter: Bool = false) async throws -> [[Double]]? {
        try Task.checkCancellation()
        guard !isPaused, switcher == nil, let model, !pairs.isEmpty else { return nil }
        calls.debug("model call=comma pairs=\(pairs.count, privacy: .public)")
        let (scores, _) = try await engine.commaScores(model: model, pairs: pairs, until: until, kind: enter ? .layout : .comma)
        try Task.checkCancellation()
        guard !isPaused, switcher == nil, model == self.model else { return nil }
        return scores
    }

    /// T3.1 (unfinished prefix, `closed: false`) and T3.2 (whole lines): the scores of `lines`, or nil while paused. A word
    /// boundary's decision cancels the early one first (the model queue is serial, the boundary's hold has priority).
    package func lineScores(_ lines: [String], closed: Bool) async throws -> [Double]? {
        try Task.checkCancellation()
        guard !isPaused, switcher == nil, let model, !lines.isEmpty else { return nil }
        let (scores, _) = try await engine.lineScores(model: model, lines: lines, closed: closed, kind: closed ? .layout : .early)
        try Task.checkCancellation()
        guard !isPaused, switcher == nil, model == self.model else { return nil }
        return scores
    }

    /// T6.2: scores of a word and its spelling candidates (the first line is the original). A word boundary's decision
    /// cancels it; the model queue then frees at the next check.
    /// - enter: a message waits for it (build 35): the rank of a held space, not that of a check behind the typing.
    package func typoScores(_ lines: [String], question: Bool = false, enter: Bool = false) async throws -> [Double]? {
        try Task.checkCancellation()
        guard !isPaused, switcher == nil, let model, lines.count > 1 else { return nil }
        let (scores, _) = try await engine.typoScores(model: model, lines: lines, kind: enter ? .layout : question ? .question : .typo)
        try Task.checkCancellation()
        guard !isPaused, switcher == nil, model == self.model else { return nil }
        return scores
    }

    /// T6.3 (`modelQueue.v1`): the model's requests by rank, or in the order of arrival.
    package func setModelQueue(_ on: Bool) { engine.setRanked(on) }

    /// Loads the model and decodes one token, so that the first word boundary is decided in time.
    package func warmUp() async throws -> Double? {
        guard !isPaused, switcher == nil, let model else { return nil }
        return try await engine.warmUp(model: model)
    }

    package func punctuation(_ input: SignEdits, automatic: Bool = false) async throws -> SignEdits.Change? {
        try Task.checkCancellation()
        guard !isPaused, switcher == nil, let model, input.candidates.count > 1 else { return nil }
        calls.debug("model call=punctuation")
        let (change, _) = try await engine.punctuation(model: model, input: input, automatic: automatic)
        try Task.checkCancellation()
        guard !isPaused, switcher == nil, model == self.model else { return nil }
        return change
    }

    package func check() { check(automatic: false) }

    private func check(automatic: Bool) {
        guard canCheck, let model else { return }
        invalidate()
        guard let layout = LayoutSource(rawValue: source),
              let input = try? LayoutInput(text: text, source: layout)
        else {
            failure = "Используйте одну строку и последнее слово до 64 символов."
            return
        }
        guard input.isEditableWord else {
            answer = WorkbenchAnswer(text: text, message: "Технический фрагмент оставлен без изменений.",
                                     source: source, milliseconds: 0)
            return
        }
        let before = snapshot
        let physicalWord = input.alternate
        let options = LayoutOptions(last: input, freshFrom: 0).includingSpelling()
        request = Task { [weak self, engine] in
            guard !Task.isCancelled else { return }
            do {
                let (result, elapsed) = try await engine.analyze(model: model, options: options, kind: .layout)
                guard !Task.isCancelled, let self, self.snapshot == before else { return }
                self.request = nil
                var message: String
                var output = before.text
                var target = before.source
                switch result.choice {
                case .replace:
                    guard let input = result.selected else { return }
                    let proposal = EditProposal(kind: input.kind, original: input.typed, replacement: input.alternate,
                                                targetSource: input.changesSource ? layout.other.rawValue : nil)
                    if let proposed = input.replacingWord(in: before.text),
                       let id = edits.begin(before, range: input.range, kind: input.kind,
                                            physical: input.kind == .combined ? physicalWord : input.alternate),
                       edits.offer(proposal, for: id, current: before) {
                        output = proposed
                        target = proposal.targetSource ?? before.source
                        switch input.kind {
                        case .typo: message = "В последнем слове возможна опечатка."
                        case .combined: message = "Можно исправить раскладку и опечатку за один раз."
                        default: message = input.isPhrase ? "Можно исправить оба слова. Раскладка останется прежней." :
                                                            "Возможно, нужна другая раскладка."
                        }
                    } else {
                        message = "Предложение пропущено. Исходный текст сохранён."
                    }
                case .keep:
                    message = "Модель предпочла исходный вариант. Исправление не требуется."
                case .review:
                    message = "Нет явного предпочтения. Оставляем исходный текст."
                }
                answer = WorkbenchAnswer(text: output, message: message, source: target, milliseconds: elapsed)
                if automatic, switcher == nil, result.selected?.isPhrase == false { accept() }
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.request = nil
                self.failure = (error as? LocalizedError)?.errorDescription ?? "Не удалось выполнить проверку."
            }
        }
    }

    package func checkPunctuation() { checkPunctuation(automatic: false) }

    private func checkPunctuation(automatic: Bool) {
        guard canCheck, let model else { return }
        invalidate()
        let before = snapshot
        let separator = before.text.last == " " ? " " : ""
        let input = SignEdits(text: String(before.text.dropLast(separator.count)),
                              trigger: automatic ? .sentence : .command)
        guard input.candidates.count > 1 else {
            guard !automatic else { return }
            answer = WorkbenchAnswer(text: text,
                message: "Подходит фраза из 2–6 слов без чисел и ссылок. Ставьте между словами один пробел.",
                source: source, milliseconds: 0)
            return
        }
        request = Task { [weak self, engine] in
            guard !Task.isCancelled else { return }
            do {
                let (change, elapsed) = try await engine.punctuation(model: model, input: input, automatic: automatic)
                guard !Task.isCancelled, let self, self.snapshot == before else { return }
                self.request = nil
                var output = before.text
                var message = "Модель не предложила дополнительных знаков."
                if let change {
                    let range = NSRange(location: 0, length: input.text.utf16.count)
                    let proposal = EditProposal(kind: .punctuation, original: change.before, replacement: change.after)
                    if let id = edits.begin(before, range: range, kind: .punctuation),
                       edits.offer(proposal, for: id, current: before) {
                        message = "Проверьте знаки препинания. Все вставки можно отменить одним действием."
                        output = change.after + separator
                    } else {
                        message = "Предложение пропущено. Исходный текст сохранён."
                    }
                }
                if automatic && (switcher != nil || output == before.text) { return }
                answer = WorkbenchAnswer(text: output, message: message, source: before.source, milliseconds: elapsed)
                if automatic { accept() }
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.request = nil
                self.failure = (error as? LocalizedError)?.errorDescription ?? "Не удалось выполнить проверку."
            }
        }
    }

    private func display(_ state: EditSnapshot, undoable: Bool) {
        invalidate()
        text = state.text
        source = state.source
        revision = state.revision
        canUndo = undoable
        justUndone = !undoable
    }

    package func accept() {
        guard !isPaused, let answer, text != answer.text,
              let next = edits.accept(snapshot) else { return }
        display(next, undoable: true)
    }

    package func undo() {
        guard !isPaused, canUndo, let original = edits.undo(snapshot) else { return }
        display(original, undoable: false)
    }
}
