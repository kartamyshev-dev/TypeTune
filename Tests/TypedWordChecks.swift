import Decisions
import Foundation

private struct TypedWordFailure: Error { let rule: String }

// ANSI virtual key codes, independent of the code under test.
private enum Code {
    static let g: UInt16 = 5, h: UInt16 = 4, b: UInt16 = 11, d: UInt16 = 2, t: UInt16 = 17, n: UInt16 = 45
    static let v: UInt16 = 9, comma: UInt16 = 43, slash: UInt16 = 44, one: UInt16 = 18
    static let space: UInt16 = 49, backspace: UInt16 = 51, left: UInt16 = 123, home: UInt16 = 115
    static let returnKey: UInt16 = 36, tab: UInt16 = 48, f5: UInt16 = 96
}

func checkTypedWord() throws -> Int {
    var count = 0
    func check(_ condition: Bool, _ rule: String) throws {
        guard condition else { throw TypedWordFailure(rule: rule) }
        count += 1
    }
    @discardableResult
    func type(_ word: inout TypedWord, _ text: String, codes: [UInt16], shift: Bool = false) -> [TypedWord.Outcome] {
        zip(text, codes).map { word.keyDown(code: $0.1, character: $0.0, modifiers: shift ? .shift : []) }
    }

    var word = TypedWord()
    try check(word.text.isEmpty && !word.startsAfterBoundary, "a new buffer does not know its left context")
    let typed = type(&word, "ghbdtn", codes: [Code.g, Code.h, Code.b, Code.d, Code.t, Code.n])
    try check(typed.allSatisfy { $0 == .typed } && word.text == "ghbdtn", "letters by the current layout")
    try check(word.keys.map(\.code) == [Code.g, Code.h, Code.b, Code.d, Code.t, Code.n], "physical keys")
    try check(TypedWord.kind(code: Code.space, character: " ", modifiers: []) == .boundary && word.text == "ghbdtn",
              "classifying a held boundary does not change the buffer")
    let finished = word.take()
    try check(finished.text == "ghbdtn" && word.text.isEmpty && word.startsAfterBoundary, "take clears and marks a boundary")
    try check(word.keyDown(code: Code.space, character: " ", modifiers: []) == .boundary && word.text.isEmpty,
              "the held boundary arrives later at an empty buffer")
    var passed = TypedWord()
    type(&passed, "vbh", codes: [Code.v, Code.b, Code.h])
    try check(passed.keyDown(code: Code.space, character: " ", modifiers: []) == .boundary && passed.text.isEmpty &&
              passed.startsAfterBoundary, "a delivered boundary ends the word by itself")

    // Shift is recorded per key; the character already includes it.
    var capital = TypedWord()
    capital.keyDown(code: Code.v, character: "V", modifiers: .shift)
    capital.keyDown(code: Code.b, character: "b", modifiers: [])
    try check(capital.text == "Vb" && capital.keys.map(\.shift) == [true, false], "Shift per key")

    // Backspace removes the last character; at an empty buffer the left text is unknown.
    var erase = TypedWord()
    type(&erase, "vbh", codes: [Code.v, Code.b, Code.h])
    try check(erase.keyDown(code: Code.backspace, character: nil, modifiers: []) == .erased && erase.text == "vb",
              "Backspace removes one character")
    erase.keyDown(code: Code.backspace, character: nil, modifiers: [])
    erase.keyDown(code: Code.backspace, character: nil, modifiers: [])
    try check(erase.text.isEmpty, "Backspace to empty")
    try check(erase.keyDown(code: Code.backspace, character: nil, modifiers: []) == .reset(.emptyBackspace) &&
              !erase.startsAfterBoundary, "Backspace beyond the word resets the context")

    // A layout change between keys keeps both characters as typed. Physical keys stay available.
    var mixed = TypedWord()
    mixed.keyDown(code: Code.v, character: "v", modifiers: [])
    mixed.keyDown(code: Code.b, character: "и", modifiers: [])
    try check(mixed.text == "vи" && mixed.keys.map(\.code) == [Code.v, Code.b], "layout change inside a word")

    // Keys that are letters in the other layout stay inside the word (б, ю, ж, э, х, ъ, ё).
    var physical = TypedWord()
    type(&physical, "k.,jdm", codes: [40, 47, Code.comma, 38, Code.d, 46])
    try check(physical.text == "k.,jdm", "punctuation on a letter key is part of a word")
    // Build 34: a sign typed right after the word stays with it until the space, so the layout of `ghbdtn/` («привет.») is decided.
    try check(physical.keyDown(code: Code.slash, character: ".", modifiers: []) == .typed && physical.text == "k.,jdm.",
              "a sign on a non-letter key stays with the word it follows")
    var signs = TypedWord()
    type(&signs, "vbh", codes: [Code.v, Code.b, Code.h])
    signs.keyDown(code: Code.slash, character: "?", modifiers: .shift)
    type(&signs, "rfr", codes: [Code.g, Code.g, Code.g])
    try check(signs.history == "vbh?" && signs.text == "rfr" && signs.startsAfterBoundary, "a letter after the sign begins the next word")
    var opening = TypedWord()
    try check(opening.keyDown(code: 25, character: "(", modifiers: .shift) == .boundary && opening.history == "(", "a sign before a word is a boundary")
    var exclamation = TypedWord()
    exclamation.keyDown(code: Code.h, character: "h", modifiers: [])
    try check(exclamation.keyDown(code: Code.one, character: "!", modifiers: .shift) == .typed && exclamation.text == "h!", "Shift+1 is a sign")
    var digits = TypedWord()
    try check(digits.keyDown(code: Code.one, character: "1", modifiers: []) == .typed, "digits stay in a word")

    // Every reset clears the buffer and forgets the left context.
    let resets: [(UInt16, Character?, KeyModifiers, TypedWord.Reset)] = [
        (Code.left, nil, [], .navigation), (Code.home, nil, [], .navigation), (Code.f5, "\u{F708}", [], .navigation),
        (Code.returnKey, "\r", [], .line), (Code.tab, "\t", [], .line),
        (Code.v, "v", .command, .shortcut), (Code.v, "v", .control, .shortcut), (Code.v, "√", .option, .shortcut)
    ]
    for (code, character, modifiers, reason) in resets {
        var buffer = TypedWord()
        buffer.keyDown(code: Code.space, character: " ", modifiers: [])
        _ = buffer.take()
        buffer.keyDown(code: Code.g, character: "g", modifiers: [])
        try check(buffer.keyDown(code: code, character: character, modifiers: modifiers) == .reset(reason) &&
                  buffer.text.isEmpty && !buffer.startsAfterBoundary, "reset \(reason)")
    }
    for reason in [TypedWord.Reset.click, .focus, .tap, .secure] {
        var buffer = TypedWord()
        buffer.keyDown(code: Code.g, character: "g", modifiers: [])
        buffer.reset(reason)
        try check(buffer.text.isEmpty && !buffer.startsAfterBoundary, "external reset \(reason)")
    }
    // Decision 54 (review №1): the history begins at a known line start only after Enter, until the next reset.
    var origin = TypedWord()
    try check(!origin.originKnown, "a new buffer: the origin is unknown")
    origin.keyDown(code: Code.returnKey, character: "\r", modifiers: [])
    try check(origin.originKnown, "after Enter the origin is known")
    type(&origin, "gh", codes: [Code.g, Code.h])
    origin.keyDown(code: Code.space, character: " ", modifiers: [])
    try check(origin.originKnown, "typing and a space keep it")
    origin.keyDown(code: Code.tab, character: "\t", modifiers: [])
    try check(!origin.originKnown, "Tab (a completion by the shell) ends it")
    // Build 34: a Backspace over a boundary erases that one character; the line before it stays known.
    var back = TypedWord()
    back.keyDown(code: Code.returnKey, character: "\r", modifiers: [])
    for character in "привет как дела " { back.keyDown(code: character == " " ? Code.space : Code.g, character: character, modifiers: []) }
    try check(back.keyDown(code: Code.backspace, character: nil, modifiers: []) == .erased, "a Backspace over a space erases it")
    try check(back.history == "привет как " && back.text == "дела", "the word before the space is the current word again")
    try check(back.originIntact && back.startsAfterBoundary && !back.partial, "the start of the line is still known")
    for _ in 0..<5 { back.keyDown(code: Code.backspace, character: nil, modifiers: []) }
    try check(back.history == "привет " && back.text == "как", "on into the word before")
    type(&back, "ой", codes: [Code.g, Code.h])
    back.keyDown(code: Code.space, character: " ", modifiers: [])
    try check(back.history == "привет какой " && back.text.isEmpty, "typing goes on in that word")
    var cut = TypedWord()
    cut.keyDown(code: Code.g, character: "g", modifiers: [])
    cut.reset(.focus, late: true)
    type(&cut, "bd", codes: [Code.b, Code.d])
    cut.keyDown(code: Code.space, character: " ", modifiers: [])
    cut.keyDown(code: Code.backspace, character: nil, modifiers: [])
    try check(cut.text == "bd" && cut.partial, "a word begun before a late reset is still never decided")
    cut.reset(.click)
    type(&cut, "vb", codes: [Code.v, Code.b])
    cut.keyDown(code: Code.space, character: " ", modifiers: [])
    cut.keyDown(code: Code.backspace, character: nil, modifiers: [])
    try check(cut.text == "vb" && !cut.partial, "a later history is not marked by that reset")
    try check(cut.reopens == 2, "reopened words are counted: the ledger asks the gaps of a reworded line again")
    var emptyBackspace = TypedWord()
    emptyBackspace.keyDown(code: Code.returnKey, character: "\r", modifiers: [])
    emptyBackspace.keyDown(code: 51, character: nil, modifiers: [])
    try check(!emptyBackspace.originKnown, "a Backspace beyond everything typed ends it")
    // Review Д3: ⌘↩, ⌃↩, ⌥↩ do not start a line.
    for modifiers in [KeyModifiers.command, .control, .option] {
        var shortcutEnter = TypedWord()
        shortcutEnter.keyDown(code: Code.returnKey, character: "\r", modifiers: modifiers)
        try check(!shortcutEnter.originKnown, "Enter with a modifier does not give a known origin")
    }
    // Review Д4: `dropped` counts for the life of the buffer (every app and field); the origin is judged by the change since it.
    var overflow = TypedWord()
    for _ in 0..<2100 { overflow.keyDown(code: Code.g, character: "g", modifiers: []) ; overflow.keyDown(code: Code.space, character: " ", modifiers: []) }
    try check(overflow.dropped > 0, "a long history drops its front")
    overflow.keyDown(code: Code.returnKey, character: "\r", modifiers: [])
    try check(overflow.originKnown && overflow.originIntact, "after Enter the origin is intact although `dropped` is not zero")
    for _ in 0..<2100 { overflow.keyDown(code: Code.g, character: "g", modifiers: []); overflow.keyDown(code: Code.space, character: " ", modifiers: []) }
    try check(overflow.originKnown && !overflow.originIntact, "a line longer than the history has lost its start")
    overflow.keyDown(code: Code.returnKey, character: "\r", modifiers: [])
    try check(overflow.originIntact, "the next line is intact again")
    // The first word after a click is collected from an empty buffer, with unknown left context.
    var afterClick = TypedWord()
    afterClick.reset(.click)
    type(&afterClick, "ghbdtn", codes: [Code.g, Code.h, Code.b, Code.d, Code.t, Code.n])
    let first = afterClick.take()
    try check(first.text == "ghbdtn" && !first.startsAfterBoundary, "first word after a click is marked unknown")
    try check(afterClick.startsAfterBoundary, "the next word starts after a seen boundary")

    // Fn alone (arrows on laptops set it) does not count as a shortcut; arrows reset by code.
    var function = TypedWord()
    try check(function.keyDown(code: Code.g, character: "g", modifiers: .function) == .typed, "Fn is not a shortcut")
    try check(function.keyDown(code: Code.left, character: nil, modifiers: .function) == .reset(.navigation),
              "arrow with Fn")
    // A word has a bounded length; longer input is not a word.
    var long = TypedWord()
    for _ in 0..<TypedWord.limit { long.keyDown(code: Code.g, character: "g", modifiers: []) }
    try check(long.keyDown(code: Code.g, character: "g", modifiers: []) == .reset(.length) && long.text.isEmpty,
              "length limit")

    // History: the text typed since the last reset, boundaries included; our edits replace its end.
    var line = TypedWord()
    type(&line, "ghbdtn", codes: [Code.g, Code.h, Code.b, Code.d, Code.t, Code.n])
    let asked = line.take()
    try check(asked.history.isEmpty && line.history == "ghbdtn", "the taken word joins the history")
    line.replaceEnd(6, with: "привет")
    line.keyDown(code: Code.space, character: " ", modifiers: [])
    try check(line.history == "привет ", "our edit, then the held boundary")
    type(&line, "мир", codes: [Code.v, Code.b, Code.h])
    line.keyDown(code: Code.slash, character: ".", modifiers: [])
    try check(line.history == "привет " && line.text == "мир.", "a delivered sign with its word")
    type(&line, "lf", codes: [37, Code.d])
    try check(line.take().history == "привет мир.", "history before the word in a decision")
    line.reset(.click)
    try check(line.history.isEmpty, "a reset forgets the history")
    var many = TypedWord()
    for _ in 0..<1100 {
        type(&many, "vbh", codes: [Code.v, Code.b, Code.h])
        many.keyDown(code: Code.space, character: " ", modifiers: [])
    }
    try check(many.history.count == TypedWord.historyLimit && many.history.hasSuffix("vbh "), "bounded history")
    var mismatch = TypedWord()
    type(&mismatch, "vb", codes: [Code.v, Code.b])
    _ = mismatch.take()
    mismatch.replaceEnd(5, with: "x")
    try check(mismatch.history.isEmpty && !mismatch.startsAfterBoundary, "an edit beyond the history resets it")
    return count
}

/// Session 17 (T1.1): the typed history ends where the keys go elsewhere. Synthetic run 2026-12-16-1608, Terminal: each
/// scenario in a new window, no click or key in between; the comma of `g9-layout-enter` was written between the last
/// word of the previous window and the first of the new one, one Backspace past the start of the new line.
func checkFocusChange() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    // The address of the page, for a field of the same app, window and element: in a web app nothing else tells two chats apart. What follows is
    // read at each look of the poll; nil is an address that did not come (a timeout). True: another field, the typed text is forgotten.
    func moves(_ reads: [String?]) -> [Bool] {
        var known: String?, looks: [Bool] = []
        for (index, read) in reads.enumerated() {
            let now = PageAddress.known(read: read, before: known)
            if index > 0 { looks.append(PageAddress.isAnother(known, now)) }
            known = now
        }
        return looks
    }
    check(moves(["chat/a", "chat/a", "chat/b"]) == [false, true], "another chat of the same web app is another field")
    check(moves(["chat/a", nil, "chat/a"]) == [false, false], "an address that was not read once is not another field")
    check(moves(["chat/a", nil, nil, "chat/b"]) == [false, false, true], "another chat is found as soon as its address is read, however many looks failed before")
    check(moves([nil, "chat/a", "chat/b"]) == [false, true] && moves([nil, nil]) == [false], "not known at first, then known: the same field")

    let first = FocusTarget(pid: 7, window: 1, element: 10)
    check(FocusTarget(pid: 7, window: 2, element: 20).moved(from: first, same: ==), "another window of the same app")
    check(FocusTarget(pid: 7, window: 1, element: 11).moved(from: first, same: ==), "another element in that window")
    check(!FocusTarget(pid: 7, window: 1, element: 10).moved(from: first, same: ==), "the same window and element")
    check(!FocusTarget(pid: 8, window: 2, element: 20).moved(from: first, same: ==),
          "another app: its activation resets already")
    check(!FocusTarget(pid: 7, window: nil, element: 10).moved(from: first, same: ==) &&
          !FocusTarget(pid: 7, window: 1, element: nil).moved(from: first, same: ==), "a part not read never counts")

    // Found late, by polling, while a word was typed: the keys before it may have gone to the other window.
    var word = TypedWord()
    word.keyDown(code: Code.g, character: "g", modifiers: [])
    word.reset(.focus, late: true)
    for (code, character) in zip([Code.b, Code.d, Code.t, Code.n], "bdtn") {
        word.keyDown(code: code, character: character, modifiers: [])
    }
    check(word.partial && word.text == "bdtn", "the word typed on after a late reset is partial")
    check(word.keyDown(code: Code.space, character: " ", modifiers: []) == .boundary && !word.partial,
          "its boundary ends it")
    word.reset(.focus, late: true)
    check(!word.partial, "a late reset between words: the next word is whole")
    word.keyDown(code: Code.g, character: "g", modifiers: [])
    word.reset(.click)
    check(!word.partial, "a click is in the key stream: the word after it starts there")
    word.keyDown(code: Code.g, character: "g", modifiers: [])
    word.reset(.focus)
    check(!word.partial, "an app activation: the keys before it went to the other app")
    word.keyDown(code: Code.g, character: "g", modifiers: [])
    word.reset(.focus, late: true)
    _ = word.take()
    check(!word.partial, "a word handed to a decision ends it too")
    guard failed.isEmpty else { throw TypedWordFailure(rule: failed.joined(separator: "; ")) }
    return count
}

/// Session 17 (T1.1), synthetic run 2026-12-16-1703: the driver closes each Terminal window before it opens the next,
/// so polling sees a moment with no window; the next window must still count as another. And a comma refused by ⌥Z in
/// one Terminal window is refused there, not in every window of Terminal (`g9-undo` then `g9-undo-later`).
func checkFocusWatch() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    var watch = FocusWatch<Int>()
    check(!watch.moved(to: FocusTarget(pid: 7, window: 1, element: 10), same: ==), "the first look")
    check(!watch.moved(to: FocusTarget(pid: 7, window: nil, element: nil), same: ==), "no window for a moment")
    check(watch.moved(to: FocusTarget(pid: 7, window: 2, element: 20), same: ==),
          "the next window is another, after a moment with none")
    check(!watch.moved(to: FocusTarget(pid: 7, window: 2, element: nil), same: ==) &&
          !watch.moved(to: FocusTarget(pid: 7, window: 2, element: 20), same: ==),
          "an element not read for a moment, then the same: no change")
    check(watch.moved(to: FocusTarget(pid: 7, window: 3, element: nil), same: ==), "a new window counts at once")
    check(!watch.moved(to: FocusTarget(pid: 7, window: 3, element: 30), same: ==),
          "its element read later does not count again")
    check(!watch.moved(to: FocusTarget(pid: 8, window: 1, element: 10), same: ==) &&
          !watch.moved(to: FocusTarget(pid: 7, window: 3, element: 30), same: ==),
          "another app and back: its activation resets, the window is the same")
    watch.record(FocusTarget(pid: 7, window: 4, element: 40))
    check(watch.last?.window == 4, "a readable field is recorded")

    var first = FocusWatch<Int>(), second = FocusWatch<Int>()
    first.record(FocusTarget(pid: 7, window: 1, element: 10))
    second.record(FocusTarget(pid: 7, window: 2, element: 20))
    check(first.place(pid: 7, hash: { $0 }) != second.place(pid: 7, hash: { $0 }),
          "two windows of one app are two comma fields")
    check(first.place(pid: 7, hash: { $0 }) == first.place(pid: 7, hash: { $0 }), "one window keeps its field")
    check(first.place(pid: 9, hash: { $0 }) == "9|keys", "another app than the one watched: the app alone")
    guard failed.isEmpty else { throw TypedWordFailure(rule: failed.joined(separator: "; ")) }
    return count
}

/// Where a line begins in an app whose text cannot be read.
func checkLineStarts() throws -> Int {
    var checks = 0
    var failed: [String] = []
    func check(_ passed: Bool, _ name: String) {
        checks += 1
        if !passed { failed.append(name); print("  FAIL \(name)") }
    }
    var starts = LineStarts()
    check(starts.begins(in: "herdr") && !starts.begins(in: nil), "an app nothing was typed in yet")
    starts.ended(app: "herdr", typed: true, reason: .focus)
    check(!starts.begins(in: "herdr") && starts.begins(in: "telegram"), "a line left for another window goes on when the owner comes back")
    starts.ended(app: "herdr", typed: true, reason: .line, code: 36)
    starts.ended(app: "herdr", typed: false, reason: .shortcut, code: 48)
    starts.ended(app: "herdr", typed: false, reason: .click, terminal: true)
    starts.ended(app: "herdr", typed: false, reason: .navigation, code: 53)
    check(starts.begins(in: "herdr"), "sent, then ⌘Tab, a click, Esc: the prompt is empty")
    for code: UInt16 in [18, 19, 30, 33, 11, 48, 21] { starts.ended(app: "herdr", typed: false, reason: .shortcut, code: code) }
    check(starts.begins(in: "herdr"), "nor does another tab or pane, reached by keys, change that")
    var panes = starts
    panes.ended(app: "herdr", typed: true, reason: .shortcut, code: 18)
    check(!panes.begins(in: "herdr"), "but a line left half typed for it does")
    panes.ended(app: "herdr", typed: true, reason: .line, code: 36)
    check(panes.begins(in: "herdr"), "a message sent there")
    panes.ended(app: "herdr", typed: false, reason: .shortcut, code: 18)
    check(!panes.begins(in: "herdr"), "and then keys that may lead back to the half-typed one")
    panes.ended(app: "herdr", typed: true, reason: .line, code: 36)
    panes.ended(app: "herdr", typed: false, reason: .shortcut, code: 48)
    check(panes.begins(in: "herdr"), "⌘Tab leads to no other pane")
    panes.ended(app: "herdr", typed: false, reason: .shortcut, code: 48, modifiers: .control)
    check(!panes.begins(in: "herdr"), "⌃Tab does: it is the next tab")
    // ⌥⌫, ⌥← and ⌥→ stay in the line: the Enter after them sends it, and nothing is left to come back to.
    for code: UInt16 in [51, 117, 123, 124] {
        var line = LineStarts()
        func shortcut(_ code: UInt16, _ modifiers: KeyModifiers, typed: Bool) { line.ended(app: "herdr", typed: typed, reason: .shortcut, code: code, modifiers: modifiers, terminal: true) }
        shortcut(code, .option, typed: true)
        check(!line.begins(in: "herdr"), "\(code): the line stands")
        line.ended(app: "herdr", typed: true, reason: .line, code: 36)
        shortcut(19, .command, typed: false)
        check(line.begins(in: "herdr"), "\(code), Enter: the line was sent, no shortcut leads back to it")
        shortcut(code, .option, typed: true)
        shortcut(19, .command, typed: false)
        line.ended(app: "herdr", typed: true, reason: .line, code: 36)
        check(line.begins(in: "herdr"), "\(code), then another pane: a message sent there")
        shortcut(18, .command, typed: false)
        check(!line.begins(in: "herdr"), "\(code), then another pane: the line still stands in the first one")
        line.ended(app: "herdr", typed: true, reason: .line, code: 36)
        shortcut(code, .option, typed: false)
        check(!line.begins(in: "herdr"), "\(code) with nothing typed: what stands before the caret is not known")
        line.ended(app: "herdr", typed: true, reason: .line, code: 36)
        check(line.begins(in: "herdr"), "\(code), then Enter: that line was sent")
    }
    // A half-typed line left by a click stands in its pane: a shortcut may lead back to it. A click may too, but far more often it leads to an empty prompt,
    // whose first word would lose its capital (review of build 51).
    for (back, code) in [(TypedWord.Reset.shortcut, UInt16?.some(18))] {
        for away in [(TypedWord.Reset.click, UInt16?.none), (.shortcut, 19)] {
            var line = LineStarts()
            line.ended(app: "herdr", typed: true, reason: away.0, code: away.1, modifiers: away.1 == nil ? [] : .command, terminal: true)
            line.ended(app: "herdr", typed: true, reason: .line, code: 36)
            check(line.begins(in: "herdr"), "left by \(away.0): a message sent in the other pane")
            line.ended(app: "herdr", typed: false, reason: back, code: code, modifiers: code == nil ? [] : .command, terminal: true)
            check(!line.begins(in: "herdr"), "left by \(away.0), back by \(back): the line still stands there")
        }
    }
    var clicks = LineStarts()
    clicks.ended(app: "herdr", typed: true, reason: .line, code: 36)
    clicks.ended(app: "herdr", typed: false, reason: .click, terminal: true)
    check(clicks.begins(in: "herdr"), "no line was ever left half typed: a click in a terminal changes nothing")
    // In Herdr the agent's field tells the two apart (`checkAgentField`), so there a click is no longer trusted once a line was left half typed.
    func clicked(_ app: String, left: Bool) -> LineStarts {
        var line = LineStarts()
        if left { line.ended(app: app, typed: true, reason: .shortcut, code: 18, modifiers: .command, terminal: true) }
        line.ended(app: app, typed: true, reason: .line, code: 36)
        line.ended(app: app, typed: false, reason: .click, terminal: true)
        return line
    }
    check(!clicked("dev.herdr.app", left: true).begins(in: "dev.herdr.app") && clicked("dev.herdr.app", left: false).begins(in: "dev.herdr.app"), "Herdr: a click may lead back to a line left half typed")
    check(clicked("com.apple.Terminal", left: true).begins(in: "com.apple.Terminal"), "another terminal cannot be looked at: the first word keeps its capital")
    for reason in [TypedWord.Reset.click, .focus, .tap] {
        var line = LineStarts()
        line.ended(app: "herdr", typed: true, reason: .shortcut, code: 51, modifiers: .option, terminal: true)
        line.ended(app: "herdr", typed: false, reason: reason, terminal: true)
        line.ended(app: "herdr", typed: true, reason: .line, code: 36)
        line.ended(app: "herdr", typed: false, reason: .shortcut, code: 18, modifiers: .command, terminal: true)
        check(!line.begins(in: "herdr"), "⌥⌫, then another pane by \(reason): the line still stands in the first one")
    }
    var arrows = LineStarts()
    arrows.ended(app: "iterm", typed: true, reason: .shortcut, code: 123, modifiers: [.command, .option, .function], terminal: true)
    arrows.ended(app: "iterm", typed: true, reason: .line, code: 36)
    arrows.ended(app: "iterm", typed: false, reason: .shortcut, code: 124, modifiers: [.command, .function], terminal: true)
    check(!arrows.begins(in: "iterm"), "an arrow with ⌘ or ⌃ may be another pane")
    starts.ended(app: "chat", typed: false, reason: .shortcut, code: 123)
    check(!starts.begins(in: "chat"), "⌥← in a draft of a messenger")
    starts.ended(app: "chat", typed: true, reason: .line, code: 36)
    starts.ended(app: "herdr", typed: false, reason: .shortcut, code: 9)
    check(!starts.begins(in: "herdr"), "⌘V put a text there")
    starts.ended(app: "herdr", typed: false, reason: .line, code: 36)
    starts.ended(app: "herdr", typed: false, reason: .navigation, code: 126)
    check(!starts.begins(in: "herdr"), "↑ brings an old line")
    starts.ended(app: "herdr", typed: false, reason: .line, code: 36)
    starts.ended(app: "herdr", typed: false, reason: .emptyBackspace, code: 51)
    check(!starts.begins(in: "herdr"), "something unknown was erased")
    starts.ended(app: "herdr", typed: true, reason: .line, code: 36)
    starts.ended(app: "herdr", typed: true, reason: .line, code: 48)
    check(!starts.begins(in: "herdr"), "Tab completed a word there")
    starts.ended(app: "herdr", typed: true, reason: .line, code: 36)
    check(starts.begins(in: "herdr") && !starts.begins(in: "herdr", window: true), "a line was left in one of its windows: which one is not known")
    starts.ended(app: "herdr", typed: false, reason: .shortcut, code: 35)
    check(!starts.begins(in: "herdr"), "⌃P brings an old line")
    starts.ended(app: "herdr", typed: true, reason: .line, code: 36)
    starts.ended(app: "herdr", typed: false, reason: .tap)
    check(!starts.begins(in: "herdr"), "keys may have passed unseen")
    starts.ended(app: "chat", typed: true, reason: .line, code: 36)
    starts.ended(app: "chat", typed: false, reason: .click)
    check(!starts.begins(in: "chat"), "a click may put the caret into a draft")
    var word = TypedWord()
    word.reset(.focus)
    word.beginLine()
    check(word.originIntact, "a line that begins here")
    _ = word.keyDown(code: 5, character: "п", modifiers: [])
    word.reset(.focus, late: true)
    word.beginLine()
    check(!word.originIntact && word.partial, "not in the middle of a word")
    guard failed.isEmpty else { throw NSError(domain: "LineStartsChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: failed.joined(separator: "; ")]) }
    return checks
}
