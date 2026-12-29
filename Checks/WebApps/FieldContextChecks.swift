// UTF-16 cases adapted from KeyType/TextCursorSplitterTests.swift, 21df2cc1.
// Copyright (c) 2026 Xi Nai Lai. MIT, see ThirdPartyNotices/KeyType-LICENSE.txt.
import Foundation

// The reader models AXStringForRange. This checks offsets and returned text,
// not the live AX policy, focus or editor-specific range support.
func checkFieldContext() {
    var checks = 0
    func expect(_ condition: Bool, _ why: String) {
        guard condition else { print(why); exit(1) }
        checks += 1
    }

    let caret = NSRange(location: 3, length: 0)
    let emoji = FocusedFieldContext(count: 4, selection: caret, leftLength: 3) { range in
        range == NSRange(location: 0, length: 4) ? "a😀b" : nil
    }
    expect(emoji?.left == "a😀" && emoji?.right == "b", "caret is a UTF-16 offset")

    let short = FocusedFieldContext(count: 4, selection: caret, leftLength: 3) { _ in "a😀" }
    expect(short == nil, "a missing suffix must not look like the document end")
    let stale = FocusedFieldContext(count: 4, selection: caret, leftLength: 3) { _ in "a😀bc" }
    expect(stale == nil, "do not trust a range with extra characters")
    let absent = FocusedFieldContext(count: 4, selection: caret, leftLength: 3) { _ in nil }
    expect(absent == nil, "no fallback to the entire field")

    let huge = NSRange(location: 5_000, length: 0)
    var requests: [NSRange] = []
    let maximum = FocusedFieldContext(count: 12_000, selection: huge, leftLength: 536) { range in
        requests.append(range)
        return String(repeating: "а", count: 536) + "0123456789abcdef"
    }
    expect(requests == [NSRange(location: 4_464, length: 552)] && maximum?.right == "0123456789abcdef",
           "read only the requested context plus at most 16 UTF-16 units on the right")
    requests = []
    for (count, selection, length) in [
        (12_000, huge, 537), (4, caret, 4), (2, caret, 3), (4, caret, 0), (4, caret, -1),
        (4, NSRange(location: 1, length: 2), 1), (4, NSRange(location: -1, length: 0), 1),
        (4, NSRange(location: 3, length: -1), 1), (4, NSRange(location: 3, length: 2), 3),
        (4, NSRange(location: NSNotFound, length: 1), 1), (NSNotFound, caret, 3)
    ] {
        let invalid = FocusedFieldContext(count: count, selection: selection, leftLength: length) { range in
            requests.append(range)
            return nil
        }
        expect(invalid == nil && requests.isEmpty, "reject invalid offsets before reading any text")
    }

    for text in ["a😀b", "ae\u{301}b", "a\r\nb"] {
        let broken = FocusedFieldContext(count: 4, selection: NSRange(location: 2, length: 0),
                                         leftLength: 2) { _ in text }
        expect(broken == nil, "caret cannot split a character")
        let part = FocusedFieldContext(count: 4, selection: NSRange(location: 2, length: 1),
                                       leftLength: 3) { _ in text }
        expect(part == nil, "selection must begin on a character boundary")
    }

    let selected = FocusedFieldContext(count: 12, selection: NSRange(location: 6, length: 2),
                                       leftLength: 4) { range in
        range == NSRange(location: 4, length: 8) ? "я 😀\r\nаб" : nil
    }
    expect(selected?.left == "я 😀" && selected?.selectedText == "😀" && selected?.right == "\r\nаб",
           "readback includes the selected span up to the original caret")
    expect(selected?.isAtEndOfLine == true && emoji?.isAtEndOfLine == false, "detect newline at caret")
    let atEnd = FocusedFieldContext(count: 3, selection: caret, leftLength: 3) { _ in "a😀" }
    expect(atEnd?.isAtEndOfLine == true && atEnd?.selectedText == "", "no selected text at document end")

    requests = []
    let typing = FocusedFieldContext.word(count: 12_000, selection: huge) { range in
        requests.append(range)
        return "б"
    }
    expect(typing == nil && requests == [NSRange(location: 4_999, length: 1)],
           "ordinary typing only probes the preceding UTF-16 unit")
    requests = []
    let active = FocusedFieldContext.word(count: 4, selection: NSRange(location: 3, length: 1)) { range in
        requests.append(range)
        return " "
    }
    expect(active == nil && requests.isEmpty, "never request new suggestions for selected text")

    let changed = FocusedFieldContext.word(count: 4, selection: caret) { $0.length == 1 ? " " : "a😀b" }
    expect(changed == nil, "recheck the separator in the snapshot")
    let bounded = FocusedFieldContext.word(count: 12_000, selection: huge) { range in
        if range == NSRange(location: 4_999, length: 1) { return " " }
        guard range == NSRange(location: 4_488, length: 528) else { return nil }
        return String(repeating: "x", count: 502) + " Hi hello " + "0123456789abcdef"
    }
    expect(bounded?.left == "Hi hello " && bounded?.right == "0123456789abcdef",
           "drop the partial leading word without shifting the suffix")
    print("Контекст у каретки без чтения приложений: \(checks)")
}
