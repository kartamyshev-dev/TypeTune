import Decisions
import Foundation

/// Decision 54: which bundles are Chromium, and the ledger of what TypeTune switched on. The real bundles are read when
/// they are installed (file names only).
func checkChromiumAccess() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    typealias C = ChromiumAccess

    // By what the bundle holds.
    check(C.isChromium(bundleIdentifier: "x.electron", frameworks: ["Electron Framework.framework"], helpers: []), "electron framework")
    check(C.isChromium(bundleIdentifier: "x.cef", frameworks: ["Chromium Embedded Framework.framework"], helpers: []), "cef")
    check(C.isChromium(bundleIdentifier: "x.chrome", frameworks: ["Google Chrome Framework.framework"], helpers: []), "chrome framework")
    check(C.isChromium(bundleIdentifier: "com.openai.codex", frameworks: ["Codex Framework.framework", "Sparkle.framework"],
                       helpers: ["Codex (Aperitif Renderer).app", "Codex (GPU).app", "Codex.app"]), "chatgpt: a framework by another name, helpers")
    check(C.isChromium(bundleIdentifier: "x.y", frameworks: ["Foo Framework.framework"], helpers: ["Foo Helper (Renderer).app"]), "helper (Renderer)")
    check(C.isChromium(bundleIdentifier: "x.y", frameworks: ["Foo Helper (GPU).app"], helpers: []), "helper (GPU) in Frameworks")
    check(!C.isChromium(bundleIdentifier: "com.apple.TextEdit", frameworks: [], helpers: []), "native app")
    check(!C.isChromium(bundleIdentifier: "x.y", frameworks: ["Sparkle.framework", "Foo.framework"], helpers: ["Updater.app"]), "frameworks without Chromium")
    check(!C.isChromium(bundleIdentifier: "x.y", frameworks: [], helpers: ["Renderer.txt", "Renderer)"]), "a name is not a helper app")
    // By id.
    for id in ["com.google.Chrome", "com.google.Chrome.beta", "com.microsoft.edgemac", "com.brave.Browser",
               "company.thebrowser.Browser", "ru.yandex.desktop.yandex-browser", "org.chromium.Chromium"] {
        check(C.isChromium(bundleIdentifier: id, frameworks: [], helpers: []), "browser " + id)
    }
    check(!C.isChromium(bundleIdentifier: "com.apple.Safari", frameworks: [], helpers: []), "Safari is not Chromium")
    check(!C.isChromium(bundleIdentifier: nil, frameworks: [], helpers: []), "no id, nothing held")

    // The installed bundles (on a Mac that has them).
    func bundle(_ path: String, _ id: String, expect: Bool) {
        guard FileManager.default.fileExists(atPath: path) else { return }
        check(C.isChromium(bundleURL: URL(fileURLWithPath: path), bundleIdentifier: id) == expect, "installed \(path)")
    }
    bundle("/Applications/ChatGPT.app", "com.openai.codex", expect: true)
    bundle("/Applications/Google Chrome.app", "com.google.Chrome", expect: true)
    bundle("/System/Applications/TextEdit.app", "com.apple.TextEdit", expect: false)
    bundle("/System/Applications/Calculator.app", "com.apple.calculator", expect: false)
    bundle("/Applications/Safari.app", "com.apple.Safari", expect: false)

    // Who is touched.
    check(C.eligible(bundleIdentifier: "com.openai.codex", own: "dev.typetune.app", inspectable: true), "ChatGPT is eligible")
    check(!C.eligible(bundleIdentifier: "dev.typetune.app", own: "dev.typetune.app", inspectable: true), "not ourselves")
    check(!C.eligible(bundleIdentifier: "DEV.TypeTune.App", own: "dev.typetune.app", inspectable: true), "not ourselves, any case")
    check(!C.eligible(bundleIdentifier: "dev.herdr.app", own: nil, inspectable: true), "not Herdr")
    check(!C.eligible(bundleIdentifier: "com.bitwarden.desktop", own: nil, inspectable: false), "not where nothing may be inspected")
    check(!C.eligible(bundleIdentifier: nil, own: nil, inspectable: true), "no id")

    // Who has the access on already is not ours to touch or put back.
    check(ChromiumAccessLedger.isForeign(manual: .on, enhanced: .off), "manual on by another technology")
    check(ChromiumAccessLedger.isForeign(manual: .unsupported, enhanced: .on), "enhanced on by another technology")
    check(!ChromiumAccessLedger.isForeign(manual: .unsupported, enhanced: .off), "off: ours to switch on")
    check(!ChromiumAccessLedger.isForeign(manual: .unsupported, enhanced: .unsupported), "an app not answering yet: not foreign")

    // The ledger.
    var ledger = ChromiumAccessLedger()
    check(ledger.wants(pid: 10), "a new process is looked at")
    ledger.settle(pid: 10, switchedOn: [.enhanced], verified: true)
    check(!ledger.wants(pid: 10) && ledger.ours[10] == [.enhanced], "done after a read-back of 1: once per process")
    ledger.settle(pid: 11, switchedOn: [], verified: false)
    check(ledger.wants(pid: 11) && ledger.ours[11] == nil, "no read-back: tried again, not ours")
    for _ in 1..<ChromiumAccessLedger.attempts - 1 { ledger.settle(pid: 11, switchedOn: [], verified: false) }
    check(ledger.wants(pid: 11), "one attempt left")
    ledger.settle(pid: 11, switchedOn: [], verified: false)
    check(!ledger.wants(pid: 11), "given up after \(ChromiumAccessLedger.attempts) attempts")
    ledger.settle(pid: 12, switchedOn: [], verified: false, foreign: true)
    check(!ledger.wants(pid: 12) && ledger.ours[12] == nil, "access on by another technology: closed, never ours (not put back)")
    ledger.close(pid: 13)
    check(!ledger.wants(pid: 13), "not Chromium: closed")
    ledger.settle(pid: 14, switchedOn: [.manual], verified: true)
    check(ledger.release(pid: 14) == [.manual] && ledger.ours[14] == nil && ledger.wants(pid: 14),
          "an excluded or paused app: put back, looked at again later")
    ledger.settle(pid: 14, switchedOn: [.manual], verified: true)
    let back = ledger.release()
    check(back.map(\.pid) == [10, 14] && back.map(\.methods) == [[.enhanced], [.manual]], "the switch off puts back only what we switched on")
    check(ledger.ours.isEmpty && ledger.wants(pid: 10) && ledger.wants(pid: 12), "after it the processes are looked at again when on")
    ledger.settle(pid: 15, switchedOn: [.manual], verified: true)
    ledger.forget(pid: 15)
    check(ledger.ours.isEmpty && ledger.wants(pid: 15), "an ended process is forgotten")

    // The record on disk (review №2): written for what we switched on, found again after a kill, for the same process only.
    let records = [ChromiumAccessRecord(bundle: "com.openai.codex", pid: 2, started: 1_000, methods: ["AXEnhancedUserInterface"]),
                   ChromiumAccessRecord(bundle: "com.google.Chrome", pid: 1, started: 900, methods: ["manual"])]
    let round = ChromiumAccessRecord.decode(ChromiumAccessRecord.encode(records))
    check(round.map(\.pid) == [1, 2] && Set(round) == Set(records), "the record round trip")
    check(ChromiumAccessRecord.decode(Data("not json".utf8)).isEmpty, "a damaged record is nothing")
    let alive = ChromiumAccessRecord.stillOurs(records) { $0 == 2 ? 1_000 : $0 == 1 ? 5_000 : nil }
    check(alive.map(\.pid) == [2], "put back only in the same process (the start time), not in a process that reused the pid or ended")

    guard failed.isEmpty else { throw ChromiumAccessFailure(failed: failed) }
    return count
}

private struct ChromiumAccessFailure: Error { let failed: [String] }
