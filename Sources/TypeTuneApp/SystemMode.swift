import AppKit
import ApplicationServices
import Carbon
import Combine
import Decisions
import OSLog
import os
import Workbench

@MainActor
final class SystemMode: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var trusted = AXIsProcessTrusted()
    @Published private(set) var automaticCorrections = true
    /// T8.1-T8.4 (`inlineContinuations.v1`, on by default): continuations in the line, keys in the tap (the only path since T9.2).
    let continuation: ContinuationController
    @Published private(set) var inlineContinuations = true
    @Published private(set) var continuationSettings = CompletionUserSettings()
    /// `offerFromKey.v1`, on by default: the key itself asks for a continuation (`OfferFromKey`).
    @Published private(set) var offerFromKey = true
    private let session: WorkbenchSession
    private var timer: Timer?
    private let timing = Logger(subsystem: "dev.typetune.workbench", category: "SuggestionTiming")
    private lazy var tracker = AccessibilityContextTracker(
        delay: FieldCadence.notificationMilliseconds,
        onChange: {}
    ) { [weak self] in
        self?.tick(notified: true)
    }
    private var subscriptions = Set<AnyCancellable>()
    private var last: FieldPosition?
    /// Fix 29: the field read last when a read failed (`clear(reason: .access)`) with the tap's in-time resets at its last
    /// successful read (`readResets`). Another field on a later read is a field change for the keys, if the tap itself has
    /// not reset since (a click, a shortcut, Enter, Tab, an activation end the history in time: review T1.2 №8).
    private var lostField: (field: FieldPosition, resets: UInt32?)?
    private var readResets: UInt32?
    private var observedKeys: UInt32?
    private let preference = "systemSuggestions.v1"
    private var keys: KeyTap?
    private var keysRetry = ShortcutRegistration()
    private var boundaryTask: Task<Void, Never>?
    /// The last edit by keys, for the undo panel and a rejection at the same place.
    private var keyEdit: (position: FieldPosition?, offset: Int?, original: String, corrected: String,
                          began: ContinuousClock.Instant)?
    /// Last verdict sent to the tap about the focused field; nil after a workspace change.
    private var holdSent: Bool?
    /// And why it was no (a code of `WhyLog`).
    private var holdWhy = ""
    private var keyRejection: (position: FieldPosition, edit: RejectedEdit, until: ContinuousClock.Instant)?
    private var undoExpiry: Task<Void, Never>?
    /// G9: commas while typing, «Запятые при наборе» (`keyCommas.v1`, on by default since T1.3). The old path's automatic
    /// punctuation is off then.
    @Published private(set) var keyCommas: Bool
    /// Decision 69: a dash and a colon inside a phrase, «Тире и двоеточие» (`keyMarks.v1`, on): the comma model's too, so only with the commas on.
    @Published private(set) var keyMarks: Bool
    /// T3.1: the early layout switch on the 3rd to 5th letter, «Раннее переключение раскладки» (`earlySwitch.v1`, on).
    @Published private(set) var keyEarly: Bool
    private var earlyTask: Task<Void, Never>?
    /// T3.2: the short first word decided with the second, «Короткое слово по следующему» (`pairWord.v1`, on). Its own
    /// switch (decision 52), apart from the early switch.
    @Published private(set) var keyPair: Bool
    /// The key «Раскладка» (`layoutFixes.v1`, on by default): the layout of a word is corrected by itself, at the space, early and at
    /// Enter. Off, the other fixes go on alone; double Shift is the owner's own command and works either way.
    @Published private(set) var layoutFixes: Bool
    /// T5.1 (`typingHistory.v1`, on by default): the switch only stops writing; «Очистить историю» erases.
    @Published private(set) var typingHistory: Bool
    /// T5.2 (`personalDictionary.v1`, on by default): words kept as typed, learned from undone edits and from history.
    @Published private(set) var personalDictionary: Bool
    private let history = HistoryRecorder()
    /// The personal dictionary behind its switch: the macOS dictionary, or a file under `TYPETUNE_SANDBOX`. The typo
    /// path (stage 6) takes `isPersonalWord`.
    private let dictionary: PersonalDictionary
    private let tracking: TrackingDictionary?
    private let lessons: UndoLessons?
    private var learner: WordLearner?
    /// Words refused at a history scan, not asked again until restart.
    private var rejectedWords = Set<String>()
    private var learning: Task<Void, Never>?
    private var commasSent: Bool?
    private var signsSent: Bool?
    private var commaTask: Task<Void, Never>?
    private var ledger = CommaLedger()
    /// Build 34: the last decisions for the window «Почему не исправлено». Not published: the window reads it while it is open.
    private(set) var why = WhyLog()
    /// What the edit just handed over at a sign holds besides the layout (`KeyTap.onDecided`).
    private var signNews: [WhyLog.Kind] = []
    /// The line as the edit at a sign leaves it, for `phraseLine` once it is written.
    private var signLine: (line: String, settled: Int)?
    /// Decision 62: on only until the day the owner agreed to.
    private(set) var recorder = TypingRecorder()
    private var recording: Task<Void, Never>?
    private let whyLog = Logger(subsystem: "dev.typetune.input", category: "Why")
    /// T6.2 (decision 52): «Исправлять опечатки» (`typoFixes.v1`, on by default, no shadow mode). The tap gets it with the
    /// commas; the fix is decided in the background after a delivered space and written like a comma.
    @Published private(set) var typoFixes: Bool
    private var typosSent: Bool?
    /// T6.3: a typo job of every space stays alive until it is done (`modelQueue.v1`); off, the next space cancels the one before.
    private var typoTasks: [Int: Task<Void, Never>] = [:]
    private var typoJobs = 0
    private var typoLedger = CommaLedger()
    /// Capitals, signs and «?» made in this line: not made again over the owner's own correction.
    private var madeTails = MadeTails()
    private var typoRefusals = TypoRefusals()
    /// Build 35: Russian words in all their forms, beside the system's dictionary. Nil without the file: the old behaviour.
    private static let wordForms = Bundle.main.url(forResource: "ru", withExtension: "bin").flatMap(WordForms.init(contentsOf:))
    private let typoSpeller = TypoSpeller(forms: SystemMode.wordForms)

    /// A word of the system's dictionary or of the app's own.
    private static func knows(_ word: String) -> Bool {
        wordForms?.contains(word) == true || SystemPersonalDictionary.systemKnows(word)
    }
    /// The frontmost app of the last typo job, for the tap's gate at the write (read on the tap thread).
    private let typoBundle = OSAllocatedUnfairLock<String?>(initialState: nil)
    /// T7.2 «Заглавная после точки» (`capitals.v1`), T7.3 «Типографика» (`typography.v1`): on by default, each with its own switch. They ride on the typo boundary of the
    /// tap (`onTypo`) and are written as a place in the typed text like a typo fix; the tap's typo gate is open while any
    /// of the three is on.
    @Published private(set) var capitals: Bool
    @Published private(set) var typography: Bool
    /// Decision 54 (review №6): the typography rules (quotes, dash, ellipsis) in terminals and code editors
    /// (`typographyInCode.v1`, on by default: «везде»). Off, they work everywhere else.
    @Published private(set) var typographyInCode: Bool
    private var tailTask: Task<Void, Never>?
    private var typoOutcome = TypoOutcome()
    private var secretSent = false
    private var assumedSent = false
    /// The app in front at the last full look of the poll (`PollCadence.lightLook`).
    private var lastFront: pid_t?
    private var blindPause: Task<Void, Never>?
    private var blindRetry = BlindRetry()
    /// The typed text and the tap's state at each of the last boundaries (review №9: a look takes up one only if nothing of ours
    /// was written since).
    private var recentBoundaries: [(typed: String, stamp: TapStamp)] = []
    private var typoWrites = 0
    /// Jobs that handed an edit to the tap (review №15): the look waits for the tap's answer only for those.
    private var typoHanded = 0
    /// T6.3 «Очередь модели» (`modelQueue.v1`, on): the model's requests by rank (layout in a hold, early switch, commas, typos,
    /// «?», continuations); a request that gave way is run again, not lost. Off: the old order, in which a boundary cancels the
    /// typo, «?» and comma jobs in flight.
    @Published private(set) var modelQueue: Bool
    /// T6.3 «Одна правка на слова» (`editMerge.v1`, on): a capital or typography at the space of a layout edit, and a tail fix at
    /// the space of a typo fix, are written in that one edit, with one undo.
    @Published private(set) var editMerge: Bool
    private var tailOn: Bool { typoFixes || capitals || typography || keyCommas && session.phraseModel != nil }
    /// Decision 59: the phrase follows the typing (`PhraseFix`) in place of the word rules for typos, commas, capitals and end marks.
    private var phraseTask: Task<Void, Never>?
    private var lateSign: Task<Void, Never>?
    private var phraseNext: KeyTap.CommaBoundary?
    private var phraseLine = PhraseLine()
    /// The line (`TapStamp.resets`) of which it was told that its first words are not the step's.
    private var openingTold: Int?
    private var ownCommas = OwnCommas()
    /// Of the edit at a sign, for `ownCommas` once it is written.
    private var signCommas: OwnCommas?
    /// A word in the personal dictionary is never fixed. The system's learned words by default; under
    /// `TYPETUNE_SANDBOX` none, so a check never reads the owner's dictionary. The coordinator connects the personal
    /// dictionary here.
    var isKnownWord: (String) -> Bool = SystemMode.defaultKnownWord
    nonisolated private static let defaultKnownWord: (String) -> Bool = { word in
        if ProcessInfo.processInfo.environment["TYPETUNE_SANDBOX"] != nil { return false }
        return MainActor.assumeIsolated { NSSpellChecker.shared.hasLearnedWord(word) }
    }
    /// Where the keys went at the last look (decision 47): where the text cannot be read, another window or element of
    /// the same app ends the typed history (`noteFocus`).
    private var focus = FocusWatch<AXUIElement>()
    /// Decision 61: where the keys went when an app was left, for its line (`KeyTap.lineBack`). In Herdr all panes are one window and element: the pane too.
    /// - panel: the app stayed in front, a panel over it had the keys.
    private var leftTargets = LeftPlaces<LeftTarget>()
    private struct LeftTarget {
        let target: FocusTarget<AXUIElement>, phrase: PhraseLine, signs: OwnCommas, panel: Bool, at = ContinuousClock.now
        var pane: String?
    }
    private var lineBack: Task<Void, Never>?
    /// The field of an agent is looked at for the beginning of the line typed now.
    private var openingTask: Task<Void, Never>?
    private var openingRun = -1
    /// At a sign no new gap is scored after this, so the reply comes within `BoundaryDecision.returnLimit`.
    private static let enterCommaBudget: Duration = .milliseconds(250)
    /// Build 35, only with an unknown word at the end of the phrase: the check of the words ends at the first, whatever the model does, and
    /// the layout and the commas go on without it; no comma is scored after the second.
    private static let enterTypoBudget: Duration = .milliseconds(300)
    private static let enterCommaAfterTypoBudget: Duration = .milliseconds(430)
    /// Decision 61: the last words of a phrase take 0.1–0.3 s; what is late goes as typed.
    private static let signPhraseBudget: Duration = .milliseconds(430)
    /// A sign ends the phrase wherever a phrase is corrected at all.
    private var signsOn: Bool { phraseAllowed.any && session.phraseModel != nil }
    /// Kept of `BoundaryDecision.returnLimit` for `stillEnds` after the last owner read at Enter (review r3 №1).
    private static let enterCheckReserve: Duration = .milliseconds(30)
    /// T2.1: the owner of the focused element at the last look (`lookOwner`), and its reads in the log.
    private var owner = ForeignWatch()
    /// T4.1: the frontmost app's bundle id as the last owner look saw it; the excluded apps are checked against it.
    private var ownerBundle: String?
    /// What the last owner look read (`.unknown` when it could not).
    private var lastVerdict: ForeignFocus.Verdict = .unknown
    private var ownerLog = OwnerReadLog()
    /// T2.2 «Готовность»: the card in the window and the line in the menu (`refreshReadiness`).
    @Published private(set) var readiness = Readiness(
        permissions: Readiness.Permissions(accessibility: false, inputMonitoring: false, postEvents: false),
        tap: .off, model: .missing)
    /// Whether the tap hears the keys the system counts, fed once a second from `tick` (`hear`).
    private var hearing = TapHearing()
    private var heardAt: ContinuousClock.Instant?
    /// The rights as last read (`refreshReadiness`).
    private var rights: (value: Readiness.Permissions, at: ContinuousClock.Instant)?
    /// `updateKeys` wants the tap now.
    private var keysWanted = false
    /// The model's warm-ups (`warmUp`): in flight, and the model whose last one succeeded or threw.
    private var warming = 0
    private var warmed: URL?
    private var warmFailed: URL?
    /// T2.4: Low Power Mode or a hot Mac pause continuations (and typo corrections, once they exist); the layout and
    /// commas keep working. Read again on `PowerPolicy.notifications`.
    @Published private(set) var power = SystemMode.readPower()
    /// T4.1 «Не исправлять в ‹приложении›»: the excluded apps (`defaults`, `AppExclusions.key`), the app the owner typed
    /// in last other than TypeTune, and the list as the window shows it.
    private var exclusions: AppExclusions
    private var lastExternal = LastExternalApp()
    @Published private(set) var lastApp: LastExternalApp.App?
    /// Secure Input for the panel, as it was when the panel opened: it takes the keyboard, and a password field under it switches Secure Input off meanwhile.
    private var secureUnderPanel = false
    func panelShown(_ shown: Bool) { secureUnderPanel = shown && IsSecureEventInputEnabled() }
    var secureInput: Bool { secureUnderPanel || IsSecureEventInputEnabled() }
    @Published private(set) var excludedApps: [(bundle: String, name: String)] = []
    /// T2.3: how often `tick` runs (`PollCadence`) and the period the timer was last armed with.
    private var cadence = PollCadence()
    private var timerMode: PollCadence.Mode?
    /// T2.3: the key pipeline's verdict for the word at the last space, so that the poll does not ask again.
    private var boundaryVerdict = BoundaryVerdict()

    init(session: WorkbenchSession) {
        self.session = session
        continuation = ContinuationController(session: session)
        inlineContinuations = continuation.enabled
        continuationSettings = continuation.settings
        offerFromKey = continuation.fromKey
        enabled = UserDefaults.standard.bool(forKey: preference)
        automaticCorrections = UserDefaults.standard.object(forKey: "automaticWords.v1") as? Bool ?? true
        keyCommas = UserDefaults.standard.object(forKey: "keyCommas.v1") as? Bool ?? true
        keyMarks = UserDefaults.standard.object(forKey: "keyMarks.v1") as? Bool ?? true
        keyEarly = UserDefaults.standard.object(forKey: "earlySwitch.v1") as? Bool ?? true
        keyPair = UserDefaults.standard.object(forKey: "pairWord.v1") as? Bool ?? true
        layoutFixes = UserDefaults.standard.object(forKey: "layoutFixes.v1") as? Bool ?? true
        exclusions = AppExclusions(stored: UserDefaults.standard.stringArray(forKey: AppExclusions.key))
        excludedApps = exclusions.stored.map { ($0, Self.appName($0)) }
        typingHistory = UserDefaults.standard.object(forKey: HistoryGate.key) as? Bool ?? true
        personalDictionary = UserDefaults.standard.object(forKey: Self.dictionaryKey) as? Bool ?? true
        let base: PersonalDictionary = switch PersonalStorage.dictionary(environment: ProcessInfo.processInfo.environment) {
        case .system: SystemPersonalDictionary()
        case .sandbox(let file): FilePersonalDictionary(url: file, onFailure: Self.dictionaryFailure)
        case .owner, .none: EmptyPersonalDictionary()
        }
        let environment = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser
        let list = PersonalStorage.learnedList(environment: environment, home: home)
        let typedList = PersonalStorage.typedList(environment: environment, home: home)
        let tracked = list.flatMap { learned in
            typedList.map { typed in
                TrackingDictionary(base, learned: FilePersonalDictionary(url: learned, onFailure: Self.dictionaryFailure),
                                   typed: FilePersonalDictionary(url: typed, exact: true, onFailure: Self.dictionaryFailure))
            }
        }
        tracking = tracked
        lessons = PersonalStorage.undoneList(environment: environment, home: home).map {
            UndoLessons(undone: FilePersonalDictionary(url: $0, exact: true, onFailure: Self.dictionaryFailure))
        }
        dictionary = GatedDictionary(tracked ?? base) { UserDefaults.standard.object(forKey: SystemMode.dictionaryKey) as? Bool ?? true }
        typoFixes = UserDefaults.standard.object(forKey: "typoFixes.v1") as? Bool ?? true
        capitals = UserDefaults.standard.object(forKey: "capitals.v1") as? Bool ?? true
        typography = UserDefaults.standard.object(forKey: "typography.v1") as? Bool ?? true
        // Build 32: the model queue (T6.3, by parts, `q32`) is on by default; the menu item and `modelQueue.v1` switch it off.
        let queueOn = UserDefaults.standard.object(forKey: "modelQueue.v1") as? Bool ?? true
        modelQueue = queueOn
        editMerge = UserDefaults.standard.object(forKey: "editMerge.v1") as? Bool ?? true
        session.setModelQueue(queueOn)
        typographyInCode = UserDefaults.standard.object(forKey: "typographyInCode.v1") as? Bool ?? true
        continuation.policy = livePolicy
        continuation.typedNow = { [weak self] in self?.keys?.typedNow }
        continuation.correcting = { [weak self] in self?.phraseTask != nil }
        continuation.onOutcome = { [weak self] in self?.note(.continuation, $0) }
        continuation.onEnd = { [weak self] code, ms in self?.recorder?.add(.note("continuation " + code, ms: ms)) }
        // The tap's keys are the continuation's: no tap, no continuation.
        continuation.power = { [weak self] in self.map { $0.keys != nil && $0.power.allows(.continuations) } ?? false }
        continuation.historySource = { [weak self] done in
            guard let self, self.typingHistory else { return done([]) }
            self.history.recentTexts(limit: 400, done)
        }
    }

    func setInlineContinuations(_ value: Bool) {
        continuation.setEnabled(value)
        inlineContinuations = value
        resetObservation()
    }

    func setOfferFromKey(_ value: Bool) {
        continuation.setFromKey(value)
        (offerFromKey, continuationSettings) = (value, continuation.settings)
        keys?.setTellsTyped(value)
    }

    /// Decision 68. Switched on without the right: macOS is asked, and its settings are opened.
    func setScreenTalk(_ value: Bool) {
        UserDefaults.standard.set(value, forKey: ScreenTalk.enabledKey)
        if !value { continuation.forgetScreen() }
        objectWillChange.send()
        guard value, !ScreenTalk.allowed else { return }
        ScreenTalk.ask()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") { NSWorkspace.shared.open(url) }
    }

    func setContinuationLength(_ value: CompletionLength) {
        continuation.setLength(value)
        continuationSettings = continuation.settings
    }

    func setContinuationDelay(_ value: Int) {
        continuation.setDelay(value)
        continuationSettings = continuation.settings
    }

    func setContinuationWithinWords(_ value: Bool) {
        continuation.setWithinWords(value)
        continuationSettings = continuation.settings
    }

    func setModelQueue(_ value: Bool) {
        modelQueue = value
        UserDefaults.standard.set(value, forKey: "modelQueue.v1")
        session.setModelQueue(value)
        keys?.setLateFixes(value)
    }

    func setEditMerge(_ value: Bool) {
        editMerge = value
        UserDefaults.standard.set(value, forKey: "editMerge.v1")
    }

    private func cancelTypos() {
        typoTasks.values.forEach { $0.cancel() }
        typoTasks = [:]
    }

    func setCapitals(_ value: Bool) {
        capitals = value
        UserDefaults.standard.set(value, forKey: "capitals.v1")
        if !value { tailTask?.cancel() }
        tailSwitched(off: !value)
    }

    func setTypographyInCode(_ value: Bool) {
        typographyInCode = value
        UserDefaults.standard.set(value, forKey: "typographyInCode.v1")
    }

    /// The typography rules at this moment: their switch, and where the app is a terminal or a code editor, the switch for those.
    private func typographyOn(bundle: String?) -> Bool {
        guard typography else { return false }
        return typographyInCode || !(HostFieldPolicy.isCodeHost(bundle ?? "") || HostFieldPolicy.isTerminal(bundle ?? ""))
    }

    func setTypography(_ value: Bool) {
        typography = value
        UserDefaults.standard.set(value, forKey: "typography.v1")
        if !value { tailTask?.cancel() }
        tailSwitched(off: !value)
    }

    /// A switch of the tail fixes: an edit decided before it is not written after it (the tap drops a waiting fix when its
    /// gate is closed; the gate opens again at once if another one is on).
    private func tailSwitched(off: Bool) {
        if off, let keys {
            keys.setTypos(false)
        }
        sendCommas()
    }

    func setTypoFixes(_ value: Bool) {
        typoFixes = value
        UserDefaults.standard.set(value, forKey: "typoFixes.v1")
        // A fix decided before the switch is not written after it.
        if !value { cancelTypos(); blindPause?.cancel() }
        tailSwitched(off: !value)
    }

    func setKeyEarly(_ value: Bool) {
        keyEarly = value
        UserDefaults.standard.set(value, forKey: "earlySwitch.v1")
        // A decision made before the switch is not written after it.
        if !value { earlyTask?.cancel() }
        keys?.setEarly(value && layoutFixes)
    }

    func setLayoutFixes(_ value: Bool) {
        layoutFixes = value
        UserDefaults.standard.set(value, forKey: "layoutFixes.v1")
        // A decision made before the switch is not written after it.
        if !value { boundaryTask?.cancel(); earlyTask?.cancel() }
        keys?.setEarly(keyEarly && value)
    }

    /// «Раскладка» is off and the word is one of the other layout: it stays as typed in every way (`OtherLayout`).
    private func leftInOtherLayout(_ word: String) -> Bool {
        !layoutFixes && OtherLayout.reads(word, translation: { BoundaryDecision.convert($0)?.text }, knows: Self.knows)
    }

    /// The same for the end of the line: no comma or «?» is decided by such words.
    private func endsInOtherLayout(_ text: String) -> Bool {
        !layoutFixes && OtherLayout.ends(FieldEdit.currentLine(in: text), reads: leftInOtherLayout)
    }

    /// A word the capitals and typography leave alone.
    private func keepsInTail(_ word: String) -> Bool {
        TypoFix.keepsAsTyped(word, in: dictionary, enabled: personalDictionary) || leftInOtherLayout(word)
    }

    /// The big key of the window: TypeTune works or does not. The corrections as a whole have no switch of their own there.
    var works: Bool { enabled && automaticCorrections }

    func setWorks(_ value: Bool) {
        // Switched on by hand is the end of a pause too: `setEnabled` refuses during one.
        if value && session.isPaused { session.resume() }
        if value && !automaticCorrections { setAutomaticCorrections(true) }
        setEnabled(value)
    }

    func setKeyPair(_ value: Bool) {
        keyPair = value
        UserDefaults.standard.set(value, forKey: "pairWord.v1")
    }

    // MARK: Excluded apps (T4.1)

    /// «Не исправлять в ‹приложении›»: the app the owner typed in last.
    var exclusionTitle: String? { lastApp.map { AppExclusions.menuTitle(app: $0.name) } }
    var canExcludeLast: Bool { lastApp.map { !exclusions.contains($0.bundle) } ?? false }

    func excludeLastApp() {
        guard let app = lastExternal.app, exclusions.exclude(app.bundle) else { return }
        exclusionsChanged()
    }

    /// «Вернуть».
    func restoreApp(_ bundle: String) {
        guard exclusions.restore(bundle) else { return }
        exclusionsChanged()
    }

    private func exclusionsChanged() {
        UserDefaults.standard.set(exclusions.stored, forKey: AppExclusions.key)
        excludedApps = exclusions.stored.map { ($0, Self.appName($0)) }
        // What was decided or held for the app in front is dropped; the typed word is unknown from here.
        boundaryTask?.cancel()
        commaTask?.cancel()
        earlyTask?.cancel()
        resetObservation()
        holdSent = nil
        keys?.fieldChanged(by: "excluded")
        timing.debug("exclusions changed count=\(self.exclusions.stored.count, privacy: .public)")
        tick(notified: false)
        wakePoll()
    }

    private func appActivated(_ app: NSRunningApplication?) {
        recoverPoll()
        leftTargets.expire(at: .now)
        timing.debug("front app=\(app?.bundleIdentifier ?? "?", privacy: .public) before=\(self.focus.last?.pid == app?.processIdentifier ? "same" : "other", privacy: .public)")
        if let left = focus.last, left.pid != app?.processIdentifier { leave(left, panel: false) }
        if let app, let bundle = app.bundleIdentifier { comeBack(pid: app.processIdentifier, bundle: bundle) }
        guard app?.activationPolicy == .regular else { return }
        lastExternal.activated(bundle: app?.bundleIdentifier, name: app?.localizedName, pid: app?.processIdentifier ?? 0,
                               own: getpid())
        if lastApp != lastExternal.app { lastApp = lastExternal.app }
    }

    /// The keys go to another app now, or to a panel.
    private func leave(_ target: FocusTarget<AXUIElement>, panel: Bool) {
        // The line typed there is over; the pane is not asked for behind a look at it.
        openingTask?.cancel()
        let left = LeftTarget(target: target, phrase: phraseLine, signs: ownCommas, panel: panel)
        leftTargets.leave(target.pid, left, at: .now)
        guard NSRunningApplication(processIdentifier: target.pid)?.bundleIdentifier == HerdrScreen.bundle else { return }
        Task { [weak self] in
            let pane = await HerdrScreen.pane()
            if self?.leftTargets[target.pid]?.at == left.at { self?.leftTargets[target.pid]?.pane = pane }
        }
    }

    /// The app has the keys again: its line is given back if it is seen as it was left. Every way out of here ends that line and leaves its code, but for another app in front meanwhile:
    /// the line is looked for again when that one is gone.
    private func comeBack(pid: Int32, bundle: String) {
        let back = leftTargets.comeBack(pid), reported = ContinuousClock.now
        if case .looking = back { return }
        lineBack?.cancel()
        lineBack = Task { [weak self] in
            // Which line it is, before anything is waited for: another one may be left there meanwhile.
            let line = await self?.keys?.keptLine(app: bundle, reported: reported)
            guard let self, !Task.isCancelled else { return }
            guard let line else {
                self.leftTargets.ended(pid)
                self.keys?.dropLine(app: bundle, line: nil)
                return
            }
            var why: String? = "back-place"
            if case .look(let left) = back {
                why = await self.elsewhere(left.target)
                if why == nil, let text = line.mustShow { why = await self.unseen(text, bundle: bundle, pid: pid) }
            }
            if Task.isCancelled { return self.note(.line, .refused("back-again"), quiet: true) }
            self.leftTargets.ended(pid)
            guard why == nil, case .look(let left) = back else {
                self.note(.line, .refused(why ?? "back-place"), quiet: true)
                self.keys?.dropLine(app: bundle, line: line.run)
                return
            }
            self.keys?.lineBack(app: bundle, line: line.run, reported: reported, seen: line.mustShow != nil) { [weak self] was, run in
                if let phrase = left.phrase.returned(was: was, run: run) { self?.phraseLine = phrase }
                if let signs = left.signs.returned(was: was, run: run) { self?.ownCommas = signs }
            }
        }
    }

    /// Why this is not the window and element that were left (a code of `WhyLog`); nil: it is. An app shows its focus a moment after it comes to the front, and may first show another.
    private func elsewhere(_ left: FocusTarget<AXUIElement>) async -> String? {
        guard left.window != nil else { return "back-place" }
        var why = "back-silent"
        for _ in 0..<20 {
            guard (try? await Task.sleep(for: .milliseconds(40))) != nil else { return "back-again" }
            guard let now = FieldPosition.focusTarget(), now.pid == left.pid, now.window != nil else { continue }
            if !now.moved(from: left, same: { CFEqual($0, $1) }) { return nil }
            why = "back-window"
        }
        return why
    }

    /// Why the line is not seen right before the caret, whole (a code of `WhyLog`); nil: it is. In the field, or in Herdr in the agent's own, in the pane it was left in. In any other app
    /// it cannot be seen.
    private func unseen(_ text: String, bundle: String, pid: Int32) async -> String? {
        guard exclusions.permitsEdits(in: bundle) else { return "back-unread" }
        if bundle == HerdrScreen.bundle {
            var why = "back-unread"
            // Twice: right after it comes to the front Herdr may be late with its answers.
            for _ in 0..<2 where !Task.isCancelled {
                guard let shown = await HerdrScreen.field() else { continue }
                guard let pane = leftTargets[pid]?.pane else { return "back-place" }
                guard shown.pane == pane else { return "back-pane" }
                if shown.field.ends(with: text) { return nil }
                why = "back-text"
            }
            return why
        }
        guard let position = FieldPosition.focused(policy), position.selection.length == 0, let before = position.leftOfCaret else { return "back-unread" }
        return before.hasSuffix(text) ? nil : "back-text"
    }

    /// The owner types where it is not known whether a line begins there (a draft left in another pane, a cleared line). In Herdr the agent's own field tells, late: the words typed
    /// meanwhile are not waited for, and without an answer the first word stays as typed, as before.
    private func lookAtOpening(run: Int) {
        openingTask?.cancel()
        openingRun = run
        guard layoutFixes || keyCommas || tailOn else { return }
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == HerdrScreen.bundle, exclusions.permitsEdits(in: HerdrScreen.bundle) else { return }
        openingTask = Task { [weak self] in
            // Two pictures a few letters apart prove it (`LineOpening`); four looks at most.
            for _ in 0..<4 {
                guard let seen = await HerdrScreen.field(), !Task.isCancelled, let self else { return }
                self.keys?.openingShown(seen.field, run: run) { [weak self] in if self?.openingRun == run { self?.openingTask?.cancel() } }
                guard (try? await Task.sleep(for: .milliseconds(250))) != nil else { return }
            }
        }
    }

    /// The app's name for the window's list; the bundle id when it is not installed any more.
    private static func appName(_ bundle: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return bundle }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    /// Holds, edits, commas and Enter decisions only where the app in front is not excluded. Double Shift (`manual`) is
    /// the owner's own command: it works there too.
    private func editsAllowed(manual: Bool = false) -> Bool {
        exclusions.permitsEdits(in: NSWorkspace.shared.frontmostApplication?.bundleIdentifier, manual: manual)
    }

    nonisolated private static let dictionaryFailure: @Sendable (String) -> Void = { reason in
        Logger(subsystem: "dev.typetune.input", category: "Dictionary").error("dictionary file: \(reason, privacy: .public)")
    }

    nonisolated private static let dictionaryKey = "personalDictionary.v1"

    /// T5.2: for the typo path (stage 6): is the word one the owner keeps as typed? Off with the switch.
    var isPersonalWord: @Sendable (String) -> Bool { dictionary.isKnown }

    func setTypingHistory(_ value: Bool) {
        typingHistory = value
        UserDefaults.standard.set(value, forKey: HistoryGate.key)
        if !value { continuation.invalidateHistory() }
    }

    /// «Очистить историю»: the file and its key.
    func clearTypingHistory() {
        history.clear()
        continuation.invalidateHistory()
    }

    func setPersonalDictionary(_ value: Bool) {
        personalDictionary = value
        UserDefaults.standard.set(value, forKey: Self.dictionaryKey)
    }

    /// T5.1: a finished piece of typing from the tap. Only the gate here; the work is the recorder's.
    private func recordFragment(_ fragment: KeyTap.Fragment) {
        let bundle = fragment.app
        let pause = PausePolicy(stored: UserDefaults.standard.object(forKey: PausePolicy.key))
        let verdict = HistoryGate.verdict(
            enabled: typingHistory, paused: session.isPaused || pause.isPaused(at: Date()),
            secure: fragment.secure || IsSecureEventInputEnabled(), app: bundle, ownApp: Bundle.main.bundleIdentifier,
            excluded: AppExclusions(stored: UserDefaults.standard.stringArray(forKey: AppExclusions.key)),
            blocked: bundle.map { !HostFieldPolicy.canInspect($0) && !HostFieldPolicy.isTerminal($0) } ?? false,
            terminal: bundle.map { HostFieldPolicy.isTerminal($0) } ?? false,
            code: bundle.map { HostFieldPolicy.isCodeHost($0) } ?? false)
        guard case .record(let field) = verdict, let bundle else { return }
        history.record(fragment.text, app: bundle, field: field, at: fragment.date)
    }

    /// Decision 62: on for two days more, or off; the file stays for the study.
    func setRecording(_ on: Bool) {
        UserDefaults.standard.set(on ? Date().addingTimeInterval(TypingRecord.duration) : Date(), forKey: TypingRecorder.key)
        recorder = TypingRecorder()
        keys?.setRecorder(recorder)
        objectWillChange.send()
    }

    /// Ends the recording at its time and deletes an old file, looked at every quarter of an hour.
    private func watchRecording() {
        recording?.cancel()
        recording = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if let recorder = self.recorder, Date() >= recorder.until {
                    self.recorder = nil
                    self.keys?.setRecorder(nil)
                    self.objectWillChange.send()
                }
                TypingRecorder.expire()
                guard (try? await Task.sleep(for: .seconds(900))) != nil else { return }
            }
        }
    }

    func deleteRecording() {
        setRecording(false)
        TypingRecorder.delete()
        objectWillChange.send()
    }

    /// «Забыть выученные слова»: what TypeTune learned, not the owner's own words.
    func forgetLearnedWords() {
        learning?.cancel()
        learner = nil
        tracking?.forgetAll()
        lessons?.forget()
    }

    /// T5.2: words typed on 3 days and more and left as typed, that the system does not know and that are not a layout
    /// slip (at most 50 per scan). The system's spelling is asked in steps of about 5 ms, 50 ms apart.
    private func learnFromHistory(_ days: [String: Int]) {
        guard personalDictionary else { return }
        learner = WordLearner(queue: PersonalWordSelection.candidates(days: days, minimumDays: 3), limit: 50,
                              rejected: rejectedWords)
        learning?.cancel()
        learning = Task { [weak self] in
            while let self, !Task.isCancelled, var current = self.learner, !current.isDone {
                let start = ContinuousClock.now
                _ = current.step(isOver: { ContinuousClock.now - start > .milliseconds(5) }) { word in
                    guard self.personalDictionary, !self.dictionary.contains(word) else { return .known }
                    guard !Self.knows(word),
                          PersonalWordPolicy.learnsFromHistory(word, translation: { BoundaryDecision.convert($0)?.text },
                                                               systemKnows: Self.knows)
                    else { return .rejected }
                    return self.dictionary.learn(word) ? .learned : .rejected
                }
                self.rejectedWords = current.rejected
                self.learner = current
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    /// Build 34: an undo teaches by `UndoLessons`: at the second undo of a word, never a word typed in the wrong layout.
    private func learnUndone(_ word: String) {
        guard personalDictionary, let lessons,
              lessons.learns(word, translation: { BoundaryDecision.convert($0)?.text }, systemKnows: Self.knows)
        else { return }
        dictionary.learn(word)
    }

    /// The layout slips earlier builds learned at one undo are forgotten, so that they are corrected again.
    private func forgetLearnedSlips() {
        guard let tracking else { return }
        UndoLessons.forgetSlips(of: tracking, translation: { BoundaryDecision.convert($0)?.text },
                                systemKnows: Self.knows)
    }

    /// T5.2: the word is kept as typed: it is in the dictionary. Words of the field (`FieldWords`) are not used here: a
    /// word TypeTune missed once (first after a click, a late reply) would stay uncorrected in that field.
    private func keepsAsTyped(_ boundary: KeyTap.Boundary) -> Bool { keepsWord(boundary.word) }

    /// The same for any word: the early decision (letters 3 to 5) and the first word of a pair.
    private func keepsWord(_ word: String) -> Bool {
        personalDictionary && PersonalWordPolicy.keepsAsTyped(word, in: dictionary)
    }

    func setAutomaticCorrections(_ value: Bool) {
        automaticCorrections = value
        UserDefaults.standard.set(value, forKey: "automaticWords.v1")
        session.invalidate()
        resetObservation()
        updateKeys()
    }

    func setKeyCommas(_ value: Bool) {
        keyCommas = value
        UserDefaults.standard.set(value, forKey: "keyCommas.v1")
        // A comma decided before the switch is not written after it.
        if !value { commaTask?.cancel() }
        sendCommas()
        updateKeys()
    }

    func setKeyMarks(_ value: Bool) {
        keyMarks = value
        UserDefaults.standard.set(value, forKey: "keyMarks.v1")
    }

    /// The tap learns the switches at once; `tick` sends them again only if they changed.
    private func sendCommas() {
        guard let keys else { return }
        commasSent = keyCommas
        keys.setCommas(keyCommas)
        typosSent = tailOn
        keys.setTypos(tailOn)
        signsSent = signsOn
        keys.setSigns(signsOn)
    }

    func start() {
        forgetLearnedSlips()
        session.findModels(in: Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".models", isDirectory: true))
        refreshSwitcher()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didActivateApplicationNotification, NSWorkspace.willSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            center.publisher(for: name).receive(on: RunLoop.main).sink { [weak self] _ in
                guard let self else { return }
                self.refreshSwitcher()
                if name == NSWorkspace.didActivateApplicationNotification {
                    self.appActivated(NSWorkspace.shared.frontmostApplication)
                }
                let backgroundEvent = name == NSWorkspace.didLaunchApplicationNotification ||
                    name == NSWorkspace.didTerminateApplicationNotification
                if backgroundEvent, self.policy.keepFocusNotifications(
                    observed: self.tracker.observedPID,
                    frontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier
                ) { return }
                self.resetObservation()
                // T2.3: a new app in front: the owner of its focus is looked at again within a typing period, not up to a
                // second later (an idle poll would leave the first words after the switch undecided).
                self.wakePoll()
            }.store(in: &subscriptions)
        }
        // KeyType InputMethodController and Cotabby KeyboardInputSourceMonitor
        // observe TIS independently of AX. A round trip between polls is stale too.
        let changed = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)
        DistributedNotificationCenter.default().publisher(for: changed).receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.enabled else { return }
                self.resetObservation()
                self.tick(notified: false)
            }.store(in: &subscriptions)
        session.$model.dropFirst().sink { [weak self] _ in
            self?.resetObservation()
            // Runs after the new model is set; the first boundary must not wait for loading.
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refreshReadiness()
                guard self.keys != nil else { return }
                _ = await self.warmUp()
            }
        }.store(in: &subscriptions)
        // T2.4: posted on any thread.
        for name in PowerPolicy.notifications {
            NotificationCenter.default.publisher(for: name).receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.powerChanged() }.store(in: &subscriptions)
        }
        powerChanged()
        // T2.2: a right granted in System Settings shows when the owner comes back to TypeTune.
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification).receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshReadiness() }.store(in: &subscriptions)
        session.$isPaused.dropFirst().sink { [weak self] _ in self?.resetObservation() }.store(in: &subscriptions)
        session.$isPaused.combineLatest(session.$model).receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateKeys() }.store(in: &subscriptions)
        // T2.3: no poll while the screen is locked, the display sleeps or another user's session is on.
        let events: [(NotificationCenter, Notification.Name, PollCadence.Event)] = [
            (DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsLocked"), .screenLocked),
            (DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsUnlocked"), .screenUnlocked),
            (center, NSWorkspace.screensDidSleepNotification, .displaySlept),
            (center, NSWorkspace.screensDidWakeNotification, .displayWoke),
            (center, NSWorkspace.sessionDidResignActiveNotification, .sessionResigned),
            (center, NSWorkspace.sessionDidBecomeActiveNotification, .sessionActivated)]
        for (source, name, event) in events {
            source.publisher(for: name).receive(on: RunLoop.main).sink { [weak self] _ in self?.pollEvent(event) }
                .store(in: &subscriptions)
        }
        appActivated(NSWorkspace.shared.frontmostApplication)
        // Learning words from the history stays off (`learnFromHistory`): it never took a word, since the English checker "knew" every Russian one
        // (build 35), and switched on as it is it would keep a repeated typo for good. It needs a rule and a measurement of its own.
        configureTimer()
        refreshReadiness()
    }

    func stop() {
        timer?.invalidate()
        subscriptions.removeAll()
        resetObservation()
        stopKeys()
        history.flush()
    }

    func setEnabled(_ value: Bool) {
        refreshSwitcher()
        if value && (session.switcher != nil || session.model == nil || session.isPaused) { return }
        enabled = value
        UserDefaults.standard.set(value, forKey: preference)
        resetObservation()
        trusted = AXIsProcessTrusted()
        if value && !trusted {
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        }
        configureTimer()
    }

    /// T2.2: the card's buttons. A System Settings pane, or a restart: this process ends, a shell opens the app again
    /// once it is gone (a second instance would quit as a duplicate).
    func perform(_ action: Readiness.Action) {
        switch action {
        case .open(let pane):
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane.rawValue)") {
                NSWorkspace.shared.open(url)
            }
        case .restart:
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", "while kill -0 \(getpid()) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\"",
                                 Bundle.main.bundlePath]
            guard (try? process.run()) != nil else { return }
            NSApp.terminate(nil)
        }
    }

    private func configureTimer() {
        timer?.invalidate()
        timer = nil
        timerMode = nil
        updateKeys()
        guard enabled else { return }
        armTimer()
    }

    /// Work in flight keeps the typing period (`PollCadence.mode(busy:)`): a continuation on the screen.
    /// An open series of owner looks that could not be read (`ForeignWatch.isBlind`, A1) keeps it too, so the next known look
    /// comes within 180 ms, before new keys: the time the series would otherwise go stale in is not counted.
    private var pollBusy: Bool {
        owner.isBlind() || continuation.isShowing
    }

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    /// T2.3: the timer for the poll's current mode (180 ms typing, 1 s idle, none stopped). `soon`: the first fire is half
    /// a typing period away instead of a whole period, for a key after idle.
    private func armTimer(soon: Bool = false) {
        timer?.invalidate()
        timer = nil
        let mode = cadence.mode(at: .now, busy: pollBusy)
        timerMode = mode
        guard enabled, let interval = mode.interval else { return }
        let period = Self.seconds(interval)
        let first = soon ? Self.seconds(.milliseconds(FieldCadence.pollMilliseconds / 2)) : period
        let timer = Timer(fire: Date(timeIntervalSinceNow: first), interval: period, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick(notified: false) }
        }
        timer.tolerance = Self.seconds(mode.tolerance)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Re-arms the timer when the mode changed since it was armed (typing ended, work started).
    private func retime() {
        guard enabled, cadence.mode(at: .now, busy: pollBusy) != timerMode else { return }
        armTimer()
    }

    /// A key from the user reached the tap (any thread: main hop). After idle the poll returns to the typing period at once.
    func keyTyped(letter: Bool = false) {
        // T3.1: a letter, a Backspace, a sign or a click that is not itself an early request ends the one in flight; one that
        // is replaces it (`early`). Cheaper than a message from the tap for each such key.
        earlyTask?.cancel()
        continuation.keyTyped(letter: letter)
        recoverPoll()
        guard enabled, cadence.keyDown(at: .now) else { return }
        armTimer(soon: true)
    }

    /// The real state of the session and display, for a poll that thinks it is stopped (`PollCadence.reconcile`).
    private static func systemState() -> (locked: Bool, asleep: Bool, away: Bool) {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        let locked = session?["CGSSessionScreenIsLocked"] as? Bool ?? false
        let onConsole = session?[kCGSessionOnConsoleKey as String] as? Bool ?? true
        return (locked, CGDisplayIsAsleep(CGMainDisplayID()) != 0, !onConsole)
    }

    /// A lost unlock, wake or session notification must not stop the poll for good: while the cadence is stopped, a key, a
    /// click or a new app in front reads the real state and clears the flags that no longer hold.
    private func recoverPoll() {
        guard cadence.mode(at: .now) == .stopped else { return }
        let state = Self.systemState()
        guard cadence.reconcile(locked: state.locked, asleep: state.asleep, away: state.away) else { return }
        timing.debug("poll state read locked=\(state.locked, privacy: .public) asleep=\(state.asleep, privacy: .public) away=\(state.away, privacy: .public)")
        pollStateChanged()
    }

    /// The poll is idle or stopped and something happened that needs a look soon.
    private func wakePoll() {
        guard enabled, cadence.mode(at: .now).isIdle, cadence.keyDown(at: .now) else { return }
        armTimer(soon: true)
    }

    private func pollEvent(_ event: PollCadence.Event) {
        guard cadence.handle(event) else { return }
        pollStateChanged()
    }

    /// The poll stopped or resumed, by a notification or by `recoverPoll`.
    private func pollStateChanged() {
        guard enabled else { return }
        if cadence.mode(at: .now) == .stopped {
            timer?.invalidate()
            timer = nil
            timerMode = .stopped
            // Nothing watches the field now: no hold, until a tick looks again.
            allowHold(false, why: "idle")
            timing.debug("poll stopped")
        } else {
            // Keys counted while it was stopped are not typing; the first look after it is a fresh start.
            observedKeys = nil
            timing.debug("poll resumed")
            armTimer(soon: true)
        }
    }

    private func refreshSwitcher() {
        session.switcher = SwitcherConflict.current().blockingName
        updateKeys()
    }

    private var policy: FieldPolicy {
        FieldPolicy(enabled: enabled && session.model != nil, trusted: AXIsProcessTrusted(), paused: session.isPaused,
                    conflict: session.switcher != nil, secureInput: IsSecureEventInputEnabled())
    }

    private var livePolicy: () -> FieldPolicy {
        { [weak self] in
            self?.policy ?? FieldPolicy(enabled: false, trusted: false, paused: true, conflict: false, secureInput: true)
        }
    }

    private enum Reset: String {
        case action, access, workspace, selection, editor, expiry, unconfirmed, moved
    }

    private func clear(keeping position: FieldPosition? = nil, reason: Reset = .action) {
        last = position
    }

    private func resetObservation() {
        boundaryVerdict.forget()
        holdSent = nil
        tracker.stop()
        lostField = nil
        continuation.reset()
        clear(reason: .workspace)
    }

    private func tick(notified: Bool) {
        // T2.3: nothing is read while the screen is locked, the display sleeps or another user's session is on.
        guard cadence.mode(at: .now) != .stopped else { return }
        defer { retime() }
        // T9.2 (idle CPU): a deep-idle tick with the same app in front reads no field and asks nobody; the tap is told that nothing
        // is held or edited and a secret field is assumed, until a key wakes a full look (review №4).
        let app = NSWorkspace.shared.frontmostApplication, front = app?.processIdentifier
        keys?.setFrontApp(app?.bundleIdentifier)
        if PollCadence.lightLook(mode: cadence.mode(at: .now, busy: pollBusy), notified: notified, frontChanged: front != lastFront) {
            session.expirePause()
            allowHold(false, why: "idle")
            if let keys, !assumedSent { assumedSent = true; keys.setSecretAssumed(true) }
            return
        }
        lastFront = front
        session.expirePause()
        let access = AXIsProcessTrusted()
        if access != trusted { trusted = access }
        updateKeys()
        hear()
        let activity = InputActivity()
        observedKeys = activity.keys
        cadence.observe(keys: activity.keys, at: .now)
        let sample = FieldPosition.focused(policy)
        let unreadable = sample == nil && FieldPosition.unreadableAllowed(policy)
        // T2.1: and the keys go to it, not to a panel over the app. Looked at with every tick while the tap runs.
        // T4.1: no holds, edits or panels in an excluded app; the tap only keeps the typed text there. With the tap
        // running, the owner look says which app is in front; without it, the system is asked.
        let holding = keys == nil ? nil : lookOwner().holds
        let allowed = keys == nil ? editsAllowed() : exclusions.permitsEdits(in: ownerBundle)
        // For a look or two macOS may still name the app before: what was typed here meanwhile is filed under that one, and must not be kept.
        if !allowed { keys?.dropFragment(recorded: false) }
        let owned = (holding ?? true) && allowed
        allowHold((sample != nil || unreadable) && owned, why: !owned ? ownerSkip : policy.allowed ? "no-field" : "policy")
        // Decision 47: where the text cannot be read, the typed history must end with the window it was typed in (a
        // readable field ends it below, by its own identity).
        if let sample { focus.record(sample.target) } else if unreadable { noteFocus(FieldPosition.focusTarget()) }
        let commas = keyCommas
        if let keys, commasSent != commas {
            commasSent = commas
            keys.setCommas(commas)
        }
        if let keys, signsSent != signsOn {
            signsSent = signsOn
            keys.setSigns(signsOn)
        }
        if let keys, typosSent != tailOn {
            typosSent = tailOn
            keys.setTypos(tailOn)
        }
        // Decision 54 (review Е1): where `focused` found no field because it looks like a secret one, the tap is told.
        let secretNow = sample == nil && FieldPosition.focusedLooksSecret()
        let secretTold = secretNow
        if let keys, secretSent != secretTold { secretSent = secretTold; keys.setSecretField(secretTold) }
        let assumedTold = PollCadence.secretAssumed(mode: cadence.mode(at: .now, busy: pollBusy))
        if let keys, assumedSent != assumedTold { assumedSent = assumedTold; keys.setSecretAssumed(assumedTold) }
        guard let sample, allowed else {
            if policy.keepFocusNotifications(observed: tracker.observedPID,
                                              frontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier) {
                tracker.detachField()
            } else {
                tracker.stop()
            }
            if sample == nil, unreadable, allowed, !secretNow, let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
               let typed = keys?.typedText {
                continuation.observeTerminal(typed: typed, owned: owned, pid: pid)
            } else {
                continuation.fieldLost()
            }
            if let previous = last { lostField = (previous, readResets); clear(reason: .access) }
            return
        }
        tracker.observe(pid: sample.pid, field: sample.field)
        let resets = keys?.heard.resets
        if let lost = lostField {
            lostField = nil
            if !lost.field.sameField(as: sample), lost.resets == resets {
                timing.debug("keys reset=lost")
                keys?.fieldChanged()
                holdSent = nil
                allowHold(owned, why: ownerSkip)
            }
        }
        readResets = resets
        continuation.observe(sample, owned: owned)
        // T9.2: what the poll does with a readable field is only what the key pipeline needs: the tap is told when the
        // field is another one. Suggestions of the old path (panels, automatic edits over AX) are gone.
        guard sample.selection.length == 0 else { last = nil; return }
        if let previous = last, !previous.sameField(as: sample) {
            keys?.fieldChanged(by: CFEqual(previous.window, sample.window) && CFEqual(previous.field, sample.field) ? "another-address" : "another-field")
            holdSent = nil
            // Review r3 №3: only where the keys go to the frontmost app (T2.1).
            allowHold(owned, why: ownerSkip)
        }
        last = sample
    }

    // AX may have published the typed prefix before its notification reaches us.
    // Accept only an exact append in the same editor. A correction cannot follow this path.
    // Reuse the same verification, write, read-back and undo as a confirmed correction.
    // Preview if the keyboard command for recovery cannot be reserved.
    // MARK: Key pipeline (G3)

    /// Runs while system suggestions and automatic corrections are on.
    private func updateKeys() {
        let wanted = enabled && automaticCorrections && session.model != nil && !session.isPaused &&
            session.switcher == nil && AXIsProcessTrusted()
        // T2.2: the card follows the tap: wanted, running, failed.
        let before = (keysWanted, keys != nil)
        keysWanted = wanted
        defer { if before != (keysWanted, keys != nil) { refreshReadiness() } }
        guard wanted else {
            stopKeys()
            return
        }
        guard keys == nil, keysRetry.shouldAttempt(registered: false) else { return }
        // Held keys are posted again: without this right they would be lost.
        guard CGPreflightPostEventAccess() else {
            CGRequestPostEventAccess()
            return
        }
        let tap = KeyTap(holdLimit: BoundaryDecision.holdLimit, returnLimit: BoundaryDecision.returnLimit) {
            [weak self] boundary, reply in
            guard let self else { return reply(nil) }
            let began = boundary.began
            let budget = boundary.kind == .sign ? BoundaryDecision.returnLimit : BoundaryDecision.holdLimit
            self.decide(boundary) { [weak self] edit in
                // Decision 53: the last look at the owner of the focus, right before the held keys are let go, within the
                // time that is left. One that took the focus meanwhile ends the barrier first (`fieldChanged(moved:)` is
                // ahead of this reply in the tap's queue): the keys are dropped, and the edit is not written into it. An
                // owner read as foreign that did not end it (T2.1) gets no edit either.
                if Thread.isMainThread {
                    let goes = MainActor.assumeIsolated { self?.finalOwnerLook(began: began, budget: budget) ?? true }
                    reply(goes ? edit : nil)
                    if !goes, edit != nil { MainActor.assumeIsolated { self?.note(boundary.kind == .sign ? .phrase : .layout, .refused("foreign")) } }
                } else {
                    DispatchQueue.main.async {
                        let goes = MainActor.assumeIsolated { self?.finalOwnerLook(began: began, budget: budget) ?? true }
                        reply(goes ? edit : nil)
                        if !goes, edit != nil { MainActor.assumeIsolated { self?.note(boundary.kind == .sign ? .phrase : .layout, .refused("foreign")) } }
                    }
                }
            }
        }
        tap.onUndo = { [weak self] in self?.undoChanged($0) }
        tap.onLost = { [weak self] in self?.note(.phrase, .refused($0)) }
        tap.onOpening = { [weak self] in self?.lookAtOpening(run: $0) }
        tap.onMiss = { [weak self] kind, code, words in
            // Since the key the field may have been told a secret one, or the app an excluded one.
            guard let self, !self.secretSent, self.exclusions.permitsEdits(in: NSWorkspace.shared.frontmostApplication?.bundleIdentifier),
                  words.isEmpty || self.needed(kind, words) else { return }
            self.tell(kind, .refused(code))
        }
        tap.onDecided = { [weak self] layout, why in
            guard let self else { return }
            let written = why == nil
            let outcome: WhyLog.Outcome = why.map { .refused($0) } ?? .done
            if layout { self.note(.layout, outcome) }
            if layout, written { self.continuation.corrected() }
            for kind in self.signNews { self.note(kind, outcome) }
            self.signNews = []
            if written, let line = self.signLine { self.phraseLine.stepped(line: line.line, settled: line.settled) }
            if written, let commas = self.signCommas { self.ownCommas = commas }
            (self.signLine, self.signCommas) = (nil, nil)
        }
        tap.continuation = continuation.hook
        tap.focusUnchanged = { [weak self] reply in reply(self.map { !$0.focusMoved() } ?? true) }
        tap.onUserKey = { [weak self] letter in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.keyTyped(letter: letter) } }
        }
        tap.onTyped = { [weak self] now, edited in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.continuation.typed(now, edited: edited) } }
        }
        tap.onDoubleShift = { [weak self] typed, stamp, armed in
            self?.doubleShift(typed: typed, stamp: stamp, undoArmed: armed)
        }
        tap.onComma = { [weak self] boundary in
            guard let self else { return }
            // The phrase brings its commas itself.
            if self.phraseHandles(boundary.typed) { self.keys?.commaDecisionEnded() } else { self.comma(boundary) }
        }
        tap.onEarly = { [weak self] in self?.early($0) }
        tap.onFragment = { [weak self] in self?.recordFragment($0) }
        tap.onTypo = { [weak self] boundary in
            guard let self else { return }
            self.tail(boundary)
            guard let out = self.phraseOut(boundary.typed) else { return self.follow(boundary) }
            // The word rules take the line: worse, but not nothing.
            self.note(.phrase, .refused(out), quiet: out != "terminal-start" || !self.needed(.phrase, self.lastWord(boundary.typed)))
            self.typo(boundary)
            self.armBlindPause(boundary)
        }
        tap.typoGate = { [typoBundle] pair in
            let defaults = UserDefaults.standard
            let bundle = typoBundle.withLock { $0 }
            // A tail fix (T7) is judged by its own power class: the rules never pause, «?» does (T2.4).
            let feature = TailRules.feature(ofPair: pair)
            return TypoFix.skip(enabled: true, power: SystemMode.readPower(), feature: feature,
                                pause: PausePolicy(stored: defaults.object(forKey: PausePolicy.key)),
                                exclusions: AppExclusions(stored: defaults.stringArray(forKey: AppExclusions.key)),
                                bundle: bundle, at: Date())
        }
        tap.onCommaUndone = { [weak self] places in
            // The places of a typo undo name the fix (`TypoRefusals`); the others are comma places.
            self?.typoRefusals.refuse(places: places)
            // A correction of the phrase: nothing of this line is touched again, and its words are kept as typed from now on, one by one.
            for texts in places.compactMap({ TypoRefusals.pair(in: $0).flatMap(TailRules.phraseTexts(inPair:)) }) {
                self?.phraseLine.takenBack()
                self?.ownCommas.takenBack()
                for word in PhraseFix.replaced(in: texts.old, by: texts.new) {
                    self?.typoRefusals.refuse(places: [TypoRefusals.place(pair: word.old + "→" + word.new)])
                    if self?.personalDictionary == true, !word.old.contains(" ") { self?.learnUndone(word.old) }
                }
            }
            // Review r3 №2 (decision 52): the word of an undone fix is kept as typed from now on, after a restart too.
            if let self, self.personalDictionary {
                for word in TypoRefusals.originals(in: places) { self.learnUndone(word) }
            }
            self?.ledger.refuse(places.filter { TypoRefusals.pair(in: $0) == nil })
        }
        tap.verifyUndo = { [weak self] text, readable, reply in
            // T2.1: an undo (⌥Z, double Shift) and a comma checked under the hold are written only into the app's field.
            guard let self, self.focusOwned(manual: true) else { return reply(false) }
            let policy = self.policy
            // Where the text cannot be read, an undo by the typed history only in the window it was typed in.
            if !readable, FieldPosition.focused(policy) == nil, self.focusMoved() { return reply(false) }
            Task {
                reply(await BoundaryDecision.settledUndoable(ending: text, readable: readable, policy: policy))
            }
        }
        guard tap.start() else {
            if !CGPreflightListenEventAccess() { CGRequestListenEventAccess() }
            return
        }
        tap.configure(editsAllowed: true, sender: nil)
        holdSent = nil
        commasSent = keyCommas
        tap.setCommas(keyCommas)
        signsSent = signsOn
        tap.setSigns(signsOn)
        tap.setRecorder(recorder)
        watchRecording()
        tap.setEarly(keyEarly && layoutFixes)
        typosSent = tailOn
        tap.setTypos(tailOn)
        tap.setLateFixes(modelQueue)
        tap.setTellsTyped(offerFromKey)
        keys = tap
        // A new tap: its own owner looks (T2.1) and its own counts (T2.2).
        owner = ForeignWatch()
        hearing = TapHearing()
        heardAt = nil
        secretSent = false
        assumedSent = false
        allowHold(BoundaryDecision.field(policy) != nil && lookOwner().holds && exclusions.permitsEdits(in: ownerBundle), why: "first-look")
        keysRetry = ShortcutRegistration()
        Task { [weak self] in
            guard let self else { return }
            // The phrase model is read into memory now, not at the first phrase.
            Task { _ = try? await self.session.phraseAnswer(PhraseFix.prompt(text: "привет", begun: "")) }
            let ms = await self.warmUp()
            self.timing.debug("keys warm-up ms=\(ms ?? -1, privacy: .public)")
        }
    }

    /// The model's warm-up, as the card shows it: loading while it runs, then loaded or failed for that model.
    private func warmUp() async -> Double? {
        let model = session.model
        warming += 1
        refreshReadiness()
        defer {
            warming -= 1
            refreshReadiness()
        }
        do {
            guard let ms = try await session.warmUp() else { return nil }
            if model == session.model {
                warmed = model
                warmFailed = nil
            }
            return ms
        } catch {
            if !(error is CancellationError), model == session.model { warmFailed = model }
            return nil
        }
    }

    /// T2.2: the card and the menu line from the rights (preflight), the tap and the model. Published only on a change.
    /// - reread: ask the system for the rights; false (the once-a-second `hear`) uses what was read within the last 30 s.
    ///   Each read of the two event rights is a round trip to tccd (T2.3: about 11 ms of the main thread at idle).
    private func refreshReadiness(reread: Bool = true) {
        let model = session.model
        let now = ContinuousClock.now
        let permissions: Readiness.Permissions
        if !reread, let rights, now - rights.at < .seconds(30) {
            permissions = rights.value
        } else {
            permissions = Readiness.Permissions(accessibility: AXIsProcessTrusted(),
                                                inputMonitoring: CGPreflightListenEventAccess(),
                                                postEvents: CGPreflightPostEventAccess())
            rights = (permissions, now)
        }
        let fresh = Readiness(
            permissions: permissions,
            tap: Readiness.Tap(wanted: keysWanted, running: keys != nil, hearing: hearing.state),
            model: Readiness.Model(selected: model != nil, warming: warming > 0, warmed: model != nil && warmed == model,
                                   failed: model != nil && warmFailed == model))
        if fresh != readiness { readiness = fresh }
    }

    /// T2.2: the system's key-down count against the tap's, once a second (a detector window is a second of typing);
    /// then the card. Cheap reads only: two counters, Secure Input, and the tap's counts without waiting on its thread.
    private func hear() {
        let now = ContinuousClock.now
        guard heardAt.map({ now - $0 >= .seconds(1) }) ?? true else { return }
        heardAt = now
        let counts = keys?.heard
        hearing.observe(TapHearing.Sample(
            system: CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown),
            tapKeys: counts?.keys, tapRestarts: counts?.restarts ?? 0, secureInput: IsSecureEventInputEnabled()))
        refreshReadiness(reread: false)
    }

    // MARK: Power (T2.4)

    nonisolated private static func readPower() -> PowerPolicy {
        let info = ProcessInfo.processInfo
        return PowerPolicy(lowPower: info.isLowPowerModeEnabled, thermal: PowerPolicy.Thermal(level: info.thermalState.rawValue))
    }

    private func powerChanged() {
        let fresh = Self.readPower()
        guard fresh != power else { return }
        let paused = power.allows(.continuations) && !fresh.allows(.continuations)
        power = fresh
        timing.debug("power continuations=\(fresh.allows(.continuations), privacy: .public) typos=\(fresh.allows(.typos), privacy: .public)")
        // A continuation offered or being predicted goes away now; nothing else is touched.
        if paused { continuation.reset() }
    }

    // MARK: Foreign focus (T2.1)

    /// The focused element is the frontmost app's (`ForeignFocus`). A panel over the app (Spotlight, Raycast,
    /// 1Password Quick Access, a system dialog) gets the keys we post, and the keys typed into it went into the typed
    /// history while the app's window and element (`FocusWatch`) stayed the same. Looked at in `tick` before
    /// `allowHold`, and again before each decision and write (`focusOwned`). An owner that changed, either way, ends
    /// the typed history there (late: the word being typed is never decided), unless the tap reset it by a key or a
    /// click since the last look. One that cannot be read is closed; it ends the history only if keys were typed over
    /// two unknown looks in a row (`ForeignWatch`).
    /// - limit: how long the main thread may wait for the read (`FieldPosition.focusOwner`).
    @discardableResult
    private func lookOwner(limit: Duration = FieldPosition.ownerLimit) -> ForeignWatch.Look {
        // Counted before the read: a key or a reset that comes during it is seen at the next look.
        let counts = keys?.heard
        let (verdict, ms, why, front, asksPassword) = FieldPosition.focusOwner(limit: limit)
        ownerBundle = front
        lastVerdict = verdict
        // A slow read (up to `ownerLimit`, then not read) holds the main thread: named in the log with its duration.
        let ownerName = ForeignFocus.logName(verdict, front: front, own: Bundle.main.bundleIdentifier)
        if ms >= 20 {
            timing.debug("keys owner slow ms=\(ms, privacy: .public) read=\(verdict != .unknown, privacy: .public) owner=\(ownerName, privacy: .public)")
        }
        // Review r3 №1, №2: read times by bucket and unknown reasons (codes only).
        for line in ownerLog.record(ms: ms, unknown: why) { timing.debug("keys owner \(line, privacy: .public)") }
        // Review r4 №2: a look that made no read is no unknown look of its own (the slow read is one).
        let before = owner.last
        let look = owner.look(verdict, keys: counts?.user, resets: counts?.resets,
                              read: why != FieldPosition.ownerBusy && why != FieldPosition.ownerBudget)
        // T5.1 (B1): what was typed over a foreign owner or a series that ended the history is not kept in history.
        // Before `fieldChanged`, which hands the piece over.
        if ForeignFocus.dropsFragment(verdict, endsHistory: look.endsHistory) { keys?.dropFragment(clean: look.clean) }
        // A password window: nothing at all of it is kept, and nothing is offered over it.
        if let asksPassword {
            keys?.setPasswordWindow(asksPassword)
            if asksPassword { continuation.fieldLost() }
        }
        if look.moved {
            let kind = switch verdict {
            case .frontmost: "frontmost"
            case .foreign: "foreign"
            case .unknown: "unknown"
            }
            if look.endsHistory {
                timing.debug("keys reset=owner to=\(kind, privacy: .public) owner=\(ownerName, privacy: .public)")
                // Decision 53: held keys are dropped only for a change that was read (an unknown owner, a timeout or a
                // busy read is no change), and never for our own process (a panel of ours cannot take the keys).
                let own = Bundle.main.bundleIdentifier
                let involvesSelf = [before, verdict].contains {
                    if case .foreign(let bundle)? = $0 { bundle == own } else { false }
                }
                // The app in front stayed the same: a panel took the keys or gave them back. Another app: `appActivated`.
                let target = focus.last.flatMap { $0.pid == NSWorkspace.shared.frontmostApplication?.processIdentifier ? $0 : nil }
                if let target, verdict != .frontmost { leave(target, panel: true) }
                keys?.fieldChanged(late: true, by: look.changed ? "foreign" : "unknown-owner", moved: look.changed && !involvesSelf ? "owner" : nil)
                if let target, let front, verdict == .frontmost, leftTargets[target.pid]?.panel == true { comeBack(pid: target.pid, bundle: front) }
            } else {
                // The tap reset the history by a key or a click since the last look (review r3 №5).
                timing.debug("keys owner to=\(kind, privacy: .public) reset=tap owner=\(ownerName, privacy: .public)")
            }
        }
        return look
    }

    /// The owner is looked at once more before a decision releases the keys it held (decision 53): a change is passed to
    /// the tap (`fieldChanged(moved:)`), which drops what was typed before it. Not while the tap is not running.
    /// - Returns: false when the owner read now is another process (no edit goes into it).
    private func finalOwnerLook(began: ContinuousClock.Instant, budget: Duration) -> Bool {
        guard keys != nil, let limit = FinalLook.limit(began: began, budget: budget, now: .now) else { return true }
        lookOwner(limit: limit)
        if case .foreign = lastVerdict { return false }
        return true
    }

    /// A decision or a write may go on: the keys go to the frontmost app, as at the last look.
    /// T4.1: and the app is not excluded, unless it is the owner's own command (`manual`: double Shift, its undo).
    private func focusOwned(limit: Duration = FieldPosition.ownerLimit, manual: Bool = false) -> Bool {
        lookOwner(limit: limit).decides && exclusions.permitsEdits(in: ownerBundle, manual: manual)
    }

    /// Why `focusOwned` has just said no (a code of `WhyLog`), by what that look read: nothing is read again. An owner that could not be read is not a foreign one.
    private var ownerSkip: String {
        guard exclusions.permitsEdits(in: ownerBundle) else { return "excluded" }
        return switch lastVerdict {
        case .foreign: "foreign"
        case .unknown: "unknown-owner"
        // The app has its keys back, and the line typed meanwhile is over.
        case .frontmost: "focus"
        }
    }

    /// No nested run loop: `KeyTap.stop` posts what it holds, in order, before the tap goes away.
    private func stopKeys() {
        guard let keys else { return }
        self.keys = nil
        boundaryTask?.cancel()
        commaTask?.cancel()
        earlyTask?.cancel()
        cancelTypos()
        blindPause?.cancel()
        tailTask?.cancel()
        endPhrase()
        commasSent = nil
        typosSent = nil
        keys.stop()
        continuation.reset()
        // No tap, no owner looks: a series left open would keep the poll busy.
        owner.forget()
        hideUndo()
    }

    /// Tells the tap whether a space in the focused field may be held for a decision, and why not.
    private func allowHold(_ wanted: Bool, why: @autoclosure () -> String) {
        // T9.2 (review №4): in deep idle the tap is told nothing is held or edited until the key that ends it has woken a look.
        let allowed = PollCadence.holdPermitted(owned: wanted, mode: cadence.mode(at: .now, busy: pollBusy))
        let why = allowed ? "" : wanted ? "idle" : why()
        guard let keys, holdSent != allowed || holdWhy != why else { return }
        (holdSent, holdWhy) = (allowed, why)
        keys.setHoldAllowed(allowed, why: why)
    }

    /// The word before a held boundary. Text read from the field if possible, else the typed history.
    private func decide(_ boundary: KeyTap.Boundary, _ reply: @escaping KeyTap.Reply) {
        (signNews, signLine, signCommas) = ([], nil, nil)
        // A suggestion for an earlier word is stale here and would hold the serial model queue. So is an early decision
        // (T3.1): the layout in a hold has the model before it.
        boundaryTask?.cancel()
        earlyTask?.cancel()
        // Here too: a letter that waited behind an earlier held key may have asked after this key went down.
        continuation.makeWay()
        // A look after a pause ends with a new boundary (review №11): its text is old.
        blindPause?.cancel()
        // T6.3 (`modelQueue.v1`): the model's queue gives this held space the model first (`ModelRequestKind.layout`): a typo,
        // a «?» or commas being scored stop between the model's batches and are run again after it, so nothing here cancels
        // them. Off, the old order: a boundary cancels them; the next job takes the word before ITS last one, so the
        // cancelled word was lost (about 20 % of the typo jobs at 100 ms a key, run 5).
        if !modelQueue {
            // Commas for an earlier space wait: their gap is decided again at the next space, at k = 3.
            commaTask?.cancel()
            // T6.2: a typo being scored must not hold the model queue under this held space (budget ~150 ms).
            cancelTypos()
        }
        // «Раскладка» is off: the word goes as typed at once, the other fixes come after its space as usual.
        guard layoutFixes || boundary.kind == .sign else { reply(nil); return kept("off", boundary) }
        // T2.1: the keys typed before this boundary went to the frontmost app, and an edit would too.
        guard focusOwned() else {
            // Before the reply, which looks at the owner once more.
            let why = ownerSkip
            reply(nil)
            return kept(why, boundary)
        }
        guard let field = BoundaryDecision.field(policy) else { reply(nil); return kept(policy.allowed ? "no-field" : "policy", boundary) }
        // Decision 47: the typed history stands for the text only in the window it was typed in.
        if field.position == nil, focusMoved() { reply(nil); return kept("focus", boundary) }
        // T5.2: a word of the personal dictionary stays as typed; at a sign the phrase is still decided.
        if boundary.kind == .sign { return decideSign(boundary, field: field, reply) }
        if keepsAsTyped(boundary) {
            reply(nil)
            // Only a word another layout reads differently was held back; an ordinary word of the dictionary is no news.
            let other = BoundaryDecision.convert(boundary.word)?.text
            note(.layout, .refused("personal"), quiet: !(other.map(Self.knows) ?? false))
            return
        }
        let position = field.position
        let offset = position.map { $0.selection.location - boundary.word.utf16.count }
        if let position, let offset, let rejected = keyRejection, ContinuousClock.now < rejected.until,
           rejected.position.sameField(as: position), rejected.edit.suppresses(offset: offset, typed: boundary.word) {
            reply(nil)
            return kept("refused", boundary)
        }
        var invalid = "stale"
        boundaryTask = BoundaryDecision.decide(boundary, field: field.text, codeHost: field.codeHost, session: session,
                                               pairs: keyPair && !boundary.undone, keeps: { [weak self] in self?.keepsWord($0) ?? false },
                                               stillValid: { [weak self] replaced in
            guard let self, self.keys != nil else { return false }
            guard self.focusOwned() else { invalid = self.ownerSkip; return false }
            guard BoundaryDecision.unchanged(field, word: replaced, policy: self.policy) else { return false }
            invalid = "focus"
            return field.position != nil || !self.focusMoved()
        }, verdict: { [weak self] lines, decision in
            self?.boundaryVerdict.record(lines: lines, decision: decision, at: .now)
        }, kept: { [weak self] in self?.kept($0 == "stale" ? invalid : $0, boundary) }) { [weak self] original in
            var edit = original
            if let self, let written = original { edit = self.foldTail(into: written, boundary: boundary, field: field) }
            if let edit {
                self?.keyEdit = (position, offset, boundary.word, edit.text, boundary.began)
            }
            reply(edit)
        }
    }

    /// A held key whose word stays as typed, told after the reply so that the key does not wait: into the recording always, to the owner only if an edit could have been needed.
    private func kept(_ code: String, _ boundary: KeyTap.Boundary) {
        guard code != "excluded", !IsSecureEventInputEnabled() else { return }
        let kind: WhyLog.Kind = boundary.kind == .sign ? .phrase : .layout
        note(kind, .refused(code), quiet: WhyLog.isNews(.refused(code)) && !needed(kind, [boundary.word]))
    }

    /// The same while a key is still held: the dictionary is asked once the decision is out of the way.
    private func noteLater(_ kind: WhyLog.Kind, _ code: String, _ words: [String]) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { guard let self else { return }; self.note(kind, .refused(code), quiet: WhyLog.isNews(.refused(code)) && !self.needed(kind, words)) }
        }
    }

    /// See `WhyLog.needed`: words typed right, or kept as typed by the owner, are no news.
    private func needed(_ kind: WhyLog.Kind, _ words: [String]) -> Bool {
        WhyLog.needed(kind, words, knows: { Self.knows($0) || keepsWord($0) || isKnownWord($0) || Self.wordForms?.isOwn($0) == true },
                      other: { BoundaryDecision.convert($0)?.text })
    }

    private func lastWord(_ typed: String) -> [String] { typed.suffix(TypedWord.limit + 1).split(separator: " ").last.map { [String($0)] } ?? [] }

    /// T6.3: a capital or typography at the space of a layout edit is made in that edit (`EditMerge.layoutTail`): one write,
    /// one double-Shift undo that gives the keys as typed (decision 48). Only where a tail fix is written at all: a readable
    /// field, every gate of `tail`, and a fix not undone before at this place.
    private func foldTail(into edit: KeystrokeEdit, boundary: KeyTap.Boundary, field: BoundaryDecision.Field) -> KeystrokeEdit {
        // Review 30 №2: the typography switch of the app in front (`typographyOn`), not the plain one.
        let typographyNow = typographyOn(bundle: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        guard editMerge, boundary.character == " ", case .read(let left) = field.text, let position = field.position,
              tailGate(.rules, enabled: capitals || typographyNow, owner: false) == nil else { return edit }
        let keep: (String) -> Bool = { [dictionary, personalDictionary] in
            TypoFix.keepsAsTyped($0, in: dictionary, enabled: personalDictionary)
        }
        guard let change = EditMerge.layoutTail(after: edit, left: left, capitals: capitals, typography: typographyNow,
                                                keepsAsTyped: keep),
              tailAdmits(change.scoped(field: fieldKey(position)).pair, run: boundary.resets),
              let folded = EditMerge.fold(change, into: edit) else { return edit }
        timing.debug("tail merged=layout")
        madeTails.made(change.scoped(field: fieldKey(position)).pair)
        keys?.prepareFold(text: folded.text, old: change.old, new: change.new, pair: change.scoped(field: fieldKey(position)).pair)
        return folded
    }

    /// Decision 61: at the held sign, the layout of the last word as at a space, then the end of the phrase in the corrected text. One edit, written
    /// before the sign is released; late, the sign goes out and the text stays as typed.
    private func decideSign(_ boundary: KeyTap.Boundary, field: BoundaryDecision.Field,
                             _ reply: @escaping KeyTap.Reply) {
        let commas = keyCommas && !field.codeHost
        boundaryTask = Task { [weak self, session] in
            guard let self else { return reply(nil) }
            // Review T1.2 №1: a readable field must show what was typed before this sign (Chromium is late with the last
            // keys). Commas built on an older text would erase the wrong characters, and `stillEnds` reads it too.
            var text = field.text
            var position = field.position
            if case .read(let first) = field.text {
                var wait = EnterField(typed: boundary.history + boundary.word, at: .now)
                var reading = CommaField.Reading.text(first)
                fresh: while true {
                    switch wait.next(reading, at: .now) {
                    case .text(let left):
                        text = .read(left)
                        break fresh
                    case .again:
                        guard (try? await Task.sleep(for: CommaField.every)) != nil else { reply(nil); return self.phraseSkip("cancelled") }
                        position = FieldPosition.focused(self.policy)
                        reading = position.flatMap(\.leftOfCaret).map { .text($0) } ?? .missing
                    case .skip(let reason):
                        self.timing.debug("sign skip=\(reason, privacy: .public)")
                        reply(nil)
                        return self.note(.phrase, .refused(reason))
                    case .unreadable:
                        reply(nil)
                        return self.phraseSkip("no-field")
                    }
                }
            }
            let left: String = switch text {
            case .read(let read): read
            case .unreadable: boundary.history + boundary.word
            }
            let offset = position.map { $0.selection.location - boundary.word.utf16.count }
            let rejected = position.flatMap { position in
                self.keyRejection.flatMap { rejection in
                    ContinuousClock.now < rejection.until && rejection.position.sameField(as: position) ? rejection.edit : nil
                }
            }
            let place = self.fieldKey(position)
            var layout: KeystrokeEdit?
            if self.layoutFixes, !boundary.word.isEmpty, !boundary.partial, !self.keepsAsTyped(boundary),
               rejected.map({ !$0.suppresses(offset: offset ?? -1, typed: boundary.word) }) ?? true {
                layout = await BoundaryDecision.layoutEdit(boundary, field: text, codeHost: field.codeHost, session: session,
                                                           kept: { self.noteLater(.layout, $0, [boundary.word]) })
            }
            var switched = layout.map { String(left.dropLast($0.deleteCount)) + $0.text } ?? left
            // The whole line is in the other layout.
            var rescued: String?, typedLine: String?
            let mine = FieldEdit.currentLine(in: boundary.history + boundary.word)
            if self.layoutFixes, !boundary.partial, !boundary.undone, !field.codeHost, position != nil || boundary.originKnown && PhraseFix.canRetype(mine), left.hasSuffix(mine),
               !mine.split(separator: " ").contains(where: { self.keepsWord(String($0)) }),
               let line = OtherLayout.whole(mine, translation: { BoundaryDecision.convert($0)?.text }, knows: Self.knows) {
                switched = String(left.dropLast(mine.count)) + line
                typedLine = line
                rescued = mine.split(separator: " ").last { $0.contains(where: \.isLetter) }.flatMap { BoundaryDecision.convert(String($0))?.layout }
                self.timing.debug("sign rescued=layout")
            }
            // Decision 59: the phrase is finished here: its last words, the commas before them, the end mark.
            let phrase = Task.isCancelled ? nil : await self.phraseAtSign(in: switched, typed: typedLine ?? mine, boundary: boundary, position: position)
            // Build 35: the words typed last, which no space has shown to the typo check yet.
            let typos = Task.isCancelled || phrase != nil ? nil : await self.enterTypos(in: switched, boundary: boundary, position: position, place: place)
            let corrected = phrase?.text ?? typos?.text ?? switched
            var commaPlaces: [String] = []
            var final = corrected
            if commas, phrase == nil, !Task.isCancelled, !self.endsInOtherLayout(corrected) {
                let budget = typos == nil ? Self.enterCommaBudget : Self.enterCommaAfterTypoBudget
                if let found = await self.commaEdit(at: .enter, left: corrected, place: place, run: boundary.run,
                                                    line: boundary.line, until: boundary.began + budget) {
                    final = String(corrected.dropLast(found.edit.deleteCount)) + found.edit.text
                    commaPlaces = found.places
                }
            }
            var typoPlaces = typos?.pairs ?? phrase?.pairs ?? []
            var whole = EnterTypo.edit(from: left, to: final, layout: rescued ?? layout?.layout,
                                       limit: phrase == nil && rescued == nil ? TypedWord.limit : KeystrokeEdit.phraseLimit)
            if whole == nil, let layout {
                // Too long as one edit: the layout of the last word alone.
                (whole, commaPlaces, typoPlaces, self.signLine, self.signCommas) = (layout, [], [], nil, nil)
            }
            guard !Task.isCancelled, let edit = whole, self.keys != nil else {
                reply(nil)
                return self.phraseSkip(Task.isCancelled ? "cancelled" : final == left ? "no-change" : "too-long")
            }
            let original = String(left.suffix(edit.deleteCount))
            // Review r3 №1: the last owner read waits only what `returnLimit` leaves after the commas, less a reserve for
            // `stillEnds`; with nothing left the owner is not read and Enter goes as typed, as it would at the limit.
            let remaining = boundary.began + BoundaryDecision.returnLimit - Self.enterCheckReserve - ContinuousClock.now
            let valid = self.focusOwned(limit: min(FieldPosition.ownerLimit, remaining)) &&
                (position.map { $0.stillEnds(with: original) } ??
                (FieldPosition.unreadableAllowed(self.policy) && !self.focusMoved()))
            guard valid else {
                let why = self.ownerSkip
                reply(nil)
                return self.phraseSkip(remaining <= .zero ? "deadline" : why == "focus" && position != nil ? "stale" : why)
            }
            // ⌥Z after the sign takes the correction back, and its words are then kept as typed. The layout of the last word stays (double Shift undoes it).
            let before = String(switched.dropFirst(left.count - edit.deleteCount))
            if before != edit.text {
                let words = PhraseFix.whole(before, edit.text, after: String(left.dropLast(edit.deleteCount)))
                self.keys?.prepareFold(text: edit.text, old: before, new: edit.text, pair: TailRules.phrasePair(from: words.old, to: words.new))
            }
            self.signNews = (commaPlaces.isEmpty ? [] : [.comma]) + (typoPlaces.isEmpty ? [] : [phrase == nil ? .typo : .phrase])
            reply(edit)
        }
    }

    // MARK: The phrase (decision 59)

    private var phraseAllowed: PhraseFix.Allowed {
        // Decision 61: the signs that end a sentence are the owner's.
        PhraseFix.Allowed(typos: typoFixes, commas: keyCommas, capitals: capitals, marks: false)
    }

    /// The same for the field the phrase is typed in. Nothing but slips in an address bar or a search.
    private func phraseAllowed(in position: FieldPosition?, run: Int) -> PhraseFix.Allowed {
        var allowed = phraseAllowed
        // Decision 66: the commas are the comma model's.
        if session.commaModel != nil { allowed.commas = false }
        (allowed.dashes, allowed.marked) = (keyMarks && phraseAllowed.commas && session.commaModel != nil, ownCommas.isMarked(run: run))
        guard let position else { return allowed }
        if position.inToolbar || position.isSearch { (allowed.commas, allowed.capitals) = (false, false) }
        return allowed
    }

    /// The owner's word: of the personal dictionary, of the project's list, or one whose correction was taken back. Decision 61: and any word that
    /// exists: it may be joined, split or hyphened («не верный»), never become another one.
    private func phraseKeeps(_ old: String, _ new: String) -> Bool {
        let letters = { (text: String) in text.filter(\.isLetter) }
        // Asked only for a word the model would change: what it is kept for is told here.
        if letters(old) != letters(new), old.split(whereSeparator: { " -".contains($0) }).allSatisfy({ Self.knows(String($0)) }) { note(.phrase, .refused("known-word"), quiet: true); return true }
        if old.split(separator: " ").contains(where: { keepsWord(String($0)) || isKnownWord(String($0)) || Self.wordForms?.isOwn(String($0)) == true }) {
            // The project's own list is no news: only a word of his dictionary may have got there by mistake.
            note(.phrase, .refused("personal"), quiet: !old.split(separator: " ").contains { keepsWord(String($0)) })
            return true
        }
        guard typoRefusals.admits(old + "→" + new) else { note(.phrase, .refused("refused")); return true }
        return false
    }

    /// A word the model would change and the rules did not let it (`PhraseFix.apply`).
    private func phraseRefused(_ code: String, _ word: String) {
        noteLater(.phrase, code, word.split(separator: " ").map(String.init))
    }

    /// The phrase model takes this text: it is installed, something of it is switched on, the line is Russian. Code editors keep the word rules.
    private func phraseHandles(_ typed: String) -> Bool { phraseOut(typed) == nil }

    /// Why it does not (a code of `WhyLog`).
    private func phraseOut(_ typed: String) -> String? {
        guard session.phraseModel != nil else { return "no-model" }
        guard phraseAllowed.any else { return "off" }
        guard power.allows(.typos) else { return "power" }
        let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        let line = FieldEdit.currentLine(in: typed)
        // A command in a terminal begins with a Latin word: «cd Документы».
        if HostFieldPolicy.isTerminal(bundle), line.first(where: { $0.isLetter || $0.isNumber || "./~$-".contains($0) }).map({ $0.isLetter && !$0.isASCII }) != true { return PhraseFix.handles(line) ? "terminal-start" : "not-russian" }
        if HostFieldPolicy.isCodeHost(bundle) { return "code-host" }
        guard PhraseFix.handles(line) else { return "not-russian" }
        return endsInOtherLayout(typed) ? "other-layout" : nil
    }

    private func endPhrase() {
        phraseTask?.cancel()
        lateSign?.cancel()
        (phraseTask, phraseNext, lateSign) = (nil, nil, nil)
    }

    /// A space: the phrase is taken a step further, `PhraseFix.lag` words behind. One step at a time; of the spaces that came meanwhile only
    /// the last is looked at, on the text as it is then.
    private func follow(_ boundary: KeyTap.CommaBoundary) {
        guard phraseTask == nil else { return phraseNext = boundary }
        continuation.makeWay()
        phraseTask = Task { [weak self] in
            var next: KeyTap.CommaBoundary? = boundary
            while let current = next, let self, !Task.isCancelled {
                self.phraseNext = nil
                await self.phraseStep(current)
                guard !Task.isCancelled, self.phraseNext != nil else { break }
                // A write of ours moved the text: the space is taken from the tap as it stands. None while a word is half typed: its own space comes.
                next = await self.keys?.currentBoundary()
                if next == nil, !Task.isCancelled { self.phraseSkip("next-space") }
            }
            if !Task.isCancelled { self?.phraseTask = nil }
        }
    }

    /// The field with all that was typed in this line. It may still show the line as it was before our last edit (live run 2026-12-27: TextEdit),
    /// and the difference would be taken for the owner's own correction. Another difference after 120 ms (macOS changed a word) is the text as it is.
    private func phraseField(_ boundary: KeyTap.CommaBoundary) async -> (left: String, position: FieldPosition?)? {
        guard var (left, position) = await tailField(boundary, kind: .phrase) else { return nil }
        let typed = FieldEdit.currentLine(in: boundary.typed)
        for _ in 0..<12 {
            guard position != nil, !left.hasSuffix(typed) else { return (left, position) }
            guard (try? await Task.sleep(for: .milliseconds(10))) != nil, let fresh = FieldPosition.focused(policy), let text = fresh.leftOfCaret else {
                phraseSkip(Task.isCancelled ? "cancelled" : "no-field")
                return nil
            }
            // Up to the last space, as `CommaField` reads it: the word begun meanwhile has its own step.
            (left, position) = (String(text.dropLast(text.reversed().prefix { !$0.isWhitespace }.count)), fresh)
        }
        return (left, position)
    }

    private func phraseStep(_ boundary: KeyTap.CommaBoundary) async {
        typoBundle.withLock { $0 = NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
        if let why = tailGate(.typos, enabled: phraseAllowed.any) { return phraseSkip(why) }
        guard let keys, let (left, position) = await phraseField(boundary) else { return }
        guard !Task.isCancelled else { return phraseSkip("cancelled") }
        let key = fieldKey(position), line = FieldEdit.currentLine(in: left)
        // What was not typed since the last click is not ours to correct, nor what cannot be erased by the typed keys.
        let mine = PhraseFix.count(FieldEdit.currentLine(in: boundary.typed)), cut = position == nil ? !boundary.originKnown : left.utf16.count >= 512 && !left.contains(where: \.isNewline)
        let older = max(0, PhraseFix.count(line) - mine, position == nil ? PhraseFix.untouchable(in: line) : 0)
        let (settled, locked) = phraseLine.begin(key: phraseKey(position), run: boundary.stamp.resets, line: line, older: older)
        let job = PhraseFix.job(line: line, settled: settled, locked: locked, cut: cut)
        // Once a line, when its first words would have been decided.
        if cut || older > 0, mine > PhraseFix.lag, openingTold != boundary.stamp.resets {
            openingTold = boundary.stamp.resets
            let blind = position == nil && cut
            note(.phrase, .refused(blind ? "first-word" : position == nil ? "symbols" : "older-words"), quiet: !blind || !needed(.phrase, line.split(separator: " ").prefix(1).map(String.init)))
        }
        guard job != nil || session.commaModel != nil else { return phraseSkip("lag") }
        var step = (line: line, settled: settled)
        if let job {
            guard let answer = try? await session.phraseAnswer(job.prompt), !Task.isCancelled else { return phraseSkip(Task.isCancelled ? "cancelled" : "no-answer") }
            timing.debug("phrase step words=\(mine, privacy: .public) ms=\(answer.ms, privacy: .public)")
            if let found = PhraseFix.apply(answer.text, to: job, allowed: phraseAllowed(in: position, run: boundary.stamp.resets), keeps: phraseKeeps, refused: phraseRefused) {
                step = found
            } else {
                // Not a correction of this text: these words stay, the phrase goes on after them.
                step.settled = job.goal
                phraseSkip("other-text")
            }
        }
        let commas: OwnCommas
        (step.line, commas) = await withCommas(step.line, key: phraseKey(position), run: boundary.stamp.resets, reopened: boundary.reopens,
                                               moved: PhraseFix.count(step.line) != PhraseFix.count(line), older: max(older, cut ? 1 : 0), position: position, final: false)
        guard !Task.isCancelled else { return phraseSkip("cancelled") }
        guard let found = PhraseFix.change(from: line, to: step.line) else {
            ownCommas = commas
            phraseSkip(job == nil ? "lag" : "no-change")
            return phraseLine.stepped(line: line, settled: step.settled)
        }
        let scoped = found.change.scoped(field: key)
        guard tailAdmits(scoped.pair, run: boundary.stamp.resets) else {
            phraseLine.stepped(line: line, settled: step.settled)
            return phraseSkip("refused")
        }
        guard let place = CommaPlace(typo: scoped, right: found.right, typed: boundary.typed, dropped: boundary.dropped,
                                     place: key + "|" + scoped.pair) else {
            // The place is not in what was typed (macOS changed a word there): the phrase goes on after it.
            phraseLine.stepped(line: line, settled: step.settled)
            return phraseSkip("stale")
        }
        if let why = tailGate(.typos, enabled: phraseAllowed.any) ?? blindWriteBlock(position: position, boundary: boundary, tail: place.tail) {
            return phraseSkip(why)
        }
        let why: String? = await withCheckedContinuation { continuation in
            keys.commas([place], stamp: boundary.stamp, readable: position != nil) { continuation.resume(returning: $0) }
        }
        let posted = why == nil
        timing.debug("phrase written=\(posted, privacy: .public)")
        if posted {
            madeTails.made(scoped.pair)
            phraseLine.stepped(line: step.line, settled: step.settled)
            ownCommas = commas
            continuation.corrected()
        }
        note(.phrase, why.map { .refused($0) } ?? .done)
    }

    /// Decision 66, 69: the line with the commas, dashes and colons of the comma model, or as it is without it.
    private func withCommas(_ line: String, key: String, run: Int, reopened: Int, moved: Bool, older: Int, position: FieldPosition?, final: Bool) async -> (line: String, own: OwnCommas) {
        guard session.commaModel != nil, phraseAllowed.commas, position.map({ !$0.inToolbar && !$0.isSearch }) ?? true, PhraseFix.handles(line),
              let asked = OwnCommas.question(line) else { return (line, ownCommas) }
        let began = ContinuousClock.now
        guard let odds = await session.commaOdds(asked.words) else { return (line, ownCommas) }
        timing.debug("commas words=\(asked.words.count, privacy: .public) ms=\((ContinuousClock.now - began) / .milliseconds(1), privacy: .public)")
        var own = ownCommas
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let placed = own.apply(to: line, first: asked.first, odds: odds.filter { keyMarks || $0.key == .comma }, terminal: front.map(HostFieldPolicy.isTerminal) ?? true,
                               key: key, run: run, reopened: reopened, moved: moved, older: older, final: final,
                               skipped: { note($0.hasPrefix("mark-") ? .mark : .comma, .refused($0)) })
        return (placed, own)
    }

    /// The end of the phrase at the owner's sign: the words by the phrase model, then the commas.
    private func phraseAtSign(in text: String, typed: String, boundary: KeyTap.Boundary, position: FieldPosition?) async -> (text: String, pairs: [String])? {
        guard let found = await phraseWordsAtSign(in: text, typed: typed, boundary: boundary, position: position) else { return nil }
        // Gemma is late: the commas come with its words (`finishLate`), or it would not find its line again.
        guard lateSign == nil else { return found }
        let line = FieldEdit.currentLine(in: found.text), was = FieldEdit.currentLine(in: text)
        let older = max(0, PhraseFix.count(was) - PhraseFix.count(typed), position == nil ? PhraseFix.untouchable(in: was) : 0)
        let (placed, commas) = await withCommas(line, key: phraseKey(position), run: boundary.resets, reopened: boundary.run &- boundary.resets,
                                                moved: PhraseFix.count(line) != PhraseFix.count(was), older: older, position: position, final: true)
        guard placed != line, !Task.isCancelled else { return found }
        (signLine, signCommas) = ((placed, signLine?.settled ?? PhraseFix.count(placed)), commas)
        return (String(found.text.dropLast(line.count)) + placed, [TailRules.phrasePair(from: was, to: placed)])
    }

    /// The end of the phrase at the owner's sign, before `BoundaryDecision.returnLimit`. Nil: the phrase is not the model's; the word rules decide.
    /// - typed: what of the last line was typed since the click, as it reads now.
    private func phraseWordsAtSign(in text: String, typed: String, boundary: KeyTap.Boundary, position: FieldPosition?) async -> (text: String, pairs: [String])? {
        if let out = phraseOut(text) { out == "terminal-start" ? noteLater(.phrase, out, [boundary.word]) : note(.phrase, .refused(out), quiet: true); return nil }
        guard !boundary.partial else { noteLater(.phrase, "cut-word", [boundary.word]); return nil }
        if let why = tailGate(.typos, enabled: phraseAllowed.any, owner: false) { phraseSkip(why); return nil }
        let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        let line = FieldEdit.currentLine(in: text), count = PhraseFix.count(line)
        // A single word in a terminal may be the answer to a password prompt.
        guard !HostFieldPolicy.isTerminal(bundle) || count > 1 else { note(.phrase, .refused("single-word"), quiet: true); return nil }
        endPhrase()
        let mine = PhraseFix.count(typed)
        let cut = position == nil ? !boundary.originKnown : text.utf16.count >= 512 && !text.contains(where: \.isNewline)
        let older = max(0, PhraseFix.count(line) - mine, position == nil ? PhraseFix.untouchable(in: line) : 0)
        let (settled, locked) = phraseLine.begin(key: phraseKey(position), run: boundary.resets, line: line, older: older)
        let allowed = phraseAllowed(in: position, run: boundary.resets)
        guard let job = PhraseFix.job(line: line, settled: settled, locked: locked, cut: cut, final: true)
        else { phraseSkip("decided"); return (text, []) }
        let asked = Task { [session] in try await session.phraseAnswer(job.prompt) }
        let late = OSAllocatedUnfairLock(initialState: false)
        let answer = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<(text: String, ms: Double)?, Never>) in
                let answered = OSAllocatedUnfairLock(initialState: false)
                @Sendable func first(_ act: () -> Void) { if answered.withLock({ let first = !$0; $0 = true; return first }) { act() } }
                Task {
                    let value = try? await asked.value
                    first { continuation.resume(returning: value) }
                }
                Task {
                    try? await Task.sleep(until: boundary.began + Self.signPhraseBudget, clock: .continuous)
                    first {
                        late.withLock { $0 = true }
                        continuation.resume(returning: nil)
                    }
                }
            }
        } onCancel: { asked.cancel() }
        timing.debug("sign phrase words=\(count, privacy: .public) ms=\(answer?.ms ?? -1, privacy: .public)")
        let step = answer.flatMap { PhraseFix.apply($0.text, to: job, allowed: allowed, keeps: phraseKeeps, refused: phraseRefused) }
        guard let step, step.line != line else {
            if answer != nil {
                if step == nil { phraseSkip("other-text") }
                phraseLine.stepped(line: line, settled: count)
            } else if late.withLock({ $0 }), !Task.isCancelled {
                phraseSkip("after-sign")
                lateSign = Task { [weak self] in
                    let answer = await withTaskCancellationHandler { try? await asked.value } onCancel: { asked.cancel() }
                    guard let self, !Task.isCancelled else { return }
                    await self.finishLate(answer?.text, job: job, line: line, allowed: allowed, boundary: boundary, older: max(older, cut ? 1 : 0), position: position)
                }
            } else {
                note(.phrase, .refused(Task.isCancelled ? "deadline" : "no-answer"))
            }
            return (text, [])
        }
        signLine = (step.line, step.settled)
        return (String(text.dropLast(line.count)) + step.line, [TailRules.phrasePair(from: line, to: step.line)])
    }

    /// The answer came after the sign had gone out: the phrase is corrected behind it, as long as nothing was typed since. A space typed meanwhile has its
    /// own step (`follow`); after an Enter the message is the owner's as it is.
    private func finishLate(_ answer: String?, job: PhraseFix.Job, line: String, allowed: PhraseFix.Allowed, boundary: KeyTap.Boundary, older: Int,
                            position: FieldPosition?) async {
        guard let answer, var step = PhraseFix.apply(answer, to: job, allowed: allowed, keeps: phraseKeeps, refused: phraseRefused) else { return phraseSkip(answer == nil ? "deadline" : "other-text") }
        let commas: OwnCommas
        (step.line, commas) = await withCommas(step.line, key: phraseKey(position), run: boundary.resets, reopened: boundary.run &- boundary.resets,
                                               moved: PhraseFix.count(step.line) != PhraseFix.count(line), older: older, position: position, final: true)
        guard let found = PhraseFix.change(from: line + " ", to: step.line + " ") else { phraseSkip("no-change"); return phraseLine.stepped(line: line, settled: step.settled) }
        // Where the text cannot be read, only as soon after the owner's last key as any late write (`BlindRetry`).
        guard let keys, position != nil || ContinuousClock.now < keys.lastUserKeyAt + BlindRetry.writeWindow else { return phraseSkip("late") }
        guard let now = await keys.currentBoundary(sign: true), !Task.isCancelled, let sign = now.typed.last,
              FieldEdit.currentLine(in: now.typed) == line + String(sign) else { return phraseSkip("deadline") }
        let key = fieldKey(position), scoped = found.change.scoped(field: key)
        guard tailAdmits(scoped.pair, run: now.stamp.resets),
              let place = CommaPlace(typo: scoped, right: found.right, end: String(sign), typed: now.typed, dropped: now.dropped, place: key + "|" + scoped.pair)
        else { return phraseSkip("stale") }
        if let why = tailGate(.typos, enabled: phraseAllowed.any) ?? blindWriteBlock(position: position, boundary: now, tail: place.tail) { return phraseSkip(why) }
        let why: String? = await withCheckedContinuation { continuation in
            keys.commas([place], stamp: now.stamp, readable: position != nil) { continuation.resume(returning: $0) }
        }
        let posted = why == nil
        timing.debug("sign late written=\(posted, privacy: .public)")
        if posted {
            madeTails.made(scoped.pair)
            phraseLine.stepped(line: step.line, settled: step.settled)
            ownCommas = commas
        }
        note(.phrase, why.map { .refused($0) } ?? .done)
    }

    /// The field for `PhraseLine`: not by its window's title, which may change with the text (a page that shows it, «— Edited»).
    private func phraseKey(_ position: FieldPosition?) -> String {
        position.map { "\($0.pid)|\(CFHash($0.window))|\(CFHash($0.field))" } ?? fieldKey(nil)
    }

    private func phraseSkip(_ reason: String) {
        timing.debug("phrase skip=\(reason, privacy: .public)")
        note(.phrase, .refused(reason))
    }

    /// Build 35: the unknown words at the end of the message, corrected (`EnterTypo`). Nil: none, or typo fixes do not run now.
    private func enterTypos(in text: String, boundary: KeyTap.Boundary, position: FieldPosition?, place: String) async
        -> (text: String, pairs: [String])? {
        let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let defaults = UserDefaults.standard
        guard let forms = Self.wordForms, !boundary.partial, !HostFieldPolicy.isCodeHost(bundle ?? ""),
              TypoFix.skip(enabled: typoFixes, power: power, pause: PausePolicy(stored: defaults.object(forKey: PausePolicy.key)),
                           exclusions: AppExclusions(stored: defaults.stringArray(forKey: AppExclusions.key)), bundle: bundle, at: Date()) == nil
        else { return nil }
        // A single word in a terminal may be the answer to a password prompt.
        guard !HostFieldPolicy.isTerminal(bundle ?? "") || FieldEdit.currentLine(in: text).split(separator: " ").count > 1 else { return nil }
        typoLedger.sync(line: boundary.line, run: boundary.resets)
        // In a readable field the text is there from its start, or its first token is cut only when it is longer than what was read.
        let whole = position == nil ? boundary.originKnown : text.contains(where: \.isNewline) || text.utf16.count < 512
        let jobs = EnterTypo.jobs(text: text, wholeStart: whole, forms: forms, common: SystemPersonalDictionary.systemKnows,
                                  keeps: { self.isKnownWord($0) || self.isKnownWord($0.lowercased()) || self.keepsWord($0) || Self.knows($0) ||
                                      self.leftInOtherLayout($0) },
                                  decided: { self.typoLedger.skips(place + "|" + $0) })
        guard !jobs.isEmpty else { return nil }
        var scores: [[Double]?] = []
        let deadline = boundary.began + Self.enterTypoBudget
        for job in jobs {
            guard !Task.isCancelled, ContinuousClock.now < deadline else { break }
            let lines = job.lines
            let scoring = Task { [session] in try await session.typoScores(lines, enter: true) }
            let limit = Task {
                try? await Task.sleep(until: deadline, clock: .continuous)
                scoring.cancel()
            }
            // A click or another end of the hold ends the scoring too: the next held space must not wait behind it.
            let found = await withTaskCancellationHandler { try? await scoring.value } onCancel: { scoring.cancel() }
            scores.append(found ?? nil)
            limit.cancel()
        }
        let result = EnterTypo.apply(jobs, scores: scores + Array(repeating: nil, count: jobs.count - scores.count), to: text,
                                     admits: { self.typoRefusals.admits($0) })
        timing.debug("enter typos jobs=\(jobs.count, privacy: .public) scored=\(scores.count, privacy: .public) fixed=\(result.pairs.count, privacy: .public)")
        return result
    }

    /// T3.1: the word typed so far (3 to 5 letters) reached the app. Decided outside any hold, below the layout in a hold
    /// in the model's queue (`decide` cancels this task first). It waits for a pause in the typing, and the next letter
    /// cancels it: fast typing costs nothing, and the model is not busy when the space comes. The context is the typed
    /// history when it holds any: then no field is read before the model, only after it, and only to confirm what was
    /// scored (same lines from the field). With no history (after a click or a flip of the layout) the field is read first,
    /// as for a space. Reason codes in the log, no text.
    private func early(_ request: KeyTap.EarlyRequest) {
        guard keyEarly, layoutFixes, keys != nil else { return }
        earlyTask?.cancel()
        earlyTask = Task { [weak self] in
            guard let self else { return }
            guard (try? await Task.sleep(for: Self.earlyPause)) != nil else { return }
            guard self.policy.allowed else { return self.earlySkip("policy") }
            // T5.2: a word of the personal dictionary is never switched early.
            guard !self.keepsWord(request.word) else { return self.earlySkip("dictionary") }
            guard !HostFieldPolicy.isCodeHost(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "") else {
                return self.earlySkip("code-host")
            }
            var word: EarlyWord?
            var target = ""
            if let typed = BoundaryDecision.early(request, field: .unreadable, codeHost: false) {
                (word, target) = (typed.0, typed.1)
            } else if let read = await self.readEarly(request) {
                (word, target) = (read.word, read.target)
            }
            guard let word, !Task.isCancelled else { return self.earlySkip("no-word") }
            let start = ContinuousClock.now
            guard let scores = try? await self.session.lineScores(word.lines, closed: false), !Task.isCancelled
            else { return self.earlySkip("cancelled") }
            let ms = (ContinuousClock.now - start) / .milliseconds(1)
            guard word.decide(scores: scores), let edit = word.edit(layout: target) else {
                return self.timing.debug("early keep letters=\(request.word.count, privacy: .public) ms=\(ms, privacy: .public)")
            }
            // After the model, as at a boundary: the field shows the same lines (the same context and the word at the
            // caret), and the keys go to our app's field.
            guard let read = await self.readEarly(request), read.word.lines == word.lines, !Task.isCancelled,
                  let keys = self.keys, self.focusOwned(),
                  BoundaryDecision.unchanged(read.field, word: request.word, policy: self.policy),
                  read.field.position != nil || !self.focusMoved() else { return self.earlySkip("stale") }
            self.timing.debug("early switch letters=\(request.word.count, privacy: .public) ms=\(ms, privacy: .public)")
            keys.early(edit, stamp: request.stamp, prefix: request.word) { [weak self] posted in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.timing.debug("early written=\(posted, privacy: .public) letters=\(request.word.count, privacy: .public)")
                        if posted { self?.note(.layout, .done) }
                    }
                }
            }
        }
    }

    /// Wait for a pause in the typing before an early decision is made.
    private static let earlyPause: Duration = .milliseconds(60)

    /// The focused field as the early decision reads it: what it shows left of the caret must end with the word, read up to
    /// four times 10 ms apart while a readable field is late with the letter. Nil with a reason in the log otherwise.
    private func readEarly(_ request: KeyTap.EarlyRequest) async
        -> (field: BoundaryDecision.Field, word: EarlyWord, target: String)? {
        for attempt in 0..<4 {
            guard !Task.isCancelled, policy.allowed, focusOwned() else { earlySkip("policy"); return nil }
            guard let field = BoundaryDecision.field(policy), !field.codeHost else { earlySkip("field"); return nil }
            if field.position == nil, focusMoved() { earlySkip("focus"); return nil }
            if let found = BoundaryDecision.early(request, field: field.text, codeHost: field.codeHost) {
                return (field, found.0, found.1)
            }
            // The keys have only just reached the app: a readable field may not show the letter yet.
            guard attempt < 3, field.position != nil, (try? await Task.sleep(for: .milliseconds(10))) != nil else {
                earlySkip("no-word")
                return nil
            }
        }
        return nil
    }

    private func earlySkip(_ reason: String) {
        timing.debug("early skip=\(reason, privacy: .public)")
    }

    /// G9: a space reached the app (after `.?!` it ends the sentence, decision 50). Decided right away, one gap per
    /// model call (the layout decision at the next space cancels it between gaps), the oldest gap first. A comma is
    /// a place in the typed text: the tap writes it when it can, after keys typed meanwhile. Gaps not decided stay
    /// for the next space.
    /// - counted: the tap counted this decision when it handed the space over (`KeyTap.commaDeciding`); every exit ends it, so that a
    ///   ⌥Z held for the decision goes on (build 32). A decision of the look after a pause is not counted.
    private func comma(_ boundary: KeyTap.CommaBoundary, counted: Bool = true) {
        guard keyCommas, let keys else {
            if counted { self.keys?.commaDecisionEnded() }
            return
        }
        commaTask?.cancel()
        commaTask = Task { [weak self] in
            var handedOver = false
            defer { if counted, !handedOver { keys.commaDecisionEnded() } }
            guard let self else { return }
            guard self.policy.allowed else { return self.commaSkip("policy") }
            // T2.1: a panel over the app has the keys.
            guard self.focusOwned() else { return self.commaSkip(self.ownerSkip) }
            // М4: no commas in code editors.
            guard !HostFieldPolicy.isCodeHost(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "") else {
                return self.commaSkip("code-host")
            }
            guard !self.endsInOtherLayout(boundary.typed) else { return self.commaSkip("no-gap") }
            // Build 32: the typo job of this space decides first (as for the tail fixes); the comma then goes by the text after the
            // fix, at the next space, or by the typed text if there was no fix. Not under the hold: this is after the space.
            if let why = await self.settleCommaAfterTypo(boundary) { return self.commaSkip(why) }
            // The space has only just reached the app: read the field until it shows the typed word and its space
            // (`CommaField`). The text a comma edit rewrites is checked below: each place's tail must end the typed
            // text too (`CommaPlace`), and in a readable field the field again under the hold.
            let line = FieldEdit.currentLine(in: boundary.typed)
            let typed = (line.dropLast().split(separator: " ", omittingEmptySubsequences: false).last ?? "") + " "
            var wait = CommaField(typed: String(typed), at: .now)
            var left = boundary.typed
            var position: FieldPosition?
            read: while true {
                position = FieldPosition.focused(self.policy)
                let reading: CommaField.Reading = if let position {
                    position.leftOfCaret.map { .text($0) } ?? .missing
                } else {
                    FieldPosition.unreadableAllowed(self.policy) ? .unreadable : .missing
                }
                switch wait.next(reading, at: .now) {
                case .text(let text):
                    left = text
                    break read
                case .unreadable:
                    // Decision 47: the typed history is the text only in the window it was typed in.
                    guard !self.focusMoved() else { return self.commaSkip("focus") }
                    break read
                case .skip(let reason):
                    return self.commaSkip(reason)
                case .again:
                    guard (try? await Task.sleep(for: CommaField.every)) != nil else { return self.commaSkip("cancelled") }
                }
            }
            let key = self.fieldKey(position)
            let gaps = self.commaGaps(at: nil, left: left, place: key, run: boundary.run, line: boundary.line)
                .compactMap { gap in
                    CommaPlace(gap: gap, typed: boundary.typed, dropped: boundary.dropped, place: key + "|" + gap.prefix)
                        .map { (gap, $0) }
                }
            guard !gaps.isEmpty else { return self.commaSkip("no-gap") }
            var chosen: [CommaPlace] = []
            var nexts: [[String]] = []
            var scored = 0
            let start = ContinuousClock.now
            let finished = Self.endsSentence(left)
            for (gap, place) in gaps {
                guard !Task.isCancelled, let scores = try? await self.session.commaScores([gap.lines]),
                      let score = scores.first else { break }
                scored += 1
                if gap.decide(score, again: self.ledger.isDoubtful(place.place)) { chosen.append(place); nexts.append(gap.next) } else {
                    self.ledger.decide([place.place], margins: [TypingComma.margin(score)], finished: finished)
                }
            }
            self.timing.debug("comma gaps=\(gaps.count, privacy: .public) scored=\(scored, privacy: .public) chosen=\(chosen.count, privacy: .public) ms=\((ContinuousClock.now - start) / .milliseconds(1), privacy: .public)")
            // Written even if the next boundary cancelled the rest: the tap checks the text is still the same.
            guard !chosen.isEmpty else { return self.note(.comma, .refused(scored < gaps.count ? "cancelled" : "model-kept"), quiet: true) }
            if position == nil, self.focusMoved() { return self.commaSkip("focus") }
            // T2.1, before the write: in a readable field the hold checks again (`verifyUndo`); here the history does not.
            guard self.focusOwned() else { return self.commaSkip(self.ownerSkip) }
            let places = chosen.map(\.place), after = nexts
            handedOver = true
            keys.commas(chosen, stamp: boundary.stamp, readable: position != nil) { [weak self] why in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        let posted = why == nil
                        if counted { keys.commaDecisionEnded() }
                        if posted { self?.ledger.wrote(places, next: after) }
                        self?.timing.debug("comma written=\(posted, privacy: .public) count=\(places.count, privacy: .public)")
                        self?.note(.comma, why.map { .refused($0) } ?? .done)
                    }
                }
            }
        }
    }

    /// T6.2, decision 52 and the T6.2 task: the word before the last typed one is fixed after the next word is typed
    /// (R1, `Candidates.Calibration.nextWord`, frozen in `benchmarks/ortho/params-0.8B.json`). All of it runs after the
    /// space, never inside its hold: the candidates off the main thread (`TypoSpeller`), the model in the background, the
    /// write like a comma (`KeyTap.commas` with a typo place): after keys typed meanwhile, only if the typed text is the
    /// same by the tap's stamp (no reset, no edit of ours), and in the readable field under a hold that checks the field
    /// ends with exactly the text the edit erases. Where the text cannot be read (terminals, Telegram) the typed
    /// history stands for it (decision 54), with the guards of `blindWriteBlock` and the tap's `exact`.
    @discardableResult
    private func typo(_ boundary: KeyTap.CommaBoundary, retry: ContinuousClock.Instant? = nil) -> Task<Void, Never>? {
        guard typoFixes, let keys else { return nil }
        if !modelQueue { cancelTypos() }
        // The tail fixes of this space wait for what becomes of this job (review 30 delta №1).
        typoOutcome.begin(boundary.at)
        typoJobs += 1
        let job = typoJobs
        let typoTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.typoOutcome.finish(boundary.at)
                self.typoTasks[job] = nil
            }
            let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            let defaults = UserDefaults.standard
            self.typoBundle.withLock { $0 = bundle }
            let gate: () -> String? = {
                TypoFix.skip(enabled: self.typoFixes, power: self.power,
                             pause: PausePolicy(stored: defaults.object(forKey: PausePolicy.key)),
                             exclusions: AppExclusions(stored: defaults.stringArray(forKey: AppExclusions.key)),
                             bundle: bundle, at: Date())
            }
            if let why = gate() { return self.typoSkip(why) }
            guard self.policy.allowed else { return self.typoSkip("policy") }
            guard self.focusOwned() else { return self.typoSkip(self.ownerSkip) }
            guard TypoFix.job(left: boundary.typed) != nil else { return self.typoSkip("no-job") }
            // The field shows the typed word and its space (`CommaField`); its line is the context.
            let line = FieldEdit.currentLine(in: boundary.typed)
            let typed = (line.dropLast().split(separator: " ", omittingEmptySubsequences: false).last ?? "") + " "
            var wait = CommaField(typed: String(typed), at: .now)
            var left = boundary.typed
            var position: FieldPosition?
            read: while true {
                position = FieldPosition.focused(self.policy)
                let reading: CommaField.Reading
                if let position {
                    reading = position.leftOfCaret.map { .text($0) } ?? .missing
                } else {
                    // Decision 54: where the text cannot be read (a terminal), the typed history is the text, as for commas.
                    reading = FieldPosition.unreadableAllowed(self.policy) ? .unreadable : .missing
                }
                switch wait.next(reading, at: .now) {
                case .text(let text):
                    left = text
                    break read
                case .unreadable:
                    guard !self.focusMoved() else { return self.typoSkip("focus") }
                    break read
                case .skip(let reason):
                    return self.typoSkip(reason)
                case .again:
                    guard (try? await Task.sleep(for: CommaField.every)) != nil else { return self.typoSkip("cancelled") }
                }
            }
            guard let job = TypoFix.job(left: left) else { return self.typoSkip("no-job") }
            let key = self.fieldKey(position)
            // The resets alone: a word retyped by hand after our fix stays as the owner typed it (review of build 34).
            self.typoLedger.sync(line: boundary.line, run: boundary.stamp.resets)
            let place = key + "|" + job.head
            guard !self.typoLedger.skips(place) else { return self.typoSkip("decided") }
            if retry != nil, !self.blindRetry.allows(place) { return self.typoSkip("retried") }
            let start = ContinuousClock.now
            // T5.2: a word of the personal dictionary is kept as typed: no work at all for it.
            let typedWord = String(job.head.split(separator: " ").last ?? "")
            guard !TypoFix.keepsAsTyped(typedWord, in: self.dictionary, enabled: self.personalDictionary) else {
                self.typoLedger.decide([place])
                return self.typoSkip("personal")
            }
            guard !self.leftInOtherLayout(typedWord) else { return self.typoSkip("no-candidates") }
            let generated = await self.typoSpeller.generate(head: job.head)
            // A key (or the next space) ended the job while the candidates were made: that is `cancelled`, not «no candidates».
            guard !Task.isCancelled else { return self.typoSkip("cancelled") }
            guard let result = generated else { return self.typoSkip("no-candidates") }
            guard !result.candidates.isEmpty else {
                self.typoLedger.decide([place])
                return self.note(.typo, .refused("no-variants"), quiet: !self.needed(.typo, [result.original]))
            }
            // The owner's own words are never fixed.
            // Nor the project's own list (build 35): talk and work words the model would turn into others («соннет» → «сонет»).
            guard !(self.isKnownWord(result.original) || self.isKnownWord(result.original.lowercased()) ||
                    Self.wordForms?.isOwn(result.original) == true) else {
                self.typoLedger.decide([place])
                return self.typoSkip("dictionary")
            }
            let lines = [job.head + job.right] + result.candidates.map { $0.head + job.right }
            guard let scores = try? await self.session.typoScores(lines), !Task.isCancelled else {
                return self.typoSkip("cancelled")
            }
            self.typoLedger.decide([place])
            // T6.4 (`typoDoubled.v1`, on): no neighbour-key swap over a missed doubled letter («тунель» is not «турель»).
            var calibration = Candidates.Calibration.nextWord
            calibration.doubledFirst = defaults.object(forKey: "typoDoubled.v1") as? Bool ?? true
            let chosen = Candidates.choose(result, scores: scores, calibration)
            self.timing.debug("typo candidates=\(result.candidates.count, privacy: .public) chosen=\(chosen != nil, privacy: .public) ms=\((ContinuousClock.now - start) / .milliseconds(1), privacy: .public)")
            guard let chosen else { return self.note(.typo, .refused("model-kept"), quiet: !self.needed(.typo, [result.original])) }
            // Review №17: a variant that only takes the «ё» out is no fix; the journal says why nothing was written.
            guard let change = TypoFix.change(head: job.head, candidate: chosen.head) else {
                if TypoFix.onlyYo(head: job.head, candidate: chosen.head) { return self.typoSkip("yo") }
                return self.typoSkip("no-change")
            }
            // The owner's switch for the short-word rule (`typoShortWords.v1`, on): off, a one- or two-letter word may be
            // replaced by another word as the frozen parameters decide.
            guard !(defaults.object(forKey: "typoShortWords.v1") as? Bool ?? true) ||
                    TypoFix.permits(original: result.original, kind: chosen.kind) else { return self.typoSkip("short") }
            guard self.typoRefusals.admits(change.pair) else { return self.typoSkip("refused") }
            // T6.3 (`editMerge.v1`): the tail fix of this space (capital, typography) that the corrected text needs is made in this
            // edit: one write, one ⌥Z that gives the typed letters back (before, the tail was dropped under the typo's ⌥Z).
            var fix = change
            var right = job.right
            if self.editMerge,
               self.tailGate(.rules, enabled: self.capitals || self.typographyOn(bundle: bundle)) == nil,
               let found = EditMerge.typoTail(after: change, right: job.right, left: left, capitals: self.capitals,
                                              typography: self.typographyOn(bundle: bundle), keepsAsTyped: { self.keepsInTail($0) }),
               self.typoRefusals.admits(found.tail.scoped(field: key).pair) {
                (fix, right) = (found.merged, "")
                self.timing.debug("typo merged tail=1")
            }
            guard let typo = CommaPlace(typo: fix, right: right, typed: boundary.typed,
                                        dropped: boundary.dropped, place: place) else { return self.typoSkip("stale") }
            // The gate again, as it is at the hand-over; the tap asks once more at the write (`KeyTap.typoGate`).
            if let why = gate() { return self.typoSkip(why) }
            guard self.policy.allowed, self.focusOwned() else { return self.typoSkip(self.ownerSkip) }
            if let why = self.blindWriteBlock(position: position, boundary: boundary, tail: typo.tail) { return self.typoSkip(why) }
            // A look after a pause (review Ж1): written only within `BlindRetry.writeWindow` of the owner's last key, and counted now.
            if let deadline = retry {
                guard ContinuousClock.now <= deadline else { return self.typoSkip("late") }
                self.blindRetry.record(place)
            }
            let corrected = key + "|" + chosen.head
            self.typoHanded += 1
            self.typoOutcome.hand(boundary.at, TypoOutcome.Write(old: change.old, new: change.new, right: job.right))
            keys.commas([typo], stamp: boundary.stamp, readable: position != nil) { [weak self] why in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        let posted = why == nil
                        self?.typoOutcome.result(boundary.at, posted: posted)
                        if posted { self?.typoWrites += 1; self?.typoLedger.decide([corrected]) } else if position == nil { self?.typoLedger.undecide([place]) }
                        self?.timing.debug("typo written=\(posted, privacy: .public)")
                        self?.note(.typo, why.map { .refused($0) } ?? .done)
                    }
                }
            }
        }
        typoTasks[job] = typoTask
        return typoTask
    }

    // MARK: Decision 54: a look after a pause, where the text cannot be read

    /// Re-armed at every space: when typing stops for `BlindRetry.pause`, the last words are looked at again (`retryBlind`).
    /// While keys keep coming it waits for the next pause.
    private func armBlindPause(_ boundary: KeyTap.CommaBoundary) {
        recentBoundaries.append((boundary.typed, boundary.stamp))
        if recentBoundaries.count > BlindRetry.boundaries {
            recentBoundaries.removeFirst(recentBoundaries.count - BlindRetry.boundaries)
        }
        blindPause?.cancel()
        blindPause = Task { [weak self] in
            for _ in 0..<20 {
                guard let self, let keys = self.keys else { return }
                let before = keys.heard.user
                guard (try? await Task.sleep(for: BlindRetry.pause)) != nil else { return }
                if keys.heard.user == before { return await self.retryBlind() }
            }
        }
    }

    /// Only in a field that cannot be read (a readable one is decided by its own path): the typo job of the last two boundaries
    /// again, with the guards of `blindWriteBlock` and the tap's `exact`, on the state of the tap now.
    /// - It waits for the ordinary jobs of the last space (review №10, Ж3): they decide first.
    /// - It takes up a boundary only if nothing of ours was written since it (review №9), apart from its own writes.
    /// - It stops at a new boundary, a key of the owner, or 1.5 s after the owner's last key (review №11, Ж1).
    /// - After a write it looks again at the text as it is now, so that two typos are fixed in one pause (review Ж5).
    private func retryBlind() async {
        guard typoFixes, let keys, FieldPosition.focused(policy) == nil, FieldPosition.unreadableAllowed(policy) else { return }
        // What is alive is waited for (up to the window of the write), not cancelled: a job longer than the pause (load, a cold model) is the one that may still write (review 32 №2).
        let windowEnd = keys.lastUserKeyAt + BlindRetry.writeWindow
        let live = Array(typoTasks.keys)
        while ContinuousClock.now < windowEnd, live.contains(where: { typoTasks[$0] != nil }) {
            guard !Task.isCancelled, (try? await Task.sleep(for: .milliseconds(10))) != nil else { return }
        }
        guard !Task.isCancelled, var fresh = await keys.currentBoundary(), !Task.isCancelled else { return }
        guard BlindRetry.mayWrite(sinceLastKey: ContinuousClock.now - keys.lastUserKeyAt) else {
            timing.debug("retry skip=window")
            return note(.typo, .refused("late"), quiet: true)
        }
        let userKeys = keys.heard.user, deadline = keys.lastUserKeyAt + BlindRetry.writeWindow
        var own = 0
        for _ in 0..<3 {
            var wrote = false
            let records = recentBoundaries
            for (index, text) in BlindRetry.texts(now: fresh.typed).enumerated() {
                guard records.count > index else { continue }
                let record = records[records.count - 1 - index]
                guard BlindRetry.unchangedSince(record.stamp, now: fresh.stamp, ownWrites: own),
                      record.typed.split(separator: " ", omittingEmptySubsequences: false).count ==
                        text.split(separator: " ", omittingEmptySubsequences: false).count else { continue }
                guard !Task.isCancelled, keys.heard.user == userKeys else { return }
                let boundary = KeyTap.CommaBoundary(typed: text, stamp: fresh.stamp, dropped: fresh.dropped,
                                                    originKnown: fresh.originKnown, at: .now, line: fresh.line, reopens: fresh.reopens)
                let before = typoWrites, handed = typoHanded
                if let task = typo(boundary, retry: deadline) { await task.value }
                // A job that handed nothing to the tap has nothing to wait for (review №15): the 1.5 s window is not spent on it.
                if typoHanded != handed, await wroteSince(before) { own += 1; wrote = true; break }
            }
            guard wrote, !Task.isCancelled, keys.heard.user == userKeys, let next = await keys.currentBoundary() else { return }
            fresh = next
        }
    }

    /// Whether a typo was written since `before` (the tap's answer comes a moment after the job ends).
    private func wroteSince(_ before: Int) async -> Bool {
        for _ in 0..<20 {
            if typoWrites != before { return true }
            guard (try? await Task.sleep(for: .milliseconds(20))) != nil else { return false }
        }
        return typoWrites != before
    }

    // MARK: T7 tail fixes

    /// Why a tail fix does not run now (reason code for the log), nil if it may. Read again right before the write: the
    /// switch, energy saving and heat, the pause, the excluded apps, the field policy (secure fields), and
    /// the owner of the keys (a panel over the app).
    /// `owner: false`: the caller has just looked at the owner of the keys.
    private func tailGate(_ feature: PowerPolicy.Feature, enabled: Bool, owner: Bool = true) -> String? {
        let defaults = UserDefaults.standard
        let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if !enabled { return "off" }
        if !power.allows(feature) { return "power" }
        if PausePolicy(stored: defaults.object(forKey: PausePolicy.key)).isPaused(at: Date()) { return "pause" }
        if AppExclusions(stored: defaults.stringArray(forKey: AppExclusions.key)).contains(bundle) { return "excluded" }
        if !policy.allowed { return "policy" }
        if owner, !focusOwned() { return ownerSkip }
        return nil
    }

    /// The readable field's text up to the typed word and its space (`CommaField`), as for typo fixes. Nil, with the reason
    /// logged: a field whose text cannot be read (terminals, Telegram) is edited from the typed history (decision 54).
    private func tailField(_ boundary: KeyTap.CommaBoundary, kind: WhyLog.Kind) async -> (left: String, position: FieldPosition?)? {
        let line = FieldEdit.currentLine(in: boundary.typed)
        let typed = (line.dropLast().split(separator: " ", omittingEmptySubsequences: false).last ?? "") + " "
        var wait = CommaField(typed: String(typed), at: .now)
        while true {
            let position = FieldPosition.focused(policy)
            let reading: CommaField.Reading
            if let position {
                reading = position.leftOfCaret.map { .text($0) } ?? .missing
            } else {
                // Decision 54: where the text is never readable (a terminal) the typed history is the text; elsewhere AX may
                // answer in a moment.
                reading = FieldPosition.unreadableAllowed(policy) ? .unreadable : .missing
            }
            switch wait.next(reading, at: .now) {
            case .text(let text):
                return (text, position)
            case .unreadable:
                guard !focusMoved() else {
                    fieldSkip(kind, "focus")
                    return nil
                }
                return (boundary.typed, nil)
            case .skip(let reason):
                fieldSkip(kind, reason)
                return nil
            case .again:
                guard (try? await Task.sleep(for: CommaField.every)) != nil else {
                    fieldSkip(kind, "cancelled")
                    return nil
                }
            }
        }
    }

    private func fieldSkip(_ kind: WhyLog.Kind, _ reason: String) {
        timing.debug("\(kind.rawValue, privacy: .public) skip=\(reason, privacy: .public)")
        note(kind, .refused(reason))
    }

    /// The tail fixes of a space wait for its typo job (review 30 delta №1, merge review 29): the tap takes one write per text
    /// state, so the typo, the rarer edit, goes first. A typo written there has its ⌥Z open, and a tail fix would take that
    /// single undo slot: a false typo the owner cannot take back is worse than a missed capital, so the tail of that space
    /// is skipped (`skip=typo-undo`; folding the two edits into one undo is T6.3). Not written, or no typo: the tail goes
    /// on as it was. The wait is bounded by `typoWait` from the space; at the limit the tail goes on, and a typo that comes
    /// later is `stale` (never a second edit of one place). False: skip (reason logged).
    private static let typoWait: Duration = .milliseconds(700)

    /// Build 32: the comma of a space waits for the typo job of that space, for `typoWait` at most. Nil: decide now. A reason: leave
    /// the gaps undecided (they are looked at again at the next space, on the text as it is then).
    private func settleCommaAfterTypo(_ boundary: KeyTap.CommaBoundary) async -> String? {
        guard typoFixes else { return nil }
        while true {
            let verdict = CommaWait.verdict(typoOutcome.resolution(at: boundary.at), expired: ContinuousClock.now >= boundary.at + Self.typoWait)
            switch verdict {
            case .proceed: return nil
            case .skip(let why): return why
            case .wait: break
            }
            guard !Task.isCancelled, (try? await Task.sleep(for: .milliseconds(10))) != nil else { return "cancelled" }
        }
    }

    private func settleAfterTypo(_ boundary: KeyTap.CommaBoundary, kind: WhyLog.Kind) async -> Bool {
        var resolution = typoOutcome.resolution(at: boundary.at)
        while resolution == .wait, ContinuousClock.now < boundary.at + Self.typoWait, !Task.isCancelled {
            guard (try? await Task.sleep(for: .milliseconds(10))) != nil else { break }
            resolution = typoOutcome.resolution(at: boundary.at)
        }
        guard !Task.isCancelled else { fieldSkip(kind, "cancelled"); return false }
        if resolution == .written {
            fieldSkip(kind, "typo-undo")
            return false
        }
        return true
    }

    /// Not undone before (⌥Z), and not made already in this line.
    private func tailAdmits(_ pair: String, run: Int) -> Bool {
        madeTails.sync(run: run)
        return typoRefusals.admits(pair) && madeTails.allows(pair)
    }

    /// T7.2 and T7.3: the rules (`TailRules`), no model, at the space that ends the word they look at. Written like a typo
    /// fix: a place in the typed text, after keys typed meanwhile, only if the tap's stamp is the same (`sameText`), in the
    /// readable field under a hold that checks the field ends with exactly the erased text. ⌥Z restores the old letters.
    private func tail(_ boundary: KeyTap.CommaBoundary) {
        // The phrase has its own capitals; the typography rules go on as they were.
        let capitals = self.capitals && !phraseHandles(boundary.typed)
        guard capitals || typography, let keys else { return }
        // Cheap look at the typed history first: most spaces change nothing, and the field is not read for them.
        let keep: (String) -> Bool = { [weak self] in self?.keepsInTail($0) ?? true }
        guard TailRules.change(left: boundary.typed, capitals: capitals,
                            typography: typographyOn(bundle: NSWorkspace.shared.frontmostApplication?.bundleIdentifier),
                            keepsAsTyped: keep) != nil
        else { return }
        tailTask?.cancel()
        tailTask = Task { [weak self] in
            guard let self else { return }
            self.typoBundle.withLock { $0 = NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
            if let why = self.tailGate(.rules, enabled: capitals || self.typography) {
                return self.fieldSkip(.tail, why)
            }
            guard let (read, position) = await self.tailField(boundary, kind: .tail), !Task.isCancelled else { return }
            // The typo of this space goes first; the tail is decided on the text that results (review 30 delta №1).
            guard await self.settleAfterTypo(boundary, kind: .tail) else { return }
            let left = read, typed = boundary.typed, stamp = boundary.stamp
            guard let change = TailRules.change(left: left, capitals: capitals,
                                                typography: self.typographyOn(bundle: NSWorkspace.shared.frontmostApplication?.bundleIdentifier),
                                                keepsAsTyped: keep) else { return self.fieldSkip(.tail, "no-change") }
            // An undone fix is not made again at the same place of the same field (decision 52, as for typos).
            let key = self.fieldKey(position)
            let scoped = change.scoped(field: key)
            guard self.tailAdmits(scoped.pair, run: boundary.stamp.resets) else { return self.fieldSkip(.tail, "refused") }
            guard let place = CommaPlace(typo: scoped, right: "", typed: typed, dropped: boundary.dropped,
                                         place: key + "|" + scoped.pair) else { return self.fieldSkip(.tail, "stale") }
            if let why = self.tailGate(.rules, enabled: capitals || self.typography) {
                return self.fieldSkip(.tail, why)
            }
            if let why = self.blindWriteBlock(position: position, boundary: boundary, tail: place.tail,
                                              leftWord: TailRules.looksAtLeftWord(pair: change.pair)) {
                return self.fieldSkip(.tail, why)
            }
            keys.commas([place], stamp: stamp, readable: position != nil) { [weak self] why in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        let posted = why == nil
                        let ms = (ContinuousClock.now - boundary.at) / .milliseconds(1)
                        self?.timing.debug("tail written=\(posted, privacy: .public) since-space-ms=\(ms, privacy: .public)")
                        if posted { self?.madeTails.made(scoped.pair) }
                        self?.note(.tail, why.map { .refused($0) } ?? .done)
                    }
                }
            }
        }
    }

    /// Decision 54 (review №1, №3): a typo fix, a tail fix or «?» in a field that cannot be read (a terminal) retypes by the
    /// typed history. Not if the window or element changed since the request (as for commas), and not if the edit would start
    /// inside the first token of a history that does not begin at a known line start. The tap adds: no key at all since the
    /// request (`exact`). Nil where the field is read, or nothing is in the way; else the reason code.
    private func blindWriteBlock(position: FieldPosition?, boundary: KeyTap.CommaBoundary, tail: String,
                                 leftWord: Bool = false) -> String? {
        guard position == nil else { return nil }
        if focusMoved() { return "focus" }
        if !TypoFix.mayEditBlind(typed: boundary.typed, tail: tail, originKnown: boundary.originKnown, leftWord: leftWord) {
            return "blind-start"
        }
        return nil
    }

    /// One decision for the owner's window and, by its code, for the system log, which keeps `notice` for days (`debug` was gone at once,
    /// so that a complaint could not be looked into).
    /// - quiet: for the recording alone: nothing had to be corrected there (`needed`).
    private func note(_ kind: WhyLog.Kind, _ outcome: WhyLog.Outcome, quiet: Bool = false) {
        let code = if case .refused(let reason) = outcome { reason } else { "done" }
        recorder?.add(.note("\(kind.rawValue) \(code)"))
        whyLog.debug("note \(kind.rawValue, privacy: .public) \(code, privacy: .public)")
        if !quiet { tell(kind, outcome) }
    }

    /// The window's and the log's part of `note`; what the tap found itself is in the recording already (`KeyTap.onMiss`).
    private func tell(_ kind: WhyLog.Kind, _ outcome: WhyLog.Outcome) {
        guard WhyLog.isNews(outcome) else { return }
        let front = NSWorkspace.shared.frontmostApplication
        why.add(kind, outcome, app: front?.localizedName ?? "?", at: Date())
        let code = if case .refused(let reason) = outcome { reason } else { "done" }
        whyLog.notice("why kind=\(kind.rawValue, privacy: .public) outcome=\(code, privacy: .public) app=\(front?.bundleIdentifier ?? "?", privacy: .public)")
    }

    /// Reason codes only: `off`, `power`, `pause`, `excluded`, `policy`, `foreign`, `unknown-owner`, `no-job`, `focus`, `blind-start`,
    /// `field-text`, `no-field`, `cancelled`, `decided`, `no-candidates`, `dictionary`, `personal`, `short`, `refused`, `stale`, `yo`.
    private func typoSkip(_ reason: String) {
        timing.debug("typo skip=\(reason, privacy: .public)")
        note(.typo, .refused(reason))
    }

    /// Reason codes only: `policy`, `foreign` (a panel over the app has the keys, T2.1), `code-host`, `no-field` (none
    /// within `CommaField.limit`), `field-text` (the field never showed the typed word), `cancelled` (the next boundary
    /// came first; its own request decides the gaps), `focus` (another window where the text cannot be read), `no-gap`.
    /// KeyTap logs `skip=verify` for the field check under the hold.
    private func commaSkip(_ reason: String) {
        timing.debug("comma skip=\(reason, privacy: .public)")
        note(.comma, .refused(reason))
    }

    /// Decision 47 where the text cannot be read: another window or element of the same app than at the last look.
    /// Ends the typed history there (late: the word being typed is never decided) and the caller gives up.
    @discardableResult
    private func focusMoved() -> Bool { noteFocus(FieldPosition.focusTarget()) }

    @discardableResult
    private func noteFocus(_ target: FocusTarget<AXUIElement>?) -> Bool {
        // A click, a shortcut or an activation the tap reset at since the last look ended the history in time (review
        // T1.2 №8): no second, late reset that would leave the first word undecided.
        guard let target, focus.moved(to: target, same: { CFEqual($0, $1) }, switches: keys?.switches) else {
            return false
        }
        timing.debug("keys reset=focus")
        keys?.fieldChanged(late: true, by: focus.windowMoved ? "another-window" : "another-element", moved: focus.windowMoved ? "window" : nil)
        return true
    }

    /// The gaps to decide: at a space every undecided gap with two words or more to its right and, after `.?!`,
    /// the sentence's gaps; at Enter the sentence's gaps. Admitted by the ledger, oldest first.
    private func commaGaps(at end: TypingComma.SentenceEnd?, left: String, place: String, run: Int,
                           line: Int) -> [TypingComma] {
        ledger.sync(line: line, run: run)
        let afterSign = end == nil && Self.endsSentence(left)
        let finished = end != nil || afterSign
        let skips = { [ledger] (prefix: String) in ledger.skips(place + "|" + prefix, finished: finished) }
        var gaps = end == nil ? TypingComma.candidates(left: left, decided: skips) : []
        if let sentence = end ?? (afterSign ? .sign : nil) {
            gaps += TypingComma.sentence(left: left, end: sentence, decided: skips)
                .filter { gap in !gaps.contains { $0.prefix == gap.prefix } }
        }
        return gaps.filter { ledger.admits(place + "|" + $0.prefix, next: $0.next, finished: finished) && !besideOtherLayout($0) }
            .sorted { $0.prefix.count < $1.prefix.count }
    }

    /// «Раскладка» is off and a word at the gap is one of the other layout: no comma there, now or later in the line.
    private func besideOtherLayout(_ gap: TypingComma) -> Bool {
        guard !layoutFixes else { return false }
        return [gap.prefix.split(separator: " ").last, gap.tail.split(separator: " ").first]
            .contains { $0.map { leftInOtherLayout(String($0)) } ?? false }
    }

    /// The space after `.?!`: the sentence is finished.
    private static func endsSentence(_ left: String) -> Bool {
        left.hasSuffix(" ") && left.dropLast().last.map { ".?!".contains($0) } == true
    }

    /// Enter, decision 50: the sentence's gaps in one model call within the hold, nearest the end first; past
    /// `until` the rest stay undecided. Declined gaps are decided for this run.
    private func commaEdit(at end: TypingComma.SentenceEnd, left: String, place: String, run: Int, line: Int,
                           until: ContinuousClock.Instant? = nil) async -> (edit: KeystrokeEdit, places: [String])? {
        var gaps = commaGaps(at: end, left: left, place: place, run: run, line: line)
        guard !gaps.isEmpty else { return nil }
        gaps.reverse()
        let start = ContinuousClock.now
        guard let scores = try? await session.commaScores(gaps.map(\.lines), until: until, enter: true), !Task.isCancelled else {
            return nil
        }
        let scored = Array(gaps.prefix(scores.count))
        let chosen = zip(scored, scores).filter { $0.0.decide($0.1, again: ledger.isDoubtful(place + "|" + $0.0.prefix)) }.map(\.0)
        ledger.decide(scored.filter { gap in !chosen.contains(gap) }.map { place + "|" + $0.prefix })
        timing.debug("comma gaps=\(gaps.count, privacy: .public) scored=\(scored.count, privacy: .public) chosen=\(chosen.count, privacy: .public) ms=\((ContinuousClock.now - start) / .milliseconds(1), privacy: .public)")
        guard let edit = TypingComma.edit(chosen) else { return nil }
        let places = chosen.map { place + "|" + $0.prefix }
        // For the ⌥Z after Enter: a refusal needs the words after the gap.
        ledger.wrote(places, next: chosen.map(\.next))
        return (edit, places)
    }

    /// The field a comma place belongs to: process, window (element and title), document and text element; where the
    /// text is not readable, the app and its focused window and element (`FocusWatch.place`). Two TextEdit documents or
    /// two Terminal windows never share one (synthetic runs G9 and 2026-12-16-1703, ⌥Z scenarios).
    private func fieldKey(_ position: FieldPosition?) -> String {
        guard let position else {
            return focus.place(pid: NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0, hash: { Int(bitPattern: CFHash($0)) })
        }
        let title = position.windowTitle ?? ""
        return "\(position.pid)|\(CFHash(position.window))|\(title)|\(position.document ?? "")|\(CFHash(position.field))"
    }

    /// Decision 48: double Shift undoes the automatic layout edit while it can be undone; otherwise it converts
    /// the last word (before the caret, or before one space with it) and switches the layout. Repeating it
    /// converts back. The field is read now: by AX, or from the typed history where the text is not readable.
    private func doubleShift(typed: String, stamp: TapStamp, undoArmed: Bool) {
        // T2.1: neither an undo nor a conversion goes to a panel over the app.
        guard let keys, focusOwned(manual: true) else { return }
        // Decision 47: the typed history (an undo, a conversion) only in the window it was typed in.
        if FieldPosition.focused(policy) == nil, FieldPosition.unreadableAllowed(policy), focusMoved() { return }
        switch DoubleShift.action(undoArmed: undoArmed, bundle: NSWorkspace.shared.frontmostApplication?.bundleIdentifier) {
        case .none:
            return
        case .undo:
            keys.undoNow()
        case .convert:
            if let position = FieldPosition.focused(policy), position.selection.length > 0 {
                // Decision 54 (review №4): a selection in the address bar is Chrome's completion, not the owner's: left alone. So is one in a
                // field whose list is open.
                if position.inToolbar || position.isExpanded { return }
                // К2, as in Punto: the selection as a whole, typed over it, then the layout. Read in full and read
                // again right before the write; anything else leaves it alone.
                let selected = position.selectedText
                guard let edit = LayoutCommand.edit(left: "", selected: selected,
                                                    selectionLength: position.selection.length,
                                                    convert: { BoundaryDecision.convert($0) }),
                      let fresh = FieldPosition.focused(policy), fresh.samePosition(as: position),
                      fresh.selectedText == selected else { return }
                keys.command(edit, stamp: stamp)
                return
            }
            guard let field = BoundaryDecision.field(policy) else { return }
            let left: String = switch field.text {
            case .read(let text): text
            case .unreadable: typed
            }
            guard let edit = LayoutCommand.edit(left: left, convert: { BoundaryDecision.convert($0) }) else { return }
            keys.command(edit, stamp: stamp)
        }
    }

    private func undoChanged(_ event: KeyTap.UndoEvent) {
        switch event {
        case .armed(_, let began):
            // Decision 48: no panel. A late reply for another boundary may have replaced `keyEdit`.
            guard let keyEdit, keyEdit.began == began else { return }
            undoExpiry?.cancel()
            undoExpiry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { return }
                self?.keys?.disarmUndo()
            }
        case .disarmed:
            hideUndo()
        case .undone(let restored, let original):
            hideUndo()
            // T5.2: the owner undid our layout edit: the word the tap undid is theirs, at the second undo (build 34).
            if let word = PersonalWordPolicy.learnedOnUndo(restored: restored, original: original) { learnUndone(word) }
            // The rejection is for the edit `keyEdit` names; an undo of another word (after Enter) is not it.
            if restored, let keyEdit, PersonalWordPolicy.sameEdit(undone: original ?? "", edited: keyEdit.original), let position = keyEdit.position,
               let offset = keyEdit.offset {
                keyRejection = (position, RejectedEdit(offset: offset, original: keyEdit.original),
                                .now.advanced(by: .seconds(30)))
            }
        }
    }

    private func hideUndo() {
        undoExpiry?.cancel()
        undoExpiry = nil
    }

}
