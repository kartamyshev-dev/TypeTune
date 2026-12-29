import AppKit
import Carbon
import CoreGraphics
import Decisions
import OSLog
import os

/// An active session event tap on its own thread. It collects the typed word from delivered key
/// events and holds new keys only while an edit is decided and written (EditBarrier).
/// The callback never calls a model or Accessibility: decisions run on the main thread and come
/// back through the tap's run loop. Logs carry reason codes, lengths and delays, never text.
///
/// The caller enables edits and verifies the field for each decision.
/// Double Shift (decision 48) goes to the main thread: for 10 s after an edit it undoes it unless a reset or
/// another edit came first (see `startUndo`); otherwise the main thread converts the last word (`command`).
///
/// G9 (`keyCommas.v1`): after a delivered space the main thread may write commas through `command`;
/// ⌥Z right after such an edit undoes it (decision 49). Enter is held like a space, longer (decision 50).
final class KeyTap: @unchecked Sendable {
    typealias Barrier = EditBarrier<CGEvent>
    typealias Reply = @Sendable (KeystrokeEdit?) -> Void
    /// Runs on the main thread and must call the reply once, from any thread.
    typealias Decide = @MainActor (_ boundary: Boundary, _ reply: @escaping Reply) -> Void
    /// Runs on the main thread before an undo: may the field lose `text` left of the caret? `readable`: only where
    /// the text can be read (В3, after Enter).
    typealias Verify = @MainActor (_ text: String, _ readable: Bool, _ reply: @escaping @Sendable (Bool) -> Void) -> Void
    /// Double Shift, on the main thread: the text typed since the last reset, the count of delivered key
    /// presses (for `command`), and whether the last automatic edit can still be undone.
    typealias DoubleShiftHandler = @MainActor (_ typed: String, _ stamp: TapStamp, _ undoArmed: Bool) -> Void
    typealias CommaHandler = @MainActor (CommaBoundary) -> Void
    typealias EarlyHandler = @MainActor (EarlyRequest) -> Void
    /// Whether an edit handed over was posted: nil, or why it was not (a code of `WhyLog`). On the tap thread.
    typealias Written = @Sendable (_ why: String?) -> Void

    /// `sign`: the owner's sign that ends the phrase (`PhraseEnd`, decision 61).
    enum BoundaryKind: Sendable { case space, sign }

    /// A space delivered to the app, for commas while typing (G9); after `.?!` it also ends the sentence.
    struct CommaBoundary: Sendable {
        /// Text typed since the last reset, the space included.
        let typed: String
        /// The tap's state at the space, for `commas`.
        let stamp: TapStamp
        /// Characters the typed history had dropped from its front by then (`CommaPlace`).
        let dropped: Int
        /// The history begins where a line begins (Enter) and nothing was dropped from its front: its first token is a whole
        /// word. Without it a blind edit does not touch that token (`TypoFix.mayEditBlind`).
        let originKnown: Bool
        let at: ContinuousClock.Instant
        /// Ended lines (Enter, another field), for the ledger.
        let line: Int
        /// Key presses delivered so far.
        var fed: Int { stamp.fed }
        /// Words reopened by a Backspace so far (`TypedWord.reopens`).
        let reopens: Int
        /// Resets of the typed text and rewordings of it, for the ledger.
        var run: Int { stamp.resets &+ reopens }
    }

    /// T3.1: the word typed so far (3 to 5 letters), on its way to the main thread for an early layout decision.
    struct EarlyRequest: Sendable {
        let word: String
        /// Text typed since the last buffer reset, before the word.
        let history: String
        let startsAfterBoundary: Bool
        /// The layout the word was typed in.
        let layout: String?
        /// The tap's state after this letter: the edit is written only on exactly this state.
        let stamp: TapStamp
        let began: ContinuousClock.Instant
    }

    /// The word before a held boundary and what the keys know about its left side.
    struct Boundary: Sendable {
        let word: String
        /// Text typed since the last buffer reset, before the word.
        let history: String
        let startsAfterBoundary: Bool
        /// The held boundary as it reads in the layout the word was typed in.
        let character: Character
        let layout: String?
        /// When the boundary was held, for latency checks.
        let began: ContinuousClock.Instant
        var kind: BoundaryKind = .space
        var run = 0
        var line = 0
        /// The word began before a late reset (`TypedWord.partial`): only commas, never its layout.
        var partial = false
        /// The owner took a switch back in this line: no pair with the word before (it may be that one).
        var undone = false
        /// Resets of the typed text, without its rewordings (`run`).
        var resets = 0
        /// The history begins where the line does (`TypedWord.originIntact`).
        var originKnown = false
    }

    /// T5.1: a finished piece of typing for the history: the text typed since the last reset, where it was typed.
    /// `secure`: Secure Input was on at some key of it. Never logged.
    struct Fragment: Sendable {
        let text: String
        /// Bundle id of the frontmost app when the piece began (`setFrontApp`).
        let app: String?
        let secure: Bool
        let reason: TypedWord.Reset
        let date: Date
    }

    /// `began` names the boundary of the armed edit, as in `Boundary.began`.
    enum UndoEvent: Sendable { case armed(switched: Bool, began: ContinuousClock.Instant), disarmed
        /// `original`: the word the undone edit had changed, as typed (T5.2 learns it).
        case undone(Bool, original: String?)
    }

    /// Technical totals for checks. No text.
    struct Counters: Equatable {
        var decisions = 0, edits = 0, backspaces = 0, unicodeUnits = 0
        var switches = 0, switchFailures = 0, replays = 0, releases = 0, held = 0, dropped = 0
        var restarts = 0, foreign = 0, undos = 0
        var ends: [String: Int] = [:]
        /// From the held boundary to the reply, and to the end of a written edit (layout switched).
        var decisionMs: [Double] = [], editMs: [Double] = []
    }

    private struct Undo {
        let original, corrected: String
        /// The edited word's boundary as it reads in the original layout.
        let boundary: Character
        let table: LayoutTable
        let until: ContinuousClock.Instant
        let began: ContinuousClock.Instant
        var boundarySeen = false
        /// Keys delivered after that boundary (Shift and Caps Lock kept), and what the app received from the
        /// boundary on.
        var keys: [(code: UInt16, modifiers: KeyModifiers)] = []
        var delivered = ""
    }

    /// The id of a swallowed ⌥Z posted after all; the barrier's ids count up from 0.
    private static let swallowedID = UInt32.max
    private static let mouseDowns: Set<CGEventType> = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
    private static let mouseEvents = mouseDowns.union([.leftMouseUp, .rightMouseUp, .otherMouseUp, .leftMouseDragged,
                                                       .rightMouseDragged, .otherMouseDragged])
    private static let mask = mouseEvents.union([.keyDown, .keyUp, .flagsChanged])
        .reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue }
    private let decide: Decide
    private let log = Logger(subsystem: "dev.typetune.input", category: "KeyTap")
    // Tap thread state.
    private var barrier: Barrier
    private var word = TypedWord()
    private var boundaryKey: Barrier.Key?
    /// The decision in flight and its edit, until its barrier ends.
    private var asked: (word: String, boundary: Character, table: LayoutTable?, began: ContinuousClock.Instant,
                        kind: BoundaryKind)?
    /// An edit was posted and its undo armed; the panel is announced when the barrier ends.
    private var announce = false
    private var undo: Undo?
    /// Language of the current layout if it has a RU/EN pair; nil: never hold.
    private var language: LayoutSource?
    /// The main thread allows holding in the focused field or application.
    private var holdAllowed = false
    /// Why it does not (a code of `WhyLog`); empty while it does.
    private var holdWhy = "first-look"
    /// How the last barrier ended, for an edit that came after it.
    private var lastEnd = BarrierEnd.keep
    private var postAccess: (checked: ContinuousClock.Instant, allowed: Bool)?
    /// The generation whose layout switch may still run on the main thread.
    private let switching = OSAllocatedUnfairLock<UInt32?>(initialState: nil)
    /// Resets of the typed text by a click, a shortcut or another app or field reported at once (review T1.2 №8): read by
    /// the main thread, which then knows a window change it finds late was ended in time already.
    private let switchResets = OSAllocatedUnfairLock<UInt32>(initialState: 0)
    /// T2.2: every key down this tap received (the user's and ours, in any app, our own window included) and its
    /// re-enables, for `TapHearing` on the main thread. Counted first thing in `receive`; read without waiting on this
    /// thread (`snapshot` would). T2.1 (`ForeignWatch`, review r3 №1, №5): the user's key downs alone (not our edits
    /// or replays, counted when they first arrived), and the resets of the typed text by a key or a click.
    private let heardCounts = OSAllocatedUnfairLock<(keys: Int, user: Int, restarts: Int, resets: UInt32)>(
        initialState: (0, 0, 0, 0))
    private var undoing = false
    /// The word of the edit being undone (`undoing`), for `UndoEvent.undone`.
    private var undoingWord: String?
    /// T5.1: the frontmost app's bundle id, set by the main thread (`setFrontApp`); the tap thread reads it when a
    /// piece of typing begins. A piece is handed over at a reset, never held back by disk or encryption work.
    private let frontApp = OSAllocatedUnfairLock<String?>(initialState: nil)
    private var fragmentApp: String?
    /// Where a line typed now begins with its first key.
    private var lineStarts = LineStarts()
    /// The line typed now, while it is not known to begin with its first key; and the first key of one, for the main thread to look at the field (`openingShown`). Set before `start`.
    private var opening: LineOpening?
    var onOpening: (@MainActor (_ run: Int) -> Void)?
    private var fragmentSecure = false
    /// B1: the piece in progress went to a foreign owner or its history was ended by blind looks: never handed over.
    private var fragmentDropped = false
    /// Then: the user's keys up to which it surely went into the app (`ForeignWatch.Look.clean`).
    private var fragmentClean: Int?
    /// A manual conversion of the last word is being written.
    private var commanding = false
    private var doubleShift = DoubleShift()
    private var sideTap = SideTap()
    /// T3.1 (`earlySwitch.v1`): the early decision is on; the word has only plain letter keys so far (no Backspace, no
    /// auto-repeat); its early edit was written.
    private var early = false
    private var earlyClean = true
    private var earlyDone = false
    /// The command being written retypes the current word in place (T3.1): the word keeps its keys.
    private var retyping = false
    /// G9: commas while typing are on; the undo of our last comma edit; a swallowed ⌥Z and the undo it started.
    private var commas = false
    /// T6.2 (`typoFixes.v1`): after a delivered space the main thread may fix the word before the last one (`commas` with a
    /// typo place, written like a comma).
    private var typos = false
    /// Decision 61: a sign after a Russian phrase is held for its last words.
    private var signs = false
    /// Decision 61: lines left for another app; and a phrase forgotten before its sign, told at Enter.
    private var leftLine = LeftLine()
    private var lost: (app: String?, code: String)?
    private var commaUndo: CommaUndo?
    private var swallowedZ: SwallowedKey<Barrier.Key>?
    private var commaUndoPending: (edit: KeystrokeEdit, stamp: TapStamp, places: [String],
                                   since: ContinuousClock.Instant)?
    /// G9: commas decided on the main thread, written when the barrier is free; and the history positions of the
    /// commas being written (their edit keeps the current word's keys).
    private var pendingCommas: (places: [CommaPlace], stamp: TapStamp, readable: Bool,
                                done: Written?)?
    private var commaInsert: [Int]?
    /// T6.2: the letters of the typed history our typo fix replaces (`TypedWord.replace`).
    private var typoReplace: (index: Int, count: Int, text: String)?
    /// A comma in a readable field while the field confirms it, keys held (`EditBarrier` `hold`).
    private var commaVerify = HeldCheck<(edit: KeystrokeEdit, indices: [Int], places: [CommaPlace],
                                         replace: (index: Int, count: Int, text: String)?,
                                         done: Written?, since: ContinuousClock.Instant,
                                         late: Bool)>()
    /// T6.3: the capital folded into the layout edit being decided (from the main thread, set before its reply): the text of that
    /// edit and the change, so that ⌥Z can take back the capital alone (`CommaUndo(folded:)`).
    private var pendingFold: (text: String, old: String, new: String, pair: String)?
    /// The place of the ⌥Z armed for a folded capital: when that ⌥Z is written the double-Shift undo of the layout edit is stale
    /// (it would find the capital it expects gone) and is taken back (review Д2-7).
    private var foldedPlace: (place: String, text: String)?
    /// `fed` for the main thread: a comma decision is not started once a key came after its space.
    /// Ended lines, for the main thread's comma ledger.
    private var lines = 0
    /// К1: key presses delivered to the app, resets of the typed text (clicks among them) and our own edits. A
    /// command or an undo decided on the main thread is stale if any of them moved.
    private var stamp = TapStamp()
    /// T6.3 (`modelQueue.v1`): a fix waiting for the model is written after edits of ours that began behind its place.
    private var lateFixes = false
    private var ownEdits = OwnEdits()
    private var fed: Int { stamp.fed }
    /// Events posted by `stop` that have not passed this tap yet.
    private var stopping: Set<UInt32> = []
    /// Set by `stop` before it disables the tap: our own disable must not re-enable it.
    private var shuttingDown = false
    private var table: LayoutTable?
    private var editsAllowed = false
    private var expectedSender: pid_t?
    private var counters = Counters()
    /// The barrier in progress, for its end line: when and by what it started (space, enter, verify, command), and when
    /// its boundary key reached the tap (a space held behind another one waits in the queue first).
    private var started: (at: ContinuousClock.Instant, kind: StaticString, key: ContinuousClock.Instant?)?
    private var port: CFMachPort?
    private var runLoop: CFRunLoop?
    private var timer: CFRunLoopTimer?
    private var sourceObserver: NSObjectProtocol?
    private var appObserver: NSObjectProtocol?
    /// Called on the main thread when a key or click comes from an unexpected process.
    var onForeign: (@MainActor () -> Void)?
    /// Called on the tap thread for each key down or click of the user's, apart from our own edits and replayed keys
    /// (T2.3: the main thread's poll goes back to its typing period). `letter`: it types one, by the layout as it is now. Set before `start`.
    var onUserKey: (@Sendable (_ letter: Bool) -> Void)?
    /// Called on the main thread when an undo becomes available, is withdrawn or is written.
    var onUndo: (@MainActor (UndoEvent) -> Void)?
    /// Build 34: an edit decided at a space or Enter was written (nil), or why it was not, for «Почему не исправлено». `layout`: it switched one.
    var onDecided: (@MainActor (_ layout: Bool, _ why: String?) -> Void)?
    /// Decision 61: a line ended whose phrase was forgotten before its sign, by the code of what ended it.
    var onLost: (@MainActor (String) -> Void)?
    /// An exit of the tap itself, already in the recording (`miss`). `words`: what stayed as typed there; none: told as it is.
    var onMiss: (@MainActor (_ kind: WhyLog.Kind, _ code: String, _ words: [String]) -> Void)?
    /// Words whose switch the owner took back in this line.
    private var undoneWords = UndoneWords()
    /// Set before `start`. Without it an undo is never written.
    var verifyUndo: Verify?
    var onDoubleShift: DoubleShiftHandler?
    var onComma: CommaHandler?
    var onEarly: EarlyHandler?
    /// T5.1: a finished piece of typing, on the main thread. Set before `start`.
    var onFragment: (@MainActor (Fragment) -> Void)?
    /// T6.2: the same boundary, for typo fixes.
    var onTypo: CommaHandler?
    /// T6.2: asked again when a typo fix is written (pause, power, exclusions, code editor); a reason code, or nil. Any thread.
    var typoGate: (@Sendable (String) -> String?)?
    /// After ⌥Z undid our commas: their places, never again.
    var onCommaUndone: (@MainActor ([String]) -> Void)?
    /// T8.2: the right ⌘ or ⌥ alone and Esc for a continuation on the screen, and the letters that shorten it. Set before `start`.
    var continuation: ContinuationTapHook?
    /// The generation of the events that write an accepted continuation: no barrier waits for it.
    private static let continuationID = UInt32.max - 1
    /// T8 (decision 54): the end of the typed line as the tap knows it, for a continuation in a
    /// terminal, where nothing can be read from the field. Written on the tap thread after each key and each reset.
    private let typedMirror = OSAllocatedUnfairLock(initialState: OfferFromKey.Typed())
    var typedText: TypedTail { typedMirror.withLock { $0.tail } }
    /// The same for a question asked by the key; nil while a key that went down has not come through (held, or this very moment).
    var typedNow: OfferFromKey.Typed? {
        let now = typedMirror.withLock { $0 }
        return now.keys == heard.user ? now : nil
    }
    /// `offerFromKey.v1`: a key came through, or a correction of ours (`edited`) was written. Called on the tap thread, only while `tellsTyped`. Set before `start`.
    var onTyped: (@Sendable (OfferFromKey.Typed, _ edited: Bool) -> Void)?
    private var tellsTyped = false
    private var underWay = KeysUnderWay()

    init(holdLimit: Duration = .milliseconds(250), returnLimit: Duration? = nil, decide: @escaping Decide) {
        barrier = Barrier(holdLimit: holdLimit, returnLimit: returnLimit)
        self.decide = decide
    }

    /// Creates the tap on a new thread. Fails without Input Monitoring or Accessibility.
    @MainActor
    func start() -> Bool {
        let table = LayoutTable.current()
        let language = BoundaryDecision.language()
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            guard let port = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                eventsOfInterest: Self.mask, callback: { _, type, event, info in
                    guard let info else { return Unmanaged.passUnretained(event) }
                    let tap = Unmanaged<KeyTap>.fromOpaque(info).takeUnretainedValue()
                    return tap.receive(type, event) ? Unmanaged.passUnretained(event) : nil
                }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
                ready.signal()
                return
            }
            let loop = CFRunLoopGetCurrent()
            // Repeating, so it survives firing; every barrier step moves its next fire date.
            let timer = CFRunLoopTimerCreateWithHandler(nil, .greatestFiniteMagnitude, 1e9, 0, 0) { [weak self] _ in
                self?.run(.tick)
            }
            CFRunLoopAddTimer(loop, timer, .commonModes)
            CFRunLoopAddSource(loop, CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)
            self.port = port
            self.runLoop = loop
            self.timer = timer
            self.table = table
            self.language = language
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "TypeTune key tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        guard runLoop != nil else {
            log.error("tap unavailable listen=\(CGPreflightListenEventAccess(), privacy: .public) post=\(CGPreflightPostEventAccess(), privacy: .public)")
            return false
        }
        // Our own switch updates the table first; anything else is a change by the user or system.
        let changed = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)
        sourceObserver = DistributedNotificationCenter.default().addObserver(forName: changed, object: nil, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated {
                let table = LayoutTable.current()
                let language = BoundaryDecision.language()
                self?.perform { tap in
                    tap.language = language
                    guard table?.id != tap.table?.id else { return }
                    tap.table = table
                    // Not our switch (Caps Lock, Globe, the menu, another app): keys since it may have been read with
                    // the old table, so the typed history no longer matches the field (review T1.2 №2). Late: the
                    // word being typed is never decided.
                    tap.resetWord(.source, late: true)
                    tap.run(.interrupt(.source))
                }
            }
        }
        continuation?.setShut(false)
        setFrontApp(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            // Nothing is held until the main thread allows the new field. Keys held for the app before are dropped
            // (decision 53), unless this is the effect of the owner's own click or ⌘Tab (the barrier knows), or our own
            // app came to the front (the keys then go to our window, as before).
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            // The app it tells of: the workspace may still name the one before (live, 2026-12-29: a whole run in Terminal went as another app's). The poll tells it again.
            let bundle = app?.bundleIdentifier ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            self?.setFrontApp(bundle)
            self?.setHoldAllowed(false, why: "first-look")
            if bundle.map(HostFieldPolicy.permitsKeys) == false { self?.setPasswordWindow(true) }
            self?.fieldChanged(by: "another-app", moved: app?.processIdentifier == getpid() ? nil : "activate")
        }
        return true
    }

    /// Another application or field took focus: the word is unknown and a pending edit is cancelled.
    /// The caller reports a field change inside one application from its Accessibility tracking.
    /// - late: found by polling, so keys may have gone there already: the word typed on is never decided.
    /// - moved: why the keys now go to another window or owner, when the main thread has seen it happen (`owner`: the
    ///   owner of the focus, `window`: the window or element, `activate`: another app came to the front). Decision 53:
    ///   the keys held until now were typed for the window before it and are dropped, not released into the new one. An
    ///   activation within `EditBarrier.leaveWindow` of the delivery of the owner's own click or ⌘Tab is the effect of that
    ///   event: the keys held are those typed after it, and go out (`BarrierInterrupt.activated`).
    /// - by: what became another one, for the recording (a code of `WhyLog`).
    func fieldChanged(late: Bool = false, by cause: String = "another-field", moved why: String? = nil) {
        continuation?.reset()
        perform { tap in
            tap.focusCause = cause
            tap.resetWord(.focus, late: late)
            if let why {
                tap.movedWhy = why
                tap.run(.interrupt(why == "activate" ? .activated : .moved))
            } else {
                tap.run(.interrupt(.focus))
            }
        }
    }

    private var movedWhy = "owner"
    private var focusCause = "another-field"

    /// The line that is kept for the app (`LeftLine.kept`); nil after 300 ms too, if the tap does not answer.
    func keptLine(app: String, reported: ContinuousClock.Instant) async -> (run: Int, mustShow: String?)? {
        await withCheckedContinuation { continuation in
            let answered = OSAllocatedUnfairLock<Bool>(initialState: false)
            @Sendable func answer(_ line: (run: Int, mustShow: String?)?) {
                guard answered.withLock({ let first = !$0; $0 = true; return first }) else { return }
                continuation.resume(returning: line)
            }
            perform { tap in
                tap.leftLine.reported(app: app, at: reported)
                answer(tap.leftLine.kept(app: app))
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(300)) { answer(nil) }
        }
    }

    /// Decision 61: the app is in front again, and the main thread sees the window and element its line was left in.
    /// - line: which one it is (`keptLine`); reported: when that was told; seen: it stands on the screen.
    /// - done: given back; the count of resets it was typed in and the one it goes on with (`CommaBoundary.stamp`).
    func lineBack(app: String, line: Int, reported: ContinuousClock.Instant, seen: Bool, done: @escaping @MainActor @Sendable (_ was: Int, _ run: Int) -> Void) {
        perform { tap in
            let why = tap.frontApp.withLock({ $0 }) != app ? "back-again" : !tap.barrier.isIdle ? "back-busy"
                : !tap.word.history.isEmpty || !tap.word.keys.isEmpty || tap.word.partial ? "back-key"
                : tap.leftLine.refusal(app: app, run: line, at: .now, reported: reported, seen: seen)
            guard why == nil, let (word, was) = tap.leftLine.back(app: app, run: line, at: .now, reported: reported, seen: seen) else {
                tap.miss(.line, why ?? "back-key")
                return tap.leftLine.drop(app: app, run: line)
            }
            tap.miss(.line, "back")
            let run = tap.stamp.resets
            DispatchQueue.main.async { MainActor.assumeIsolated { done(was, run) } }
            tap.word = word
            tap.fragmentApp = app
            tap.lost = nil
            tap.log.info("line back length=\(word.history.count + word.keys.count, privacy: .public)")
        }
    }

    /// What the agent's field shows. If that is the line typed now and nothing else, the line begins with its first key.
    /// - run: the line it was looked at for (`onOpening`); over: proved, or that line has ended.
    func openingShown(_ field: AgentField, run: Int, over: @escaping @MainActor @Sendable () -> Void) {
        perform { tap in
            tap.opening?.stands(tap.word.history + tap.word.text)
            let proved = tap.opening?.isProved(by: field, run: run, dropped: tap.word.dropped) == true
            if proved {
                tap.opening = nil
                tap.word.lineProved()
                tap.log.info("line start seen length=\(tap.word.history.count + tap.word.keys.count, privacy: .public)")
            }
            if tap.opening?.run != run { DispatchQueue.main.async { MainActor.assumeIsolated { over() } } }
        }
    }

    /// The app is in front again in another window, or it cannot be seen in which: its line is not given back later either.
    /// - line: which one it is; nil: any.
    func dropLine(app: String, line: Int?) { perform { $0.leftLine.drop(app: app, run: line) } }

    /// A phrase that is forgotten before its sign is not corrected any more: said when its line ends (`onLost`), so that the owner sees why.
    private func forgotten(_ typed: String, _ reason: TypedWord.Reset) {
        let line = FieldEdit.currentLine(in: typed)
        if reason == .line {
            if let lost, lost.app == frontApp.withLock({ $0 }) {
                DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.onLost?(lost.code) } }
            }
            lost = nil
        } else if [.shortcut, .navigation, .click, .focus].contains(reason) || [.source, .tap, .length].contains(reason) && !fragmentSecure && holdWhy != "excluded",
                  line.contains(" "), PhraseFix.handles(line),
                  line.last(where: { !$0.isWhitespace }).map(PhraseEnd.signs.contains) == false {
            let owner = reason == .focus ? ["foreign": "lost-foreign", "unknown-owner": "lost-unknown"][focusCause] : nil
            lost = (fragmentApp, owner ?? "lost-" + reason.rawValue)
        }
    }

    /// An exit without an edit, by its code (`WhyLog`): into the recording here, as every key is, in memory; and to the main thread only if it is news. Where the typing is
    /// secret or the app excluded, nothing more is said than before.
    /// - words: what stayed as typed, for the main thread to see whether an edit could have been needed; empty: told as it is; nil: the recording alone.
    private func miss(_ kind: WhyLog.Kind, _ code: String, words: [String]? = nil) {
        guard holdWhy != "excluded", !IsSecureEventInputEnabled(), !secret.withLock({ $0.marksHistory }) else { return }
        recorder?.add(.note("\(kind.rawValue) \(code)"))
        log.debug("note \(kind.rawValue, privacy: .public) \(code, privacy: .public)")
        guard let words, WhyLog.isNews(.refused(code)), let onMiss else { return }
        DispatchQueue.main.async { MainActor.assumeIsolated { onMiss(kind, code, words) } }
    }

    /// The end of the line as it was typed: at most two words, and none if it has only one (it may be a password). Bounded: it runs for a key.
    private func lastWords(_ typed: String) -> (line: String, words: [String]?) {
        let line = FieldEdit.currentLine(in: String(typed.suffix(200)))
        let words = line.split(separator: " ").suffix(PhraseFix.lag).map(String.init)
        return (line, words.count > 1 ? words : nil)
    }

    /// The space after a word is not held: nobody decides its layout.
    private func spaceMissed(_ key: Barrier.Key) {
        let typed = word.text
        guard key.modifiers.isDisjoint(with: .shortcut), typed.contains(where: \.isLetter) else { return }
        if let why = !holdAllowed ? holdWhy : word.partial ? "cut-word" : undoneWords.contains(typed) ? "refused" : BoundaryWord.skip(word: typed, language: language) {
            miss(.layout, why, words: [typed])
        }
    }

    /// The owner's sign is not held: nobody looks at the last words of the phrase.
    private func signMissed(_ key: Barrier.Key) {
        guard key.modifiers.isDisjoint(with: .shortcut), let sign = character(key.code, key.modifiers), PhraseEnd.signs.contains(sign) else { return }
        let typed = word.history + word.text
        guard typed.contains(where: \.isLetter) else { return }
        var why = PhraseEnd.skip(code: key.code, typed: typed, word: String(word.last))
        if !signs { why = "off" } else if why != "sign-again" { why = !holdAllowed ? holdWhy : word.partial ? "cut-word" : why }
        if let why { miss(.phrase, why, words: lastWords(typed).words) }
    }

    /// Enter without the owner's sign changes nothing (decision 61): the last words were not looked at. Tab ends a line too, and the recording could not tell it from Enter.
    private func lineEnded(_ typed: String, tab: Bool) {
        if tab { return miss(.line, "tab") }
        let (line, words) = lastWords(typed)
        guard let last = line.last(where: { !$0.isWhitespace }), !PhraseEnd.signs.contains(last), line.contains(where: \.isLetter) else { return }
        let russian = PhraseFix.handles(line)
        miss(russian ? .phrase : .layout, "enter", words: russian ? words : words.map { Array($0.suffix(1)) })
    }

    /// T5.1 (B1): what is typed so far went to a foreign owner (a panel over the app): it is not recorded. Without text
    /// typed there is nothing to drop, and the next piece is not marked.
    /// - clean: `fragmentClean`; nil: none of it may be kept.
    func dropFragment(recorded: Bool = true, clean: Int? = nil) {
        perform { tap in
            if !tap.word.history.isEmpty || !tap.word.keys.isEmpty {
                if !tap.fragmentDropped || clean == nil { tap.fragmentClean = clean }
                tap.fragmentDropped = true
            }
            if !recorded { tap.recorder?.hide() }
        }
    }

    /// T5.1: the app the keys go to. Any thread.
    func setFrontApp(_ bundle: String?) {
        frontApp.withLock { $0 = bundle }
        continuation?.setFront(bundle)
    }

    /// See `switchResets`. Any thread.
    var switches: UInt32 { switchResets.withLock { $0 } }

    /// Decision 54: the typed text as it stands at a space (nothing of the next word typed), with the tap's state now, for a look
    /// after a pause. Nil if a word is half typed or the history does not end with a space.
    /// Answers nil after 300 ms if the tap does not (a stopped tap runs no block): the caller never waits for good (review Ж4).
    /// - sign: right after the sign that ended a phrase instead (decision 61).
    func currentBoundary(sign: Bool = false) async -> CommaBoundary? {
        await withCheckedContinuation { continuation in
            let answered = OSAllocatedUnfairLock<Bool>(initialState: false)
            @Sendable func answer(_ value: CommaBoundary?) {
                guard answered.withLock({ let first = !$0; $0 = true; return first }) else { return }
                continuation.resume(returning: value)
            }
            perform { tap in
                guard tap.word.keys.isEmpty, let last = tap.word.history.last, sign ? PhraseEnd.signs.contains(last) : last == " " else { return answer(nil) }
                answer(CommaBoundary(typed: tap.word.history, stamp: tap.stamp, dropped: tap.word.dropped,
                                     originKnown: tap.word.originIntact, at: .now, line: tap.lines, reopens: tap.word.reopens))
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(300)) { answer(nil) }
        }
    }

    /// Build 32: comma decisions handed to the main thread and not ended yet (`commaDecisionEnded`): their ⌥Z waits (`CommaUndoGate`).
    private let commaDeciding = OSAllocatedUnfairLock<(count: Int, since: ContinuousClock.Instant)>(initialState: (0, .now))
    /// A decision is pending, for at most 1.5 s: a lost end must not hold a ⌥Z for good.
    private var decisionPending: Bool {
        commaDeciding.withLock { state in
            // A decision whose end was lost (a verify overwritten without its `done`) must not hold ⌥Z for good: after 1.5 s the count is reset.
            if state.count > 0, ContinuousClock.now - state.since >= .milliseconds(1500) { state.count = 0 }
            return state.count > 0
        }
    }

    /// Review 32 №11: the held ⌥Z waits for a comma decision (not for held keys only): at its judgement it takes only a comma's undo that was
    /// armed after the press.
    private var queuedForDecision = false

    /// Review 32 №14 (decision 53): asked on the main thread before a ⌥Z held for a decision is given back by the timer: the same field and window?
    var focusUnchanged: (@MainActor (@escaping @Sendable (Bool) -> Void) -> Void)?

    /// A ⌥Z that is swallowed and not settled stands in the way of a write of ours, except one that waits only for the decision of that very
    /// comma (build 32): it is judged right after the write.
    /// Only for the write of a comma (review 32 №11): a typo fix or a tail fix waits as it always did.
    private func zBlocksWrite(forComma: Bool) -> Bool {
        guard let z = swallowedZ, z.isPending else { return false }
        return !(forComma && z.phase == .queued && decisionPending)
    }

    /// The main thread ended one comma decision (written, or none): a ⌥Z that waited for it is judged now. Any thread.
    func commaDecisionEnded() {
        commaDeciding.withLock { $0.count = max(0, $0.count - 1) }
        perform { $0.startQueuedUndo() }
    }

    /// When the owner last pressed a key (not ours). Any thread.
    var lastUserKeyAt: ContinuousClock.Instant { lastUserKey.withLock { $0 } }
    private let lastUserKey = OSAllocatedUnfairLock<ContinuousClock.Instant>(initialState: .now)

    /// Decision 54 (review Е1): the focused field looks like a secret one that has no secure role (a password shown by the page's
    /// «eye», one named so): set by the main thread's poll. Keys typed meanwhile are no history, and nothing is held for them.
    /// `real` marks the typed piece secret for the history; `assumed` (deep idle, review T9.2 Δ1) only blocks keys and holds.
    private let secret = OSAllocatedUnfairLock<PollCadence.SecretView>(initialState: .init())
    /// The keys typed before it was found so are no history either: the first letters of a password, after which Secure Input came on.
    func setSecretField(_ value: Bool) {
        let found = secret.withLock { state in
            defer { state.real = value }
            return value && !state.real
        }
        continuation?.setShut(secret.withLock { $0.blocks })
        if found { dropFragment() }
    }
    func setSecretAssumed(_ value: Bool) {
        secret.withLock { $0.assumed = value }
        continuation?.setShut(secret.withLock { $0.blocks })
    }
    /// A password window has the keys. Told at every look and when one comes to the front; the keys typed before it was known are forgotten too.
    func setPasswordWindow(_ value: Bool) {
        let opened = secret.withLock { state in
            defer { state.window = value }
            return value && !state.window
        }
        continuation?.setShut(secret.withLock { $0.blocks })
        if opened { dropFragment(recorded: false) }
    }

    /// See `heardCounts`. Any thread.
    var heard: (keys: Int, user: Int, restarts: Int, resets: UInt32) { heardCounts.withLock { $0 } }

    /// The main thread's verdict on the focused field: holding a space there may lead to an edit. `why`: if not (a code of `WhyLog`).
    func setHoldAllowed(_ allowed: Bool, why: String = "") { perform { ($0.holdAllowed, $0.holdWhy) = (allowed, why) } }

    func setTellsTyped(_ value: Bool) { perform { $0.tellsTyped = value } }

    /// G9: commas while typing (`keyCommas.v1`).
    func setCommas(_ enabled: Bool) {
        perform { tap in
            tap.commas = enabled
            if !enabled {
                tap.endCommaUndo(.commasOff)
                tap.pendingCommas?.done?("off")
                tap.pendingCommas = nil
            }
        }
    }

    /// T3.1 (`earlySwitch.v1`).
    func setEarly(_ enabled: Bool) { perform { $0.early = enabled } }

    /// T3.1: the layout switch of the word typed so far, decided on the main thread outside any hold. Written only if
    /// the tap is exactly in the state the request was made in (`stamp`: no key, click or edit of ours since), the word
    /// still is `prefix` with its plain keys, nothing is held or checked, and the main thread still allows the field. The
    /// edit goes the way of a command: no boundary, new keys held while it is written, and no undo of its own (double
    /// Shift then converts the word like any other). `done` gets whether the edit was posted, on the tap thread.
    func early(_ edit: KeystrokeEdit, stamp requested: TapStamp, prefix: String, done: (@Sendable (Bool) -> Void)? = nil) {
        perform { tap in
            let zPending = tap.swallowedZ?.isPending ?? false
            guard tap.early, tap.earlyClean, !tap.earlyDone, tap.holdAllowed, tap.stamp == requested, !zPending,
                  tap.pendingCommas == nil, tap.commaUndoPending == nil, tap.barrier.isIdle, tap.editsAllowed,
                  KeystrokeWriter.canPost, !tap.word.partial, tap.word.text == prefix,
                  tap.word.keys.count == edit.deleteCount else {
                done?(false)
                return
            }
            tap.disarm()
            tap.commanding = true
            tap.retyping = true
            let posted = tap.run(.command(edit)).contains { if case .edit = $0 { true } else { false } }
            tap.retyping = false
            if posted {
                tap.earlyDone = true
                tap.log.info("early edit letters=\(prefix.count, privacy: .public)")
            } else {
                tap.commanding = false
            }
            done?(posted)
        }
    }

    /// T6.3 (`modelQueue.v1`): see `textKept`.
    func setLateFixes(_ enabled: Bool) { perform { $0.lateFixes = enabled } }

    /// Decision 62: records the typing for as long as the owner agreed to.
    func setRecorder(_ recorder: TypingRecorder?) { perform { $0.recorder = recorder } }
    private var recorder: TypingRecorder?

    /// Decision 61: see `PhraseEnd`.
    func setSigns(_ enabled: Bool) { perform { $0.signs = enabled } }

    /// T6.2: typo fixes while typing (`typoFixes.v1`). Off: a fix waiting for the barrier is not written.
    func setTypos(_ enabled: Bool) {
        perform { tap in
            tap.typos = enabled
            if !enabled, tap.pendingCommas?.places.first?.fix != nil {
                tap.pendingCommas?.done?("off")
                tap.pendingCommas = nil
            }
        }
    }

    /// Double Shift while the automatic edit can be undone.
    func undoNow() { perform { $0.startUndo() } }

    /// G9: commas at their places in the typed text. Written when the barrier is free, if the typed text is the
    /// same apart from keys typed since (`TapStamp.sameText`): those keys are erased and typed back with them.
    /// `done` gets whether the edit was posted, or why not, on the tap thread.
    /// In a readable field the barrier holds new keys and the main thread confirms the field ends with exactly the
    /// text the edit erases (macOS autocorrect changes words without our keys); then the edit, or the keys as typed.
    /// Decision 58: a typo or tail fix in a field that cannot be read is written over keys typed since as a comma is (before, only if
    /// no key came at all: at the owner's pace six of seven were dropped, and took the commas of their spaces with them).
    func commas(_ places: [CommaPlace], stamp requested: TapStamp, readable: Bool,
                done: Written? = nil) {
        perform { tap in
            // A tail fix never displaces a typo fix waiting for the barrier (merge review 29 №1).
            if let waiting = tap.pendingCommas,
               !TypoFix.mayReplacePending(existing: waiting.places.first?.fix?.pair, new: places.first?.fix?.pair) {
                tap.log.info("tail skip why=pending-typo")
                done?("pending-typo")
                return
            }
            // Nothing waiting for the barrier is pushed out by a place the text has left behind (a reset, review T6.3 №4).
            if requested.resets != tap.stamp.resets {
                tap.log.info("comma end=stale why=reset")
                done?("reset")
                return
            }
            tap.pendingCommas?.done?("replaced")
            tap.pendingCommas = (places, requested, readable, done)
            tap.writeCommas()
        }
    }

    /// T6.3: `SystemMode.foldTail` made a capital (or other tail fix, `old` → `new`) inside the layout edit whose text is `text`. Decision 61: or the
    /// edit at a sign, all of it.
    func prepareFold(text: String, old: String, new: String, pair: String) {
        perform { $0.pendingFold = (text, old, new, pair) }
    }

    /// В4: another edit (the old path) changed the field: our comma and Enter edits can no longer be undone.
    func disarmCommaUndo() { perform { $0.endCommaUndo(.fieldEdit) } }
    func disarmUndo() { perform { $0.disarm() } }

    /// Double Shift otherwise: the main thread's conversion of the last word or selection. Written only on the state it was decided on (`stamp`:
    /// no key, click or edit of ours since), with nothing held and posting still allowed. `done` gets whether the
    /// edit was posted, on the tap thread.
    func command(_ edit: KeystrokeEdit, stamp requested: TapStamp, done: (@Sendable (Bool) -> Void)? = nil) {
        perform { tap in
            // Not while a ⌥Z is checked or waits for Option: its undo was decided on this text.
            let zPending = tap.swallowedZ?.isPending ?? false
            guard tap.stamp == requested, !zPending, tap.barrier.isIdle, tap.editsAllowed, KeystrokeWriter.canPost else {
                done?(false)
                return
            }
            tap.disarm()
            tap.commanding = true
            let posted = tap.run(.command(edit)).contains { if case .edit = $0 { true } else { false } }
            if !posted { tap.commanding = false }
            // A word the owner converted by hand stays his, as one whose switch he took back.
            if posted, edit.layout != nil { tap.undoneWords.add(edit.text) }
            done?(posted)
        }
    }

    @MainActor
    func stop() {
        if let sourceObserver { DistributedNotificationCenter.default().removeObserver(sourceObserver) }
        if let appObserver { NSWorkspace.shared.notificationCenter.removeObserver(appObserver) }
        sourceObserver = nil
        appObserver = nil
        let done = DispatchSemaphore(value: 0)
        perform { tap in
            // Held events go out first, in order; the edit in flight is not switched or undone. They pass this
            // tap on their way: it stays in the chain until they are back, since a tap removed with events in
            // its queue loses them (build 16: a held space vanished when the switch was turned off).
            tap.editsAllowed = false
            let outputs = tap.barrier.drain()
            tap.process(outputs)
            // A ⌥Z that waited behind those keys goes to the app after them, as typed: not lost with the tap.
            if var queued = tap.swallowedZ, queued.phase == .queued {
                let events = queued.giveBack()
                tap.swallowedZ = queued
                for event in events { KeystrokeWriter.release(event, id: Self.swallowedID) }
            }
            tap.undo = nil
            tap.endCommaUndo(.stopped)
            tap.stopping = Set(outputs.compactMap {
                switch $0 {
                case .release(_, let id), .replay(_, let id): id
                default: nil
                }
            })
            let end = ContinuousClock.now + .milliseconds(300)
            while !tap.stopping.isEmpty, ContinuousClock.now < end { CFRunLoopRunInMode(.defaultMode, 0.005, true) }
            if let port = tap.port {
                tap.shuttingDown = true
                CGEvent.tapEnable(tap: port, enable: false)
                // Events already handed to the tap still come through before the port goes away.
                let settle = ContinuousClock.now + .milliseconds(30)
                while ContinuousClock.now < settle { CFRunLoopRunInMode(.defaultMode, 0.005, true) }
                CFMachPortInvalidate(port)
            }
            if let timer = tap.timer { CFRunLoopTimerInvalidate(timer) }
            tap.port = nil
            CFRunLoopStop(CFRunLoopGetCurrent())
            done.signal()
        }
        _ = done.wait(timeout: .now() + 1)
    }

    /// Edits only for a field the caller verified; `sender` limits user input to one process (checks).
    func configure(editsAllowed: Bool, sender: pid_t?) {
        perform { tap in
            tap.editsAllowed = editsAllowed
            tap.expectedSender = sender
        }
    }

    func setTable(_ table: LayoutTable?) {
        perform { $0.table = table }
    }

    /// Waits for the tap thread. Not for the tap thread itself.
    func snapshot() -> (counters: Counters, idle: Bool) {
        var result = (Counters(), false)
        let done = DispatchSemaphore(value: 0)
        perform { tap in
            result = (tap.counters, tap.barrier.isIdle)
            done.signal()
        }
        _ = done.wait(timeout: .now() + 1)
        return result
    }

    private func perform(_ block: @escaping (KeyTap) -> Void) {
        guard let runLoop else { return }
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { [self] in block(self) }
        CFRunLoopWakeUp(runLoop)
    }

    // MARK: Tap thread

    private func receive(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .keyDown {
            let user = KeystrokeTag(event.getIntegerValueField(.eventSourceUserData)) == nil
            heardCounts.withLock {
                $0.keys &+= 1
                if user { $0.user &+= 1 }
            }
            if user { lastUserKey.withLock { $0 = .now }; onUserKey?(typesLetter(event)) }
        }
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // `stop` disabled it: re-enabling here would leave events in a port about to be invalidated.
            if shuttingDown { return true }
            counters.restarts += 1
            heardCounts.withLock { $0.restarts &+= 1 }
            log.error("tap re-enabled reason=\(type == .tapDisabledByTimeout ? "timeout" : "user", privacy: .public)")
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            // Keys may have passed without us: the word is unknown, the barrier stops deciding.
            resetWord(.tap)
            continuation?.reset(.hidden)
            run(.interrupt(.tap))
            return true
        case _ where Self.mouseEvents.contains(type):
            return mouse(type, event)
        case .keyDown, .keyUp, .flagsChanged:
            break
        default:
            return true
        }
        switch KeystrokeTag(event.getIntegerValueField(.eventSourceUserData)) {
        case .own(let generation):
            run(.own(generation))
            return true
        case .replay(let id):
            // A held key reaches the app now: count it once, as the user's input.
            if type == .keyDown { underWay.came(); feed(event) }
            stopping.remove(id)
            run(.replayed(id))
            return true
        case nil:
            break
        }
        checkSender(event)
        let kind: KeyEventKind = type == .keyDown ? .keyDown : type == .keyUp ? .keyUp : .flagsChanged
        let key = Barrier.Key(event: event.copy() ?? event, kind: kind,
                              code: UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode)),
                              modifiers: Self.modifiers(event.flags),
                              isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0, arrived: .now)
        // Decision 63: written once the release of the key has gone on, as our comma undo is.
        if kind == .keyDown { sideTap.interrupt() }
        else if kind == .flagsChanged, let side = sideTap.flags(code: key.code, modifiers: key.modifiers, offer: continuation.flatMap { $0.current.visible ? $0.current.remaining : nil }, at: .now) {
            let until = ContinuousClock.now + .milliseconds(300)
            perform { $0.takeContinuation(all: side == .option, until: until) }
        }
        // T8.2: before everything else, so that Esc of a suggestion on the screen never reaches the barrier.
        if continuationKey(type, event, key) {
            doubleShift.interrupt()
            return false
        }
        // Before the barrier and `feed`: as a shortcut it would reset the typed text the undo needs.
        if !commaKey(key) {
            // It may be given back behind the held keys, or go out after all.
            if kind == .keyDown { underWay.pressed(passed: false, idle: false) }
            doubleShift.interrupt()
            return false
        }
        let idle = barrier.isIdle
        let passed = run(.user(key)).contains { if case .pass = $0 { true } else { false } }
        if kind == .keyDown { underWay.pressed(passed: passed, idle: idle) }
        // T3.1: an auto-repeated key is not a word typed by hand; the early decision leaves it to the space.
        if key.isRepeat { earlyClean = false }
        // Our comma undo goes out once Option is released: Backspace under Option erases a word.
        if commaUndoPending != nil, kind == .flagsChanged, key.modifiers.isDisjoint(with: .shortcut) {
            perform { $0.writeCommaUndo() }
        }
        if passed && type == .keyDown { feed(event) }
        // Shift events are only observed; any other key press ends a double Shift.
        if kind == .keyDown || kind == .flagsChanged && key.code == 57 {
            // Any other key, Caps Lock included (М2), ends a double Shift. Scrolling does not: the tap does not
            // see the wheel, which would wake it on every scroll (known: Shift, scroll, Shift still counts).
            doubleShift.interrupt()
        } else if kind == .flagsChanged, doubleShift.flags(shift: key.modifiers.contains(.shift),
                                                           others: key.modifiers.intersection(.shortcut), at: .now) {
            let armed = undo.map { ContinuousClock.now < $0.until } ?? false
            let typed = word.history + word.text
            let requested = stamp
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.onDoubleShift?(typed, requested, armed) }
            }
        }
        return passed
    }

    /// Only while the barrier is idle and no ⌥Z waits: otherwise the text would come out of order, and the suggestion is gone instead.
    private func mayTouchContinuation(_ continuation: ContinuationTapHook) -> Bool {
        guard barrier.isIdle, swallowedZ == nil, commaUndoPending == nil,
              // Decision 54: a field that looks like a secret one takes no continuation key either.
              !secret.withLock({ $0.blocks }) else {
            continuation.reset(.hidden)
            return false
        }
        return true
    }

    /// T8.2: a key while a continuation is on the screen. true: the key is ours and does not go on.
    private func continuationKey(_ type: CGEventType, _ event: CGEvent, _ key: Barrier.Key) -> Bool {
        guard let continuation else { return false }
        let code = Int(key.code)
        if type == .keyUp { return continuation.release(code: code) == .consume }
        guard type == .keyDown, mayTouchContinuation(continuation) else { return false }
        let characters = character(key.code, key.modifiers).map(String.init) ?? ""
        return continuation.press(code: code, characters: characters, flags: ContinuationTapHook.flags(event.flags), isRepeat: key.isRepeat) == .consume
    }

    /// Decision 63: the right ⌘ or ⌥ pressed alone. The text is posted here, before the next key is looked at, and the typed line goes on with it.
    private func takeContinuation(all: Bool, until: ContinuousClock.Instant) {
        guard let continuation, continuation.current.visible else { return }
        // The session may still show ⌘ down right after its release has passed this tap, as with our ⌥Z; and a space that is the suggestion's own may be held for a correction: again in
        // 20 ms, the suggestion stays meanwhile.
        guard barrier.isIdle, KeystrokeWriter.canPost else {
            if ContinuousClock.now < until { later(.milliseconds(20)) { $0.takeContinuation(all: all, until: until) } }
            return
        }
        guard mayTouchContinuation(continuation) else { return }
        continuation.take(all: all) { text in
            guard editsAllowed,
                  let edit = KeystrokeEdit(deleteCount: 0, text: text, layout: nil),
                  KeystrokeWriter.post(edit, generation: Self.continuationID) == edit.eventCount else { return false }
            stamp.edited()
            ownEdits.record(count: stamp.edits, start: word.dropped + (word.history + word.text).count)
            word.accepted(text)
            mirror(word.history)
            disarm()
            endCommaUndo(.edited)
            recorder?.add(.edit(erased: 0, text: text))
            counters.edits += 1
            counters.unicodeUnits += text.utf16.count
            log.info("continuation written units=\(text.utf16.count, privacy: .public)")
            return true
        }
    }

    /// While the barrier holds, mouse events queue behind the held keys and go out after them, so a click
    /// never moves the caret under typed keys. A click delivered to the app ends the typed word.
    private func mouse(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let down = Self.mouseDowns.contains(type)
        if case .replay(let id) = KeystrokeTag(event.getIntegerValueField(.eventSourceUserData)) {
            if down { resetWord(.click) }
            stopping.remove(id)
            run(.replayed(id))
            return true
        }
        if down {
            continuation?.reset()
            onUserKey?(false)
            checkSender(event)
            leftLine.touch(app: frontApp.withLock { $0 })
            doubleShift.interrupt()
            sideTap.interrupt()
            // В4: a click while a ⌥Z is checked drops it: nothing sent, nothing undone.
            swallowedZ?.click()
            commaUndoPending = nil
        }
        if barrier.isIdle {
            if down { resetWord(.click) }
            barrier.delivered(at: .now)
            return true
        }
        let key = Barrier.Key(event: event.copy() ?? event, kind: .mouse, code: 0, modifiers: Self.modifiers(event.flags),
                              isRepeat: false)
        return run(.user(key)).contains { if case .pass = $0 { true } else { false } }
    }

    /// Erases the alternate, the boundary and the keys typed after it, retypes them as they read in the
    /// original layout and switches back. The main thread first checks a readable field still ends with
    /// what we wrote; a key delivered meanwhile cancels the undo.
    private func startUndo() {
        guard let undo, ContinuousClock.now < undo.until, editsAllowed, !IsSecureEventInputEnabled(),
              barrier.isIdle, let verifyUndo else { return disarm() }
        var tail = ""
        for key in undo.keys {
            guard let character = undo.table.character(code: key.code, modifiers: key.modifiers) else {
                return disarm()
            }
            tail.append(character)
        }
        guard let edit = BoundaryWord.undo(original: undo.original, corrected: undo.corrected, boundary: undo.boundary,
                                           tail: tail, layout: undo.table.id) else { return disarm() }
        let expected = undo.corrected + undo.delivered
        let requested = stamp
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated {
                verifyUndo(expected, false) { verified in
                    self.perform { tap in
                        guard verified, tap.stamp == requested, tap.undo != nil, tap.barrier.isIdle, tap.editsAllowed,
                              KeystrokeWriter.canPost else { return tap.disarm() }
                        tap.writeUndo(edit)
                    }
                }
            }
        }
    }

    private func writeUndo(_ edit: KeystrokeEdit) {
        undoingWord = undo?.original
        if let undoingWord { undoneWords.add(undoingWord) }
        undo = nil
        undoing = true
        let started = run(.command(edit)).contains { if case .edit = $0 { true } else { false } }
        if started {
            counters.undos += 1
        } else {
            undoing = false
            notify(.undone(false, original: undoingWord))
        }
    }

    /// Decision 49: ⌥Z right after our comma edit (or our commas at Enter in a document, В3) undoes it and never
    /// reaches the app; in any other case it passes and types its character. While its undo is checked and
    /// written it is a `SwallowedKey` (В4). False: swallow the event.
    ///
    /// A ⌥Z that comes while the barrier holds keys (session 17, `g9-undo-fast`) is swallowed and waits behind them:
    /// held and replayed it would type its character, the undo never looked at again. Once the keys are out
    /// (`startQueuedUndo`) it is judged as if it had just come. A key pressed before that puts it back into the
    /// barrier's queue ahead of itself, in order, with no undo (the same rule as a key during the check).
    private func commaKey(_ key: Barrier.Key) -> Bool {
        if barrier.isIdle { startQueuedUndo() }
        if var swallowed = swallowedZ {
            let step = swallowed.key(key, kind: key.kind, code: key.code, isRepeat: key.isRepeat, allowed: holdAllowed)
            swallowedZ = swallowed
            switch step {
            case .swallow:
                return false
            case .requeue(let events):
                // Keys are still held ahead of it: the ⌥Z goes behind them and ahead of this key, in order.
                log.info("comma undo end=key")
                swallowedZ = nil
                for event in events {
                    // Out of the tap's callback: an event the barrier passes is posted again, not returned.
                    if run(.user(event)).contains(where: { if case .pass = $0 { true } else { false } }) {
                        KeystrokeWriter.release(event, id: Self.swallowedID)
                    }
                }
            case .post(let events):
                // A key during the check: no undo; the ⌥Z goes out before it, in order. Not into a field we no longer
                // allow (a panel opened on top): then only the key goes out.
                commaUndoPending = nil
                if holdAllowed {
                    log.info("comma undo end=key")
                } else {
                    log.info("comma undo end=hold-off")
                }
                for event in events { KeystrokeWriter.release(event, id: Self.swallowedID) }
                return false
            case .pass:
                if key.kind == .keyDown, swallowed.phase == .consumed || swallowed.phase == .reposted { swallowedZ = nil }
            }
        }
        let state = undoState(at: .now)
        switch CommaUndoGate.verdict(kind: key.kind, code: key.code, modifiers: key.modifiers, isRepeat: key.isRepeat,
                                     hasUndo: state.has, windowOpen: state.open, barrierIdle: barrier.isIdle,
                                     editsAllowed: editsAllowed, secure: IsSecureEventInputEnabled(),
                                     canCheck: verifyUndo != nil, deciding: decisionPending) {
        case .ignore:
            return true
        case .skip(let why):
            log.info("comma undo skip why=\(why.rawValue, privacy: .public)")
            return true
        case .later:
            swallowedZ = SwallowedKey(down: key, code: key.code, at: .now, queued: true)
            queuedForDecision = decisionPending
            log.info("comma undo queued held=\(self.barrier.heldCount, privacy: .public) deciding=\(self.decisionPending, privacy: .public)")
            // A ⌥Z that waits for a comma decision is judged when it ends, and at the latest after 1.6 s: then only if the field and the
            // window are the same (decision 53); else it is dropped, as at any change of field.
            if decisionPending {
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(1600)) { [weak self] in
                    guard let self else { return }
                    guard let check = self.focusUnchanged else { return self.perform { $0.startQueuedUndo() } }
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            check { same in
                                self.perform { tap in
                                    if !same, tap.swallowedZ?.phase == .queued { tap.swallowedZ?.fieldChanged() } else { tap.startQueuedUndo() }
                                }
                            }
                        }
                    }
                }
            }
            return false
        case .take:
            guard let request = commaUndoRequest(key) else {
                log.info("comma undo skip why=\(CommaUndoGate.Skip.noEdit.rawValue, privacy: .public)")
                return true
            }
            startCommaCheck(SwallowedKey(down: key, code: key.code, at: .now), request)
            return false
        }
    }

    /// The comma undo that is armed, and whether its window is open (for the log's reasons).
    private func undoState(at now: ContinuousClock.Instant) -> (has: Bool, open: Bool) {
        return (commaUndo != nil, commaUndo.map { now < $0.until } ?? false)
    }

    private typealias UndoRequest = (edit: KeystrokeEdit, expected: String, readable: Bool, places: [String])

    private func startCommaCheck(_ swallowed: SwallowedKey<Barrier.Key>, _ request: UndoRequest) {
        guard let verifyUndo else { return }
        swallowedZ = swallowed
        let requested = stamp
        let started = swallowed.started
        if let runLoop {
            let limit = Int(SwallowedKey<Barrier.Key>.checkLimit / .milliseconds(1))
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(limit)) { [weak self] in
                CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) {
                    self?.expireCommaCheck(requested, started: started)
                }
                CFRunLoopWakeUp(runLoop)
            }
        }
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated {
                verifyUndo(request.expected, request.readable) { verified in
                    self.perform { $0.commaChecked(verified, edit: request.edit, stamp: requested, places: request.places) }
                }
            }
        }
    }

    /// The barrier is free: a ⌥Z that waited behind held keys is judged now, on the typed text they left. No undo
    /// any more (a reset, our later edit, the window): the ⌥Z goes out as typed, in its place after them.
    private func startQueuedUndo() {
        guard var queued = swallowedZ, queued.phase == .queued, barrier.isIdle, !decisionPending else { return }
        let key = queued.down
        let state = undoState(at: .now)
        // Review 32 №11: held for a comma decision, it takes only the undo of a comma armed after the press, never a typo's, nor one
        // armed before (that one would have been taken at once).
        let forDecision = queuedForDecision
        queuedForDecision = false
        let freshComma = commaUndo.map { !$0.isTypo && $0.until - CommaUndo.window >= queued.started } ?? false
        let verdict: CommaUndoGate.Verdict = forDecision && !freshComma
            ? .skip(.notArmed)
            : CommaUndoGate.verdict(kind: key.kind, code: key.code, modifiers: key.modifiers, isRepeat: false,
                                    hasUndo: state.has, windowOpen: state.open, barrierIdle: true,
                                    editsAllowed: editsAllowed, secure: IsSecureEventInputEnabled(),
                                    canCheck: verifyUndo != nil)
        switch verdict {
        case .take:
            // The comma was written a moment ago: a rich field (a contenteditable) shows it a little later, and the check of the undo reads
            // the field (full run 2026-12-19-1103, chrome-rich `g9-undo-fast@10`: `comma undo end=field`, the comma stayed, «ђ» went on).
            // A ⌥Z held for the decision waits until the write is 100 ms old.
            if forDecision, let armed = commaUndo.map({ $0.until - CommaUndo.window }), ContinuousClock.now - armed < .milliseconds(100) {
                queuedForDecision = true
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(100)) { [weak self] in
                    self?.perform { $0.startQueuedUndo() }
                }
                return
            }
            if let request = commaUndoRequest(key) {
                queued.begin(at: .now)
                return startCommaCheck(queued, request)
            }
            log.info("comma undo skip why=\(CommaUndoGate.Skip.noEdit.rawValue, privacy: .public)")
        case .skip(let why):
            log.info("comma undo skip why=\(why.rawValue, privacy: .public)")
        case .ignore, .later:
            break
        }
        let events = queued.giveBack()
        swallowedZ = queued
        for event in events { KeystrokeWriter.release(event, id: Self.swallowedID) }
    }

    /// The undo ⌥Z starts now, if any: our last comma edit, else our commas at Enter in a document.
    private func commaUndoRequest(_ key: Barrier.Key) -> UndoRequest? {
        if let undo = commaUndo, undo.swallows(code: key.code, modifiers: key.modifiers, at: .now) {
            let typed = word.history + word.text
            commaUndo = nil
            logCleared(.used)
            guard let edit = undo.edit(typed: typed) else { return nil }
            return (edit, String(typed.suffix(edit.deleteCount)), false, undo.places)
        }
        return nil
    }

    private func commaChecked(_ verified: Bool, edit: KeystrokeEdit, stamp requested: TapStamp, places: [String]) {
        guard var swallowed = swallowedZ, swallowed.phase == .checking else { return }
        guard stamp == requested else {
            // Not a key or a click (those settled it already): a reset or an edit of ours. Nothing sent.
            swallowed.click()
            swallowedZ = swallowed
            return
        }
        let events = swallowed.checked(verified && editsAllowed, at: .now)
        swallowedZ = swallowed
        guard events.isEmpty else {
            log.info("comma undo end=field")
            for event in events { KeystrokeWriter.release(event, id: Self.swallowedID) }
            return
        }
        commaUndoPending = (edit, requested, places, .now)
        writeCommaUndo()
    }

    /// Our ⌥Z undo, once Option is up. Given up after 2 s: then the ⌥Z goes out after all.
    private func writeCommaUndo() {
        guard let pending = commaUndoPending else { return }
        // A key or a click since the check: `commaKey` and `mouse` settled the swallowed key; anything else drops it.
        guard stamp == pending.stamp else {
            commaUndoPending = nil
            swallowedZ?.click()
            return
        }
        guard var swallowed = swallowedZ else {
            commaUndoPending = nil
            return
        }
        guard barrier.isIdle, editsAllowed else {
            commaUndoPending = nil
            log.info("comma undo end=late")
            for event in swallowed.gaveUp() { KeystrokeWriter.release(event, id: Self.swallowedID) }
            swallowedZ = swallowed
            return
        }
        // The session state may still show Option right after its release passed this tap (synthetic run G9): look
        // again every 20 ms; after 2 s the ⌥Z goes out after all. Review r3 №4, r4 №1: written later than its check, so
        // only while the main thread still allows the field (the tick takes it back under a panel or an owner it cannot
        // read, T2.1); not allowed for 2 s, the ⌥Z is dropped, never typed.
        let step = swallowed.write(canPost: KeystrokeWriter.canPost, allowed: holdAllowed, at: .now)
        swallowedZ = swallowed
        switch step {
        case .now:
            break
        case .retry(let delay):
            return retryCommaUndo(after: delay)
        case .giveUp(let events):
            commaUndoPending = nil
            log.info("comma undo end=late")
            for event in events { KeystrokeWriter.release(event, id: Self.swallowedID) }
            return
        case .drop:
            commaUndoPending = nil
            log.info("comma undo end=hold-off")
            return
        }
        commaUndoPending = nil
        commanding = true
        if run(.command(pending.edit)).contains(where: { if case .edit = $0 { true } else { false } }) {
            swallowedZ?.wrote()
            counters.undos += 1
            // Only the undo of the very edit the capital was folded into (review Д3-4).
            if let folded = foldedPlace, pending.places == [folded.place] {
                foldedPlace = nil
                if undo?.corrected == folded.text { disarm() }
            }
            let places = pending.places
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.onCommaUndone?(places) } }
        } else {
            commanding = false
            for event in swallowedZ?.gaveUp() ?? [] { KeystrokeWriter.release(event, id: Self.swallowedID) }
        }
    }

    private func retryCommaUndo(after delay: Duration) { later(delay) { $0.writeCommaUndo() } }

    private func later(_ delay: Duration, _ block: @escaping (KeyTap) -> Void) {
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(Int(delay / .milliseconds(1)))) { [weak self] in self?.perform(block) }
    }

    /// A ⌥Z whose check did not come back in time is given back as typed, or dropped if keys moved meanwhile. Only the
    /// ⌥Z this timer was started for (`started`, review T1.2 №6).
    private func expireCommaCheck(_ requested: TapStamp, started: ContinuousClock.Instant) {
        guard var swallowed = swallowedZ else { return }
        let expiry = swallowed.expire(started: started, sameText: stamp == requested, at: .now)
        swallowedZ = swallowed
        guard case .post(let events) = expiry else { return }
        log.info("comma undo end=timeout")
        for event in events { KeystrokeWriter.release(event, id: Self.swallowedID) }
    }

    private func writeCommas() {
        guard let pending = pendingCommas else { return }
        // Keys held for a boundary: again when the barrier ends (`ended`).
        guard barrier.isIdle else { return }
        pendingCommas = nil
        // Review r3 №4: a comma waiting for the barrier is written later than the main thread's check; only while it
        // still allows the field (the tick takes it back under a panel or an owner it cannot read, T2.1).
        guard holdAllowed else {
            log.info("comma end=hold-off")
            pending.done?(["idle", "first-look"].contains(holdWhy) ? "focus" : holdWhy)
            return
        }
        // T6.2: a typo fix is written only if its switch, the gate and the undo slot allow it now (`typoBlock`).
        let late = !stamp.sameText(as: pending.stamp)
        if let place = pending.places.first, let fix = place.fix, let why = typoBlock(place: place, late: late) {
            log.info("\(TypoFix.skipLabel(pair: fix.pair), privacy: .public) skip why=\(why, privacy: .public)")
            pending.done?(why)
            return
        }
        let zPending = zBlocksWrite(forComma: pending.places.first?.fix == nil)
        guard textKept(pending.places, stamp: pending.stamp, readable: pending.readable),
              !zPending, editsAllowed, KeystrokeWriter.canPost,
              !IsSecureEventInputEnabled(), let written = CommaPlace.edit(pending.places, typed: word.history + word.text, dropped: word.dropped)
        else {
            log.info("comma end=stale kind=\(TypoFix.skipLabel(pair: pending.places.first?.fix?.pair ?? ""), privacy: .public)")
            pending.done?(zPending ? "undo-pending" : "stale")
            return
        }
        // The text cannot be read: nothing is erased that the app may have made another symbol of.
        if !pending.readable, !PhraseFix.canRetype(String((word.history + word.text).suffix(written.edit.deleteCount))) {
            log.info("comma end=symbols")
            pending.done?("symbols")
            return
        }
        if pending.readable {
            // A check that never came back: its place is free, its caller is told.
            commaVerify.payload?.done?("replaced")
            commaVerify.start((written.edit, written.indices, pending.places, written.replace, pending.done, .now, late))
            if !run(.hold).contains(where: { if case .verify = $0 { true } else { false } }) {
                commaVerify.cancel()
                log.info("comma end=busy")
                pending.done?("busy")
            }
            return
        }
        pending.done?(writeComma(written.edit, indices: written.indices, replace: written.replace,
                                 places: pending.places, generation: nil) ? nil : "unwritten")
    }

    /// The typed text is the one the places were decided on, apart from keys typed since (`TapStamp.sameText`). T6.3: a typo or
    /// tail fix in a readable field (the hold still checks the field) also stays valid after edits of ours that all began behind
    /// its tail (a layout switch or a capital of a later word): they move nothing at the place, and the edit is made on the text as
    /// it is now (`CommaPlace.edit` checks the tail on it). Any reset, any edit that began earlier, or one the log no longer
    /// holds ends it.
    private func textKept(_ places: [CommaPlace], stamp requested: TapStamp, readable: Bool) -> Bool {
        LateWrite.kept(sameText: stamp.sameText(as: requested), allowed: lateFixes, readable: readable,
                       isFix: places.first?.fix != nil, sameResets: stamp.resets == requested.resets,
                       end: places.map { $0.anchor + $0.tail.count }.max() ?? .max, log: ownEdits, since: requested.edits,
                       now: stamp.edits)
    }

    /// The field's answer for a held comma: the edit, or the keys as typed. An answer for an earlier hold (its deadline
    /// passed) only releases what that hold kept, if it still does (review T1.2 №5).
    private func commaChecked(_ generation: UInt32, agrees: Bool) {
        guard let verify = commaVerify.answer(generation) else {
            run(.decision(generation, nil))
            return
        }
        let ms = (ContinuousClock.now - verify.since) / .milliseconds(1)
        let blocked = verify.replace != nil ? verify.places.first.flatMap { typoBlock(place: $0, late: verify.late) } : nil
        // Review r3 №1: a ⌥Z that came during the hold was decided on the undo of the earlier edit; no new edit under it.
        let allowed = agrees && editsAllowed && KeystrokeWriter.canPost && !IsSecureEventInputEnabled() && blocked == nil
            && !zBlocksWrite(forComma: verify.replace == nil)
        let posted = allowed && writeComma(verify.edit, indices: verify.indices, replace: verify.replace,
                                           places: verify.places, generation: generation)
        if !posted {
            run(.decision(generation, nil))
            // The field under the hold: it did not end with the text the edit erases, posting was not allowed, or the
            // barrier did not take the edit.
            let why: StaticString = !agrees ? "mismatch" : !allowed ? "blocked" : "unposted"
            log.info("comma skip=verify why=\(why, privacy: .public) ms=\(ms, privacy: .public)")
            if let blocked {
                log.info("\(TypoFix.skipLabel(pair: verify.places.first?.fix?.pair ?? ""), privacy: .public) skip why=\(blocked, privacy: .public)")
            }
        } else {
            log.info("comma verified ms=\(ms, privacy: .public)")
        }
        verify.done?(posted ? nil : !agrees ? "mismatch" : allowed ? "unwritten" : blocked ?? "blocked")
    }

    /// T6.2: why a typo fix is not written now: its switch, an open comma undo (`TypoFix.blocksWrite`), the gate.
    /// T7: a tail fix (capital, dash, quotes, ellipsis, «?») changes the word at the caret, which the owner sees at once, so
    /// ⌥Z undoing it is the right one and it takes the single undo slot like a comma does (`endCommaUndo(.replaced)`); it
    /// is not held back by an open comma undo as the invisible fix of an earlier word is.
    private func typoBlock(place: CommaPlace, late: Bool) -> String? {
        guard let pair = place.fix?.pair else { return nil }
        if !typos { return "off" }
        let zPending = swallowedZ?.isPending ?? false
        // Decision 48: the layout undo holds back a tail fix only in the word it switched (the same space); later the fix is
        // written and the undo is cleared (`writeComma`).
        let layoutUndo = undo.map { undo in
            TypoFix.layoutUndoOpen(until: undo.until, at: .now) &&
                TypoFix.layoutUndoCovers(index: place.anchor - word.dropped, typedCount: (word.history + word.text).count,
                                         correctedCount: undo.corrected.count, deliveredCount: undo.delivered.count)
        } ?? false
        if TypoFix.blocksWrite(undo: commaUndo, zPending: zPending, layoutUndo: layoutUndo, pair: pair, at: .now) {
            return zPending ? "undo-pending" : TailRules.isTail(pair: pair) ? "layout-undo" : "comma-undo"
        }
        // T6.3: written after edits of ours (`textKept`), the fix is older than what the owner sees at the caret: it does not take
        // the open ⌥Z of a comma, and a typo does not take the double-Shift undo of a later switch of layout.
        if late {
            let commaOpen = commaUndo.map { !$0.isTypo && TypoFix.layoutUndoOpen(until: $0.until, at: .now) } ?? false
            let anyOpen = commaUndo.map { $0.isTypo ? TypoFix.layoutUndoOpen(until: $0.until, at: .now) : $0.holdsTypos(at: .now) } ?? false
            let layoutOpen = undo.map { TypoFix.layoutUndoOpen(until: $0.until, at: .now) } ?? false
            if let why = LateWrite.blocked(pair: pair, commaUndoOpen: commaOpen, anyUndoOpen: anyOpen, layoutUndoOpen: layoutOpen) {
                return why
            }
        }
        return typoGate?(pair)
    }

    /// Posts our commas: as a command, or as the decision of the hold that confirmed them.
    private func writeComma(_ edit: KeystrokeEdit, indices: [Int], replace: (index: Int, count: Int, text: String)?,
                            places: [CommaPlace], generation: UInt32?) -> Bool {
        if replace != nil, undo != nil { log.info("layout undo cleared why=\(TypoFix.skipLabel(pair: places.first?.fix?.pair ?? ""), privacy: .public)") }
        disarm()
        commanding = true
        commaInsert = replace == nil ? indices : nil
        typoReplace = replace
        let input: Barrier.Input = generation.map { .decision($0, edit) } ?? .command(edit)
        let posted = run(input).contains { if case .edit = $0 { true } else { false } }
        commaInsert = nil
        typoReplace = nil
        if posted {
            // A fix that takes the ⌥Z of a comma still in its own window (the hold of `TypoFix.commaHold` ended): its undo teaches nothing
            // (merge review 32 №1). The double undo (the comma's ⌥Z back after the fix is taken back) is not done.
            let displacing = replace != nil && !TailRules.isTail(pair: places.first?.fix?.pair ?? "") &&
                (commaUndo.map { !$0.isTypo && ContinuousClock.now < $0.until } ?? false)
            endCommaUndo(.replaced)
            armCommaUndo(replace == nil ? CommaUndo(edit: edit, indices: indices, places: places.map(\.place), at: .now)
                                        : places.first.flatMap { CommaUndo(typo: $0, edit: edit, at: .now, displacing: displacing) })
        } else {
            commanding = false
        }
        return posted
    }

    /// The typed history was cut: our earlier positions mean nothing (`OwnEdits`).
    private func historyCut() {
        miss(.phrase, "lost-edit", words: [])
        word.reset(.length)
        ownEdits.invalidateLast()
    }

    private func endCommaUndo(_ why: CommaUndoGate.Cleared) {
        foldedPlace = nil
        let armed = commaUndo != nil
        commaUndo = nil
        commaUndoPending = nil
        if armed { logCleared(why) }
    }

    /// Session 17: why a ⌥Z did or did not undo is in the log, by reason codes only.
    private func armCommaUndo(_ undo: CommaUndo?) {
        commaUndo = undo
        if let undo { log.info("comma undo armed n=\(undo.distances.count, privacy: .public)") }
    }

    private func logCleared(_ why: CommaUndoGate.Cleared) {
        log.info("comma undo cleared why=\(why.why, privacy: .public)")
    }

    private func disarm() {
        guard undo != nil else { return }
        undo = nil
        notify(.disarmed)
    }

    /// Called from `ContinuationTapHook.press` (`insert`) under the hook's lock: nothing reached from here may call
    /// `continuation?.reset()` or any other method of the hook that takes that lock (review №14).
    private func resetWord(_ reason: TypedWord.Reset, late: Bool = false) {
        defer { if continuation != nil { mirror("") } }
        let typed = word.history + word.text
        let app = fragmentApp ?? frontApp.withLock { $0 }
        lineStarts.ended(app: app, typed: !typed.isEmpty, reason: reason, terminal: app.map(HostFieldPolicy.isTerminal) ?? false)
        forgotten(typed, reason)
        if reason == .focus, !typed.isEmpty { miss(.line, focusCause) }
        recorder?.close(app: app, end: reason.rawValue, text: typed, secure: reason == .secure || fragmentSecure || fragmentDropped || IsSecureEventInputEnabled())
        // Another app or a panel has the keys, with no ⌘Tab. What was typed over the panel is not kept: it may be meant for a password manager.
        if reason == .focus, ["another-app", "foreign"].contains(focusCause), LeftLine.isWhole(dropped: fragmentDropped, clean: fragmentClean, keys: heard.user) {
            leftLine.leave(app: app, word: word, run: Int(stamp.resets), secret: fragmentSecure || IsSecureEventInputEnabled() || secret.withLock({ $0.marksHistory }), at: .now)
            expireLeftLine()
        }
        emitFragment(typed, reason)
        word.reset(reason, late: late)
        // Another window noticed late too: `beginLine` does nothing if a word was being typed then.
        if lineStarts.begins(in: frontApp.withLock { $0 }, window: late) { word.beginLine() }
        disarm()
        reset(reason, late: late)
        // A swallowed ⌥Z never goes to another field later: dropped, nothing sent, nothing undone.
        swallowedZ?.fieldChanged()
    }

    /// The typed text is unknown from here: the comma ledger starts a new run, a new line after Enter or
    /// another field, and our comma can no longer be undone.
    private func reset(_ reason: TypedWord.Reset, late: Bool = false) {
        if reason == .click || reason == .shortcut || reason == .focus && !late { switchResets.withLock { $0 &+= 1 } }
        // T2.1: the history ended in time, by a key or a click (Esc or Enter closing a panel among them).
        if reason == .click || reason == .shortcut || reason == .navigation || reason == .line ||
            reason == .emptyBackspace || reason == .focus && !late {
            heardCounts.withLock { $0.resets &+= 1 }
        }
        stamp.reset()
        opening = nil
        undoneWords.clear()
        if reason == .line || reason == .focus { lines &+= 1 }
        endCommaUndo(.reset(reason))
    }

    /// T5.1: hands a piece of typing to the main thread. Only the copy of at most 256 characters and a flag read here;
    /// the checks, the scrubbing and the disk are elsewhere. Resets that leave the text doubtful (`length`, `secure`,
    /// `tap`, `source`) hand over nothing.
    private func emitFragment(_ text: String, _ reason: TypedWord.Reset) {
        defer { fragmentApp = nil; fragmentSecure = false; fragmentDropped = false }
        guard !fragmentDropped else { return }
        switch reason {
        case .length, .secure, .tap, .source: return
        default: break
        }
        guard let onFragment, text.count >= TypingHistory.minimumLength else { return }
        let fragment = Fragment(text: String(text.suffix(256)), app: fragmentApp, secure: fragmentSecure || IsSecureEventInputEnabled(),
                                reason: reason, date: Date())
        DispatchQueue.main.async { MainActor.assumeIsolated { onFragment(fragment) } }
    }

    private func notify(_ event: UndoEvent) {
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.onUndo?(event) } }
    }

    private func checkSender(_ event: CGEvent) {
        guard let expectedSender,
              pid_t(truncatingIfNeeded: event.getIntegerValueField(.eventSourceUnixProcessID)) != expectedSender
        else { return }
        counters.foreign += 1
        editsAllowed = false
        run(.interrupt(.foreign))
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.onForeign?() } }
    }

    private static func modifiers(_ flags: CGEventFlags) -> KeyModifiers {
        var result: KeyModifiers = []
        if flags.contains(.maskShift) { result.insert(.shift) }
        if flags.contains(.maskControl) { result.insert(.control) }
        if flags.contains(.maskAlternate) { result.insert(.option) }
        if flags.contains(.maskCommand) { result.insert(.command) }
        if flags.contains(.maskSecondaryFn) { result.insert(.function) }
        if flags.contains(.maskAlphaShift) { result.insert(.capsLock) }
        return result
    }

    private func character(_ code: UInt16, _ modifiers: KeyModifiers) -> Character? {
        table?.character(code: code, modifiers: modifiers)
    }

    private func expireLeftLine() {
        guard !leftLine.isEmpty else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + LeftLine.limit / .seconds(1)) { [weak self] in
            self?.perform { $0.leftLine.expire(at: .now) }
        }
    }

    private func typesLetter(_ event: CGEvent) -> Bool {
        let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode)), modifiers = Self.modifiers(event.flags)
        guard let character = character(code, modifiers), character.isLetter else { return false }
        return TypedWord.kind(code: code, character: character, modifiers: modifiers) == .typed
    }

    /// - edited: by a correction; the key it was held for is still to come.
    private func mirror(_ typed: String, edited: Bool = false) {
        let tail = TypedTail(typed, run: stamp.resets), keys = edited ? nil : heard.user - underWay.count
        typedMirror.withLock { $0 = .init(tail, keys: keys ?? $0.keys) }
    }

    private func tellTyped(edited: Bool = false) {
        if tellsTyped { onTyped?(typedMirror.withLock { $0 }, edited) }
    }

    private func feed(_ event: CGEvent) {
        defer { if continuation != nil { mirror(word.history + word.text); tellTyped() } }
        let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let modifiers = Self.modifiers(event.flags)
        let typed = character(code, modifiers)
        stamp.delivered()
        // T5.1: a piece of typing begins at its first key; `keyDown` clears the text at a reset, so it is read first.
        if word.history.isEmpty && word.keys.isEmpty {
            fragmentApp = frontApp.withLock { $0 }
            fragmentSecure = false
            fragmentDropped = false
        }
        if code == 48, modifiers.contains(.command) {
            leftLine.tab(app: frontApp.withLock { $0 }, word: word, run: Int(stamp.resets), secret: fragmentSecure || fragmentDropped || IsSecureEventInputEnabled(), at: .now)
            expireLeftLine()
        } else if TypedWord.kind(code: code, character: typed, modifiers: modifiers) != .kept {
            leftLine.touch(app: frontApp.withLock { $0 })
        }
        var finished: String?
        switch TypedWord.kind(code: code, character: typed, modifiers: modifiers) {
        case .reset: finished = word.history + word.text
        case .erased where word.keys.isEmpty: finished = word.history
        default: break
        }
        // T3.1: only a word typed by hand with plain keys is decided early, and once. A key that begins a word (after a
        // boundary, a reset or an erase to nothing) starts it clean.
        if word.keys.isEmpty { earlyClean = true; earlyDone = false }
        // A word too long to be one ends the line with no key of its own: what was typed before it.
        let before = word.keys.count >= TypedWord.limit ? word.history : ""
        // Before the key too: an edit of ours may have changed it since the last one.
        opening?.stands(word.history + word.text)
        let outcome = word.keyDown(code: code, character: typed, modifiers: modifiers)
        if let onOpening, outcome == .typed, word.history.isEmpty, word.keys.count == 1, !word.originIntact, !word.partial, !IsSecureEventInputEnabled() {
            let run = Int(stamp.resets)
            opening = LineOpening(run: run, dropped: word.dropped)
            DispatchQueue.main.async { MainActor.assumeIsolated { onOpening(run) } }
        }
        opening?.stands(word.history + word.text)
        if outcome == .reset(.length) { forgotten(before, .length) }
        if outcome == .reset(.line), let finished { lineEnded(finished, tab: code == 48) }
        if let recorder {
            switch outcome {
            case .typed, .boundary: recorder.add(.key(typed ?? " "))
            case .erased: recorder.add(.erase)
            case .kept, .reset(.shortcut), .reset(.navigation): recorder.add(.shortcut(code, modifiers))
            case .reset(.line): recorder.add(.key("\n"))
            case .reset: break
            }
            if secret.withLock({ $0.window }) { recorder.hide() }
            if case .reset(let reason) = outcome {
                recorder.close(app: fragmentApp ?? frontApp.withLock { $0 }, end: reason.rawValue, text: finished ?? "", secure: fragmentSecure || fragmentDropped || IsSecureEventInputEnabled())
            }
        }
        if case .reset(let reason) = outcome {
            let app = fragmentApp ?? frontApp.withLock { $0 }
            lineStarts.ended(app: app, typed: finished?.isEmpty == false, reason: reason, code: code, modifiers: modifiers, terminal: app.map(HostFieldPolicy.isTerminal) ?? false)
            if lineStarts.begins(in: app) { word.beginLine() }
        }
        if outcome == .erased { earlyClean = false }
        if case .reset(let reason) = outcome, let finished {
            forgotten(finished, reason)
            emitFragment(finished, reason)
        }
        if outcome == .typed || outcome == .boundary, IsSecureEventInputEnabled() || secret.withLock({ $0.marksHistory }) { fragmentSecure = true }
        askEarly(outcome)
        if case .reset(let reason) = outcome { reset(reason) }
        if var commaUndo {
            let kept = commaUndo.delivered(outcome)
            self.commaUndo = kept ? commaUndo : nil
            if !kept { logCleared(.erased) }
        }
        // G9: a space reached the app. The main thread decides outside any hold. A sentence sign alone is not
        // enough: `site.ru` or `3.5` go on after it, so `.?!` counts at the space after it (or at Enter).
        if commas || typos, editsAllowed, holdAllowed, code == 49, outcome == .boundary {
            let boundary = CommaBoundary(typed: word.history + word.text, stamp: stamp, dropped: word.dropped,
                                         originKnown: word.originIntact, at: .now, line: lines, reopens: word.reopens)
            if commas, let onComma {
                // The 1.5 s of `decisionPending` count from the newest decision (review 32 №13).
                commaDeciding.withLock { state in
                    state.since = .now
                    state.count += 1
                }
                DispatchQueue.main.async { MainActor.assumeIsolated { onComma(boundary) } }
            }
            if typos, let onTypo { DispatchQueue.main.async { MainActor.assumeIsolated { onTypo(boundary) } } }
        } else if code == 49, outcome == .boundary, commas || typos, editsAllowed, !holdAllowed,
                  let last = word.history.suffix(TypedWord.limit + 1).split(separator: " ").last, last.contains(where: \.isLetter) {
            // Nor is it handed over for its commas, typos and the phrase.
            miss(.phrase, holdWhy, words: [String(last)])
        }
        guard var undo else { return }
        switch outcome {
        case .kept:
            return
        case .reset:
            return disarm()
        // The edited word's own boundary arrives first.
        case .boundary where !undo.boundarySeen:
            undo.boundarySeen = true
        case .typed, .boundary:
            guard undo.boundarySeen, typed != nil else { return disarm() }
            undo.keys.append((code, modifiers.intersection([.shift, .capsLock])))
        case .erased:
            // The buffer had a key of the current word, which is the last key here.
            guard undo.boundarySeen, !undo.keys.isEmpty, !undo.delivered.isEmpty else { return disarm() }
            undo.keys.removeLast()
            undo.delivered.removeLast()
            self.undo = undo
            return
        }
        undo.delivered.append(typed ?? " ")
        // Bounded by what one keystroke edit may erase.
        guard undo.corrected.count + undo.delivered.count <= TypedWord.limit else { return disarm() }
        self.undo = undo
    }

    /// T3.1: after a delivered letter, outside any hold or check, the main thread may decide the word typed so far.
    private func askEarly(_ outcome: TypedWord.Outcome) {
        guard early, earlyClean, !earlyDone, outcome == .typed, !undoneWords.begins(word.text), barrier.isIdle, editsAllowed, swallowedZ == nil,
              commaUndoPending == nil, pendingCommas == nil, let onEarly,
              EarlyWord.asks(word: word.text, language: language, allowed: holdAllowed, partial: word.partial)
        else { return }
        let request = EarlyRequest(word: word.text, history: word.history, startsAfterBoundary: word.startsAfterBoundary,
                                   layout: table?.id, stamp: stamp, began: .now)
        DispatchQueue.main.async { MainActor.assumeIsolated { onEarly(request) } }
    }

    /// Holds only a space after a word the main thread could edit; checks nothing outside this thread
    /// except the right to post, which is cached for a second.
    private func decides(_ key: Barrier.Key) -> Bool {
        guard editsAllowed else { return false }
        if key.code != 49 {
            // Decision 61: the owner's sign ends the phrase.
            guard signs, !word.partial, PhraseEnd.holds(sign: character(key.code, key.modifiers), code: key.code, modifiers: key.modifiers,
                                                        typed: word.history + word.text, word: String(word.last), allowed: holdAllowed)
            else { signMissed(key); return false }
        } else {
            // A word begun before a late reset: its first keys may be in another window.
            guard !word.partial, !undoneWords.contains(word.text), BoundaryWord.holds(word: word.text, code: key.code, modifiers: key.modifiers,
                                                    language: language, allowed: holdAllowed) else { spaceMissed(key); return false }
        }
        if postAccess.map({ ContinuousClock.now - $0.checked > .seconds(1) }) ?? true {
            postAccess = (.now, CGPreflightPostEventAccess())
        }
        // Without the right to post, held keys could not be posted again.
        guard postAccess?.allowed == true else { miss(key.code == 49 ? .layout : .phrase, "no-access", words: []); return false }
        guard !IsSecureEventInputEnabled(), !secret.withLock({ $0.blocks }) else {
            resetWord(.secure)
            return false
        }
        boundaryKey = key
        return true
    }

    @discardableResult
    private func run(_ input: Barrier.Input) -> [Barrier.Output] {
        let wasIdle = barrier.isIdle
        let outputs = barrier.handle(input, at: .now) { decides($0) }
        process(outputs)
        // A ⌥Z that came while the keys were held is judged first: the commas below wait for its check.
        if !wasIdle, barrier.isIdle { startQueuedUndo() }
        // A comma decided while keys were held waits for the barrier. `ended` cannot write it while the last held key
        // is still on its way to the app, and the barrier turns idle when that key passes, with no output of its own
        // (review T1.2 №3): write it now, not at the next space or Enter.
        if !wasIdle, barrier.isIdle, pendingCommas != nil {
            log.info("comma resume=idle")
            perform { $0.writeCommas() }
        }
        return outputs
    }

    private func process(_ outputs: [Barrier.Output]) {
        for output in outputs {
            switch output {
            case .pass:
                break
            case .hold:
                counters.held += 1
            case .decide(let generation):
                request(generation)
            case .verify(let generation):
                // Keys are held now: the typed text is what the edit erases.
                started = (.now, "verify", nil)
                commaVerify.holding(generation)
                guard let verify = commaVerify.payload, let verifyUndo else {
                    perform { $0.commaChecked(generation, agrees: false) }
                    continue
                }
                let expected = String((word.history + word.text).suffix(verify.edit.deleteCount))
                DispatchQueue.main.async { [self] in
                    MainActor.assumeIsolated {
                        verifyUndo(expected, true) { agrees in self.perform { $0.commaChecked(generation, agrees: agrees) } }
                    }
                }
            case .edit(let edit, let generation):
                // A command (an undo, a conversion, commas written by the history) starts its barrier here.
                if started == nil { started = (.now, "command", nil) }
                let posted = KeystrokeWriter.post(edit, generation: generation)
                recorder?.add(.edit(erased: edit.deleteCount, text: edit.text))
                // T8.2: the text a suggestion was made for has changed under it.
                continuation?.reset(.hidden)
                stamp.edited()
                ownEdits.record(count: stamp.edits, start: word.dropped + (word.history + word.text).count - edit.deleteCount)
                // Our later edit at the end moves our commas; one that reaches them ends their undo.
                if var commaUndo {
                    let kept = commaUndo.edited(deleteCount: edit.deleteCount, inserted: edit.text.count)
                    self.commaUndo = kept ? commaUndo : nil
                    if !kept { logCleared(.edited) }
                }
                if let typoReplace {
                    // T6.2: our typo fix: the history gets the corrected letters, the current word keeps its keys.
                    if !word.replace(at: typoReplace.index, count: typoReplace.count, with: typoReplace.text) {
                        historyCut()
                    }
                } else if let commaInsert {
                    // Our commas: the history gets them, the current word keeps its keys.
                    if !word.insert(",", at: commaInsert) { historyCut() }
                } else if retyping {
                    // T3.1: the word being typed now reads in the other layout, on the same keys; its history stays.
                    if !word.retype(as: edit.text) { historyCut() }
                } else if commanding || undoing {
                    // A command or an undo rewrote the end of the typed text; the history follows it, so a repeated
                    // double Shift converts the restored word back where the field is not readable (owner, build 22).
                    word.replaceTyped(edit.deleteCount, with: edit.text)
                    if word.history.isEmpty, !edit.text.isEmpty { miss(.phrase, "lost-edit", words: []) }
                } else {
                    // The text after an earlier edit changes now: only this edit may be undone, however
                    // its barrier ends (edited, layout failed, interrupted or stalled).
                    disarm()
                    // T3.2: the original is all the edit erases: one word, or a short first word with the second one.
                    if edit.layout != nil, let asked, let table = asked.table, let original = word.ending(edit.deleteCount) {
                        undo = Undo(original: original, corrected: edit.text, boundary: asked.boundary, table: table,
                                    until: .now + .seconds(10), began: asked.began)
                        announce = true
                    }
                    word.replaceEnd(edit.deleteCount, with: edit.text)
                    if word.history.isEmpty, !edit.text.isEmpty { miss(.phrase, "lost-edit", words: []) }
                    // T6.3: a capital folded into this layout edit has its own ⌥Z (it takes the place of an open comma undo,
                    // which the owner no longer sees at the caret); the double Shift gives all of it back as typed.
                    if let fold = pendingFold, fold.text == edit.text {
                        endCommaUndo(.replaced)
                        armCommaUndo(CommaUndo(folded: fold.old, new: fold.new, pair: fold.pair, edit: edit, at: .now))
                        foldedPlace = (TypoRefusals.place(pair: fold.pair), edit.text)
                    }
                }
                pendingFold = nil
                if tellsTyped { mirror(word.history + word.text, edited: true); tellTyped(edited: true) }
                counters.edits += 1
                counters.backspaces += edit.deleteCount
                counters.unicodeUnits += edit.text.utf16.count
                log.info("edit erase=\(edit.deleteCount, privacy: .public) insert=\(edit.text.count, privacy: .public) events=\(posted, privacy: .public)")
            case .switchLayout(let id, let generation):
                switching.withLock { $0 = generation }
                DispatchQueue.main.async { [weak self, switching] in
                    // A barrier that ended meanwhile (reset, interrupt, stop) must not switch the layout.
                    guard switching.withLock({ $0 == generation }) else { return }
                    let table = MainActor.assumeIsolated { LayoutTable.select(id) }
                    let language = MainActor.assumeIsolated { BoundaryDecision.language() }
                    self?.perform { tap in
                        tap.language = language
                        if let table {
                            tap.table = table
                            tap.counters.switches += 1
                        } else {
                            tap.counters.switchFailures += 1
                        }
                        tap.run(.layout(generation, table != nil))
                    }
                }
            case .replay(let key, let id):
                counters.replays += 1
                KeystrokeWriter.replay(key, id: id, table: table)
            case .release(let key, let id):
                counters.releases += 1
                KeystrokeWriter.release(key, id: id)
            case .dropped(let count):
                counters.dropped += count
                log.info("barrier drop=focus held=\(count, privacy: .public) kind=\(self.started?.kind ?? "none", privacy: .public) why=\(self.movedWhy, privacy: .public)")
            case .discard:
                break
            case .end(let reason):
                lastEnd = reason
                switching.withLock { $0 = nil }
                ended(reason)
                counters.ends[reason.rawValue, default: 0] += 1
                // ms: from the decision request (or the field check, or the command) to the end; key: from the
                // boundary key's arrival, the time it was held (a queued space waited before its request).
                let now = ContinuousClock.now
                let ms = started.map { (now - $0.at) / .milliseconds(1) } ?? -1
                let key = started?.key.map { (now - $0) / .milliseconds(1) } ?? -1
                let kind = started?.kind ?? "none"
                started = nil
                recorder?.add(.hold(kind: "\(kind)", end: reason.rawValue, ms: Int(ms), waiting: barrier.heldCount))
                log.info("barrier end=\(reason.rawValue, privacy: .public) held=\(self.barrier.heldCount, privacy: .public) ms=\(ms, privacy: .public) kind=\(kind, privacy: .public) key=\(key, privacy: .public)")
            }
        }
        if let timer {
            let delay = barrier.deadline.map { max(0, ($0 - .now) / .seconds(1)) }
            CFRunLoopTimerSetNextFireDate(timer, delay.map { CFAbsoluteTimeGetCurrent() + $0 } ?? .greatestFiniteMagnitude)
        }
    }

    private func ended(_ reason: BarrierEnd) {
        // A capital folded into a layout edit was told before the reply; if that edit was not written it is not for the next one.
        pendingFold = nil
        if pendingCommas != nil { perform { $0.writeCommas() } }
        if commanding {
            commanding = false
        } else if undoing {
            undoing = false
            notify(.undone(reason == .edited || reason == .layoutFailed, original: undoingWord))
        } else if announce, let undo {
            if reason == .edited { counters.editMs.append((ContinuousClock.now - undo.began) / .milliseconds(1)) }
            notify(.armed(switched: reason == .edited, began: undo.began))
            if reason == .layoutFailed { miss(.layout, "layout-failed", words: []) }
        }
        announce = false
    }

    private func request(_ generation: UInt32) {
        let partial = word.partial
        let finished = word.take()
        let began = ContinuousClock.now
        let kind: BoundaryKind = boundaryKey.map { $0.code != 49 } == true ? .sign : .space
        started = (began, kind == .sign ? "sign" : "space", boundaryKey?.arrived)
        let typed = boundaryKey.flatMap { character($0.code, $0.modifiers) } ?? " "
        // The sign ends the word as a space does for the layout rule.
        let boundary = kind == .sign ? " " : typed
        asked = (finished.text, typed, table, began, kind)
        announce = false
        counters.decisions += 1
        log.info("decide length=\(finished.keys.count, privacy: .public)")
        let request = Boundary(word: finished.text, history: finished.history,
                               startsAfterBoundary: finished.startsAfterBoundary, character: boundary, layout: table?.id,
                               began: began, kind: kind, run: stamp.resets &+ word.reopens, line: lines,
                               partial: partial || undoneWords.contains(finished.text), undone: !undoneWords.isEmpty, resets: stamp.resets,
                               originKnown: word.originIntact)
        let decide = self.decide
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            MainActor.assumeIsolated {
                decide(request) { [self] edit in
                    self.perform { tap in
                        let ms = (ContinuousClock.now - began) / .milliseconds(1)
                        tap.counters.decisionMs.append(ms)
                        tap.log.info("decision edit=\(edit != nil, privacy: .public) ms=\(ms, privacy: .public)")
                        // The last check before posting happens here, in the same call chain as the post.
                        // T3.2: an edit over more than the word (a pair) needs the first word in the typed history, or
                        // double Shift could not restore it (review fix 28).
                        var erasable = true
                        if let edit, let asked = tap.asked, asked.kind == .space {
                            erasable = tap.word.erasable(edit.deleteCount, wordLength: asked.word.count)
                        }
                        if !erasable { tap.log.info("decision refused why=no-first-word") }
                        let allowed = tap.editsAllowed && KeystrokeWriter.canPost && erasable
                        let written = tap.run(.decision(generation, allowed ? edit : nil))
                            .contains { if case .edit = $0 { true } else { false } }
                        if let edit, let onDecided = tap.onDecided {
                            let layout = edit.layout != nil
                            let why = written ? nil : !erasable ? "blind-start" : !allowed ? "blocked"
                                : tap.lastEnd == .modifiers ? "modifiers" : tap.lastEnd == .interrupted ? "interrupted" : "deadline"
                            DispatchQueue.main.async { MainActor.assumeIsolated { onDecided(layout, why) } }
                        }
                    }
                }
            }
        }
    }
}
