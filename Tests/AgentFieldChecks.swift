import Decisions
import Foundation

private struct AgentFieldFailure: Error { let failed: [String] }

/// The field of an agent in Herdr: where a line begins, and whether the line that was left still stands there. The frames have the form of real ones (Claude Code, 2026-12-29), the words are made up.
func checkAgentField() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    let grey = "\u{1b}[38;2;136;136;136m", off = "\u{1b}[0m"
    let rule = off + grey + String(repeating: "─", count: 40) + off
    /// The first picture of a terminal: the modes, the rows, the caret; then what the program draws next.
    func frame(_ box: [String], caret: (row: Int, column: Int), above: [String] = ["● Готово.", ""], top: String? = nil, bottom: String? = nil, under: [String] = ["  [Opus] │ проект", "  ⏵⏵ режим"]) -> String {
        "\u{18}\u{1b}[!p\u{1b}[?2026l\u{1b}[=0;1u\u{1b}[H\u{1b}[2J\u{1b}[9G\u{1b}H\u{1b}[1;1H" + (above + [top ?? rule] + box + [bottom ?? rule] + under).joined(separator: "\r\n") +
            "\u{1b}[>4;2m\u{1b}[\(above.count + 1 + caret.row);\(caret.column)H\(off)\u{1b}[=5;1u\u{1b}]2;❯ окно\u{1b}\\\u{1b}]7501;state=idle:app=claude-code\u{1b}\\\u{1b}[2;2Hдальше"
    }
    func field(_ box: [String], caret: (row: Int, column: Int)) -> AgentField? { AgentField(frame: frame(box, caret: caret)) }
    let hint = "❯\u{a0}\(off)\u{1b}[2mTry \"how do I log an error?\"\(off)"

    // The line begins with what was typed.
    let typed = field(["❯\u{a0}посмотри почему"], caret: (1, 18))
    check(typed?.isWhole("посмотри почему") == true && typed?.ends(with: "посмотри почему") == true, "typed, the caret at the end")
    check(field(["❯\u{a0}посмотри"], caret: (1, 12))?.isWhole("посмотри ") == true, "a space at the end is told by the caret")
    check(field(["❯\u{a0}посмотри"], caret: (1, 12))?.isWhole("посмотри") == false && field(["❯\u{a0}посмотри"], caret: (1, 11))?.isWhole("посмотри ") == false, "one space more or less")
    check(field(["❯\u{a0}старое посмотри"], caret: (1, 18))?.isWhole("посмотри") == false, "an old draft before it: not the beginning")
    check(field(["❯\u{a0}посмотри"], caret: (1, 7))?.isWhole("посм") == false, "text after the caret")
    let empty = field([hint], caret: (1, 3))
    check(empty != nil && empty?.isWhole("Try \"how do I log an error?\"") == false && empty?.ends(with: "?") == false, "the grey hint is no text")
    check(empty?.isWhole("") == false && empty?.ends(with: " ") == false, "nothing typed proves nothing")
    check(field(["❯\u{a0}ему"], caret: (1, 3))?.isWhole("ему") == false, "⌃U in the middle: the rest stands after the caret")
    check(field(["❯\u{a0}посмотри\(off)\u{1b}[2m почему\(off)"], caret: (1, 11))?.isWhole("посмотри") == true, "a grey suggestion after the typed words")
    check(field(["❯\u{a0}\u{1b}[38;2;200;2;2mпосмотри\(off)"], caret: (1, 11))?.isWhole("посмотри") == true, "a colour with a 2 in it is not grey")

    // Claude Code on a screen of its own: the terminal's other screen is drawn first, with a caret too.
    let own = frame(["❯\u{a0}посмотри"], caret: (1, 11)).replacingOccurrences(of: "\u{1b}[1;1H", with: "\u{1b}[H% claude\r\nRemote\r\n\u{1b}[4;1H\u{1b}]2;окно\u{1b}\\\u{1b}[?1049h\u{1b}[!p\u{1b}[H")
    check(AgentField(frame: own)?.isWhole("посмотри") == true, "the screen of its own is the one that is seen")
    check(!AgentField.isDrawn(own.components(separatedBy: "\u{1b}[?1049h")[0]) && !AgentField.isDrawn(own.components(separatedBy: "\u{1b}[>4;2m")[0]) && AgentField.isDrawn(own), "not drawn to its end")

    // A wrapped line, more lines.
    let wrapped = ["❯\u{a0}если будешь дома позвони мне и скажи", "  что купить"]
    check(field(wrapped, caret: (2, 13))?.ends(with: "если будешь дома позвони мне и скажи что купить") == true, "a wrapped line stands as typed")
    check(field(wrapped, caret: (2, 14))?.ends(with: "мне и скажи что купить ") == true, "typed after a click")
    check(field(wrapped, caret: (1, 13))?.ends(with: "если будешь") == false, "the caret in the first row of two")
    check(field(["❯\u{a0}первая строка", "  вторая"], caret: (2, 9))?.isWhole("вторая") == false, "the second line of a message is not its beginning")

    // What is not understood changes nothing.
    check(AgentField(frame: "") == nil && AgentField(frame: "user@host ~ % ls\r\nфайлы\r\n\u{1b}[2;1H") == nil, "a shell")
    check(AgentField(frame: frame(["❯\u{a0}посмотри"], caret: (1, 11)).components(separatedBy: "\u{1b}[>4;2m")[0]) == nil, "a picture that is not complete")
    check(AgentField(frame: frame(["❯\u{a0}посмотри"], caret: (1, 11), top: "")) == nil && AgentField(frame: frame(["❯\u{a0}посмотри"], caret: (1, 11), bottom: "")) == nil, "no box")
    check(field(["!\u{a0}ls"], caret: (1, 5)) == nil && field(["›\u{a0}посмотри"], caret: (1, 11)) == nil, "a shell mode; another agent")
    check(field(["❯\u{a0}посмотри", "не поле"], caret: (1, 11)) == nil, "something else in the box")
    check(AgentField(frame: frame(["❯\u{a0}да"], caret: (4, 5))) == nil && AgentField(frame: frame(["❯\u{a0}да"], caret: (-1, 5))) == nil, "the caret is not in the box: a question or a search has the keys")
    check(AgentField(frame: frame(["  ❯ 1. Yes", "    2. No"], caret: (1, 5))) == nil, "a menu")

    // The start of a line, proved late: what is typed is seen growing in the field, with nothing else in it.
    func proved(_ pictures: [AgentField?], stood: [String] = ["п", "по", "пос", "посм", "посмотри", "посмотри п"], run: Int = 7, dropped: Int = 0) -> Bool {
        var opening = LineOpening(run: 7, dropped: 0)
        for typed in stood { opening.stands(typed) }
        return pictures.map { $0.map { opening.isProved(by: $0, run: run, dropped: dropped) } ?? false }.last ?? false
    }
    let one = field(["❯\u{a0}п"], caret: (1, 4)), three = field(["❯\u{a0}пос"], caret: (1, 6)), eight = field(["❯\u{a0}посмотри"], caret: (1, 11))
    check(one != nil && three != nil && eight != nil && empty != nil, "the pictures are read")
    check(proved([empty, three]) && proved([one, eight]) && proved([empty, one, three]), "empty, then the first letters; or fewer of them, then more")
    check(!proved([empty, one]) && !proved([field(["❯\u{a0}не"], caret: (1, 6)), field(["❯\u{a0}не н"], caret: (1, 7))], stood: ["н", "не", "не ", "не н", "не на"]),
          "a letter or two more: «не » left there and «н» of the new «не надо» look the same")
    check(!proved([eight]) && !proved([three, three]), "one picture: a draft of the same letters looks so too until the new ones reach the screen")
    check(!proved([three, field(["❯\u{a0}поспос"], caret: (1, 9))]), "and this is that draft with them")
    check(!proved([empty]) && !proved([one, empty]), "an empty field alone: the keys may have gone elsewhere")
    check(!proved([field(["❯\u{a0}старое пос"], caret: (1, 13)), field(["❯\u{a0}старое посм"], caret: (1, 14))]), "typed on in an old draft")
    check(!proved([one, field(["❯\u{a0}посмотрю"], caret: (1, 11))]), "never typed")
    check(!proved([empty, three], run: 8) && !proved([empty, three], dropped: 3), "not another line, nor one that lost its front")
    check(proved([one, field(["❯\u{a0}посмтри"], caret: (1, 10)), eight]), "a picture in the middle of an edit is passed over")
    check(proved([empty, field(["❯\u{a0}привет мир"], caret: (1, 13))], stood: ["g", "ghbdtn", "ghbdtn ", "привет ", "привет v", "привет мир"]), "after our own edit")
    // A click into an empty pane of Herdr after a line was left half typed in another: `LineStarts` does not know, the field does, before the first phrase step needs it.
    var starts = LineStarts(), prompt = TypedWord()
    starts.ended(app: "dev.herdr.app", typed: true, reason: .shortcut, code: 18, modifiers: .command, terminal: true)
    starts.ended(app: "dev.herdr.app", typed: true, reason: .line, code: 36)
    starts.ended(app: "dev.herdr.app", typed: false, reason: .click, terminal: true)
    prompt.reset(.click)
    if starts.begins(in: "dev.herdr.app") { prompt.beginLine() }
    check(!prompt.originIntact && !prompt.partial, "after the click it is asked")
    var asked = LineOpening(run: 7, dropped: prompt.dropped)
    for (letter, picture) in zip("посмо", [nil, empty, nil, nil, field(["❯\u{a0}посм"], caret: (1, 7))]) {
        prompt.keyDown(code: 0, character: letter, modifiers: [])
        asked.stands(prompt.history + prompt.text)
        if let picture, asked.isProved(by: picture, run: 7, dropped: prompt.dropped) { prompt.lineProved() }
    }
    check(prompt.originIntact && prompt.text == "посмо", "and the first word gets its capital as before")
    var gone = LineOpening(run: 7, dropped: 0)
    gone.stands("посмотри")
    check(empty.map { gone.isProved(by: $0, run: 7, dropped: 0) } == false, "only empty so far")
    gone.stands("")
    check(eight.map { gone.isProved(by: $0, run: 7, dropped: 0) } == false, "all of it was erased or forgotten since: the old words prove nothing of the next ones")
    var word = TypedWord()
    word.reset(.focus)
    for character in "посмотри" { word.keyDown(code: 0, character: character, modifiers: []) }
    check(!word.originIntact, "the beginning is not known")
    word.lineProved()
    check(word.originIntact && word.text == "посмотри", "it is, and the word goes on")
    word.reset(.click)
    check(!word.originIntact, "until the next reset")
    if !failed.isEmpty { throw AgentFieldFailure(failed: failed) }
    return count
}
