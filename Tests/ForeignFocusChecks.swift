import Decisions

private struct ForeignFocusFailure: Error { let failed: [String] }

/// T2.1: nothing held or edited when the focused element is not the frontmost app's: a launcher or a password
/// manager panel over it, a system dialog. All assertions run; failures are listed.
func checkForeignFocus() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    let terminal: Int32 = 401
    func verdict(_ pid: Int32?, _ bundle: String?, frontmost: Int32? = terminal) -> ForeignFocus.Verdict {
        ForeignFocus.verdict(focusedPID: pid, focusedBundle: bundle, frontmostPID: frontmost)
    }

    check(verdict(terminal, "com.apple.Terminal") == .frontmost, "the frontmost app's own field")
    check(verdict(terminal, "com.apple.Terminal").allowsEdit, "is held and edited as usual")

    // Non-activating panels: the app under them stays frontmost, the keys go to the panel.
    check(verdict(512, "com.apple.Spotlight") == .foreign(owner: "com.apple.Spotlight"), "Spotlight over Terminal")
    check(verdict(513, "com.raycast.macos") == .foreign(owner: "com.raycast.macos"), "Raycast over Terminal")
    check(verdict(514, "com.1password.1password") == .foreign(owner: "com.1password.1password"),
          "1Password Quick Access over Terminal")
    check(!verdict(512, "com.apple.Spotlight").allowsEdit, "nothing held or edited under a panel")

    // System dialogs: a password prompt, an alert, the save panel of a sandboxed app (its own process).
    check(verdict(88, "com.apple.SecurityAgent") == .foreign(owner: "com.apple.SecurityAgent"), "a password prompt")
    check(verdict(89, "com.apple.UserNotificationCenter") == .foreign(owner: "com.apple.UserNotificationCenter"),
          "a system alert")
    check(!verdict(90, "com.apple.appkit.xpc.openAndSavePanelService").allowsEdit, "a sandboxed app's save panel")

    // The bundle id only names the owner: another process of the same app is still another process.
    check(verdict(402, "com.apple.Terminal") == .foreign(owner: "com.apple.Terminal"), "same bundle, another process")
    check(verdict(512, nil) == .foreign(owner: nil), "an owner without a bundle id")

    // Fails closed when either side is not known.
    check(verdict(nil, nil) == .unknown, "the owner could not be read")
    check(verdict(terminal, "com.apple.Terminal", frontmost: nil) == .unknown, "no frontmost app")
    check(verdict(0, nil, frontmost: 0) == .unknown && verdict(-1, nil, frontmost: -1) == .unknown, "invalid pids")
    check(!verdict(nil, nil).allowsEdit && !verdict(terminal, nil, frontmost: nil).allowsEdit, "unknown is closed")

    // Wiring (SystemMode): whose pid the verdict judges. The system-wide focused application, then its focused element.
    typealias Read = ForeignFocus.ElementRead
    let spotlight: Int32 = 512
    check(ForeignFocus.owner(application: terminal, element: .element(terminal)) == terminal, "the app's own element")
    check(ForeignFocus.owner(application: spotlight, element: .element(spotlight)) == spotlight, "a panel's element")
    check(ForeignFocus.owner(application: terminal, element: .element(90)) == 90,
          "an element of another process inside the app (a sandboxed app's save panel) is that process's")
    check(ForeignFocus.owner(application: terminal, element: .none) == terminal,
          "an app that answers it has no focused element (Telegram Desktop may) is judged by the app")
    check(ForeignFocus.owner(application: terminal, element: .failed) == nil, "a read that failed (a timeout): no owner")
    check(ForeignFocus.owner(application: nil, element: .none) == nil && ForeignFocus.owner(application: 0, element: .none) == nil,
          "no focused application: no owner")
    check(verdict(ForeignFocus.owner(application: terminal, element: .failed), nil) == .unknown,
          "so a failed read is closed")
    // Review r3 №2: a listed app whose text cannot be read (terminals, Telegram Desktop; `unreadableAllowed` always
    // tolerated a failed read there) is its own owner when its element read fails, if the system's focused
    // application is that frontmost app.
    check(ForeignFocus.owner(application: terminal, element: .failed, frontmost: terminal, unreadableHost: true) == terminal,
          "a listed unreadable app with a failed element read, focused and frontmost: the app")
    check(ForeignFocus.owner(application: spotlight, element: .failed, frontmost: terminal, unreadableHost: true) == nil,
          "a failed read in another focused application is no owner, listed or not")
    check(ForeignFocus.owner(application: terminal, element: .failed, frontmost: terminal, unreadableHost: false) == nil,
          "an app that is not listed stays closed")
    check(ForeignFocus.owner(application: terminal, element: .element(spotlight), frontmost: terminal,
                             unreadableHost: true) == spotlight, "an element that was read still decides")

    // A password window of macOS (`com.apple.SecurityAgent`) or a password manager's panel: in front or over the app in front, by the focused
    // application or by the owner of its element. Its element may not answer, and the keys are its own all the same.
    let agent: Int32 = 88, service: Int32 = 91
    func passwordWindow(_ application: Int32?, _ element: Read, front: Int32? = nil) -> Bool? {
        ForeignFocus.isPasswordWindow(application: application, element: element, frontmost: front) { [agent, service].contains($0) }
    }
    check(passwordWindow(agent, .element(agent)) == true, "the password window itself, whatever app is in front")
    check(passwordWindow(agent, .failed) == true && passwordWindow(agent, .none) == true, "its element did not answer: still the password window")
    check(passwordWindow(terminal, .element(service)) == true, "a password field of the system's own process inside an app's window")
    check(passwordWindow(terminal, .element(terminal)) == false && passwordWindow(spotlight, .element(spotlight)) == false, "an app, Spotlight: none")
    check(passwordWindow(terminal, .failed) == false, "an app that does not answer for its element: none, or it would stay closed for good")
    check(passwordWindow(nil, .failed) == nil && passwordWindow(0, .none) == nil, "no focused application was read: not known, what was known stays")
    // It came to the front, and the system still names the app before it as the focused one: the look must not take back what the activation told.
    check(passwordWindow(terminal, .element(terminal), front: agent) == true && passwordWindow(terminal, .failed, front: agent) == true && passwordWindow(nil, .failed, front: agent) == true,
          "the password window is in front, the focus is not read there yet")
    check(passwordWindow(terminal, .element(terminal), front: terminal) == false && passwordWindow(spotlight, .element(spotlight), front: terminal) == false && passwordWindow(nil, .failed, front: terminal) == nil,
          "an ordinary app in front changes nothing")

    // Wiring: keys typed while a panel was over the app went to the panel, yet the typed history kept them and the
    // app's own window and element did not change. A changed owner, either way, ends the history (late), unless the
    // tap reset it by a key or a click since the last look (`resets`, as `FocusWatch` with review T1.2 №8): Esc or
    // Enter closing Spotlight ended it in time, and the first word typed in the app after them is decided.
    // A line left for a panel is given back later only if no key of it can have gone to the panel (review of build 52).
    var raycast = ForeignWatch()
    _ = raycast.look(.frontmost, keys: 5, resets: 1)
    let over = raycast.look(.foreign(owner: "com.raycast.macos"), keys: 8, resets: 1)
    check(over.clean == 5, "the keys up to the last look that saw the app have them: 3 more may be the panel's")
    check(!LeftLine.isWhole(dropped: true, clean: over.clean, keys: 8) && !LeftLine.isWhole(dropped: true, clean: 8, keys: 9), "typed over the panel, or since that look: not kept")
    check(LeftLine.isWhole(dropped: true, clean: 5, keys: 5) && LeftLine.isWhole(dropped: false, clean: nil, keys: 8), "the panel came when nothing was being typed; no panel at all")
    check(!LeftLine.isWhole(dropped: true, clean: nil, keys: 5), "a field found secret, a password window: never")
    check(raycast.look(.foreign(owner: "com.raycast.macos"), keys: 9, resets: 1).clean == nil && raycast.look(.frontmost, keys: 9, resets: 1).clean == nil, "after a look that saw a panel")
    var dark = ForeignWatch()
    check(dark.look(.unknown, keys: 1).clean == nil && dark.look(.frontmost, keys: 1).clean == nil, "nor before any look that saw it")
    _ = dark.look(.unknown, keys: 4)
    _ = dark.look(.unknown, keys: 6)
    check(dark.look(.frontmost, keys: 6).clean == 1, "keys typed while nobody could be read count too")
    var watch = ForeignWatch()
    let mine = ForeignFocus.Verdict.frontmost
    let panel = ForeignFocus.Verdict.foreign(owner: "com.apple.Spotlight")
    let first = watch.look(mine, keys: 0, resets: 0)
    check(first.holds && first.decides && !first.moved && !first.endsHistory, "the first look: no move")
    let same = watch.look(mine, keys: 4, resets: 0)
    check(same.holds && same.decides && !same.moved && !same.endsHistory, "the same owner: hold and decide")
    let opened = watch.look(panel, keys: 4, resets: 0)
    check(!opened.holds && !opened.decides && opened.moved && opened.endsHistory,
          "a panel opened by no key: no hold, no decision, the history ends")
    let still = watch.look(panel, keys: 9, resets: 0)
    check(!still.holds && !still.decides && !still.moved && !still.endsHistory, "the panel stays: closed, no second reset")
    let closed = watch.look(mine, keys: 9, resets: 0)
    check(closed.holds && !closed.decides && closed.moved && closed.endsHistory,
          "the panel went away with no key or click: hold again, nothing decided on the history it saw; it ends")
    let after = watch.look(mine, keys: 9, resets: 0)
    check(after.holds && after.decides && !after.moved, "the next look decides again")
    let shortcut = watch.look(panel, keys: 9, resets: 1)
    check(!shortcut.holds && !shortcut.decides && shortcut.moved && !shortcut.endsHistory,
          "a panel opened by a shortcut (the tap reset then): closed, no late reset")
    let escape = watch.look(mine, keys: 15, resets: 2)
    check(escape.holds && escape.decides && escape.moved && !escape.endsHistory,
          "closed by Esc, Enter or a click (the tap reset then): the first word after it is decided")
    _ = watch.look(.foreign(owner: "com.raycast.macos"), keys: 15, resets: 2)
    check(watch.look(panel, keys: 15, resets: 2).endsHistory, "another panel is another owner")
    var noResets = ForeignWatch()
    _ = noResets.look(panel)
    check(noResets.look(mine, keys: nil, resets: nil).endsHistory, "no reset count: the history ends")

    // An owner that cannot be read is closed. Keys typed meanwhile may have gone to an owner that could not be read
    // (a panel whose process did not answer in time), so the next known look ends the history, but only after two
    // unknown looks in a row (review r3 №1): one slow read is one tick, and the first read of a newly focused process
    // took 52-58 ms (Telegram Desktop, coordinator 2026-12-16), past the element's 40 ms. Without keys it is no move:
    // the read fails while an app launches or opens or closes a window (app-check 2026-12-16-2014: 129 such spans,
    // none while typing). `keys`: the user's key downs the tap received (`KeyTap.heard.user`), not our own edits.
    var unknown = ForeignWatch()
    _ = unknown.look(mine, keys: 10, resets: 0)
    let lost = unknown.look(.unknown, keys: 10, resets: 0)
    check(!lost.holds && !lost.decides && !lost.moved && !lost.endsHistory, "an owner that cannot be read: closed")
    let lostAgain = unknown.look(.unknown, keys: 10, resets: 0)
    check(!lostAgain.holds && !lostAgain.decides && !lostAgain.endsHistory, "still unknown: closed")
    let back = unknown.look(mine, keys: 10, resets: 0)
    check(back.holds && back.decides && !back.endsHistory, "back to the last known owner, nothing typed meanwhile: decide")
    _ = unknown.look(.unknown, keys: 10, resets: 0)
    let oneBlind = unknown.look(mine, keys: 13, resets: 0)
    check(oneBlind.holds && oneBlind.decides && !oneBlind.endsHistory,
          "keys typed over one unknown look: no reset (one slow read)")
    _ = unknown.look(.unknown, keys: 13, resets: 0)
    _ = unknown.look(.unknown, keys: 14, resets: 0)
    let typedBlind = unknown.look(mine, keys: 16, resets: 0)
    check(typedBlind.holds && !typedBlind.decides && typedBlind.endsHistory,
          "keys typed over two unknown looks in a row: the history ends")
    _ = unknown.look(.unknown, keys: 16, resets: 1)
    _ = unknown.look(.unknown, keys: 17, resets: 1)
    let blindReset = unknown.look(mine, keys: 18, resets: 1)
    check(blindReset.endsHistory && !blindReset.decides,
          "keys typed while blind end the history even after a reset: where they went is not known")
    let settled = unknown.look(mine, keys: 20, resets: 1)
    check(settled.decides && !settled.endsHistory, "known looks count keys only after unknown ones")
    _ = unknown.look(.unknown, keys: 20, resets: 1)
    _ = unknown.look(.unknown, keys: 20, resets: 1)
    let noCount = unknown.look(mine, keys: nil, resets: 1)
    check(noCount.endsHistory && !noCount.decides, "no key count after unknown looks: the history ends")
    _ = unknown.look(panel, keys: 30, resets: 1)
    _ = unknown.look(.unknown, keys: 30, resets: 1)
    let behind = unknown.look(mine, keys: 30, resets: 1)
    check(behind.holds && !behind.decides && behind.endsHistory,
          "a panel, an unknown look, then the app: a move against the last known owner")
    check(unknown.last == mine, "the last known owner is kept")
    unknown.forget()
    let fresh = unknown.look(mine, keys: 30, resets: 1)
    check(fresh.decides && !fresh.moved, "a new tap starts over")
    // Review r4 №2: a look that made no read (`busy`: the earlier read still runs; `budget`: no time left at Enter) is
    // closed but no unknown look of its own: one slow read and the looks on its tail are one blind look.
    var slow = ForeignWatch()
    _ = slow.look(mine, keys: 10, resets: 0)
    _ = slow.look(.unknown, keys: 10, resets: 0)
    let tail = slow.look(.unknown, keys: 11, resets: 0, read: false)
    check(!tail.holds && !tail.decides && !tail.endsHistory, "a look on a slow read's tail: closed")
    let afterSlow = slow.look(mine, keys: 13, resets: 0)
    check(afterSlow.decides && !afterSlow.endsHistory, "one slow read and its tail: one blind look, keys typed: no reset")
    _ = slow.look(.unknown, keys: 13, resets: 0)
    _ = slow.look(.unknown, keys: 13, resets: 0, read: false)
    _ = slow.look(.unknown, keys: 14, resets: 0)
    check(slow.look(mine, keys: 15, resets: 0).endsHistory, "two reads that failed, with a tail between: two blind looks")
    var blind = ForeignWatch()
    let start = blind.look(.unknown, keys: 5, resets: 0)
    check(!start.holds && !start.decides && !start.moved && blind.last == nil, "unknown from the start: closed")
    let quiet = blind.look(panel, keys: 5, resets: 0)
    check(!quiet.moved && blind.look(mine, keys: 5, resets: 0).endsHistory,
          "the first known owner is the baseline, if nothing was typed")
    var typedFirst = ForeignWatch()
    _ = typedFirst.look(.unknown, keys: 5, resets: 0)
    _ = typedFirst.look(.unknown, keys: 6, resets: 0)
    let firstKnown = typedFirst.look(mine, keys: 7, resets: 0)
    check(firstKnown.endsHistory && !firstKnown.decides, "keys typed before the first known owner: the history ends")

    // The log (review r3 №1, №2): read times by bucket and unknown reasons, a line when the reason changes and a
    // summary every `OwnerReadLog.every` reads. Reason codes only.
    var log = OwnerReadLog()
    check(log.record(ms: 0.4, unknown: nil).isEmpty, "a fast known read: no line")
    check(log.record(ms: 61, unknown: "timeout") == ["unknown why=timeout"], "a new reason: one line")
    check(log.record(ms: 0, unknown: "busy") == ["unknown why=busy"], "another reason: one line")
    check(log.record(ms: 0, unknown: "busy").isEmpty, "the same reason again: no line")
    check(log.record(ms: 3, unknown: nil).isEmpty && log.record(ms: 0, unknown: "busy") == ["unknown why=busy"],
          "the reason after a known read is a change")
    var summary: [String] = []
    for index in 0..<(OwnerReadLog.every - 6) {
        summary = log.record(ms: index == 0 ? 12 : 0.5, unknown: index == 1 ? "app:-25212" : nil)
    }
    check(summary.last == "reads n=\(OwnerReadLog.every) lt1=\(OwnerReadLog.every - 3) lt5=1 lt20=1 lt60=0 ge60=1 " +
          "unknown=app:-25212:1,busy:3,timeout:1", "a summary of the last reads, by bucket and reason")
    check(log.record(ms: 0.5, unknown: nil).isEmpty, "counted anew after a summary")

    // Round 2, A1: an open blind series keeps the poll at the typing period, so the next known look comes within ~180 ms
    // and before new keys; the time rule is gone (a hung panel is not given slower looks).
    var blindWatch = ForeignWatch()
    let nowTick = ContinuousClock.now
    var pollCadence = PollCadence()
    check(!blindWatch.isBlind(at: nowTick), "no look yet: not blind")
    _ = blindWatch.look(.frontmost, keys: 10, resets: 0)
    check(!blindWatch.isBlind(at: nowTick) && pollCadence.mode(at: nowTick, busy: blindWatch.isBlind(at: nowTick)) == .idle,
          "a known look: the poll is idle again")
    _ = blindWatch.look(.unknown, keys: 10, resets: 0)
    check(blindWatch.isBlind(at: nowTick) && pollCadence.mode(at: nowTick, busy: blindWatch.isBlind(at: nowTick)) == .typing,
          "an unknown look opens a series: the poll stays at the typing period")
    _ = blindWatch.look(.unknown, keys: 11, resets: 0)
    check(blindWatch.isBlind(at: nowTick), "a second unknown look: still blind")
    _ = blindWatch.look(.unknown, keys: 11, resets: 0, read: false)
    check(blindWatch.isBlind(at: nowTick), "a look with no read changes nothing")
    let known = blindWatch.look(.frontmost, keys: 14, resets: 0)
    check(known.endsHistory && !blindWatch.isBlind(at: nowTick) && pollCadence.mode(at: nowTick, busy: blindWatch.isBlind(at: nowTick)) == .idle,
          "the known look after typed keys ends the history, and the poll is idle")
    var hungPanel = ForeignWatch()
    _ = hungPanel.look(.frontmost, keys: 10, resets: 0)
    _ = hungPanel.look(.unknown, keys: 10, resets: 0)
    _ = hungPanel.look(.unknown, keys: 11, resets: 0)
    check(hungPanel.look(.frontmost, keys: 14, resets: 0).endsHistory,
          "looks are counted, not timed: a hung panel is not given slower looks (the rule of 450 ms is gone)")
    hungPanel.forget()
    check(!hungPanel.isBlind(at: nowTick), "forget closes the series")

    // Round 3, 3: the typing period for a blind series lasts 2 s from its steadyAt unknown look; an app that always answers
    // unknown (Terminal -25212) must not keep the poll at 180 ms for good (the idle CPU goal).
    var steady = ForeignWatch()
    let steadyAt = ContinuousClock.now
    check(!steady.isBlind(at: steadyAt), "no series: not blind")
    _ = steady.look(.unknown, keys: 1, resets: 0, at: steadyAt)
    check(steady.isBlind(at: steadyAt + .milliseconds(100)), "a series just opened: blind")
    _ = steady.look(.unknown, keys: 1, resets: 0, at: steadyAt + .milliseconds(180))
    check(steady.isBlind(at: steadyAt + .milliseconds(1900)), "within 2 s of its steadyAt look: blind")
    check(!steady.isBlind(at: steadyAt + .milliseconds(2100)), "longer than 2 s: the poll goes idle")
    check(PollCadence().mode(at: steadyAt + .milliseconds(2100), busy: steady.isBlind(at: steadyAt + .milliseconds(2100))) == .idle
          && PollCadence().mode(at: steadyAt + .milliseconds(100), busy: steady.isBlind(at: steadyAt + .milliseconds(100))) == .typing,
          "the cadence follows: typing at steadyAt, idle after 2 s")
    _ = steady.look(.unknown, keys: 1, resets: 0, at: steadyAt + .seconds(3))
    check(!steady.isBlind(at: steadyAt + .seconds(3)), "more unknown looks do not restart the 2 s")
    _ = steady.look(.frontmost, keys: 1, resets: 0, at: steadyAt + .seconds(4))
    _ = steady.look(.unknown, keys: 1, resets: 0, at: steadyAt + .seconds(5))
    check(steady.isBlind(at: steadyAt + .seconds(5)), "a known look closes the series; the next one has its own 2 s")

    // Round 2, B1: what was typed over a foreign owner, or over a series that ended the history, is not kept in history.
    check(ForeignFocus.dropsFragment(.foreign(owner: "com.apple.Spotlight"), endsHistory: false), "a foreign panel")
    check(ForeignFocus.dropsFragment(.foreign(owner: nil), endsHistory: false), "a foreign owner not named")
    check(ForeignFocus.dropsFragment(.frontmost, endsHistory: true), "the owner came back and the history ended")
    check(ForeignFocus.dropsFragment(.unknown, endsHistory: true), "a blind series that ended the history")
    check(!ForeignFocus.dropsFragment(.unknown, endsHistory: false), "one unknown look (Terminal -25212) drops nothing")
    check(!ForeignFocus.dropsFragment(.frontmost, endsHistory: false), "the app's own field: kept")

    if !failed.isEmpty { throw ForeignFocusFailure(failed: failed) }
    return count
}
