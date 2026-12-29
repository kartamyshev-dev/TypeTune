import Decisions

private struct ReviewFailure: Error { let failed: [String] }

/// Findings of the G3 review (benchmarks/input/g3-review-session16.md) that code checks can show.
/// Every assertion is evaluated; all failures are printed before the group fails.
func checkReview() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    typealias Barrier = EditBarrier<Int>
    func key(_ id: Int, _ kind: KeyEventKind, _ code: UInt16) -> Barrier.Key {
        Barrier.Key(event: id, kind: kind, code: code, modifiers: [], isRepeat: false)
    }
    func ended(_ outputs: [Barrier.Output]) -> Bool { outputs.contains { if case .end = $0 { true } else { false } } }
    func posted(_ outputs: [Barrier.Output]) -> [Int] {
        outputs.compactMap {
            switch $0 {
            case .release(let key, _), .replay(let key, _): key.event
            default: nil
            }
        }
    }
    let now = ContinuousClock.now
    let never = Duration.seconds(1000)

    // К2: a disabled tap let keys pass; an edit in flight must not keep the rest held until its echoes.
    do {
        var barrier = Barrier(holdLimit: never, stepLimit: never)
        _ = barrier.handle(.user(key(0, .keyDown, 49)), at: now) { _ in true }
        _ = barrier.handle(.user(key(1, .keyDown, 9)), at: now) { _ in false }
        _ = barrier.handle(.decision(1, KeystrokeEdit(deleteCount: 1, text: "x", layout: "ru")), at: now) { _ in false }
        let out = barrier.handle(.interrupt(.tap), at: now) { _ in false }
        check(ended(out) && posted(out) == [0], "К2: tap off during an edit releases the held keys at once")
    }

    // В3: only a space ends a decided word; a sign keeps the token together.
    for sign in ["@", ",", ".", "-", "/", "(", "=", "#", "!"] {
        check(BoundaryWord(word: "ghbdtn", field: .read("ghbdtn"), history: "", startsAfterBoundary: true, source: .en,
                           alternate: "привет", boundary: Character(sign), codeHost: false) == nil,
              "В3: no decision on \(sign)")
    }
    check(BoundaryWord(word: "ghbdtn", field: .read("ghbdtn"), history: "", startsAfterBoundary: true, source: .en,
                       alternate: "привет", boundary: " ", codeHost: false) != nil, "В3: a space still decides")
    // В3: a trailing sign on a letter key competes as punctuation (`привет,`), so `приветб` can lose.
    let comma = BoundaryWord(word: "ghbdtn,", field: .read("ghbdtn,"), history: "", startsAfterBoundary: true,
                             source: .en, alternate: "приветб", boundary: " ", codeHost: false)
    check(comma?.options.lines == ["ghbdtn,", "приветб", "привет,"], "В3: `привет,` competes with `приветб`")
    check(comma.flatMap { word in word.options.decide(scores: [0, 5, 9]).flatMap { word.edit($0, layout: "ru") } } == nil,
          "В3: no edit when the sign reads as punctuation")
    let bread = BoundaryWord(word: "[kt,", field: .read("Это дело моих [kt,"), history: "", startsAfterBoundary: true,
                             source: .en, alternate: "хлеб", boundary: " ", codeHost: false)
    check(bread?.options.lines.last == "Это дело моих хле,", "В3: `хле,` competes with `хлеб`")
    check(bread.flatMap { word in word.options.decide(scores: [0, 9, 3]).flatMap { word.edit($0, layout: "ru") } } ==
          KeystrokeEdit(deleteCount: 4, text: "хлеб", layout: "ru"), "В3: a letter on that key still wins")
    // К1: a click while keys are held queues behind them: edit, space and earlier keys first, then the
    // click (posted as it was), then what came after it.
    do {
        var barrier = Barrier(holdLimit: never, stepLimit: never)
        var order: [Int] = []
        var kinds: [Int: Bool] = [:]
        func step(_ input: Barrier.Input) -> [Barrier.Output] {
            let out = barrier.handle(input, at: now) { _ in false }
            for output in out {
                if case .release(let key, _) = output { order.append(key.event); kinds[key.event] = true }
                if case .replay(let key, _) = output { order.append(key.event); kinds[key.event] = false }
            }
            return out
        }
        _ = barrier.handle(.user(key(0, .keyDown, 49)), at: now) { _ in true }
        let click = step(.user(key(1, .mouse, 0)))
        _ = step(.user(key(2, .keyDown, 9)))
        check(click.contains { if case .hold = $0 { true } else { false } }, "К1: a click is held during the wait")
        let edit = KeystrokeEdit(deleteCount: 1, text: "x", layout: "ru")!
        _ = step(.decision(1, edit))
        for _ in 0..<edit.eventCount { _ = step(.own(1)) }
        var out = step(.layout(1, true))
        for id in UInt32(0)...2 {
            out = step(.replayed(id))
            _ = out
        }
        check(order == [0, 1, 2], "К1: space, click, then the next key")
        check(kinds[1] == true && kinds[2] == false, "К1: the click goes out as it was, the key in the new layout")
        check(barrier.isIdle, "К1: idle after the queue")
    }
    // К2 / В7: stopping posts everything held, in order, without a decision.
    do {
        var barrier = Barrier(holdLimit: never, stepLimit: never)
        _ = barrier.handle(.user(key(0, .keyDown, 49)), at: now) { _ in true }
        _ = barrier.handle(.user(key(1, .keyDown, 9)), at: now) { _ in false }
        _ = barrier.handle(.user(key(2, .mouse, 0)), at: now) { _ in false }
        let out = barrier.drain()
        check(ended(out) && posted(out) == [0, 1, 2] && barrier.isIdle, "В7: stop releases the queue in order")
        check(barrier.drain().isEmpty, "В7: nothing to drain when idle")
    }
    // В4: the tap holds only a space after a word of the current layout's alphabet, in an allowed field.
    check(BoundaryWord.holds(word: "ghbdtn", code: 49, modifiers: [], language: .en, allowed: true), "В4: a space after a word")
    check(!BoundaryWord.holds(word: "ghbdtn", code: 27, modifiers: [], language: .en, allowed: true), "В4: not after a sign")
    check(!BoundaryWord.holds(word: "ghbdtn", code: 49, modifiers: [], language: nil, allowed: true), "В4: not without a RU/EN pair")
    check(!BoundaryWord.holds(word: "ghbdtn", code: 49, modifiers: [], language: .en, allowed: false), "В4: not in a field the main thread refused")
    check(!BoundaryWord.holds(word: "привет", code: 49, modifiers: [], language: .en, allowed: true), "В4: not letters of another alphabet")
    check(!BoundaryWord.holds(word: "123", code: 49, modifiers: [], language: .en, allowed: true), "В4: not without a letter")
    check(!BoundaryWord.holds(word: "ghbdtn", code: 49, modifiers: .command, language: .en, allowed: true), "В4: not a shortcut")
    // В2: in a terminal or code editor the alternate must be a dictionary word and the typed word must not.
    let words: (String, LayoutSource) -> Bool = { word, _ in ["привет", "hello", "мир"].contains(word) }
    func code(_ typed: String, _ alternate: String, source: LayoutSource = .en,
              dictionary: ((String, LayoutSource) -> Bool)?) -> BoundaryWord? {
        BoundaryWord(word: typed, field: .unreadable, history: "echo ", startsAfterBoundary: true, source: source,
                     alternate: alternate, boundary: " ", codeHost: true, dictionary: dictionary)
    }
    check(code("ghbdtn", "привет", dictionary: words) != nil, "В2: a dictionary word in the other layout")
    check(code("ghbdtnx", "приветч", dictionary: words) == nil, "В2: a password-like word stays")
    check(code("руддщ", "hello", source: .ru, dictionary: { word, _ in ["hello", "руддщ"].contains(word) }) == nil,
          "В2: the typed word is a word")
    check(code("ghbdtn", "привет", dictionary: nil) == nil, "В2: no dictionary, no edit in a terminal")
    // Owner test, build 16: in Herdr the first word after switching to it was never corrected (start unknown),
    // and the next word then stayed beside it. Decision 47: terminals follow the rules of other apps.
    func first(_ typed: String, _ alternate: String, source: LayoutSource = .en) -> BoundaryWord? {
        BoundaryWord(word: typed, field: .unreadable, history: "", startsAfterBoundary: false, source: source,
                     alternate: alternate, boundary: " ", codeHost: false)
    }
    check(first("ghbdtn", "привет") != nil, "terminal: the first word after a switch")
    check(first("ntcn", "тест") != nil, "terminal: a 4-letter first word, as in a readable field")
    check(first("рук", "her", source: .ru) == nil, "terminal: a short Cyrillic word without context stays, as everywhere")
    check(first("vbh", "мир") != nil, "terminal: a short Latin word goes to the model, as everywhere")
    check(first("ыефегы", "status", source: .ru) != nil, "terminal: Cyrillic to Latin, as in other apps")
    // Owner, build 18: `ye;yj` never became `нужно` — `;` is the key of «ж» in the Russian layout.
    check(first("ye;yj", "нужно") != nil, "a letter key that is a sign in Latin (`;` = ж), unreadable field")
    check(BoundaryWord(word: "ye;yj", field: .read("Мне ye;yj"), history: "", startsAfterBoundary: true, source: .en,
                       alternate: "нужно", boundary: " ", codeHost: false) != nil,
          "a letter key that is a sign in Latin (`;` = ж), readable field")
    // Н2: Cyrillic typed for a Latin word is a command in a terminal (vim normal mode, `пше ыефегы`): it stays,
    // even when the Latin word is in the dictionary. Only Latin typed for a Russian word (prose to agents) changes.
    check(code("ыефегы", "status", source: .ru, dictionary: { word, _ in word == "status" }) == nil,
          "Н2: Cyrillic to Latin stays in a terminal")
    check(code("цкшеу", "write", source: .ru, dictionary: { word, _ in word == "write" }) == nil,
          "Н2: a vim command typed in Cyrillic stays")
    if !failed.isEmpty { throw ReviewFailure(failed: failed) }
    return count
}
