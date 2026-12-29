import Decisions

private struct BoundaryVerdictFailure: Error { let failed: [String] }

/// T2.3: the field poll takes the key pipeline's verdict where it would ask the model the same question.
/// All assertions run; failures are listed.
func checkBoundaryVerdict() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    let start = ContinuousClock.now
    func at(_ ms: Int) -> ContinuousClock.Instant { start + .milliseconds(ms) }
    let pair = ["Привет hello", "Привет руддщ"]
    let keep = LayoutDecision(choice: .keep, selected: nil)
    let review = LayoutDecision(choice: .review, selected: nil)
    let replace = LayoutDecision(choice: .replace,
                                 selected: try? LayoutInput(text: "ghbdtn", source: .en, physical: "привет"))

    var verdict = BoundaryVerdict()
    check(verdict.known(for: pair, spelling: false, at: at(0)) == nil, "nothing known before the pipeline asked")
    verdict.record(lines: pair, decision: keep, at: at(0))
    check(verdict.known(for: pair, spelling: false, at: at(50))?.choice == .keep, "the same two lines: the verdict stands in")
    check(verdict.known(for: pair + ["Привет hello again", "Привет руддщ again"], spelling: false, at: at(50))?.choice == .keep,
          "the poll's extra lines for the neighbouring words do not change the pair")
    // The two paths read different amounts of the text before the word: one line is the other's tail.
    let long = ["Это дело моих рук, а это не наше. Привет hello", "Это дело моих рук, а это не наше. Привет руддщ"]
    verdict.record(lines: long, decision: keep, at: at(0))
    check(verdict.known(for: pair, spelling: false, at: at(50))?.choice == .keep, "the poll read a shorter context: its lines are tails")
    verdict.record(lines: pair, decision: keep, at: at(0))
    check(verdict.known(for: long, spelling: false, at: at(50))?.choice == .keep, "the poll read a longer context")
    check(verdict.known(for: ["Привет help", "Привет руддщ"], spelling: false, at: at(50)) == nil,
          "a context that is a tail but another word: ask")
    check(verdict.known(for: ["hello", "руддщ"], spelling: false, at: at(50))?.choice == .keep,
          "no context at all: the word and its alternative still stand")
    check(verdict.known(for: ["Привет hello", "Привет ghbdtn"], spelling: false, at: at(50)) == nil,
          "the alternative differs: ask")
    // Review fix 28: the shorter line must start at a word boundary of the longer, not at any letter.
    verdict.record(lines: ["to", "ео"], decision: keep, at: at(0))
    check(verdict.known(for: ["tto", "ео"], spelling: false, at: at(50)) == nil &&
          verdict.known(for: ["Привет to", "Привет ео"], spelling: false, at: at(50))?.choice == .keep &&
          verdict.known(for: ["to", "ео"], spelling: false, at: at(50))?.choice == .keep,
          "«to» is not the tail of «tto»")
    verdict.record(lines: pair, decision: keep, at: at(0))
    check(verdict.known(for: pair, spelling: true, at: at(50)) == nil, "spelling candidates the pipeline did not score: ask")
    check(verdict.known(for: ["Привет help", "Привет руддщ"], spelling: false, at: at(50)) == nil, "another word: ask")
    check(verdict.known(for: ["Другое hello", pair[1]], spelling: false, at: at(50)) == nil, "another context: ask")
    check(verdict.known(for: Array(pair.prefix(1)), spelling: false, at: at(50)) == nil, "fewer than two lines: ask")
    check(verdict.known(for: pair, spelling: false, at: at(1999))?.choice == .keep &&
          verdict.known(for: pair, spelling: false, at: at(2000)) == nil, "it stands in for 2 s")

    verdict.record(lines: pair, decision: review, at: at(0))
    check(verdict.known(for: pair, spelling: false, at: at(10))?.choice == .review && verdict.known(for: pair, spelling: false, at: at(10))?.selected == nil,
          "an unsure verdict too: no continuation was offered after it either")
    verdict.record(lines: pair, decision: replace, at: at(0))
    check(verdict.known(for: pair, spelling: false, at: at(10)) == nil, "a replacement is never reused, and it forgets the earlier verdict")
    verdict.record(lines: pair, decision: keep, at: at(0))
    verdict.forget()
    check(verdict.known(for: pair, spelling: false, at: at(10)) == nil, "forgotten")
    verdict.record(lines: ["one"], decision: keep, at: at(0))
    check(verdict.known(for: ["one"], spelling: false, at: at(0)) == nil, "a record of fewer than two lines is no verdict")

    if !failed.isEmpty { throw BoundaryVerdictFailure(failed: failed) }
    return count
}
