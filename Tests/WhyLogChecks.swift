import Decisions
import Foundation

private struct WhyLogFailure: Error { let failed: [String] }

/// Build 34: the owner sees what was corrected and why something was not, without a word of the text.
func checkWhyLog() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    let start = Date(timeIntervalSince1970: 0)
    var log = WhyLog()
    log.add(.typo, .done, app: "Herdr", at: start)
    log.add(.comma, .refused("excluded"), app: "Herdr", at: start + 1)
    log.add(.layout, .refused("personal"), app: "Telegram", at: start + 2)
    check(log.entries.map(\.text) == ["раскладка: слово в личном словаре", "запятая: приложение в исключениях", "опечатка исправлена"],
          "newest first, in plain words: \(log.entries.map(\.text))")
    check(log.entries.first?.app == "Telegram", "the app is named")
    log.add(.layout, .refused("personal"), app: "Telegram", at: start + 3)
    check(log.entries.count == 3 && log.entries.first?.times == 2 && log.entries.first?.at == start + 3, "a repeat is one line with a count")
    log.add(.comma, .refused("excluded"), app: "Herdr", at: start + 3.5)
    check(log.entries.count == 3 && log.entries.first?.text == "запятая: приложение в исключениях" && log.entries.first?.times == 2,
          "a repeat among other lines moves up, it does not fill the list")
    for silent in ["no-gap", "no-job", "decided", "retried", "off", "no-change", "cancelled", "typo-cancelled", "key-meanwhile"] {
        log.add(.comma, .refused(silent), app: "Herdr", at: start + 4)
    }
    check(log.entries.count == 3 && !WhyLog.isNews(.refused("no-job")) && WhyLog.isNews(.done), "nothing to correct is no news")
    check(!WhyLog.isNews(.refused("one-word")), "at every letter of a first word: no news either")
    log.add(.continuation, .refused("some-new-code"), app: "Herdr", at: start + 5)
    check(log.entries.first?.text == "продолжение: some-new-code", "an unknown code is shown as it is, not hidden")
    for second in 0..<300 { log.add(.comma, .done, app: "App \(second)", at: start + 10 + Double(second)) }
    check(log.entries.count == WhyLog.limit, "bounded")
    // Every code the app writes has words, the quiet ones too: read from the source, so that a new code cannot be forgotten.
    let app = ["KeyTap.swift", "SystemMode.swift", "BoundaryDecision.swift", "Continuation/ContinuationController.swift", "Continuation/ContinuationRules.swift"].map { "Sources/TypeTuneApp/" + $0 }
    let rules = ["BoundaryWord.swift", "PhraseEnd.swift", "PhraseFix.swift", "OwnCommas.swift", "Completion/CompletionGate.swift"].map { "Sources/Decisions/" + $0 }
    var codes = Set<String>()
    for file in app + rules {
        let source = try String(contentsOfFile: file, encoding: .utf8)
        for pattern in ["(?:\\b(?!early)[a-z]+Skip|\\bskip|skipped|refused|kept|done\\?|miss)\\((?:\\.[a-z]+, )?\"([a-z]+(?:-[a-z]+)*)\"", "(?:return|by:) \"([a-z]+(?:-[a-z]+)*)\""] {
            let regex = try NSRegularExpression(pattern: pattern)
            for match in regex.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                if let range = Range(match.range(at: 1), in: source) { codes.insert(String(source[range])) }
            }
        }
    }
    // Made of parts, or chosen on the spot: no pattern sees them. The early switch (`early skip=`) has none: its word is still being typed, and the space decides it.
    codes.formUnion(["shortcut", "navigation", "click", "focus", "foreign", "unknown", "source", "tap", "length", "edit"].map { "lost-" + $0 })
    codes.formUnion(["comma-undo", "layout-undo", "layout-undo-late", "undo-open-late", "pending-typo", "undo-pending"])
    codes.formUnion(["idle", "first-look", "unknown-owner", "deadline", "modifiers", "interrupted", "typo-pending", "typo-written", "typo-cancelled"])
    let unknown = codes.filter { !WhyLog.knows($0) }.sorted()
    check(codes.count > 80 && unknown.isEmpty, "every code has words, \(codes.count) seen; without: \(unknown)")
    // What the readers of the recording take for a code (`1/count.py`), and no reason that reads as a correction made.
    check(codes.allSatisfy { $0.count <= 25 && !$0.hasSuffix("done") }, "codes fit the recording's readers")
    check(WhyLog.isNews(.refused("unknown-owner")) && WhyLog.isNews(.refused("foreign")), "an owner that could not be read is not a foreign one")
    // What was typed right is no news, whatever the reason.
    let dictionary: Set<String> = ["привет", "дела", "hello", "нужно"], flip = ["ghbdtn": "привет", "ye;yj": "нужно", "руддщ": "hello", "rfr": "как", "chrome": "сркщьу"]
    func needed(_ kind: WhyLog.Kind, _ words: String...) -> Bool { WhyLog.needed(kind, words, knows: { dictionary.contains($0.lowercased()) }, other: { flip[$0] }) }
    check(needed(.layout, "ghbdtn") && needed(.layout, "ye;yj") && needed(.layout, "руддщ"), "a word that reads in the other layout")
    check(!needed(.layout, "привет") && !needed(.layout, "дила") && !needed(.layout, "chrome") && !needed(.layout, "123") && !needed(.layout), "nothing for the layout")
    check(needed(.phrase, "привет", "дила") && needed(.phrase, "ghbdtn") && !needed(.phrase, "привет,", "дела"), "a slip is news, a word of the dictionary is not")
    check(!needed(.phrase, "chrome", "42", "—"), "nor a Latin name, a number, a sign")
    if !failed.isEmpty { throw WhyLogFailure(failed: failed) }
    return count
}
