import Foundation
import Decisions

private struct PollCadenceFailure: Error { let failed: [String] }

/// T2.3: the field poll by state: 180 ms while typing, about 1 s idle, none while locked or asleep.
/// All assertions run; failures are listed.
func checkPollCadence() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    let start = ContinuousClock.now
    func at(_ ms: Int) -> ContinuousClock.Instant { start + .milliseconds(ms) }
    typealias Mode = PollCadence.Mode

    check(FieldCadence.pollMilliseconds == 180 && Mode.typing.interval == .milliseconds(180), "180 ms while typing")
    check(Mode.idle.interval == .seconds(1), "about 1 s idle")
    check(Mode.stopped.interval == nil, "no poll when stopped")
    check(Mode.typing.tolerance == .milliseconds(25) && Mode.idle.tolerance == .milliseconds(250),
          "a loose tolerance idle lets wakeups coalesce")

    // T9.2 (idle CPU): after 30 s without a key the idle poll slows to once in 5 s. A key, a lock or a wake starts over.
    check(Mode.deepIdle.interval == .seconds(5) && Mode.deepIdle.tolerance == .seconds(1), "5 s deep idle, loose tolerance")
    check(Mode.deepIdle.isIdle && Mode.idle.isIdle && !Mode.typing.isIdle && !Mode.stopped.isIdle, "idle modes")
    var deep = PollCadence()
    check(deep.mode(at: at(0)) == .idle && deep.mode(at: at(29_000)) == .idle, "idle for the first 30 s")
    check(deep.mode(at: at(30_500)) == .deepIdle, "deep idle after 30 s without a key")
    check(deep.mode(at: at(30_500), busy: true) == .typing, "work in flight is never deep idle")
    check(deep.keyDown(at: at(40_000)) && deep.mode(at: at(40_000)) == .typing, "a key in deep idle re-arms the poll at once")
    check(deep.mode(at: at(42_000)) == .idle && deep.mode(at: at(69_999)) == .idle && deep.mode(at: at(70_000)) == .deepIdle,
          "30 s after the last key it is deep again")
    check(deep.handle(.screenLocked) && deep.handle(.screenUnlocked) && deep.mode(at: ContinuousClock.now) == .idle,
          "unlocked: idle again, not deep, until 30 s have passed")

    // Review T9.2 №4: what the tap was told about the field may be old when the first key comes after a deep idle: until the
    // poll that the first key wakes has looked again, nothing is held or edited, and a secret field is assumed.
    check(!PollCadence.holdPermitted(owned: true, mode: .deepIdle) && PollCadence.holdPermitted(owned: true, mode: .typing) &&
          PollCadence.holdPermitted(owned: true, mode: .idle), "no holds in deep idle, holds as before otherwise")
    check(!PollCadence.holdPermitted(owned: false, mode: .typing) && !PollCadence.holdPermitted(owned: false, mode: .idle),
          "a field that is not ours never gets a hold")
    check(PollCadence.secretAssumed(mode: .deepIdle) && !PollCadence.secretAssumed(mode: .idle) && !PollCadence.secretAssumed(mode: .typing),
          "a secret field is assumed in deep idle only")
    typealias View = PollCadence.SecretView
    check(View(real: false, assumed: true).blocks && !View(real: false, assumed: true).marksHistory &&
          View(real: true, assumed: false).blocks && View(real: true, assumed: false).marksHistory &&
          !View().blocks && !View().marksHistory,
          "history after a pause over 30 s: the typed piece is kept unless the field is really secret; a real secret drops it")
    check(View(window: true).blocks && View(window: true).marksHistory && !View(real: true).window && !View(assumed: true).window,
          "a password window blocks holds and keeps the piece out of the history; an ordinary secret field is no such window")
    // Review T9.2 Δ1: the assumption of deep idle blocks holds but never marks a typed piece secret for the
    // history (only a real secret field, or Secure Input, does). Δ2: a new tap forgets what was told before it.
    let root = FileManager.default.currentDirectoryPath
    let tap = (try? String(contentsOfFile: root + "/Sources/TypeTuneApp/KeyTap.swift", encoding: .utf8)) ?? ""
    let poll = (try? String(contentsOfFile: root + "/Sources/TypeTuneApp/SystemMode.swift", encoding: .utf8)) ?? ""
    check(tap.contains("IsSecureEventInputEnabled() || secret.withLock({ $0.marksHistory }) { fragmentSecure = true }") &&
          tap.contains("secret.withLock({ $0.blocks })") && !tap.contains("secretField.withLock"),
          "deep-idle assumption does not mark the typed piece secret (history after a pause)")
    check(poll.contains("secretSent = false") && poll.contains("assumedSent = false") && poll.contains("keys.setSecretAssumed("),
          "a new tap is told the secret flags again")
    // The password window: told at every look and at the activation; the keys typed before that was known go too, before the reset that writes the piece.
    let bridge = (try? String(contentsOfFile: root + "/Sources/TypeTuneApp/EditorBridge.swift", encoding: .utf8)) ?? ""
    func inOrder(_ text: String, _ parts: String...) -> Bool {
        var rest = text[...]
        for part in parts {
            guard let found = rest.range(of: part) else { return false }
            rest = rest[found.upperBound...]
        }
        return true
    }
    check(bridge.contains("ForeignFocus.isPasswordWindow(application: value.application, element: value.element, frontmost: frontPID)") &&
          inOrder(poll, "func lookOwner(", "keys?.setPasswordWindow(asksPassword)", "keys?.fieldChanged(late: true"), "the owner look tells the tap, before the piece ends")
    check(inOrder(tap, "didActivateApplicationNotification", "setPasswordWindow(true)", "fieldChanged(by: \"another-app\", moved:"), "nor is the first key after it came to the front kept")
    check(inOrder(tap, "case .reset(.line): recorder.add(.key(", "$0.window }) { recorder.hide() }", "recorder.close("), "a key typed into it is not recorded")
    // Review 51: Secure Input may come on after the first letters of a password, and the tap sees no key after them: what was typed before the field was known goes too.
    check(inOrder(tap, "func setSecretField(_ value: Bool) {", "return value && !state.real", "if found { dropFragment() }", "func setSecretAssumed("), "a field found secret: the piece typed so far keeps no letter")
    // Review 52: nor is it kept for the way back.
    check(inOrder(poll, "let allowed = keys == nil ? editsAllowed() : exclusions.permitsEdits(in: ownerBundle)", "if !allowed { keys?.dropFragment(recorded: false) }", "let owned = (holding ?? true) && allowed"),
          "typed into an excluded app while macOS still named the one before: not kept")
    check(poll.contains("keys?.dropFragment(clean: look.clean)") && inOrder(tap, "private func resetWord(", "LeftLine.isWhole(dropped: fragmentDropped, clean: fragmentClean, keys: heard.user)", "leftLine.leave(", "endFragment()"),
          "what was typed over a panel is not kept with the line")
    // Review 54: the tap hears which app is in front at every look, before the light one ends, and from the notice itself.
    check(inOrder(poll, "func tick(notified: Bool)", "keys?.setFrontApp(app?.bundleIdentifier)", "PollCadence.lightLook("), "the tap hears at every look which app is in front")
    check(inOrder(tap, "let bundle = app?.bundleIdentifier ??", "self?.setFrontApp(bundle)", "if bundle.map(HostFieldPolicy.permitsKeys) == false"), "and when another one comes to the front")
    check(inOrder(poll, "func lookAtOpening(run: Int)", "guard layoutFixes || keyCommas || tailOn", "HerdrScreen.field()"), "the agent's field is not read for corrections that are all switched off")
    // Review 51: a change of what may be edited, of the holds of a secret field or of the commas is a change of the input path: `scripts/deploy.sh` asks for a review of it.
    // The script is not published (`scripts/publish.sh`): nothing to look at there.
    if let deploy = try? String(contentsOfFile: root + "/scripts/deploy.sh", encoding: .utf8) {
        let hashed = deploy.components(separatedBy: "\ninput_files='").last?.components(separatedBy: "'").first?.split(whereSeparator: \.isWhitespace).map(String.init) ?? []
        check(["Sources/TypeTuneApp/KeyType/HostFieldPolicy.swift", "Sources/Decisions/PollCadence.swift", "Sources/Decisions/OwnCommas.swift",
               "Sources/Decisions/AgentField.swift", "Sources/TypeTuneApp/HerdrScreen.swift", "Sources/Inference/CommaModel.swift"].allSatisfy(hashed.contains), "the hash of the input path covers them")
        check(!hashed.isEmpty && hashed.allSatisfy { FileManager.default.fileExists(atPath: root + "/" + $0) }, "every file of the hash is there")
    }
    // T9.2: in deep idle a tick that no notification asked for and that sees the same app in front reads nothing from other apps.
    check(PollCadence.lightLook(mode: .deepIdle, notified: false, frontChanged: false), "deep idle, same app: a light look")
    check(!PollCadence.lightLook(mode: .deepIdle, notified: true, frontChanged: false) &&
          !PollCadence.lightLook(mode: .deepIdle, notified: false, frontChanged: true), "a notification or another app: a full look")
    check(!PollCadence.lightLook(mode: .idle, notified: false, frontChanged: false) &&
          !PollCadence.lightLook(mode: .typing, notified: false, frontChanged: false), "never outside deep idle")
    var woken = PollCadence()
    check(woken.mode(at: at(31_000)) == .deepIdle && woken.keyDown(at: at(31_000)) &&
          PollCadence.holdPermitted(owned: true, mode: woken.mode(at: at(31_050))),
          "the first key leaves deep idle at once: the poll it wakes may allow holds again")

    // By the last key down.
    var cadence = PollCadence()
    check(cadence.mode(at: at(0)) == .idle, "idle before any key")
    check(cadence.keyDown(at: at(0)), "the first key re-arms the poll")
    check(cadence.mode(at: at(0)) == .typing && cadence.mode(at: at(1999)) == .typing, "typing for 2 s after a key")
    check(cadence.mode(at: at(2000)) == .idle, "idle 2 s after the last key")
    check(!cadence.keyDown(at: at(1500)), "a key while typing does not re-arm")
    check(cadence.mode(at: at(3499)) == .typing && cadence.mode(at: at(3500)) == .idle, "each key extends typing")
    check(cadence.mode(at: at(9000), busy: true) == .typing, "work in flight keeps the typing cadence")
    check(cadence.keyDown(at: at(9000)) && cadence.mode(at: at(9000)) == .typing, "a key after idle re-arms")

    // Screen lock.
    var locked = PollCadence()
    locked.keyDown(at: at(0))
    check(locked.handle(.screenLocked), "locking stops the poll")
    check(locked.mode(at: at(100)) == .stopped && locked.mode(at: at(100), busy: true) == .stopped,
          "stopped right after a key and with work in flight")
    check(!locked.keyDown(at: at(200)) && locked.mode(at: at(200)) == .stopped, "keys on the lock screen change nothing")
    check(!locked.handle(.screenLocked), "locked twice")
    check(locked.handle(.screenUnlocked) && locked.mode(at: at(300)) == .idle, "unlocked: idle until a key")
    check(locked.keyDown(at: at(400)) && locked.mode(at: at(400)) == .typing, "then typing")

    // Display sleep and lock are independent.
    var asleep = PollCadence()
    check(asleep.handle(.displaySlept) && asleep.mode(at: at(0)) == .stopped, "display asleep stops the poll")
    check(!asleep.handle(.screenLocked), "locked while asleep: already stopped")
    check(!asleep.handle(.screenUnlocked) && asleep.mode(at: at(0)) == .stopped,
          "unlocked with the display asleep: still stopped")
    check(asleep.handle(.displayWoke) && asleep.mode(at: at(0)) == .idle, "display awake: idle")
    var lockScreen = PollCadence()
    lockScreen.handle(.screenLocked)
    lockScreen.handle(.displaySlept)
    check(!lockScreen.handle(.displayWoke) && lockScreen.mode(at: at(0)) == .stopped,
          "display awake on the lock screen: still stopped")
    check(lockScreen.handle(.screenUnlocked) && lockScreen.mode(at: at(0)) == .idle, "then unlocked: idle")

    // Fast user switching.
    var away = PollCadence()
    check(away.handle(.sessionResigned) && away.mode(at: at(0)) == .stopped, "another user's session")
    check(away.handle(.sessionActivated) && away.mode(at: at(0)) == .idle, "back to this session")

    // The tick sees keys by the system's counter: the timer follows what is typed even if the tap's signal was missed.
    var counter = PollCadence()
    check(!counter.observe(keys: 500, at: at(0)) && counter.mode(at: at(0)) == .idle, "the first read only sets the count")
    check(!counter.observe(keys: 500, at: at(1000)) && counter.mode(at: at(1000)) == .idle, "no new key, idle")
    check(counter.observe(keys: 501, at: at(2000)) && counter.mode(at: at(2000)) == .typing, "a key: re-arm, typing")
    check(!counter.observe(keys: 504, at: at(2180)) && counter.mode(at: at(4179)) == .typing &&
          counter.mode(at: at(4180)) == .idle, "keys while typing extend it and re-arm nothing")
    check(counter.observe(keys: 2, at: at(9000)) && counter.mode(at: at(9000)) == .typing, "the counter wraps around")
    var stopped = PollCadence()
    stopped.observe(keys: 10, at: at(0))
    stopped.handle(.screenLocked)
    check(!stopped.observe(keys: 40, at: at(100)) && stopped.mode(at: at(100)) == .stopped, "keys on the lock screen")
    stopped.handle(.screenUnlocked)
    check(!stopped.observe(keys: 40, at: at(200)) && stopped.mode(at: at(200)) == .idle,
          "after unlocking the count is only set again: the lock screen's keys are no typing")
    check(stopped.observe(keys: 41, at: at(300)) && stopped.mode(at: at(300)) == .typing, "then a key is typing")

    // Review fix 28: a lost unlock or wake notification must not stop the poll for good. A key, a click or a new app in
    // front reads the real state (`reconcile`) and clears the flags that no longer hold.
    var stuck = PollCadence()
    stuck.keyDown(at: at(0))
    stuck.handle(.screenLocked)
    check(stuck.mode(at: at(10)) == .stopped && !stuck.keyDown(at: at(20)), "locked, the unlock never came")
    check(stuck.reconcile(locked: false, asleep: false, away: false) && stuck.mode(at: at(30)) == .idle,
          "the real state is unlocked: the poll resumes, idle until a key")
    check(stuck.keyDown(at: at(40)) && stuck.mode(at: at(40)) == .typing, "and then a key is typing")
    check(!stuck.reconcile(locked: false, asleep: false, away: false), "nothing to change")
    var real = PollCadence()
    real.handle(.screenLocked)
    check(!real.reconcile(locked: true, asleep: false, away: false) && real.mode(at: at(0)) == .stopped,
          "really locked: still stopped")
    var woke = PollCadence()
    woke.handle(.displaySlept)
    woke.handle(.sessionResigned)
    check(!woke.reconcile(locked: false, asleep: false, away: true) && woke.mode(at: at(0)) == .stopped,
          "the display woke, the other session is still in front")
    check(woke.reconcile(locked: false, asleep: false, away: false) && woke.mode(at: at(0)) == .idle, "then it is back")
    var late = PollCadence()
    late.observe(keys: 10, at: at(0))
    late.handle(.screenLocked)
    late.reconcile(locked: false, asleep: false, away: false)
    check(!late.observe(keys: 40, at: at(100)) && late.observe(keys: 41, at: at(200)),
          "after a recovery the count is only set again, as after an unlock")
    var wrongly = PollCadence()
    check(wrongly.reconcile(locked: true, asleep: false, away: false) && wrongly.mode(at: at(0)) == .stopped,
          "a lock whose notification was missed is found too")

    if !failed.isEmpty { throw PollCadenceFailure(failed: failed) }
    return count
}
