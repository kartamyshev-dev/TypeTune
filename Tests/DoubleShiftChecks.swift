import Decisions

private struct DoubleShiftFailure: Error { let failed: [String] }

/// Decision 48: double Shift as a manual layout command. All assertions run; failures are listed.
func checkDoubleShift() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    let start = ContinuousClock.now
    func at(_ ms: Int) -> ContinuousClock.Instant { start + .milliseconds(ms) }
    /// Shift presses and releases at these milliseconds; `nil` marks another key or a click.
    func fires(_ steps: [(Bool, Int)?], others: KeyModifiers = []) -> [Bool] {
        var shift = DoubleShift()
        return steps.map { step in
            guard let (down, ms) = step else { shift.interrupt(); return false }
            return shift.flags(shift: down, others: others, at: at(ms))
        }
    }

    // Recognition: two taps, nothing between, the second pressed soon after the first.
    check(fires([(true, 0), (false, 80), (true, 200), (false, 280)]) == [false, false, false, true], "two taps fire on release")
    check(!fires([(true, 0), (false, 80), nil, (true, 200), (false, 280)]).contains(true), "a letter between the taps")
    check(!fires([(true, 0), nil, (false, 80), (true, 200), (false, 280)]).contains(true), "Shift+letter, then a tap")
    check(!fires([(true, 0), (false, 80), (true, 200), nil, (false, 280)]).contains(true), "Shift+letter on the second press")
    check(!fires([(true, 0), (false, 80), (true, 80 + 360), (false, 80 + 420)]).contains(true), "second press too late")
    check(fires([(true, 0), (false, 80), (true, 80 + 340), (false, 80 + 400)]).last == true, "second press just in time")
    check(!fires([(true, 0), (false, 500), (true, 600), (false, 650)]).contains(true), "a held Shift is not a tap")
    check(!fires([(true, 0), (false, 80), (true, 200), (false, 280)], others: .command).contains(true), "⌘⇧ is a shortcut")
    check(fires([(true, 0), (false, 60), (true, 150), (false, 220), (true, 300), (false, 360)]) ==
          [false, false, false, true, false, false], "a third tap starts over")

    // The word: just before the caret, or before one space together with it; never further back.
    check(LastWord(left: "Это дело моих her") == LastWord(word: "her", trailing: ""), "the word at the caret")
    check(LastWord(left: "Это дело моих her ") == LastWord(word: "her", trailing: " "), "the word before a space")
    check(LastWord(left: "Это дело моих her  ") == nil, "not across two spaces")
    check(LastWord(left: "") == nil && LastWord(left: " ") == nil, "no word")
    check(LastWord(left: "строка\nghbdtn")?.word == "ghbdtn", "current line only")
    check(LastWord(left: "k.,jdm")?.word == "k.,jdm", "signs on letter keys stay in the word")

    // Conversion there and back with the US / Russian PC positions.
    let convert: (String) -> (text: String, layout: String)? = { word in
        for (source, layout) in [(LayoutSource.en, "ru"), (.ru, "en")] where BoundaryWord.script(word, source) {
            guard let input = try? LayoutInput(text: word, source: source), input.alternate != word else { return nil }
            return (input.alternate, layout)
        }
        return nil
    }
    let there = LayoutCommand.edit(left: "Привет ghbdtn ", convert: convert)
    check(there == KeystrokeEdit(deleteCount: 7, text: "привет ", layout: "ru"), "the word before a space, with it")
    check(LayoutCommand.edit(left: "Привет привет ", convert: convert) == KeystrokeEdit(deleteCount: 7, text: "ghbdtn ", layout: "en"),
          "and back")
    check(LayoutCommand.edit(left: "Это дело моих her", convert: convert) == KeystrokeEdit(deleteCount: 3, text: "рук", layout: "ru"),
          "the word at the caret")
    check(LayoutCommand.edit(left: "ghbdtn  ", convert: convert) == nil, "nothing across two spaces")

    // Where the text cannot be read, the typed history follows the conversion, so a repeat converts back.
    var typed = TypedWord()
    for (character, code) in zip("ghbdtn", [5, 4, 11, 2, 17, 45] as [UInt16]) {
        typed.keyDown(code: code, character: character, modifiers: [])
    }
    typed.replaceTyped(6, with: "привет")
    check(typed.history == "привет" && typed.text.isEmpty, "the word at the caret, converted, in the history")
    typed.keyDown(code: 49, character: " ", modifiers: [])
    typed.replaceTyped(7, with: "ghbdtn ")
    check(typed.history == "ghbdtn ", "and back, with the space")
    typed.replaceTyped(20, with: "x")
    check(typed.history.isEmpty && !typed.startsAfterBoundary, "beyond the typed text the history is unknown")

    // Undo of the automatic edit comes first; JetBrains keeps double Shift for Search Everywhere.
    check(DoubleShift.action(undoArmed: true, bundle: "com.apple.TextEdit") == .undo, "undo the automatic edit")
    check(DoubleShift.action(undoArmed: false, bundle: "com.tdesktop.Telegram") == .convert, "convert otherwise")
    check(DoubleShift.action(undoArmed: true, bundle: "com.jetbrains.intellij") == .none &&
          DoubleShift.action(undoArmed: false, bundle: "com.jetbrains.WebStorm") == .none, "not in JetBrains")
    // В1: Android Studio opens Search Everywhere on double Shift too.
    check(DoubleShift.action(undoArmed: true, bundle: "com.google.android.studio") == .none &&
          DoubleShift.action(undoArmed: false, bundle: "com.google.android.studio") == .none, "not in Android Studio")

    // К2: with a selection, as in Punto: the selected text converted as a whole, typed over the selection without
    // Backspace (build 23 erased from the selection start: «Hello ghbdtn» became «HРуддщ »).
    check(LayoutCommand.edit(left: "Hello ", selected: "ghbdtn", selectionLength: 6, convert: convert) ==
          KeystrokeEdit(deleteCount: 0, text: "привет", layout: "ru"), "the selection, typed over")
    // The app converts the whole string key by key (`InputSources.alternate`); here only that it gets all of it.
    check(LayoutCommand.edit(left: "", selected: "ghbdtn vbh", selectionLength: 10,
                             convert: { $0 == "ghbdtn vbh" ? ("привет мир", "ru") : nil }) ==
          KeystrokeEdit(deleteCount: 0, text: "привет мир", layout: "ru"), "a selection of several words")
    check(LayoutCommand.edit(left: "Hello ", selected: nil, selectionLength: 6, convert: convert) == nil &&
          LayoutCommand.edit(left: "Hello ", selected: "ghbd", selectionLength: 6, convert: convert) == nil,
          "a selection that could not be read is left alone")
    check(LayoutCommand.edit(left: "Hello ", selected: "Hello", selectionLength: 5, convert: { _ in nil }) == nil,
          "nothing to convert, nothing typed over the selection")
    check(LayoutCommand.edit(left: "Привет ghbdtn ", selected: nil, selectionLength: 0, convert: convert) ==
          KeystrokeEdit(deleteCount: 7, text: "привет ", layout: "ru"), "no selection: the last word as before")

    // К1: a command is written only on the state it was decided on: no key delivered, no click or other reset of
    // the typed text, none of our own edits (double Shift, automatic edit, undo, comma) in between.
    var decided = TapStamp()
    decided.delivered()
    var now = decided
    check(now == decided, "nothing happened")
    now.reset()
    check(now != decided, "a click in between")
    now = decided
    now.edited()
    check(now != decided, "our own edit in between")
    now = decided
    now.delivered()
    check(now != decided, "a key in between")
    if !failed.isEmpty { throw DoubleShiftFailure(failed: failed) }
    return count
}
