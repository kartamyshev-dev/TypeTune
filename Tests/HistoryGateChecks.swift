import Decisions
import Foundation

private struct HistoryGateFailure: Error { let failed: [String] }

/// T5.1: which pieces of typing may enter history at all. All assertions run; failures are listed.
func checkHistoryGate() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    func verdict(enabled: Bool = true, paused: Bool = false, secure: Bool = false, app: String? = "com.apple.TextEdit",
                 excluded: [String] = [], blocked: Bool = false, terminal: Bool = false,
                 code: Bool = false) -> HistoryGate.Verdict {
        HistoryGate.verdict(enabled: enabled, paused: paused, secure: secure, app: app, ownApp: "dev.typetune.workbench",
                            excluded: AppExclusions(stored: excluded), blocked: blocked, terminal: terminal, code: code)
    }
    check(verdict() == .record(.text), "an ordinary app: a text line")
    check(verdict(terminal: true) == .record(.terminal), "a terminal: only phrases (the field kind says so)")
    check(verdict(code: true) == .record(.code), "a code editor: only phrases")
    check(verdict(enabled: false) == .skip(.off), "the switch is off")
    check(verdict(paused: true) == .skip(.paused), "during a pause")
    check(verdict(secure: true) == .skip(.secure), "Secure Input")
    check(verdict(secure: true, terminal: true) == .skip(.secure), "Secure Input in a terminal")
    check(verdict(app: nil) == .skip(.unknownApp), "no app: nothing is recorded")
    check(verdict(app: "dev.typetune.workbench") == .skip(.ownApp), "TypeTune's own window")
    check(verdict(excluded: ["COM.APPLE.TEXTEDIT"]) == .skip(.excluded), "«Не исправлять»: no history either")
    check(verdict(excluded: ["com.apple.notes"]) == .record(.text), "another app is excluded: this one stays")
    check(verdict(blocked: true) == .skip(.passwordManager), "a password manager or the login window")
    check(verdict(enabled: false, secure: true) == .skip(.off), "the switch comes first")
    if !failed.isEmpty { throw HistoryGateFailure(failed: failed) }
    return count
}
