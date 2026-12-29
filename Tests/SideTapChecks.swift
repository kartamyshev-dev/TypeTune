import Decisions

private struct SideTapFailure: Error { let failed: [String] }

/// Decision 63: the right ⌘ and the right ⌥ pressed alone.
func checkSideTap() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    /// Modifier changes (code, everything held after it); nil: another key or a click.
    func taps(_ steps: [(UInt16, KeyModifiers)?], held: Int = 90) -> [SideTap.Side] {
        var tap = SideTap(), now = ContinuousClock.now
        return steps.compactMap { step in
            now += .milliseconds(held)
            guard let (code, modifiers) = step else { tap.interrupt(); return nil }
            return tap.flags(code: code, modifiers: modifiers, offer: "обы не было", at: now)
        }
    }
    let command: UInt16 = 54, option: UInt16 = 61
    check(taps([(command, .command), (command, [])]) == [.command], "right ⌘")
    check(taps([(option, .option), (option, [])]) == [.option], "right ⌥")
    check(taps([(command, .command), (command, []), (command, .command), (command, []), (command, .command), (command, [])]) == [.command, .command, .command], "word after word")
    check(taps([(command, [.command, .capsLock]), (command, .capsLock)]) == [.command], "with Caps Lock on")
    check(taps([(command, .command), nil, (command, [])]).isEmpty, "⌘C or ⌘ and a click")
    check(taps([(55, .command), (55, [])]).isEmpty && taps([(58, .option), (58, [])]).isEmpty, "the left keys")
    check(taps([(56, .shift), (command, [.shift, .command]), (command, .shift), (56, [])]).isEmpty, "with Shift")
    check(taps([(command, .command), (option, [.command, .option]), (option, .command), (command, [])]).isEmpty, "both together")
    check(taps([(55, .command), (command, .command), (command, .command), (55, [])]).isEmpty, "with the left ⌘")
    check(taps([(command, .command), (55, .command), (command, .command), (55, [])]).isEmpty, "the left ⌘ after it")
    check(taps([(command, [])]).isEmpty, "a release alone")
    check(taps([(command, .command), (command, [])], held: 1500) == [.command], "no need to be quick")
    check(taps([(option, .option), (option, [])], held: 2001).isEmpty, "held for dictation")
    for before in [nil, "другая"] {
        var late = SideTap()
        _ = late.flags(code: command, modifiers: .command, offer: before, at: .now)
        check(late.flags(code: command, modifiers: [], offer: "обы не было", at: .now) == nil, "the suggestion came after the press: \(before ?? "none")")
    }
    if !failed.isEmpty { throw SideTapFailure(failed: failed) }
    return count
}
