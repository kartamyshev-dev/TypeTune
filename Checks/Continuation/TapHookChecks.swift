import CoreGraphics
import Foundation

// T8.2: what the tap thread's hook does with each key: takes it or lets it go, writes the text before it answers, and
// loses nothing when the write fails. Plain calls, no tap, no events.
func checkContinuationTapHook() {
    var count = 0
    func expect(_ condition: Bool, _ why: @autoclosure () -> String) {
        guard condition else { print("T8.2 hook: \(why())"); exit(1) }
        count += 1
    }
    let tab = 48, right = 124, escape = 53
    final class Box: @unchecked Sendable { var changes: [ContinuationTapHook.Change] = [] }
    func hook(_ text: String, host: ContinuationHost = .regular) -> (ContinuationTapHook, Box) {
        let hook = ContinuationTapHook()
        let box = Box()
        hook.onChange = { box.changes.append($0) }
        hook.present(text: text, host: host)
        return (hook, box)
    }
    func press(_ hook: ContinuationTapHook, _ code: Int, _ characters: String = "", _ flags: ContinuationModifiers = [], repeated: Bool = false) -> ContinuationTapHook.Verdict {
        hook.press(code: code, characters: characters, flags: flags, isRepeat: repeated)
    }
    func take(_ hook: ContinuationTapHook, all: Bool, posts: Bool = true) -> [String] {
        var written: [String] = []
        hook.take(all: all) { written.append($0); return posts }
        return written
    }

    // Nothing on the screen: every key is the app's, a tap writes nothing and spoils no request that is on its way.
    let idle = ContinuationTapHook()
    for code in [tab, right, escape, 0] { expect(press(idle, code) == .pass, "idle hook took key \(code)") }
    let before = idle.sequence
    expect(take(idle, all: true).isEmpty && idle.sequence == before && idle.release(code: escape) == .pass, "idle hook wrote or took a release")

    // The right ⌥: all of it, byte for byte.
    let text = "тест, мир — ёж 👍"
    var (h, box) = hook(text)
    let asked = h.sequence
    var written = take(h, all: true)
    expect(written == [text] && written.joined().utf8.elementsEqual(text.utf8), "wrote \(written)")
    expect(!h.current.visible && h.current.remaining.isEmpty && box.changes == [.accepted(text: text, remaining: "")], "changes \(box.changes)")
    expect(take(h, all: true).isEmpty, "twice")
    expect(!h.present(text: "поздно", host: .regular, ifSequence: asked), "a suggestion asked for before the tap is stale")

    // The right ⌘: one word at a time, the pieces add up to the text exactly.
    (h, box) = hook(text)
    written = []
    while h.current.visible, written.count < 20 { written += take(h, all: false) }
    expect(written.joined() == text && written.first == "тест,", "pieces \(written)")
    expect(box.changes.first == .accepted(text: "тест,", remaining: " мир — ёж 👍"), "changes \(box.changes)")

    // A write that fails: the suggestion is gone, nothing half done.
    (h, box) = hook(text)
    expect(take(h, all: false, posts: false) == ["тест,"] && !h.current.visible && box.changes == [.hidden], "failed write \(box.changes)")

    // Tab and → are the app's everywhere, and the suggestion goes.
    for host: ContinuationHost in [.regular, .terminalOrCode] {
        for (code, characters) in [(tab, "\t"), (right, "")] {
            (h, box) = hook(text, host: host)
            expect(press(h, code, characters) == .pass && !h.current.visible && box.changes == [.hidden] && h.release(code: code) == .pass, "key \(code) belongs to the app: \(host)")
        }
    }

    // Esc hides and is taken (its repeat and release too); in a terminal or editor it goes to the app.
    (h, box) = hook(text)
    expect(press(h, escape, "\u{1B}") == .consume && !h.current.visible && box.changes == [.dismissed], "Esc changes \(box.changes)")
    expect(press(h, escape, "\u{1B}", repeated: true) == .consume && h.release(code: escape) == .consume && h.release(code: escape) == .pass, "repeat and release of Esc, once")
    (h, box) = hook(text, host: .terminalOrCode)
    expect(press(h, escape, "\u{1B}") == .pass && !h.current.visible, "Esc in a terminal belongs to the app")

    // Letters shorten the suggestion and always go to the app; a wrong one ends it.
    (h, box) = hook(text)
    expect(press(h, 17, "т") == .pass && h.current.remaining == "ест, мир — ёж 👍", "typed т")
    expect(press(h, 14, "е") == .pass && h.current.remaining == "ст, мир — ёж 👍", "typed е")
    expect(box.changes == [.shortened("ест, мир — ёж 👍"), .shortened("ст, мир — ёж 👍")], "shorten changes \(box.changes)")
    expect(press(h, 0, "ф") == .pass && !h.current.visible, "a wrong letter ends it")
    expect(box.changes.last == .hidden, "wrong letter change")

    // Shift keeps it, a command key does not; Backspace ends it.
    (h, box) = hook("Тест")
    expect(press(h, 17, "Т", [.shift]) == .pass && h.current.remaining == "ест", "shifted letter in the text")
    expect(press(h, 8, "c", [.command]) == .pass && !h.current.visible, "⌘C ends it")
    (h, box) = hook(text)
    expect(press(h, 51, "") == .pass && !h.current.visible, "Backspace ends it")

    // A click, a field change or a disabled tap: `reset` ends it and says so once.
    (h, box) = hook(text)
    h.reset()
    h.reset()
    expect(!h.current.visible && box.changes == [.hidden] && take(h, all: true).isEmpty, "reset changes \(box.changes)")

    // How it ended, for the diary: the poll may see it gone before the change arrives, so the hook remembers.
    func ends(_ text: String = "тест мир", host: ContinuationHost = .regular, _ act: (ContinuationTapHook) -> Void) -> String {
        let (h, _) = hook(text, host: host)
        expect(h.ended.how == nil && !h.ended.took, "a new one has not ended")
        act(h)
        return ContinuationRules.ended(h.ended.how, took: h.ended.took, why: "key")
    }
    expect(ends { _ = take($0, all: true) } == "end-taken", "all of it at once")
    expect(ends { _ = take($0, all: false); _ = take($0, all: false) } == "end-taken", "all of it word by word")
    expect(ends { _ = take($0, all: false); _ = press($0, 0, "ф") } == "end-part", "a part, then something else")
    expect(ends("да") { _ = press($0, 2, "д"); _ = press($0, 0, "а") } == "end-typed", "the same typed by hand")
    expect(ends { _ = press($0, 17, "т"); _ = press($0, 0, "ф") } == "end-other", "another letter")
    expect(ends { _ = press($0, 51, "") } == "end-other" && ends { _ = press($0, 49, " ") } == "end-other", "Backspace, a space")
    expect(ends { _ = press($0, escape, "\u{1B}") } == "end-esc" && ends(host: .terminalOrCode) { _ = press($0, escape, "\u{1B}") } == "end-esc", "Esc, whoever gets it")
    expect(ends { $0.reset() } == "end-away" && ends { _ = press($0, 36, "\r") } == "end-away" && ends { _ = press($0, right, "\u{F703}") } == "end-away", "a click, Enter, an arrow")
    expect(ends { _ = press($0, 8, "", [.command]) } == "end-away", "a shortcut")
    expect(ends { $0.reset(.hidden); $0.reset() } == "end-hidden", "our own edit; the first end counts")
    expect(ends { _ = take($0, all: false, posts: false) } == "end-hidden", "a write that failed")
    expect(ContinuationRules.ended(nil, took: false, why: "idle") == "end-hidden" && ContinuationRules.ended(nil, took: false, why: "field") == "end-away"
           && ContinuationRules.ended(nil, took: true, why: "idle") == "end-part", "taken off the screen by the app")
    (h, box) = hook(text)
    _ = take(h, all: false)
    h.present(text: "ещё", host: .regular)
    expect(h.ended.how == nil && !h.ended.took, "the next one starts anew")

    // A suggestion the app's own replaced: shown with `yielding`, nothing is taken.
    let yielded = ContinuationTapHook()
    yielded.present(text: text, host: .regular, yielding: true)
    expect(take(yielded, all: true).isEmpty, "taken while yielding to the app")

    // Flags from the event.
    expect(ContinuationTapHook.flags([.maskAlternate, .maskSecondaryFn]) == [.option, .function], "flags")
    // A card on the screen can be taken, always. Live, 2026-12-29: the tap believed another app to be in front than the one the card was made for, and for a whole run the right ⌘ and ⌥
    // took nothing: the card stood, and went at the tap.
    let (card, told) = hook("мир")
    card.reset()
    card.setFront("com.apple.Terminal")
    expect(card.present(text: "мир", host: .terminalOrCode, bundle: "com.apple.Terminal") && take(card, all: true) == ["мир"], "a card for the app in front is taken")
    card.setFront("us.zoom.xos")
    expect(!card.present(text: "мир", host: .terminalOrCode, bundle: "com.apple.Terminal") && !card.current.visible, "a card for an app the tap does not have in front is not shown")
    card.setFront("com.apple.Terminal")
    card.present(text: "мир", host: .terminalOrCode, bundle: "com.apple.Terminal")
    told.changes = []
    card.setFront("com.apple.Terminal")
    expect(card.current.visible && told.changes.isEmpty, "the same app told again")
    card.setFront("us.zoom.xos")
    expect(!card.current.visible && told.changes == [.hidden], "another app comes to the front: the card goes, not at the next key")
    card.setFront("com.apple.Terminal")
    card.present(text: "мир", host: .terminalOrCode, bundle: "com.apple.Terminal")
    told.changes = []
    card.setShut(true)
    expect(!card.current.visible && told.changes == [.hidden] && !card.present(text: "мир", host: .terminalOrCode, bundle: "com.apple.Terminal"), "a field found to be a secret one: the card goes and none comes")
    card.setShut(false)
    expect(card.present(text: "мир", host: .terminalOrCode, bundle: "com.apple.Terminal"), "and an ordinary one again")
    told.changes = []
    expect(!card.present(text: "дом", host: .terminalOrCode, bundle: "com.apple.Terminal", ifSequence: card.sequence - 1) && told.changes == [.hidden], "a stale one that disarms the card on the screen takes it away too")
    print("T8.2 hook: \(count) проверок")
}

// The rules apart from AX.
func checkContinuationRules() {
    var count = 0
    func expect(_ condition: Bool, _ why: @autoclosure () -> String) {
        guard condition else { print("T8.1 rules: \(why())"); exit(1) }
        count += 1
    }
    expect(ContinuationRules.host(bundle: "com.apple.TextEdit") == .regular, "TextEdit")
    expect(ContinuationRules.host(bundle: "com.google.Chrome") == .regular, "Chrome")
    expect(ContinuationRules.host(bundle: nil) == .regular, "no bundle")
    for bundle in ["com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "com.microsoft.VSCode",
                   "com.apple.dt.Xcode", "com.jetbrains.intellij"] {
        expect(ContinuationRules.host(bundle: bundle) == .terminalOrCode, "\(bundle) keeps Esc")
    }
    expect(ContinuationRules.mayOffer(right: ""), "end of the field")
    expect(!ContinuationRules.mayOffer(right: "", inToolbar: true), "the address bar is never offered a continuation")
    expect(ContinuationRules.mayOffer(right: "", inToolbar: false), "an ordinary field is")
    expect(ContinuationRules.mayOffer(right: " дела"), "a space to the right")
    expect(ContinuationRules.mayOffer(right: "\nвторая строка"), "a new line to the right")
    expect(ContinuationRules.mayOffer(right: ", потом"), "a sign to the right")
    expect(!ContinuationRules.mayOffer(right: "ивет"), "inside a word")
    expect(!ContinuationRules.mayOffer(right: "42"), "before a number")
    expect(ContinuationRules.expectedCaret(anchor: 10, shown: "тест мир", remaining: "т мир") == 13, "caret after typing 3 letters")
    expect(ContinuationRules.expectedCaret(anchor: 10, shown: "ёж 👍", remaining: "") == 10 + "ёж 👍".utf16.count, "UTF-16 units")
    // Review №1: two looks without geometry, the grace runs out, the gate says hide; hide disarms, a tap writes nothing.
    var gate = PresentationGate()
    let frame = CGRect(x: 100, y: 100, width: 80, height: 18)
    let offer = ContinuationPresentation(text: "мир", placement: ContinuationPlacement(form: .inline, frame: frame))
    let probe = ContinuationTapHook()
    probe.present(text: "мир", host: .regular)
    expect(!ContinuationRules.disarms(gate.propose(offer, now: 0)), "a show does not disarm")
    expect(!ContinuationRules.disarms(gate.unavailable(now: 1.0)), "the first miss is kept")
    let late = gate.unavailable(now: 1.4)
    expect(late == .hide && ContinuationRules.disarms(late), "after the grace the gate hides and that disarms")
    var hidden = 0
    ContinuationRules.perform(late, hook: probe, show: { _ in }, hide: { hidden += 1 })
    expect(hidden == 1 && !probe.current.visible, "perform(.hide) must reset the hook and hide the window")
    var out: [String] = []
    probe.take(all: true) { out.append($0); return true }
    expect(out.isEmpty, "nothing written after the hide")
    // Review №2: a key between the read of the field and the arming; the suggestion is not armed.
    let late2 = ContinuationTapHook()
    let seen = late2.sequence
    _ = late2.press(code: 14, characters: "е", flags: [], isRepeat: false)
    expect(!late2.present(text: "ечи", host: .regular, ifSequence: seen) && !late2.current.visible, "stale offer armed")
    expect(late2.present(text: "ечи", host: .regular, ifSequence: late2.sequence) && late2.current.visible, "fresh offer refused")
    let before = late2.sequence
    late2.reset()
    expect(late2.sequence != before, "reset counts as a key")
    // Review №3: the hook's own changes are counted, the app's are not; the suggestion belongs to one app.
    let counted = ContinuationTapHook()
    counted.setFront("com.apple.TextEdit")
    counted.present(text: "ечи моя", host: .regular, bundle: "com.apple.TextEdit")
    let m0 = counted.mutations
    expect(counted.current.visible, "armed")
    _ = counted.press(code: 14, characters: "е", flags: [], isRepeat: false)
    expect(counted.mutations == m0 + 1, "a matching letter is the hook's change")
    _ = counted.press(code: 0, characters: "ф", flags: [], isRepeat: false)
    expect(!counted.current.visible, "another letter ends it")
    expect(ContinuationRules.mayOfferBlind(typed: "Изучи проблему") && ContinuationRules.mayOfferBlind(typed: "Изучи пр"), "two words: an offer")
    expect(!ContinuationRules.mayOfferBlind(typed: "hunter2") && !ContinuationRules.mayOfferBlind(typed: "hunter2 ") &&
           !ContinuationRules.mayOfferBlind(typed: "первая строка\nhunter") && !ContinuationRules.mayOfferBlind(typed: "12 34"),
           "one word may be a password: none")
    expect(ContinuationRules.asksForSecret(lastLine: "[sudo] password for ivan: "), "sudo prompt")
    expect(ContinuationRules.asksForSecret(lastLine: "Enter passphrase for key '/Users/x/.ssh/id_ed25519': "), "ssh passphrase")
    expect(ContinuationRules.asksForSecret(lastLine: "Пароль: "), "russian prompt")
    // The question was asked on a text up to a second old; the card is checked on the one that stands there now.
    expect(ContinuationRules.refusal(asked: "~ % git", now: "Password: ") == "secret-prompt", "a password asked for meanwhile")
    expect(ContinuationRules.refusal(asked: "~ % git", now: nil) == "no-context", "a text that was read and cannot be now")
    expect(ContinuationRules.refusal(asked: "~ % git", now: "~ % git co") == nil && ContinuationRules.refusal(asked: nil, now: nil) == nil, "as it was, or never readable (Herdr)")
    expect(!ContinuationRules.asksForSecret(lastLine: "ivan@mac ~ % git commit -m \"fix the login page\" "), "ordinary line")
    print("T8.1 rules: \(count) проверок")
}
