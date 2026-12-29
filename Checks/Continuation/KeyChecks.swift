import Foundation

// T8.2 (logic): the continuation key machine. It decides; it never posts, taps or inserts anything.
func checkContinuationKeys() {
    var count = 0
    func expect(_ condition: Bool, _ why: @autoclosure () -> String) {
        guard condition else { print("T8.2: \(why())"); exit(1) }
        count += 1
    }
    func key(_ code: Int, _ chars: String = "", _ flags: ContinuationModifiers = [], repeated: Bool = false) -> ContinuationKeyEvent {
        ContinuationKeyEvent(keyCode: code, characters: chars, flags: flags, isRepeat: repeated)
    }
    let tab = key(48, "\t"), right = key(124, "", [.function]), escape = key(53, "\u{1B}")
    func shown(_ text: String, host: ContinuationHost = .regular) -> ContinuationKeyMachine {
        var machine = ContinuationKeyMachine()
        machine.present(text: text, host: host)
        return machine
    }
    let text = "ть вам, как дела"

    // Nothing visible: every key goes to the app, untouched, and a tap takes nothing.
    var idle = ContinuationKeyMachine()
    for event in [tab, right, escape, key(0, "a")] {
        let outcome = idle.handle(event)
        expect(outcome.disposition == .pass && !outcome.visible, "idle machine must not touch \(event)")
    }
    expect(idle.take(all: true) == nil && idle.take(all: false) == nil, "nothing to take")

    // Right ⌥: everything, once.
    var machine = shown(text)
    expect(machine.visible && machine.remaining == text, "present")
    expect(machine.take(all: true) == text && !machine.visible && machine.remaining.isEmpty, "all of it")
    expect(machine.take(all: true) == nil, "only once")

    // Right ⌘: one word at a time, leading space travels with the word.
    machine = shown(text)
    var inserted: [String] = []
    while let piece = machine.take(all: false), inserted.count < 10 { inserted.append(piece) }
    expect(inserted == ["ть", " вам,", " как", " дела"], "words \(inserted)")
    machine = shown(text)
    expect(machine.take(all: false) == "ть" && machine.take(all: true) == " вам, как дела", "a word, then the rest")
    machine = shown(" слово ")
    expect(machine.take(all: false) == " слово " && !machine.visible, "trailing blanks go with the last word")
    machine = shown("a\nb")
    expect(machine.take(all: false) == "a" && machine.take(all: false) == "\nb", "a newline is a word boundary")

    // Decision 63: a key that types or moves the caret is the app's, whatever the field: it takes nothing and the suggestion goes.
    for host: ContinuationHost in [.regular, .terminalOrCode] {
        for event in [tab, right, key(48, "\t", [.option]), key(48, "\t", [.shift]), key(124, "", [.option, .function]), key(50, "ё"), key(50, "`"), key(51), key(36, "\r"), key(76, "\r"),
                      key(123), key(125), key(126), key(115), key(0, "a", [.command]), key(8, "c", [.control]), key(122), key(0, "a")] {
            machine = shown(text, host: host)
            let outcome = machine.handle(event)
            expect(outcome.disposition == .pass && !outcome.visible && machine.take(all: true) == nil, "\(event) must pass and hide")
        }
    }

    // Esc hides and is taken; in a terminal or an editor it goes on (vim, an agent's «stop»). A repeat or a shortcut with it is the app's.
    machine = shown(text)
    expect(machine.handle(escape) == ContinuationOutcome(disposition: .consume, visible: false, remaining: ""), "Esc")
    machine = shown(text, host: .terminalOrCode)
    expect(machine.handle(escape) == ContinuationOutcome(disposition: .pass, visible: false, remaining: ""), "Esc in a terminal")
    for event in [key(53, "\u{1B}", [.shift]), key(53, "\u{1B}", [.command]), key(53, "\u{1B}", repeated: true)] {
        machine = shown(text)
        expect(machine.handle(event).disposition == .pass && !machine.visible, "\(event) passes")
    }

    // Typing matching letters shortens; the key itself always reaches the app.
    machine = shown(text)
    expect(machine.handle(key(17, "т")) == ContinuationOutcome(disposition: .pass, visible: true, remaining: "ь вам, как дела"), "match")
    expect(machine.handle(key(40, "ь")).remaining == " вам, как дела", "second letter")
    expect(machine.handle(key(49, " ")).remaining == "вам, как дела" && machine.visible, "a space matches too")
    expect(machine.take(all: false) == "вам,", "a tap after typed letters takes the next word")
    machine = shown("ть")
    _ = machine.handle(key(17, "т"))
    expect(machine.handle(key(40, "ь")) == ContinuationOutcome(disposition: .pass, visible: false, remaining: ""), "typing the whole text finishes it")
    machine = shown("ть")
    expect(!machine.handle(key(17, "Т", [.shift])).visible, "a different case is a mismatch")
    machine = shown("ть вам")
    expect(machine.handle(key(17, "ть")).remaining == " вам", "a multi-letter commit shortens by its length")
    machine = shown("е\u{301}x")
    expect(!machine.handle(key(14, "е")).visible, "a letter that would cut a combined character hides")
    machine = shown("😀 ok")
    expect(machine.handle(key(0, "😀")).remaining == " ok", "emoji typed as one piece")

    // A click, the app's own suggestion: nothing is left to take.
    machine = shown(text)
    machine.reset()
    expect(!machine.visible && machine.take(all: true) == nil && machine.handle(escape).disposition == .pass, "after a reset")
    machine.present(text: text, host: .regular, yielding: true)
    expect(!machine.visible && machine.take(all: true) == nil, "present while yielding stays hidden")

    // Property: for any mix of typed letters, words and the rest, typed + inserted == the original, byte for byte.
    let pool = ["ть вам, как дела", "e\u{301}to  tak\n\nstrok", "😀 ok 👨‍👩‍👧 go", "  лидирующие пробелы", "x", "a b", "終わり です"]
    var seed: UInt64 = 8_1812
    func next(_ bound: Int) -> Int {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Int(seed >> 33) % bound
    }
    for _ in 0..<3000 {
        let original = pool[next(pool.count)]
        var machine = shown(original, host: next(5) == 0 ? .terminalOrCode : .regular), trace = "", steps = 0
        while machine.visible, steps < 100 {
            steps += 1
            switch next(4) {
            case 0, 1:
                let letter = String(machine.remaining.first!)
                expect(machine.handle(key(0, letter)).disposition == .pass, "typed letters always pass")
                trace += letter
            case 2: trace += machine.take(all: false) ?? "<nil>"
            default: trace += machine.take(all: true) ?? "<nil>"
            }
        }
        expect(trace.unicodeScalars.elementsEqual(original.unicodeScalars), "rebuilt text differs: [\(original)] vs [\(trace)]")
    }
    print("T8.2 Клавиши продолжения: машина состояний: \(count) проверок")
}
