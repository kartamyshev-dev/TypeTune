import CoreGraphics
import Foundation

// T8.1: form choice, window frames, flicker gate, hide signals. Pure values; no window is created.
func checkContinuationLayout() {
    var count = 0
    func expect(_ condition: Bool, _ why: @autoclosure () -> String) {
        guard condition else { print("T8.1: \(why())"); exit(1) }
        count += 1
    }
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let metrics = ContinuationMetrics(textWidth: 120, lineHeight: 18)
    func geometry(caret: CGRect? = CGRect(x: 100, y: 500, width: 2, height: 18), quality: CaretGeometry = .exact,
                  field: CGRect? = CGRect(x: 50, y: 400, width: 600, height: 200), right: Bool = false,
                  readable: Bool = true) -> ContinuationGeometry {
        ContinuationGeometry(caret: caret, quality: quality, field: field, screen: screen,
                             textRightOfCaret: right, fieldReadable: readable)
    }

    // Form choice.
    expect(ContinuationLayout.form(for: geometry()) == .inline, "exact caret, nothing to the right: inline")
    expect(ContinuationLayout.form(for: geometry(right: true)) == .pill, "text to the right: pill")
    expect(ContinuationLayout.form(for: geometry(quality: .approximate)) == .card, "approximate caret: card")
    expect(ContinuationLayout.form(for: geometry(quality: .approximate, right: true)) == .card, "approximate beats right text")
    expect(ContinuationLayout.form(for: geometry(readable: false)) == .card, "unreadable field: card")
    expect(ContinuationLayout.form(for: geometry(caret: nil, quality: .unavailable)) == .card, "no caret: card")

    // Inline sits on the caret line, right of the caret, with the text width and the key.
    let inline = ContinuationLayout.placement(for: geometry(), metrics: metrics)
    expect(inline == ContinuationPlacement(form: .inline, frame: CGRect(x: 102, y: 497, width: 144, height: 24)),
           "inline frame \(String(describing: inline))")
    let half = ContinuationLayout.placement(for: geometry(caret: CGRect(x: 100.5, y: 500, width: 0, height: 18)), metrics: metrics)!
    expect(half.frame.minX == 100 && half.start == 0.5, "the part of a point is kept \(half)")
    let noKey = ContinuationLayout.placement(for: geometry(caret: CGRect(x: 510, y: 500, width: 2, height: 18)), metrics: metrics)!
    expect(noKey.form == .inline && noKey.frame.width == 120, "no room for the key: the text alone \(noKey)")
    // Ten points a letter, 133 points left: the words that fit, whole.
    let narrowLine = geometry(caret: CGRect(x: 510, y: 500, width: 2, height: 18))
    let ten = { (text: String) in CGFloat(text.count) * 10 }
    expect(ContinuationLayout.fitting("обы не было сквозняков", in: narrowLine, width: ten) == "обы не было", "whole words")
    expect(ContinuationLayout.fitting("обы", in: narrowLine, width: ten) == "обы" && ContinuationLayout.fitting("противопоставление", in: narrowLine, width: ten) == nil, "all or not even one")
    // The baseline: TextKit's own numbers for Menlo 11 and Helvetica 12 (this Mac, 2026-12-28), a taller line; Chrome: the font in the middle of its line.
    func baseline(_ box: CGFloat, _ up: CGFloat, _ down: CGFloat, _ kit: (CGFloat, CGFloat)? = nil, raised: Bool = false) -> CGFloat {
        ContinuationLayout.baseline(box: box, ascent: up, descent: down, textKit: kit.map { (line: $0.0, baseline: $0.1) }, raised: raised)
    }
    expect(baseline(13, 10.21, 2.59, (13, 10)) == 10 && baseline(14, 9.24, 2.76, (14, 11)) == 11 && baseline(20, 9.24, 2.76, (14, 11)) == 17, "TextKit")
    expect(baseline(24, 14.5, 3.16) == 18 && baseline(17, 14.5, 3.16) == 14 && baseline(18, 12.3, 3.68, raised: true) == 14, "a web page")
    // Inline text that does not fit in the line falls back to the pill, never clipped.
    let tight = ContinuationLayout.placement(for: geometry(caret: CGRect(x: 600, y: 500, width: 2, height: 18)), metrics: metrics)
    expect(tight?.form == .pill, "no room right of the caret: pill, got \(String(describing: tight))")
    // A field wider than the screen edge is limited by the screen.
    let edge = ContinuationLayout.placement(for: geometry(caret: CGRect(x: 1400, y: 500, width: 2, height: 18),
                                                          field: CGRect(x: 50, y: 400, width: 1600, height: 200)),
                                            metrics: metrics)
    expect(edge?.form == .pill, "screen edge counts as the right edge")

    // Pill: below the caret, centred, kept inside the field horizontally.
    let pill = ContinuationLayout.placement(for: geometry(caret: CGRect(x: 300, y: 500, width: 2, height: 18), right: true), metrics: metrics)!
    expect(pill.form == .pill && pill.frame.width == 140 && pill.frame.height == 26, "pill size \(pill.frame)")
    expect(pill.frame.maxY == 495 && pill.frame.minX == 291, "pill under the caret \(pill.frame)")
    let leftEdge = ContinuationLayout.placement(for: geometry(caret: CGRect(x: 52, y: 500, width: 2, height: 18), right: true),
                                                metrics: metrics)!
    expect(leftEdge.frame.minX == 43, "its words begin at the caret \(leftEdge.frame)")
    let rightEdge = ContinuationLayout.placement(for: geometry(caret: CGRect(x: 648, y: 500, width: 2, height: 18), right: true),
                                                 metrics: metrics)!
    expect(rightEdge.frame.minX == 639, "past the field's end, whole \(rightEdge.frame)")
    let low = ContinuationLayout.placement(for: geometry(caret: CGRect(x: 100, y: 10, width: 2, height: 18),
                                                         field: CGRect(x: 50, y: 0, width: 600, height: 200), right: true),
                                           metrics: metrics)!
    expect(low.frame.minY == 33 && low.frame.minY > 28, "no room below the screen: pill above the caret \(low.frame)")
    let narrow = ContinuationLayout.placement(for: geometry(field: CGRect(x: 90, y: 400, width: 60, height: 200), right: true),
                                              metrics: ContinuationMetrics(textWidth: 300, lineHeight: 18))!
    expect(narrow.frame.width == 320, "a narrow field does not cut it \(narrow.frame)")

    // Card: under the field, or at the caret when the field is unknown; nothing without any anchor.
    let card = ContinuationLayout.placement(for: geometry(quality: .approximate), metrics: metrics)!
    expect(card.form == .card && card.frame.maxY == 394 && card.frame.minX == 50, "card under the field \(card.frame)")
    expect(card.frame.width == 144 && card.frame.height == 34, "card size \(card.frame)")
    // Build 36: Herdr gives its whole window, full screen (measured 2026-12-27: 1512×949): the card is inside it, low on the right, above the line
    // one types in, not in a corner of the screen.
    let whole = CGRect(x: 0, y: 0, width: 1512, height: 949)
    let window = ContinuationGeometry(caret: nil, quality: .unavailable, field: whole, screen: whole, textRightOfCaret: false, fieldReadable: false)
    let inside = ContinuationLayout.placement(for: window, metrics: metrics)!
    expect(inside.form == .card && inside.frame.maxX == 1488 && inside.frame.minY == 72 && whole.contains(inside.frame), "card inside a whole window \(inside.frame)")
    var terminal = window
    terminal.centred = true
    let middle = ContinuationLayout.placement(for: terminal, metrics: metrics)!
    expect(middle.frame.midX == 756 && middle.frame.minY == 150, "in a terminal in the middle \(middle.frame)")
    // The owner's Herdr, 2026-12-28: the mark of macOS at 250,847, seen or not; the card stands under the line one types in, from its caret on.
    let hidden = ContinuationLayout.caretLine(ofMark: CGRect(x: 250, y: 847, width: 64, height: 64))
    expect(hidden == ContinuationLayout.caretLine(ofMark: CGRect(x: 250, y: 834, width: 84, height: 77)) && hidden.minX == 282, "one line for both sizes of the mark \(hidden)")
    expect(ContinuationLayout.caretLine(ofMark: CGRect(x: 120, y: 108, width: 64, height: 64)).maxY == 118, "TextEdit's first line ended at 118")
    // TextEdit, 2026-12-28 (origin at the top): the field began at 134, its first line at 134..147, and the empty range at the end of it was given at 121..134.
    let first = ContinuationLayout.caret(CGRect(x: 323, y: 121, width: 0, height: 13), point: CGRect(x: 317, y: 121, width: 0, height: 13), letter: CGRect(x: 317, y: 134, width: 6, height: 13))
    expect(first == CGRect(x: 323, y: 134, width: 0, height: 13), "a line down \(first)")
    let small = CGRect(x: 323, y: 134, width: 0, height: 13)
    expect(ContinuationLayout.caret(small, point: CGRect(x: 317, y: 134, width: 0, height: 13), letter: CGRect(x: 317, y: 122, width: 12, height: 28)) == small, "a larger letter beside a right caret")
    let chrome = CGRect(x: 263, y: 398, width: 0, height: 24)
    expect(ContinuationLayout.caret(chrome, point: CGRect(x: 254, y: 398, width: 0, height: 24), letter: CGRect(x: 254, y: 400, width: 9, height: 20)) == chrome, "a letter lower than its line is no shift")
    expect(ContinuationLayout.caret(chrome, point: CGRect(x: 254, y: 398, width: 0, height: 24), letter: CGRect(x: 40, y: 422, width: 9, height: 24)) == chrome, "another place says nothing")
    var typing = terminal
    typing.line = CGRect(x: 282, y: 100, width: 1, height: 26)
    let under = ContinuationLayout.placement(for: typing, metrics: metrics)!
    expect(under.frame.minX == 282 && under.frame.maxY == 94, "under the line \(under.frame)")
    typing.line = CGRect(x: 1450, y: 20, width: 1, height: 26)
    let above = ContinuationLayout.placement(for: typing, metrics: metrics)!
    expect(above.frame.maxX == 1512 && above.frame.minY == 52, "over the line at the screen's bottom, inside the window \(above.frame)")
    typing.line = CGRect(x: 100, y: 2000, width: 1, height: 26)
    expect(ContinuationLayout.placement(for: typing, metrics: metrics) == middle, "a mark outside the window says nothing")
    // What the suggestion goes on with: the last whole words of the line.
    expect(ContinuationLayout.lead(of: "Закрой окно в спальне, ") == "Закрой окно в спальне, ", "a short line whole")
    expect(ContinuationLayout.lead(of: "Привет\nПожалуйста, закрой окно в спальне, чт") == "…окно в спальне, чт", "whole words of a long one")
    expect(ContinuationLayout.lead(of: "Привет\n").isEmpty && ContinuationLayout.lead(of: "").isEmpty, "a new line")
    expect(ContinuationLayout.placement(for: geometry(), metrics: metrics, inline: false)?.form == .pill, "did not fit the line")
    let wide = ContinuationLayout.placement(for: geometry(readable: false),
                                            metrics: ContinuationMetrics(textWidth: 900, lineHeight: 18))!
    expect(wide.frame.width == 640, "card width is capped \(wide.frame)")
    let cardNoField = ContinuationLayout.placement(for: geometry(quality: .approximate, field: nil), metrics: metrics)!
    expect(cardNoField.form == .card && cardNoField.frame.maxY <= 495, "card under the caret when no field")
    let fieldOnly = ContinuationLayout.placement(for: geometry(caret: nil, quality: .unavailable), metrics: metrics)!
    expect(fieldOnly.form == .card && fieldOnly.frame.maxY == 394, "card from the field alone")
    expect(ContinuationLayout.placement(for: geometry(caret: nil, quality: .unavailable, field: nil), metrics: metrics) == nil,
           "no geometry: show nothing")
    let fieldAtBottom = ContinuationLayout.placement(
        for: geometry(quality: .approximate, field: CGRect(x: 50, y: 0, width: 600, height: 60)), metrics: metrics)!
    expect(fieldAtBottom.frame.minY >= 0 && fieldAtBottom.frame.minY >= 60, "card above the field when no room below \(fieldAtBottom.frame)")

    // A caret scrolled out of its field, or off the screen, shows nothing.
    expect(ContinuationLayout.placement(for: geometry(caret: CGRect(x: 100, y: 700, width: 2, height: 18)), metrics: metrics) == nil,
           "caret above the field: scrolled away")
    expect(ContinuationLayout.placement(for: geometry(caret: CGRect(x: 100, y: 380, width: 2, height: 18)), metrics: metrics) == nil,
           "caret below the field: scrolled away")
    expect(ContinuationLayout.placement(for: geometry(caret: CGRect(x: 2000, y: 500, width: 2, height: 18), field: nil), metrics: metrics) == nil,
           "caret outside the screen")
    // TextEdit's field frame starts at the caret's line: a caret touching the frame from outside is still its own line.
    let touching = geometry(caret: CGRect(x: 100, y: 600, width: 0, height: 13), field: CGRect(x: 50, y: 200, width: 600, height: 400))
    expect(ContinuationLayout.placement(for: touching, metrics: metrics) != nil, "caret on the line at the field's edge")
    let belowEdge = geometry(caret: CGRect(x: 100, y: 190, width: 0, height: 13), field: CGRect(x: 50, y: 200, width: 600, height: 400))
    expect(ContinuationLayout.placement(for: belowEdge, metrics: metrics) == nil, "caret just below the field is not its line")
    let aLineAway = geometry(caret: CGRect(x: 100, y: 640, width: 0, height: 13), field: CGRect(x: 50, y: 200, width: 600, height: 400))
    expect(ContinuationLayout.placement(for: aLineAway, metrics: metrics) == nil, "caret well outside the field")
    expect(ContinuationLayout.placement(for: geometry(), metrics: ContinuationMetrics(textWidth: 0, lineHeight: 18)) == nil,
           "empty text shows nothing")

    // Screen choice: the one holding most of the caret/field.
    let left = CGRect(x: 0, y: 0, width: 1440, height: 900), right = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
    expect(ContinuationLayout.screen(containing: CGRect(x: 1430, y: 100, width: 2, height: 18), among: [left, right]) == left, "caret on the left screen")
    expect(ContinuationLayout.screen(containing: CGRect(x: 1500, y: 100, width: 2, height: 18), among: [left, right]) == right, "caret on the right screen")
    expect(ContinuationLayout.screen(containing: CGRect(x: 5000, y: 100, width: 2, height: 18), among: [left, right]) == nil, "caret nowhere")

    // Property: every placed frame is non-empty and lies inside the screen, whatever the inputs.
    var seed: UInt64 = 20261218
    func random(_ range: ClosedRange<CGFloat>) -> CGFloat {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return range.lowerBound + CGFloat(seed >> 33) / CGFloat(1 << 31) * (range.upperBound - range.lowerBound)
    }
    var placed = 0
    for _ in 0..<4000 {
        let field = CGRect(x: random(-50...1400), y: random(-50...850), width: random(30...900), height: random(14...600))
        let caret = CGRect(x: random(-50...1500), y: random(-50...950), width: 2, height: random(10...30))
        let value = ContinuationGeometry(caret: random(0...1) < 0.1 ? nil : caret,
                                         quality: [CaretGeometry.exact, .approximate, .unavailable][Int(random(0...2.99))],
                                         field: random(0...1) < 0.2 ? nil : field, screen: screen,
                                         textRightOfCaret: random(0...1) < 0.5, fieldReadable: random(0...1) < 0.8)
        guard let result = ContinuationLayout.placement(for: value,
                                                        metrics: ContinuationMetrics(textWidth: random(1...700), lineHeight: random(10...30))) else { continue }
        placed += 1
        expect(!result.frame.isEmpty && screen.insetBy(dx: -0.001, dy: -0.001).contains(result.frame),
               "frame outside the screen: \(result) for \(value)")
    }
    expect(placed > 1500, "the sweep placed only \(placed) frames")

    // Flicker gate.
    let base = ContinuationPresentation(text: "ть вам", placement: inline!)
    var gate = PresentationGate()
    expect(gate.propose(nil, now: 0) == .keep, "nothing shown, nothing proposed")
    expect(gate.propose(base, now: 0) == .show(base), "first proposal shows")
    expect(gate.propose(base, now: 0.1) == .keep, "same again: keep")
    func moved(_ dx: CGFloat, _ dy: CGFloat = 0, text: String = "ть вам", form: ContinuationForm = .inline) -> ContinuationPresentation {
        ContinuationPresentation(text: text, placement: ContinuationPlacement(form: form, frame: base.placement.frame.offsetBy(dx: dx, dy: dy)))
    }
    expect(gate.propose(moved(5.9), now: 0.2) == .keep, "caret jitter below 6 pt is not redrawn")
    expect(gate.propose(moved(0, -5.9), now: 0.2) == .keep, "vertical jitter below 6 pt is not redrawn")
    expect(gate.propose(moved(8), now: 0.3) == .update(moved(8)), "a real move is redrawn in place, never hide then show")
    expect(gate.propose(moved(8, text: "ть"), now: 0.4) == .update(moved(8, text: "ть")), "shorter text updates at once")
    expect(gate.propose(moved(8, text: "ть", form: .pill), now: 0.5) == .keep, "a form switch must persist first")
    expect(gate.propose(moved(8, text: "ть", form: .pill), now: 0.55) == .keep, "still inside the dwell time")
    expect(gate.propose(moved(8, text: "ть", form: .inline), now: 0.58) == .keep, "form returns: candidate dropped")
    expect(gate.propose(moved(8, text: "ть", form: .pill), now: 0.6) == .keep, "candidate restarts")
    expect(gate.propose(moved(8, text: "ть", form: .pill), now: 0.73) == .update(moved(8, text: "ть", form: .pill)), "form switches after the dwell time")
    expect(gate.propose(moved(8, text: "т", form: .card), now: 0.74) == .update(moved(8, text: "т", form: .card)),
           "a changed text is not held back by the form dwell")
    expect(gate.propose(nil, now: 0.8) == .hide, "a definite no hides")
    expect(gate.propose(nil, now: 0.9) == .keep, "already hidden")
    expect(gate.propose(base, now: 1.0) == .show(base), "shows again")

    // Unreadable moments keep the shown text for a grace period only.
    gate = PresentationGate()
    _ = gate.propose(base, now: 0)
    expect(gate.unavailable(now: 0.1) == .keep, "a missed read keeps the text")
    expect(gate.unavailable(now: 0.3) == .keep, "still inside the grace period")
    expect(gate.unavailable(now: 0.4) == .hide, "after the grace period it hides")
    _ = gate.propose(base, now: 1)
    expect(gate.unavailable(now: 1.1) == .keep, "grace starts at the first miss")
    expect(gate.propose(base, now: 1.2) == .keep, "a good read resets the grace period")
    expect(gate.unavailable(now: 1.5) == .keep, "new grace period")
    expect(gate.unavailable(now: 1.8) == .hide, "…and ends 0.25 s after the first miss of the series")
    expect(gate.unavailable(now: 1.9) == .keep, "nothing shown")

    // After an accepted word the caret read lags; stale frames are ignored for 0.3 s, text changes are not.
    gate = PresentationGate()
    _ = gate.propose(base, now: 0)
    gate.noteAcceptance(now: 1)
    expect(gate.propose(moved(-40), now: 1.1) == .keep, "stale caret after acceptance is ignored")
    expect(gate.propose(moved(40, text: "вам"), now: 1.2) == .update(moved(40, text: "вам")), "the shortened text is applied")
    expect(gate.propose(moved(60, text: "вам"), now: 1.25) == .keep, "frame-only change is still frozen")
    expect(gate.propose(moved(60, text: "вам"), now: 1.31) == .update(moved(60, text: "вам")), "the freeze ends after 0.3 s")
    expect(gate.hide() == .hide && gate.hide() == .keep, "explicit hide is idempotent")

    // Hide signals.
    expect(HideSignals().reason == nil, "no signal, no hide")
    expect(HideSignals(scrollWheel: true).reason == .scrolled, "scroll wheel")
    expect(HideSignals(screenshotShortcut: true).reason == .screenCapture, "screenshot shortcut")
    expect(HideSignals(captureUIVisible: true).reason == .screenCapture, "capture UI")
    expect(HideSignals(fieldScrolled: true).reason == .scrolled, "field scrolled")
    for (code, flags, shot): (Int, ContinuationModifiers, Bool) in [
        (20, [.command, .shift], true), (21, [.command, .shift], true), (23, [.command, .shift], true), (22, [.command, .shift], true),
        (20, [.command], false), (20, [.shift], false), (20, [.command, .shift, .option], false), (18, [.command, .shift], false),
        (21, [.command, .shift, .control], true), (0, [.command, .shift], false)
    ] {
        expect(HideSignals.isScreenshotShortcut(keyCode: code, flags: flags) == shot, "shortcut \(code) \(flags)")
    }
    let caret = CGRect(x: 100, y: 500, width: 2, height: 18)
    expect(!HideSignals.caretScrolled(previous: caret, now: caret.offsetBy(dx: 5, dy: 5), selectionUnchanged: true), "small drift is not a scroll")
    expect(HideSignals.caretScrolled(previous: caret, now: caret.offsetBy(dx: 0, dy: -20), selectionUnchanged: true), "caret moved with the same offset: scroll")
    expect(!HideSignals.caretScrolled(previous: caret, now: caret.offsetBy(dx: 0, dy: -20), selectionUnchanged: false), "offset changed: not a scroll")
    print("T8.1 Показ: форма, раскладка окон, без мерцания, сигналы скрытия: \(count) проверок")
}
