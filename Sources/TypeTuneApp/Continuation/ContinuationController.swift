// Continuations on the screen (T8.1, T8.2, T8.3, T8.4) from the app's side: when to ask the engine, what to show where,
// when to take it away. The keys are the tap's (`ContinuationTapHook`, called from `KeyTap`); this class tells the hook what
// is on the screen and hears from it what the keys did. It reads AX only on the main thread, one field at a time.
// It never writes into a field: an accepted text is posted by the tap (`KeyTap.continuationKey`).
import AppKit
import ApplicationServices
import Carbon
import Decisions
import OSLog
import Workbench

@MainActor
final class ContinuationController {
    static let enabledKey = "inlineContinuations.v1"
    static let lengthKey = "continuationLength.v1"
    static let delayKey = "continuationDelay.v1"
    static let withinWordsKey = "continuationWithinWords.v1"
    static let fromKeyKey = "offerFromKey.v1"

    let hook = ContinuationTapHook()
    private let session: WorkbenchSession
    private let window = ContinuationWindow()
    private let log = Logger(subsystem: "dev.typetune.workbench", category: "Continuation")
    private var gate = PresentationGate()
    private var hints = AppHintTracker()
    private var task: Task<Void, Never>?
    private var ticket = 0
    private var scrollMonitor: Any?
    private var scrolled = false
    private var historyLines: [String] = []
    private var frequent: FrequentPhrases?
    private var historyRead: ContinuousClock.Instant?
    private var historyReading = false
    /// Delta №2: «Очистить историю» makes a read already in flight stale; its answer is dropped.
    private var historyGeneration = 0
    private let clock = ContinuousClock()
    private let epoch = ContinuousClock.now

    /// What is on the screen: where it was decided and what the caret has to read now.
    private struct Shown {
        var position: FieldPosition
        var anchor: Int
        var text: String
        var host: ContinuationHost
        /// What stood before the caret when it was offered.
        var left = ""
        var misses = 0
        /// `hook.mutations` at the last look that missed the caret.
        var missedAt = 0
        var style: ContinuationTextStyle
        /// `hook.mutations` at the last look that found the caret where it had to be (review №3).
        var mutations = 0
        /// Caret and length of the field at the last look that found the caret where it had to be.
        var lastCaret = 0
        var lastCount = 0
        /// The page's host, read once at the offer: it does not change while the suggestion stands.
        var urlHost: String?
    }
    private var shown: Shown?
    private var lastScan: ContinuousClock.Instant?
    /// The last key of the user's (`keyTyped`), for the 10 s limit of a suggestion.
    private var lastKey: ContinuousClock.Instant?
    /// The last look at the field the controller took part in: a typed letter is a caret that moved a little.
    private var seen: (position: FieldPosition, caret: Int, count: Int)?
    /// After a whole suggestion was taken nothing new is asked for until a key of the user's comes.
    private var quiet = false
    /// TypeTune's own correction took the suggestion away, or the request for it: asked again at the next look (`corrected`).
    private var again = false
    private var conflictSeen = false

    /// The switch (`inlineContinuations.v1`, on by default).
    private(set) var enabled: Bool
    private(set) var settings: CompletionUserSettings
    /// `offerFromKey.v1`, on by default: `OfferFromKey`. Off: as in build 51.
    private(set) var fromKey: Bool
    /// Gives the typing history for examples and frequent phrases (`HistoryRecorder`), when the owner keeps one.
    var historySource: ((@escaping @Sendable ([String]) -> Void) -> Void)?
    var power: (() -> Bool)?
    /// Shown, or the reason it was not, for «Почему не исправлено» (build 34).
    var onOutcome: ((WhyLog.Outcome) -> Void)?
    /// How a shown one ended (a code of `WhyLog`) and for how many ms it stood; no word of it (`ContinuationRules.ended`). The outcomes are those of Pretype's
    /// `SuggestionJournal` (MIT), which writes them with the text.
    var onEnd: ((_ code: String, _ ms: Int) -> Void)?
    /// When the one on the screen appeared.
    private var offeredAt: ContinuousClock.Instant?

    private func skip(_ why: String) {
        log.debug("skip why=\(why, privacy: .public)")
        onOutcome?(.refused(why))
    }

    /// It is on the screen.
    private func offered() {
        if offeredAt != nil { ended(why: "replaced") }
        offeredAt = clock.now
        onOutcome?(.done)
    }

    /// From the last key to now, ms: how long a suggestion was in coming.
    private var waited: Int { keyAt.map { Int((clock.now - $0) / .milliseconds(1)) } ?? -1 }

    private func ended(why: String) {
        guard let at = offeredAt else { return }
        offeredAt = nil
        let (how, took) = hook.ended
        let code = ContinuationRules.ended(how, took: took, why: why), ms = Int((clock.now - at) / .milliseconds(1))
        log.debug("ended \(code, privacy: .public) ms=\(ms, privacy: .public)")
        onEnd?(code, ms)
    }
    var policy: (() -> FieldPolicy)?

    private let sandbox = ProcessInfo.processInfo.environment["TYPETUNE_SANDBOX"].map { !$0.isEmpty } ?? false
    private var stub: String? {
        sandbox ? ProcessInfo.processInfo.environment["TYPETUNE_CONTINUATION_STUB"].flatMap { $0.isEmpty ? nil : $0 } : nil
    }
    private var hostOverride: ContinuationHost? {
        guard sandbox else { return nil }
        switch ProcessInfo.processInfo.environment["TYPETUNE_CONTINUATION_HOST"] {
        case "code"?: return .terminalOrCode
        default: return nil
        }
    }

    init(session: WorkbenchSession) {
        self.session = session
        let defaults = UserDefaults.standard
        enabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        fromKey = defaults.object(forKey: Self.fromKeyKey) as? Bool ?? true
        settings = CompletionUserSettings(
            length: defaults.string(forKey: Self.lengthKey).flatMap(CompletionLength.init(rawValue:)) ?? .medium,
            delayMilliseconds: CompletionUserSettings.pause(owner: defaults.object(forKey: Self.delayKey) as? Int, fromKey: fromKey),
            completeWithinWords: defaults.object(forKey: Self.withinWordsKey) as? Bool ?? true)
        herdr.landed = { [weak self] in self?.readAhead(self?.herdr.conversation?.prompt(typed: "")) }
        screen.landed = { [weak self] in self?.readAhead(self?.screen.text.map { ScreenText.prompt(block: $0, typed: "") }) }
        hook.onChange = { [weak self] change in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.changed(change) } }
        }
    }

    // MARK: Switches

    func setEnabled(_ value: Bool) {
        enabled = value
        UserDefaults.standard.set(value, forKey: Self.enabledKey)
        if !value { reset() }
    }

    func setFromKey(_ value: Bool) {
        reset()
        fromKey = value
        UserDefaults.standard.set(value, forKey: Self.fromKeyKey)
        settings = CompletionUserSettings(length: settings.length, delayMilliseconds: CompletionUserSettings.pause(owner: UserDefaults.standard.object(forKey: Self.delayKey) as? Int, fromKey: value),
                                          completeWithinWords: settings.completeWithinWords)
    }

    func setLength(_ value: CompletionLength) {
        settings.length = value
        UserDefaults.standard.set(value.rawValue, forKey: Self.lengthKey)
        reset()
    }

    func setDelay(_ value: Int) {
        settings = CompletionUserSettings(length: settings.length, delayMilliseconds: value,
                                          completeWithinWords: settings.completeWithinWords)
        UserDefaults.standard.set(settings.delayMilliseconds, forKey: Self.delayKey)
    }

    func setWithinWords(_ value: Bool) {
        settings.completeWithinWords = value
        UserDefaults.standard.set(value, forKey: Self.withinWordsKey)
        reset()
    }

    // MARK: From the poll

    /// Every poll that read a field the owner may type in (after the checks of `SystemMode.tick`).
    func observe(_ position: FieldPosition, owned: Bool) {
        guard enabled, owned, power?() != false, session.model != nil, !session.isPaused else { reset(); return }
        // The address bar: no suggestion, no keys (review №2).
        if position.inToolbar { seen = nil; screen.forget(); reset(); return }
        looked = nil
        let caret = position.selection.location
        lookAtPage(position, caret: caret)
        defer { seen = (position, caret, position.count) }
        if var current = shown {
            if !hook.current.visible || !current.position.sameField(as: position) || position.selection.length != 0 {
                // A key ended it (a letter that is not from the suggestion starts the next request below), or the field moved.
                hideWindow(why: "field")
            } else {
            let remaining = hook.current.remaining
            let expected = ContinuationRules.expectedCaret(anchor: current.anchor, shown: current.text, remaining: remaining)
            if caret != expected {
                // The hook changed the suggestion since the last good look (a matching letter, a word): AX may not have
                // published the caret yet, a second look decides. Otherwise the app moved the caret itself (autocorrect,
                // paired brackets, dictation): the suggestion is stale now and goes at once (review №3).
                // Delta №5: the lag is tolerated only when it looks like one: the caret is between the last good place and the
                // expected one, and the field grew by exactly that much (a clean insertion at the caret, nothing to its right).
                // Another tap or letter since the last miss: the field is late again, not lost (review 43).
                current.misses = current.missedAt == hook.mutations ? current.misses + 1 : 1
                current.missedAt = hook.mutations
                shown = current
                let cleanLag = caret >= current.lastCaret && caret < expected &&
                    position.count - current.lastCount == caret - current.lastCaret
                if hook.mutations == current.mutations || !cleanLag || current.misses >= 2 { hideWindow(why: "caret") }
                return
            }
            current.misses = 0
            current.mutations = hook.mutations
            current.lastCaret = caret
            current.lastCount = position.count
            current.position = position
            shown = current
            refresh(position, remaining: remaining, scan: true)
            return
            }
        }
        guard let before = seen, before.position.sameField(as: position), position.selection.length == 0 else {
            task?.cancel()
            again = false
            return
        }
        if again {
            again = false
            if typedLately, !quiet { schedule(for: position) }
            return
        }
        let moved = caret - before.caret
        // The caret moved because a suggestion was taken whole: that is not typing.
        if moved != 0, quiet { quiet = false; return }
        // One to a few letters typed since the last look, nothing else changed: a pause in typing is coming.
        guard moved >= 1, moved <= 8, position.count - before.count == moved else { return }
        schedule(for: position)
    }

    /// A suggestion is on the screen: the poll keeps its typing period (`SystemMode.pollBusy`).
    var isShowing: Bool { shown != nil || terminal != nil }

    /// «Очистить историю», the history switched off: nothing of it stays in memory (review №5).
    func invalidateHistory() {
        historyLines = []
        kept.forget()
        frequent = nil
        historyRead = nil
        historyReading = false
        historyGeneration &+= 1
    }

    /// No readable field, nothing allowed, the app is excluded: nothing is shown.
    func fieldLost() {
        seen = nil
        termSeen = nil
        herdr.forget()
        screen.forget()
        again = false
        reset(.away)
    }

    /// A correction of ours was written: a comma, a typo, a capital. The text left of the caret is another one now, so that what was asked for or shown is gone; before,
    /// nothing new was asked until the next key, and with a correction at every second or third space there was seldom a suggestion at all.
    func corrected() { again = true }

    private var typedLately: Bool { lastKey.map { clock.now - $0 < .milliseconds(1500) } ?? false }

    /// A key of the user's: what is being asked for is stale (and the model is free for the layout decision). Not where the key asks: a letter may go on with it.
    func keyTyped(letter: Bool = false) {
        (lastKey, keyAt) = (clock.now, clock.now)
        ahead?.cancel()
        if looked != nil, !asking.pressed(letter: letter) { return }
        takeBack()
    }

    /// The question is over; its model stops at the next token (`LocalModel.phrase`, `checkCancellation`).
    private func takeBack() {
        task?.cancel()
        ticket &+= 1
        asking.stop()
    }

    /// A correction is being decided: the model's time is its own, 174 ms a step alone and 223 with questions beside it (2026-12-28).
    func makeWay() { if fromKey { takeBack() } }

    func reset(_ how: ContinuationTapHook.Ending = .hidden) {
        takeBack()
        looked = nil
        kept.forget()
        hook.reset(how)
        if shown != nil || terminal != nil || window.isVisible { hideWindow(why: "reset") }
    }

    // MARK: Keys told us

    private func changed(_ change: ContinuationTapHook.Change) {
        switch change {
        case .hidden, .dismissed:
            if hook.ended.how == .other { asking.missed() }
            takeBack()
            hideWindow(why: change == .dismissed ? "esc" : "key")
        case .shortened:
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(30))
                self?.refreshNow()
            }
        case .accepted(let text, let remaining):
            gate.noteAcceptance(now: now())
            log.debug("accepted units=\(text.utf16.count, privacy: .public) left=\(remaining.utf16.count, privacy: .public)")
            again = false
            asking.note(typedNow?())
            if remaining.isEmpty { quiet = true; hideWindow(why: "accepted") }
            else {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(60))
                    self?.refreshNow()
                }
            }
        }
    }

    /// After a key of ours or the user's moved the caret: look again once AX shows the caret where it must be (a few tries,
    /// 40 ms apart), so that the window never jumps back to a caret that has not moved yet.
    private func refreshNow(attempt: Int = 0) {
        if terminal != nil { refreshTerminal(); return }
        guard let current = shown, hook.current.visible, let policy = policy?(), let live = FieldPosition.focused(policy),
              current.position.sameField(as: live) else { return }
        let remaining = hook.current.remaining
        let expected = ContinuationRules.expectedCaret(anchor: current.anchor, shown: current.text, remaining: remaining)
        guard live.selection.location == expected else {
            if attempt < 4 {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(40))
                    self?.refreshNow(attempt: attempt + 1)
                }
            }
            return
        }
        // The good look is noted here too (Delta №5); no search for lists on a key's behalf (Delta №1).
        var updated = current
        updated.mutations = hook.mutations
        updated.lastCaret = live.selection.location
        updated.lastCount = live.count
        updated.misses = 0
        shown = updated
        refresh(live, remaining: remaining, scan: false)
    }

    // MARK: Asking

    private func now() -> Double { Double((clock.now - epoch) / .milliseconds(1)) / 1000 }

    private func schedule(for position: FieldPosition) {
        task?.cancel()
        ticket &+= 1
        let mine = ticket
        let delay = pause
        log.debug("request scheduled delay=\(delay, privacy: .public)")
        task = Task { @MainActor [weak self] in
            var asked = false
            do {
                if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
                try await self?.afterCorrection()
                asked = true
                try await self?.generate(for: position, ticket: mine)
            } catch {
                self?.failed(error, asked: asked)
            }
        }
    }

    /// - asked: false while the pause in the typing was waited for: a key there is just the next letter, at almost every key, and says nothing.
    private func failed(_ error: Error, asked: Bool) {
        guard error is CancellationError else { log.debug("request failed"); return skip("no-answer") }
        if asked { skip("cancelled") }
    }

    private func generate(for position: FieldPosition, ticket mine: Int) async throws {
        guard ticket == mine else { return skip("stale") }
        // Before anything is read: a key that comes after this makes the suggestion stale (review №2).
        let sequence = hook.sequence
        // The field may show the last letter only while the space or the sign after it is held for a correction.
        if fromKey, typedNow?() == nil { return skip("key-meanwhile") }
        // With the short pause the look that saw the letter is 20 ms old and no key came since: a whole one more for every letter would hold up the main thread. The caret is read again below.
        guard let policy = self.policy?(), let live = fromKey ? position : FieldPosition.focused(policy) else { return skip("no-field") }
        guard live.sameEditor(as: position), live.selection == position.selection, live.selection.length == 0,
              live.selection.location > 0 else { return skip("moved") }
        guard let context = live.completionContext(leftLength: min(live.selection.location, CompletionPrompt.fieldLimit))
        else { return skip("no-context") }
        guard ContinuationRules.mayOffer(right: context.right, inToolbar: live.inToolbar) else { return skip("inside-word") }
        // Delta №3: before the model works, not after.
        guard !ContinuationAX.fieldHasList(live.field) else { return skip("field-has-list") }
        let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let host = hostOverride ?? ContinuationRules.host(bundle: bundle)
        let left = context.left
        guard let trigger = CompletionTrigger.analyze(left: left, minPrefix: settings.minPrefix()) else {
            return skip("trigger")
        }
        let (text, why) = try await produce(left: left, trigger: trigger, prompt: screen.text.map { ScreenText.prompt(block: $0, typed: left) })
        guard ticket == mine, !Task.isCancelled else { return skip("cancelled") }
        guard let text, !text.isEmpty else { return skip(why) }
        guard text.count <= 120 else { return skip("long-offer") }
        // Nothing moved while the model worked.
        guard let again = FieldPosition.focused(policy), again.samePosition(as: live) else { return skip("moved-meanwhile") }
        present(text, at: again, context: context, host: host, bundle: bundle, sequence: sequence)
    }

    /// The text to offer after `left`: a frequent phrase of the owner's, else the model's words cut by the gate. nil: nothing, and why (a code of `WhyLog`).
    /// - history: false where a passphrase may be typed (a terminal whose text cannot be read): nothing typed before is offered then.
    /// - prompt: with what the owner answers at its head; nil: the field alone.
    private func produce(left: String, trigger: CompletionTrigger, history: Bool = true, prompt talk: String? = nil) async throws -> (text: String?, why: String) {
        let rules = session.offerModel == nil ? settings.policy() : settings.policy().forBaseModel
        refreshHistoryIfNeeded()
        var text: String?, why = "nothing-to-show"
        if let stub {
            text = stub
        } else if history, let phrase = frequent?.suggest(left: left, maxWords: rules.maxWords), CompletionGate.isSafePhrase(phrase) {
            text = phrase
        } else {
            // Gemma writes the app's name into the text («версия приложения Herdr») and is right less often with it: 163 letters of 100 places, not 205.
            let app = session.phraseModel == nil && session.offerModel == nil ? NSWorkspace.shared.frontmostApplication?.localizedName : nil
            let prompt = talk ?? CompletionPrompt.build(field: left, app: app, examples: history ? examples(for: left) : [])
            let start = clock.now
            let words = try await session.phrase(prompt: prompt, trigger: trigger, maxWords: rules.maxWords,
                                                 stopBelow: min(rules.firstWordMin, rules.nextWordMin))
            try Task.checkCancellation()
            let ms = (clock.now - start) / .milliseconds(1)
            switch CompletionGate.decide(words, policy: rules) {
            case .show(let shownText): text = shownText
            case .hide(let reason): why = reason.code
            }
            log.debug("phrase words=\(words.count, privacy: .public) shown=\(text != nil, privacy: .public) ms=\(ms, privacy: .public) talk=\(talk?.count ?? 0, privacy: .public)")
        }
        return (text, why)
    }

    private func examples(for left: String) -> [String] {
        fromKey ? kept.examples(history: historyLines, field: left) : CompletionPrompt.examples(history: historyLines, field: left)
    }
    private var kept = KeptExamples()

    // MARK: Asked by the key (`OfferFromKey`)

    private var asking = OfferFromKey()
    private var pause: Int { CompletionUserSettings.pause(owner: UserDefaults.standard.object(forKey: Self.delayKey) as? Int, fromKey: fromKey, missed: asking.hasMissed) }
    /// The line the poll looked at last, where the field cannot be read: the owner's, and no secret one. A key asks only there, and reads nothing itself.
    private var looked: (pid: pid_t, run: Int, at: ContinuousClock.Instant)? { didSet { if looked == nil { screenRead = nil } } }
    /// The last key of the user's: `lastKey` moves with a question too.
    private var keyAt: ContinuousClock.Instant?
    /// The typed line as the tap has it (`KeyTap.typedNow`).
    var typedNow: (() -> OfferFromKey.Typed?)?
    /// The phrase model works on a correction (`SystemMode.phraseTask`).
    var correcting: (() -> Bool)?

    /// A key came through, or a correction was written (`KeyTap.onTyped`).
    func typed(_ now: OfferFromKey.Typed, edited: Bool) {
        guard fromKey else { return }
        // It stands: the letter is its own.
        if terminal != nil { return asking.note(now) }
        // While one types the poll looks every 180 ms; after a pause the first letter waits for the look it wakes.
        if asking.typed(now, recent: looked.map { clock.now - $0.at < .milliseconds(400) } ?? false, edited: edited) { ask() }
    }

    private func ask() {
        guard let pid = looked?.pid else { return }
        task?.cancel()
        ticket &+= 1
        let mine = ticket, delay = pause
        task = Task { @MainActor [weak self] in
            var asked = false
            do {
                if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
                try await self?.afterCorrection()
                guard let self, let now = self.typedNow?(), self.asking.asks(now) else { return }
                asked = true
                try await self.generateTerminal(typed: now.tail.text, pid: pid, ticket: mine)
            } catch {
                self?.failed(error, asked: asked)
            }
            if let self, self.ticket == mine { self.asking.over() }
        }
    }

    private func afterCorrection() async throws {
        while fromKey, correcting?() == true { try await Task.sleep(for: .milliseconds(10)) }
    }

    /// The text of a terminal that gives it. A question for every letter takes the one read within the second; what is shown is checked on a new one (`fresh`).
    private func terminalText(pid: pid_t, fresh: Bool = false) -> String? {
        guard fromKey else { return ContinuationAX.terminalText(pid: pid) }
        if !fresh, let kept = screenRead, kept.pid == pid, kept.run == looked?.run, clock.now - kept.at < .seconds(1) { return kept.text }
        let text = ContinuationAX.terminalText(pid: pid)
        screenRead = ScreenRead(pid: pid, run: looked?.run, text: text, at: clock.now)
        return text
    }
    private struct ScreenRead {
        let pid: pid_t, run: Int?, text: String?, at: ContinuousClock.Instant
        /// Read through once: 20 ms.
        lazy var talk = text.flatMap { Conversation(screen: $0) }
    }
    private var screenRead: ScreenRead?

    // MARK: What one answers (decisions 67 and 68)

    /// The head of the prompt is read before the letters need it (`LocalModel.held`): the first suggestion of a message does not wait for it.
    /// nil: the conversation is over, and the model forgets it.
    private func readAhead(_ head: String?) {
        ahead?.cancel()
        guard session.offerModel != nil, let trigger = CompletionTrigger.analyze(left: "да ", minPrefix: 2) else { return }
        let reading = Task { _ = try? await session.phrase(prompt: head ?? " ", trigger: trigger, maxWords: 0, stopBelow: 1) }
        // A key may stop the reading, not the forgetting.
        ahead = head == nil ? nil : reading
    }

    /// «Разговор с экрана» switched off.
    func forgetScreen() { screen.forget() }

    private func lookAtPage(_ position: FieldPosition, caret: Int) {
        guard let app = ScreenText.app(NSWorkspace.shared.frontmostApplication?.bundleIdentifier), app != .telegram else { return screen.forget() }
        let reason: ScreenTalk.Reason
        if let before = seen, before.position.sameField(as: position) {
            guard caret != before.caret, position.count != before.count else { return }
            reason = before.caret == 0 && caret > 0 ? .firstLetter : .typing
        } else { reason = .entered }
        screen.refresh(reason) { [weak self] in
            guard let self, let policy = self.policy?(), let live = FieldPosition.focused(policy), live.sameField(as: position), !live.inToolbar,
                  let page = app == .site ? ContinuationAX.page(around: live.field, in: live.window) : ContinuationAX.page(of: live.window), ScreenText.reads(app, host: page.host),
                  let window = ContinuationAX.frame(of: live.window), let field = ContinuationAX.frame(of: live.field), app != .site || window.contains(field) else { return nil }
            let chat = ScreenText.isChat(host: page.host)
            let typed = live.completionContext(leftLength: min(live.selection.location, 2000))?.left ?? ""
            return .init(pid: live.pid, window: .init(frame: window, title: ContinuationAX.title(of: live.window)), field: chat ? field : nil,
                         caret: chat ? nil : ContinuationAX.caret(of: live).rect ?? field, top: page.top, typed: typed)
        }
    }

    private func telegramLook(pid: pid_t) -> ScreenTalk.Look? {
        guard let (mark, window) = systemCaret.place(pid: pid) else { return nil }
        // The name of the chat stands in the top 56 pt.
        return ScreenText.telegramField(mark: mark, window: window).map { .init(pid: pid, window: .init(frame: window), field: $0, caret: nil, mark: mark.offsetBy(dx: -window.minX, dy: -window.minY), top: window.minY + 56, typed: termSeen?.text ?? "") }
    }

    // MARK: Terminals (decision 54)

    /// What is on the screen in a terminal: there is no caret and no text to read, so the context is what the tap typed
    /// since the last reset (`KeyTap.typedText`) and the suggestion is a card under the focused element.
    private struct Terminal { var pid: pid_t; var style: ContinuationTextStyle; var left: String; var text: String; var line: CGRect? }
    private var terminal: Terminal?
    private var termSeen: TypedTail?
    private let systemCaret = SystemCaret()
    private let herdr = HerdrScreen()
    private let screen = ScreenTalk()
    private var ahead: Task<Void, Never>?
    private var termPid: pid_t?

    /// A poll in a listed terminal (the field cannot be read). `typed`: the tap's text of the line, `owned`: as for `observe`.
    func observeTerminal(typed: TypedTail, owned: Bool, pid: pid_t) {
        guard enabled, owned, power?() != false, session.model != nil, !session.isPaused, !IsSecureEventInputEnabled() else {
            termSeen = nil
            reset()
            return
        }
        let fresh = termPid != pid || typed.isNew(after: termSeen)
        let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if bundle == HerdrScreen.bundle {
            if !typed.text.isEmpty { herdr.refresh(fresh: fresh) }
        } else { herdr.forget() }
        if ScreenText.app(bundle) == .telegram {
            // Another message may be for another chat: what was read goes at once. It is read again when there are letters to find in the picture (`ScreenText.above`).
            if fresh { screen.forget() }
            if typed != termSeen, ScreenText.findable(typed.text) {
                screen.refresh(fresh || !ScreenText.findable(termSeen?.text ?? "") ? .firstLetter : .typing) { [weak self] in self?.telegramLook(pid: pid) }
            }
        } else { screen.forget() }
        defer { termSeen = typed; termPid = pid; seen = nil }
        looked = fromKey ? (pid, typed.run, clock.now) : nil
        if let read = screenRead, clock.now - read.at > .seconds(1) { screenRead = nil }
        if let current = terminal {
            if !hook.current.visible || current.pid != pid { hideWindow(why: "field") } else { refreshTerminal(); return }
        }
        if fromKey {
            (again, quiet) = (false, false)
            if asking.looked(typed) { ask() }
            return
        }
        let after = again && typedLately && termPid == pid
        again = false
        // The line grew because a suggestion was taken whole: that is not typing.
        if quiet, typed != termSeen { quiet = false; return }
        guard let before = termSeen, after || typed.grew(from: before) else { return }
        task?.cancel()
        ticket &+= 1
        let mine = ticket
        let delay = settings.delayMilliseconds
        task = Task { @MainActor [weak self] in
            var asked = false
            do {
                if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
                asked = true
                try await self?.generateTerminal(typed: typed.text, pid: pid, ticket: mine)
            } catch {
                self?.failed(error, asked: asked)
            }
        }
    }

    private func generateTerminal(typed asked: String, pid: pid_t, ticket mine: Int) async throws {
        var typed = asked
        var sequence = hook.sequence   // before anything is read (review №2)
        lastKey = clock.now
        guard ticket == mine, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let trigger = CompletionTrigger.analyze(left: typed, minPrefix: settings.minPrefix()) else {
            return skip("terminal-trigger")
        }
        // Where the terminal's last line asks for a password or passphrase, what is typed is that secret: no offer.
        // Where the text cannot be read (Herdr, Telegram) two words must be typed first (decision 56).
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let area = terminalText(pid: pid)
        var tail = area.map(ContinuationAX.lastLine)
        // Decision 67: above an agent's box stands what is being answered; it is told from a password prompt by its shape.
        let talk = front == HerdrScreen.bundle ? herdr.conversation?.prompt(typed: typed) : ScreenText.app(front) == .telegram ? screen.text.map { ScreenText.prompt(block: $0, typed: typed) }
            : fromKey ? screenRead?.talk?.prompt(typed: typed) : area.flatMap { Conversation(screen: $0)?.prompt(typed: typed) }
        if let tail {
            if ContinuationRules.asksForSecret(lastLine: tail) { return skip("secret-prompt") }
        } else if talk == nil || front != HerdrScreen.bundle, !ContinuationRules.mayOfferBlind(typed: typed) {
            // An agent's box is no place for a password; Telegram has a passcode of its own (review 49).
            return skip("one-word")
        }
        var (text, why) = try await produce(left: typed, trigger: trigger, history: tail != nil || !HostFieldPolicy.isTerminal(front ?? ""), prompt: talk)
        // A card away from the caret is not worth a look for one or two letters.
        guard ticket == mine, !Task.isCancelled else { return skip("cancelled") }
        if fromKey {
            // In this order: a key after the first line is refused by `present`, one before it by `typedNow`.
            sequence = hook.sequence
            let now = typedNow?()
            switch asking.answer(text, now: now) {
            case .show(let rest): (text, typed) = (rest, now?.tail.text ?? typed)
            case .again:
                skip(text == nil ? why : "key-meanwhile")
                return ask()
            case .nothing: if text != nil { return skip("key-meanwhile") }
            }
            if text != nil {
                let now = terminalText(pid: pid, fresh: true).map(ContinuationAX.lastLine)
                if let why = ContinuationRules.refusal(asked: tail, now: now) { return skip(why) }
                tail = now
            }
        }
        guard let text, !text.isEmpty else { return skip(why) }
        guard text.count >= 3, text.count <= 120 else { return skip(text.count < 3 ? "short-offer" : "long-offer") }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, !IsSecureEventInputEnabled() else { return skip("moved-meanwhile") }
        let style = ContinuationTextStyle(font: .systemFont(ofSize: 14), color: nil)
        // Once for a suggestion: the list of all windows takes 2 ms.
        let line = ContinuationAX.focusedFrame(pid: pid).flatMap { systemCaret.line(pid: pid, in: $0) }
        // What a terminal hides (a passphrase) the card does not show: the last word must stand in the terminal's text, or, where that cannot be read,
        // the line must read as a Russian phrase.
        let word = typed.split(whereSeparator: \.isWhitespace).last ?? ""
        let left = tail.map { $0.contains(word) } ?? PhraseFix.handles(FieldEdit.currentLine(in: typed)) ? typed : ""
        guard let presentation = terminalPresentation(text: text, left: left, pid: pid, line: line) else {
            return skip("terminal-geometry")
        }
        let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        guard hook.present(text: text, host: ContinuationRules.host(bundle: bundle), bundle: bundle, ifSequence: sequence) else {
            return skip("key-meanwhile")
        }
        terminal = Terminal(pid: pid, style: style, left: left, text: text, line: line)
        scrolled = false
        startScrollWatch()
        apply(gate.propose(presentation, now: now()), style: style)
        offered()
        log.debug("shown form=card terminal units=\(text.utf16.count, privacy: .public) at=\(presentation.placement.frame.debugDescription, privacy: .public) wait=\(self.waited, privacy: .public)")
    }

    private func refreshTerminal() {
        guard let current = terminal, hook.current.visible else { return }
        // As for the window of a field: the card goes after 10 s without a key (review №3).
        if let last = lastKey, clock.now - last > .seconds(10) { hideWindow(why: "idle"); return }
        guard let presentation = terminalPresentation(text: hook.current.remaining, left: Self.left(current.left, current.text, hook.current.remaining), pid: current.pid, line: current.line) else {
            apply(gate.unavailable(now: now()), style: current.style)
            return
        }
        apply(gate.propose(presentation, now: now()), style: current.style)
    }

    /// What stands before the caret once a part of the suggestion was typed or taken.
    private static func left(_ left: String, _ text: String, _ remaining: String) -> String { left + text.dropLast(remaining.count) }

    private func terminalPresentation(text: String, left: String, pid: pid_t, line: CGRect?) -> ContinuationPresentation? {
        let screens = NSScreen.screens
        guard let primary = screens.first, let raw = ContinuationAX.focusedFrame(pid: pid) else { return nil }
        let field = ContinuationAX.appKit(raw, primaryHeight: primary.frame.height)
        guard let screen = ContinuationLayout.screen(containing: field, among: screens.map(\.visibleFrame)) else { return nil }
        var geometry = ContinuationGeometry(caret: nil, quality: .unavailable, field: field, screen: screen,
                                            textRightOfCaret: false, fieldReadable: false,
                                            centred: ContinuationRules.host(bundle: NSWorkspace.shared.frontmostApplication?.bundleIdentifier) == .terminalOrCode)
        geometry.line = line.map { ContinuationAX.appKit($0, primaryHeight: primary.frame.height) }
        let (lead, metrics) = ContinuationWindow.hud(text: text, lead: ContinuationLayout.lead(of: left))
        return ContinuationLayout.placement(for: geometry, metrics: metrics).map { ContinuationPresentation(text: text, placement: $0, lead: lead) }
    }

    private func refreshHistoryIfNeeded() {
        guard !historyReading, let historySource,
              historyRead.map({ clock.now - $0 > .seconds(300) }) ?? true else { return }
        historyReading = true
        let generation = historyGeneration
        historySource { [weak self] lines in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.historyGeneration == generation else { return }
                    self.historyLines = lines
                    self.kept.forget()
                    self.frequent = lines.isEmpty ? nil : FrequentPhrases(lines: lines)
                    self.historyRead = self.clock.now
                    self.historyReading = false
                }
            }
        }
    }

    // MARK: Showing

    private func present(_ text: String, at position: FieldPosition, context: FocusedFieldContext,
                         host: ContinuationHost, bundle: String?, sequence: Int) {
        let urlHost = position.chromium ? ContinuationAX.urlHost(of: position.window) : nil
        // Review №4: a field that says it has a list of its own (a combo box, autocomplete, a popup): no suggestion, no keys.
        if ContinuationAX.fieldHasList(position.field) { return skip("field-has-list") }
        let observation = observation(of: position, context: context, bundle: bundle, urlHost: urlHost, scanPopups: true)
        let kind = hints.update(AppSuggestionDetector.detect(observation), now: now())
        guard AppSuggestionPolicy.mayShowOwn(yielding: kind) else {
            if kind == .macOSInline { conflictSeen = true; offerSystemPredictionOff() }
            hook.present(text: text, host: host, yielding: true)
            hideWindow(why: "app-suggestion")
            return
        }
        let style = textStyle(at: position)
        guard let presentation = presentation(text: text, position: position, left: context.left, right: context.right, style: style, offer: true) else {
            return skip("no-geometry")
        }
        let text = presentation.text
        guard hook.present(text: text, host: host, bundle: bundle, ifSequence: sequence) else {
            return skip("key-meanwhile")
        }
        shown = Shown(position: position, anchor: position.selection.location, text: text, host: host, left: context.left, style: style,
                      mutations: hook.mutations, lastCaret: position.selection.location, lastCount: position.count,
                      urlHost: urlHost)
        scrolled = false
        lastKey = clock.now
        lastScan = clock.now
        startScrollWatch()
        apply(gate.propose(presentation, now: now()), style: style)
        offered()
        log.debug("shown form=\(presentation.placement.form.rawValue, privacy: .public) units=\(text.utf16.count, privacy: .public) at=\(presentation.placement.frame.debugDescription, privacy: .public) font=\(style.font.fontName, privacy: .public) \(style.font.pointSize, privacy: .public) wait=\(self.waited, privacy: .public)")
    }

    /// The suggestion's rest at the caret as it is now.
    private func refresh(_ position: FieldPosition, remaining: String, scan: Bool) {
        guard var current = shown else { return }
        // The poll without keys for 10 s: the suggestion is old (it also lets the poll go back to its idle period).
        if let last = lastKey, clock.now - last > .seconds(10) { hideWindow(why: "idle"); return }
        let context = position.completionContext(leftLength: min(max(position.selection.location, 1), 64))
        let signals = HideSignals(scrollWheel: scrolled, fieldScrolled: false, screenshotShortcut: false,
                                  captureUIVisible: NSWorkspace.shared.runningApplications.contains {
                                      $0.bundleIdentifier == "com.apple.screencaptureui"
                                  })
        if signals.reason != nil { hideWindow(why: "signal"); return }
        let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if ContinuationAX.fieldHasList(position.field) { hideWindow(why: "field-has-list"); return }
        // Delta №1: the search for lists around the field is not cheap: at most once a second, never on a key's behalf.
        let scanNow = scan && lastScan.map { clock.now - $0 > .seconds(1) } ?? scan
        if scanNow { lastScan = clock.now }
        if let context {
            // Review №4: lists are looked for at every look while the suggestion stands, not only when it is offered.
            let kind = hints.update(AppSuggestionDetector.detect(observation(of: position, context: context, bundle: bundle,
                                                                             urlHost: current.urlHost, scanPopups: scanNow)), now: now())
            if !AppSuggestionPolicy.mayShowOwn(yielding: kind) {
                if kind == .macOSInline { conflictSeen = true; offerSystemPredictionOff() }
                hideWindow(why: "app-suggestion")
                return
            }
        }
        guard let presentation = presentation(text: remaining, position: position, left: Self.left(current.left, current.text, remaining), right: context?.right ?? "",
                                              style: current.style) else {
            apply(gate.unavailable(now: now()), style: current.style)
            return
        }
        current.position = position
        shown = current
        apply(gate.propose(presentation, now: now()), style: current.style)
    }

    private func apply(_ action: PresentationGate.Action, style: ContinuationTextStyle) {
        // Review №1: a suggestion that is not on the screen is not armed either (the rule resets the hook itself).
        ContinuationRules.perform(action, hook: hook, show: { window.show($0, style: style) }, hide: { hideWindow(why: "unavailable") })
    }

    private func hideWindow(why: String) {
        if shown != nil || terminal != nil || window.isVisible { log.debug("hidden why=\(why, privacy: .public)") }
        ended(why: why)
        shown = nil
        terminal = nil
        hook.reset()
        _ = gate.hide()
        window.hide()
        stopScrollWatch()
    }

    private func startScrollWatch() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.scrolled = true; self?.hideWindow(why: "scroll") } }
        }
    }

    private func stopScrollWatch() {
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        scrollMonitor = nil
    }

    // MARK: Geometry (AX reads)

    /// The test build only: geometry is read at the offer and lost at every later look (`cont-nogeo`, review №1).
    private var geometryLoss: Bool { sandbox && ProcessInfo.processInfo.environment["TYPETUNE_CONTINUATION_GEO_LOSS"] == "1" }

    private func presentation(text: String, position: FieldPosition, left: String, right: String,
                              style: ContinuationTextStyle, offer: Bool = false) -> ContinuationPresentation? {
        if geometryLoss, !offer { return nil }
        let reading = ContinuationAX.caret(of: position)
        let screens = NSScreen.screens
        guard let primary = screens.first else { return nil }
        let caret = reading.rect.map { ContinuationAX.appKit($0, primaryHeight: primary.frame.height) }
        let field = ContinuationAX.frame(of: position.field).map { ContinuationAX.appKit($0, primaryHeight: primary.frame.height) }
        let anchor = caret ?? field
        guard let anchor,
              let screen = ContinuationLayout.screen(containing: anchor, among: screens.map(\.visibleFrame)) ?? screens.first?.visibleFrame
        else {
            log.debug("geometry no-anchor quality=\(String(describing: reading.quality), privacy: .public) raw=\(reading.rect.debugDescription, privacy: .public)")
            return nil
        }
        let geometry = ContinuationGeometry(caret: caret, quality: reading.quality, field: field, screen: screen,
                                            textRightOfCaret: right.first.map { !$0.isNewline } ?? false,
                                            fieldReadable: true)
        let form = ContinuationLayout.form(for: geometry)
        // At the offer: what the line has room for is what is offered.
        var text = text
        if offer, form == .inline,
           let fit = ContinuationLayout.fitting(text, in: geometry, width: { ContinuationWindow.metrics(text: $0, font: style.font).textWidth }), fit != text {
            text = CompletionGate.withoutDangling(fit)
        }
        let (lead, metrics) = form == .inline ? ("", ContinuationWindow.metrics(text: text, font: style.font))
            : ContinuationWindow.hud(text: text, lead: form == .card ? ContinuationLayout.lead(of: left) : "")
        guard let placement = ContinuationLayout.placement(for: geometry, metrics: metrics) else {
            log.debug("geometry quality=\(String(describing: reading.quality), privacy: .public) caret=\(caret.debugDescription, privacy: .public) field=\(field.debugDescription, privacy: .public) screen=\(screen.debugDescription, privacy: .public) metrics=\(metrics.textWidth, privacy: .public)x\(metrics.lineHeight, privacy: .public)")
            return nil
        }
        // An inline one that does not fit its line comes as a pill, measured as such.
        if form == .inline, placement.form == .pill {
            return ContinuationLayout.placement(for: geometry, metrics: ContinuationWindow.hud(text: text, lead: "").metrics, inline: false)
                .map { ContinuationPresentation(text: text, placement: $0) }
        }
        return ContinuationPresentation(text: text, placement: placement, lead: lead)
    }

    private func textStyle(at position: FieldPosition) -> ContinuationTextStyle {
        var style = ContinuationAX.style(of: position)
        style.web = position.chromium || HostFieldPolicy.isBrowser(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "")
        return style
    }

    // MARK: Yielding to the app (T8.4)

    private func observation(of position: FieldPosition, context: FocusedFieldContext, bundle: String?,
                             urlHost: String?, scanPopups: Bool) -> HostObservation {
        let caret = position.selection.location
        let after = position.field.stringRange(NSRange(location: caret, length: min(200, max(0, position.count - caret))))
        let reading = ContinuationAX.caret(of: position)
        let primary = NSScreen.screens.first?.frame.height ?? 0
        return HostObservation(
            bundle: bundle ?? "", urlHost: urlHost,
            selection: position.selection, markedRange: ContinuationAX.markedRange(of: position.field),
            textCount: position.count, textAfterCaret: after,
            caret: reading.rect.map { ContinuationAX.appKit($0, primaryHeight: primary) },
            field: ContinuationAX.frame(of: position.field).map { ContinuationAX.appKit($0, primaryHeight: primary) },
            nodes: scanPopups ? ContinuationAX.popupNodes(near: position, primaryHeight: primary) : [])
    }

    /// Once, after our continuation has yielded to the macOS prediction: tell the owner and offer the settings. Nothing is
    /// changed without the owner (decision 52); nothing is offered in the test build.
    private func offerSystemPredictionOff() {
        guard !sandbox else { return }
        let defaults = UserDefaults.standard
        let setting = SystemPredictionSetting(globalDomainValue:
            defaults.persistentDomain(forName: UserDefaults.globalDomain)?["NSAutomaticInlinePredictionEnabled"])
        guard SystemPredictionOffer.shouldOffer(setting: setting, continuationsEnabled: enabled,
                                                alreadyOffered: defaults.bool(forKey: SystemPredictionOffer.alreadyOfferedKey),
                                                conflictSeen: conflictSeen) else { return }
        defaults.set(true, forKey: SystemPredictionOffer.alreadyOfferedKey)
        Task { @MainActor in
            let alert = NSAlert()
            alert.messageText = SystemPredictionOffer.title
            alert.informativeText = SystemPredictionOffer.message
            // Enter must not open the settings: «Не сейчас» is the default button.
            alert.addButton(withTitle: SystemPredictionOffer.laterButton)
            alert.addButton(withTitle: SystemPredictionOffer.openButton)
            if alert.runModal() == .alertSecondButtonReturn, let url = URL(string: SystemPredictionOffer.keyboardSettingsURL) {
                NSWorkspace.shared.open(url)
            }
        }
    }
}

/// AX reads for the window and for recognising the app's own suggestions. Short timeouts, nothing is written.
@MainActor
enum ContinuationAX {
    private static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }

    private static func cgRect(_ item: CFTypeRef?) -> CGRect? {
        guard let item, CFGetTypeID(item) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        return AXValueGetValue(item as! AXValue, .cgRect, &rect) ? rect : nil
    }

    private static func bounds(_ element: AXUIElement, _ range: NSRange) -> CGRect? {
        var cf = CFRange(location: range.location, length: range.length)
        guard let parameter = AXValueCreate(.cfRange, &cf) else { return nil }
        var result: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXBoundsForRangeParameterizedAttribute as CFString,
                                                         parameter, &result) == .success,
              let rect = cgRect(result), rect.height > 0, rect.height < 300, rect.width >= 0 else { return nil }
        return rect
    }

    /// The caret rectangle in AX coordinates: exact from the caret itself, approximate from the letter before it.
    static func caret(of position: FieldPosition) -> (rect: CGRect?, quality: CaretGeometry) {
        let caret = position.selection.location
        if let rect = bounds(position.field, NSRange(location: caret, length: 0)) {
            // A letter beside it tells whether this field places its caret a line too high (`ContinuationLayout.caret`).
            let probe = caret > 0 ? caret - 1 : 0
            guard !position.chromium, probe < position.count, let point = bounds(position.field, NSRange(location: probe, length: 0)),
                  let letter = bounds(position.field, NSRange(location: probe, length: 1)) else { return (rect, .exact) }
            return (ContinuationLayout.caret(rect, point: point, letter: letter), .exact)
        }
        if caret > 0, let rect = bounds(position.field, NSRange(location: caret - 1, length: 1)) {
            return (CGRect(x: rect.maxX, y: rect.minY, width: 0, height: rect.height), .approximate)
        }
        return (nil, .unavailable)
    }

    /// The frame of the app's focused element (a terminal's text area), AX coordinates; for an app that does not answer for it
    /// (Telegram), its front window as the window server knows it (the same coordinates; sizes only, no screen recording right).
    static func focusedFrame(pid: pid_t) -> CGRect? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.06)
        if let item = value(app, kAXFocusedUIElementAttribute), CFGetTypeID(item) == AXUIElementGetTypeID(),
           let frame = frame(of: item as! AXUIElement), frame.width > 0, frame.height > 0 { return frame }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for window in windows where window[kCGWindowOwnerPID as String] as? Int32 == pid && window[kCGWindowLayer as String] as? Int == 0 {
            guard let bounds = window[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds),
                  frame.width > 200, frame.height > ContinuationLayout.cardWholeWindow else { continue }
            return frame
        }
        return nil
    }

    /// The field has a list of suggestions of its own open now: it is expanded, or a list it owns is on the screen. That it can open one (`AXHasPopup`,
    /// `AXAutocompleteValue`) is no reason to be silent: a chat's input has such a mark for its «@» and «/» all the time, and nothing was
    /// ever offered there (the owner's Chrome, 2026-12-28: 29 refusals of 29). A list without any mark on the field is looked for by `AppSuggestionDetector`.
    static func fieldHasList(_ field: AXUIElement) -> Bool {
        if (value(field, kAXExpandedAttribute) as? NSNumber)?.boolValue == true { return true }
        for name in ["AXOwns", "AXLinkedUIElements"] {
            for item in value(field, name) as? [AnyObject] ?? [] where CFGetTypeID(item) == AXUIElementGetTypeID() {
                let element = item as! AXUIElement
                if let role = value(element, kAXRoleAttribute) as? String, ["AXList", "AXMenu", "AXTable", "AXOutline"].contains(role),
                   let frame = frame(of: element), frame.width > 1, frame.height > 1 { return true }
            }
        }
        return false
    }

    /// The end of the terminal's text, or nil when it cannot be read. Nil is not "no secret": the caller still offers (the owner's decision 54), the check only adds a refusal.
    static func terminalText(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.06)
        guard let item = value(app, kAXFocusedUIElementAttribute), CFGetTypeID(item) == AXUIElementGetTypeID() else { return nil }
        guard let text = value(item as! AXUIElement, kAXValueAttribute) as? String, text.contains(where: { !$0.isWhitespace }) else { return nil }
        return String(text.suffix(8000))
    }

    /// The last line of the terminal's text: what the terminal printed before the caret.
    static func lastLine(of text: String) -> String {
        String((text.split(separator: "\n", omittingEmptySubsequences: true).last ?? "").suffix(160))
    }

    static func frame(of element: AXUIElement) -> CGRect? {
        guard let origin = value(element, kAXPositionAttribute), CFGetTypeID(origin) == AXValueGetTypeID(),
              let size = value(element, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(origin as! AXValue, .cgPoint, &point), AXValueGetValue(size as! AXValue, .cgSize, &extent),
              extent.width > 0, extent.height > 0 else { return nil }
        return CGRect(origin: point, size: extent)
    }

    /// AX rectangles have their origin at the top left of the primary screen; AppKit's at the bottom left.
    static func appKit(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static func markedRange(of field: AXUIElement) -> NSRange? {
        guard let item = value(field, "AXMarkedTextRange"), CFGetTypeID(item) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(item as! AXValue, .cfRange, &range), range.location >= 0 else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    static func urlHost(of window: AXUIElement) -> String? { page(of: window)?.host }

    static func title(of window: AXUIElement) -> String? { value(window, kAXTitleAttribute) as? String }

    /// The page in a window: its site and where it begins under the tabs.
    static func page(of window: AXUIElement) -> (host: String?, top: CGFloat)? {
        // The web area is a descendant of the window; its URL names the page. Breadth-first, a few levels.
        var queue = [window]
        var visited = 0
        while !queue.isEmpty, visited < 40 {
            let element = queue.removeFirst()
            visited += 1
            if value(element, kAXRoleAttribute) as? String == "AXWebArea", let page = site(of: element) { return page }
            if let children = value(element, kAXChildrenAttribute) as? [AXUIElement] { queue += children.prefix(12) }
        }
        return nil
    }

    private static func site(of page: AXUIElement) -> (host: String?, top: CGFloat)? {
        let url = value(page, "AXURL")
        guard let host = (url as? URL)?.host ?? (url as? String).flatMap({ URL(string: $0)?.host }), let frame = frame(of: page) else { return nil }
        return (host, frame.minY)
    }

    /// The page that holds the field, by the way up to its window: the first page found from the window down may be another one. The outermost: a frame inside it is a part of it.
    /// nil when the way does not end at the window.
    static func page(around field: AXUIElement, in window: AXUIElement) -> (host: String?, top: CGFloat)? {
        var node = field, found: AXUIElement?
        for _ in 0..<FieldPosition.ancestorLimit {
            guard let parent = value(node, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { return nil }
            node = parent as! AXUIElement
            AXUIElementSetMessagingTimeout(node, 0.06)
            if CFEqual(node, window) { return found.flatMap(site) }
            if value(node, kAXRoleAttribute) as? String == "AXWebArea" { found = node }
        }
        return nil
    }

    /// Elements near the caret that may be a suggestion list: the other windows of the app (popovers, one level) and the
    /// neighbourhood of the field, searched from its third ancestor down (Delta №1). Bounded by elements and by time.
    static func popupNodes(near position: FieldPosition, primaryHeight: CGFloat) -> [SuggestionNode] {
        let app = AXUIElementCreateApplication(position.pid)
        AXUIElementSetMessagingTimeout(app, 0.06)
        let deadline = CFAbsoluteTimeGetCurrent() + 0.005
        var budget = 40
        func node(_ element: AXUIElement, depth: Int, limit: Int) -> SuggestionNode? {
            guard budget > 0, CFAbsoluteTimeGetCurrent() < deadline else { return nil }
            budget -= 1
            let frame = frame(of: element).map { appKit($0, primaryHeight: primaryHeight) }
            var children: [SuggestionNode] = []
            if depth < limit, let list = value(element, kAXChildrenAttribute) as? [AXUIElement] {
                children = list.prefix(8).compactMap { node($0, depth: depth + 1, limit: limit) }
            }
            return SuggestionNode(role: value(element, kAXRoleAttribute) as? String,
                                  subrole: value(element, kAXSubroleAttribute) as? String,
                                  roleDescription: value(element, kAXRoleDescriptionAttribute) as? String,
                                  title: value(element, kAXTitleAttribute) as? String,
                                  description: value(element, kAXDescriptionAttribute) as? String,
                                  help: value(element, kAXHelpAttribute) as? String,
                                  expanded: (value(element, kAXExpandedAttribute) as? NSNumber)?.boolValue,
                                  frame: frame, children: children)
        }
        var nodes: [SuggestionNode] = []
        // The field's neighbourhood: up to three levels above it, then two levels down.
        var top = position.field
        for _ in 0..<3 {
            guard let parent = value(top, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            top = parent as! AXUIElement
        }
        if let near = node(top, depth: 0, limit: 2) { nodes.append(near) }
        let windows = (value(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        for window in windows.prefix(4) where !CFEqual(window, position.window) {
            if let other = node(window, depth: 0, limit: 1) { nodes.append(other) }
        }
        return nodes
    }

    /// The field's own font and colour at the letter before the caret, when the app reports them.
    /// Where it does not, the system's font of the size that fills the caret's box.
    static func style(of position: FieldPosition) -> ContinuationTextStyle {
        let caret = position.selection.location
        func plain(_ size: CGFloat? = nil, _ color: NSColor? = nil) -> ContinuationTextStyle {
            let fit = size ?? Self.caret(of: position).rect.map { min(max(($0.height / 1.2).rounded(), 10), 28) } ?? 13
            return ContinuationTextStyle(font: .systemFont(ofSize: fit), color: color)
        }
        guard caret > 0 else { return plain() }
        var cf = CFRange(location: caret - 1, length: 1)
        guard let parameter = AXValueCreate(.cfRange, &cf) else { return plain() }
        var result: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(position.field, kAXAttributedStringForRangeParameterizedAttribute as CFString,
                                                         parameter, &result) == .success,
              let text = result as? NSAttributedString, text.length > 0 else { return plain() }
        let attributes = text.attributes(at: 0, effectiveRange: nil)
        var font: NSFont?, size: CGFloat?
        if let info = attributes[NSAttributedString.Key("AXFont")] as? [String: Any],
           let points = (info["AXFontSize"] as? NSNumber)?.doubleValue, points > 4, points < 80 {
            size = points
            font = ["AXFontName", "AXFontFamily", "AXVisibleName"].lazy.compactMap { info[$0] as? String }.compactMap { NSFont(name: $0, size: points) }.first
        }
        var color: NSColor?
        if let raw = attributes[NSAttributedString.Key("AXForegroundColor")], CFGetTypeID(raw as CFTypeRef) == CGColor.typeID {
            color = NSColor(cgColor: raw as! CGColor)
        }
        guard let font else { return plain(size, color) }
        return ContinuationTextStyle(font: font, color: color)
    }
}

private extension AXUIElement {
    func stringRange(_ range: NSRange) -> String? {
        if range.length == 0 { return "" }
        var cf = CFRange(location: range.location, length: range.length)
        guard let parameter = AXValueCreate(.cfRange, &cf) else { return nil }
        var result: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(self, kAXStringForRangeParameterizedAttribute as CFString,
                                                         parameter, &result) == .success else { return nil }
        return result as? String
    }
}
