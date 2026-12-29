// Display geometry for continuations (T8.1). Pure values: no AppKit, no AX, no window.
// Coordinates are AppKit screen coordinates (origin bottom-left, y up). The caller converts AX rectangles
// (origin top-left) before it calls in. Thresholds marked "unmeasured" come from the session 16 analysis
// of other projects' comments and have not been measured for TypeTune.
// Capsule metrics (padding 10 x 4, gap 5 under the caret) follow KeyType CompletionUI, 21df2cc1, Copyright (c) 2026
// Xi Nai Lai, MIT, see ThirdPartyNotices/KeyType-LICENSE.txt.
import CoreGraphics
import Foundation

enum ContinuationForm: String, Equatable {
    /// Grey text on the caret line, to the right of the caret.
    case inline
    /// A small capsule under the caret; used when text follows the caret, so inline text would cover it.
    case pill
    /// A card under the field; used when the caret rectangle is not trustworthy or the field cannot be read.
    case card
}

enum CaretGeometry: Equatable { case exact, approximate, unavailable }

struct ContinuationMetrics: Equatable {
    var textWidth: CGFloat
    var lineHeight: CGFloat
}

struct ContinuationGeometry {
    var caret: CGRect?
    var quality: CaretGeometry
    var field: CGRect?
    /// Visible frame of the screen that holds the caret (see `ContinuationLayout.screen`).
    var screen: CGRect
    var textRightOfCaret: Bool
    var fieldReadable: Bool
    /// A terminal's whole window: the card stands in its middle, above the line one types in, not at the right edge, far from what one looks at.
    var centred = false
    /// The line one types in where the text cannot be read, as macOS last told it (`SystemCaret`).
    var line: CGRect?
}

struct ContinuationPlacement: Equatable {
    var form: ContinuationForm
    var frame: CGRect
    /// Where an inline text begins in its frame: less than a point.
    var start: CGFloat = 0
}

struct ContinuationPresentation: Equatable {
    var text: String
    var placement: ContinuationPlacement
    /// What stands before the caret, shown in a card, which is not at the caret: without it one cannot tell what the suggestion goes on with.
    var lead = ""
}

enum ContinuationLayout {
    /// Room over and under the line for what sticks out of its box.
    static let inlineMargin: CGFloat = 3
    /// The key after the text, with the gap before it.
    static let inlineKey: CGFloat = 24
    /// Text fields keep their text this far from the edge.
    static let inlineInset: CGFloat = 5
    static let pillPadding = CGSize(width: 10, height: 4)
    static let pillGap: CGFloat = 5
    static let cardPadding = CGSize(width: 12, height: 8)
    static let cardGap: CGFloat = 6
    static let cardMaxWidth: CGFloat = 640
    /// An unreadable element taller than this is a window, not a line of input.
    static let cardWholeWindow: CGFloat = 200
    static let cardInset = CGSize(width: 24, height: 72)
    /// A terminal: over the input of an agent with its status lines, not on it.
    static let cardAboveInput: CGFloat = 150
    static let leadLimit = 24
    static let caretSlack: CGFloat = 2

    static func form(for geometry: ContinuationGeometry) -> ContinuationForm {
        guard geometry.fieldReadable, geometry.quality == .exact, geometry.caret != nil else { return .card }
        return geometry.textRightOfCaret ? .pill : .inline
    }

    /// nil: show nothing (no anchor, the caret is outside its field or the screen, or the text is empty).
    /// - inline: false: it did not fit the line.
    static func placement(for geometry: ContinuationGeometry, metrics: ContinuationMetrics, inline fits: Bool = true) -> ContinuationPlacement? {
        guard metrics.textWidth > 0, metrics.lineHeight > 0, !geometry.screen.isEmpty else { return nil }
        let form = form(for: geometry)
        if form == .card { return card(geometry, metrics).map { ContinuationPlacement(form: .card, frame: $0) } }
        guard let caret = geometry.caret, caretIsVisible(caret, field: geometry.field, screen: geometry.screen) else { return nil }
        if form == .inline, fits, let frame = inline(caret, geometry, metrics) {
            return ContinuationPlacement(form: .inline, frame: frame, start: caret.maxX - frame.minX)
        }
        return ContinuationPlacement(form: .pill, frame: pill(caret, geometry, metrics))
    }

    /// TextEdit (TextKit) gives the place of an empty range one line above the true one, on every line, and the place of a letter right (measured 2026-12-28; Cotabby
    /// notes the same). On the first line the suggestion stood in the window's title. `point` and `letter`: an empty range and the letter at one and the same place.
    static func caret(_ caret: CGRect, point: CGRect, letter: CGRect) -> CGRect {
        let shift = letter.minY - point.minY
        // Down by that very line: a larger letter beside a right caret is no such shift.
        guard abs(letter.minX - point.minX) <= 2, point.height > 0, abs(shift - point.height) <= 2 else { return caret }
        return caret.offsetBy(dx: 0, dy: shift)
    }

    /// The line of the caret at which macOS put its language mark (both with the origin at the top): a window of 64×64, or of 84×77 while the mark is seen, centred on the
    /// caret and starting 10 pt above the end of its line (TextEdit and Chrome, 2026-12-28).
    static func caretLine(ofMark frame: CGRect) -> CGRect {
        CGRect(x: frame.minX + 32, y: frame.maxY - 64 - 14, width: 1, height: 24)
    }

    /// The last words of the line before the caret, whole ones.
    static func lead(of left: String) -> String {
        let line = left.split(separator: "\n", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        guard line.count > leadLimit else { return line }
        let tail = line.suffix(leadLimit)
        return "…" + (tail.firstIndex(where: \.isWhitespace).map { String(tail[tail.index(after: $0)...]) } ?? String(tail))
    }

    /// The screen that holds most of the rectangle; nil when it is on none.
    static func screen(containing rect: CGRect, among screens: [CGRect]) -> CGRect? {
        let probe = rect.insetBy(dx: -4, dy: -4)
        var best: (screen: CGRect, area: CGFloat)?
        for screen in screens {
            let overlap = screen.intersection(probe)
            let area = overlap.isNull ? 0 : overlap.width * overlap.height
            if area > 0, area > (best?.area ?? 0) { best = (screen, area) }
        }
        return best?.screen
    }

    // A caret outside its field was scrolled away; one outside the screen cannot be shown.
    private static func caretIsVisible(_ caret: CGRect, field: CGRect?, screen: CGRect) -> Bool {
        let centre = CGPoint(x: caret.midX, y: caret.midY)
        guard screen.contains(centre) else { return false }
        guard let field, !field.isEmpty else { return true }
        // At the top edge a line of leeway: some fields place their caret a line too high. One scrolled away is farther than that.
        var area = field.insetBy(dx: -caretSlack, dy: -caretSlack)
        area.size.height += max(0, caret.height - caretSlack)   // AppKit coordinates: the top edge is maxY
        return area.contains(centre)
    }

    /// The line itself: the text begins at the caret (`ContinuationPlacement.start` keeps what is less than a point), the key after it if there is room.
    private static func inline(_ caret: CGRect, _ geometry: ContinuationGeometry, _ metrics: ContinuationMetrics) -> CGRect? {
        let room = room(caret, geometry), start = caret.maxX.rounded(.down)
        guard metrics.textWidth <= room else { return nil }
        let width = caret.maxX - start + metrics.textWidth + (metrics.textWidth + inlineKey <= room ? inlineKey : 0)
        let frame = CGRect(x: start, y: caret.minY - inlineMargin, width: width.rounded(.up), height: caret.height + inlineMargin * 2)
        return geometry.screen.contains(frame) ? frame : nil
    }

    private static func room(_ caret: CGRect, _ geometry: ContinuationGeometry) -> CGFloat {
        min(geometry.field.map { $0.isEmpty ? .infinity : $0.maxX - inlineInset } ?? .infinity, geometry.screen.maxX) - caret.maxX
    }

    /// As many whole words as the line has room for; nil: not even the first. What is taken is what was seen, so that the rest is not offered.
    static func fitting(_ text: String, in geometry: ContinuationGeometry, width: (String) -> CGFloat) -> String? {
        guard let caret = geometry.caret else { return nil }
        let room = room(caret, geometry)
        var kept = "", rest = text
        while !rest.isEmpty {
            let word = ContinuationKeyMachine.firstWord(of: rest)
            guard width(kept + word) <= room else { break }
            kept += word
            rest = String(rest.dropFirst(word.count))
        }
        return kept.isEmpty ? nil : kept
    }

    /// From the top of the caret's box to the line the letters stand on.
    /// - textKit: the line's height and its baseline by the system's own rule (`NSLayoutManager`); nil: a web page, whose engine rounds both parts of the font and puts
    ///   them in the middle of a taller line. Blink and WebKit raise Times, Helvetica and Courier by 15 % to match their Windows counterparts.
    static func baseline(box: CGFloat, ascent: CGFloat, descent: CGFloat, textKit: (line: CGFloat, baseline: CGFloat)?, raised: Bool = false) -> CGFloat {
        if let textKit { return abs(box - textKit.line) <= 1 ? textKit.baseline : max(textKit.baseline, box - (textKit.line - textKit.baseline)) }
        var up = ascent.rounded()
        let down = descent.rounded()
        if raised { up += ((up + down) * 0.15).rounded() }
        // A box one point less than both parts: the engine rounded the upper one down (the system font at 15 px).
        if box == up + down - 1 { up -= 1 }
        return max(0, (box - up - down) / 2).rounded(.down) + up
    }

    /// Its words begin under the caret; wider than a narrow field, it goes past its end, not past the screen's.
    private static func pill(_ caret: CGRect, _ geometry: ContinuationGeometry, _ metrics: ContinuationMetrics) -> CGRect {
        let screen = geometry.screen
        let width = min(metrics.textWidth + pillPadding.width * 2, screen.width)
        let height = metrics.lineHeight + pillPadding.height * 2
        let x = min(max(caret.midX - pillPadding.width, screen.minX), screen.maxX - width)
        var y = caret.minY - pillGap - height
        if y < screen.minY { y = caret.maxY + pillGap }
        y = min(max(y, screen.minY), screen.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private static func card(_ geometry: ContinuationGeometry, _ metrics: ContinuationMetrics) -> CGRect? {
        let screen = geometry.screen
        let width = min(metrics.textWidth + cardPadding.width * 2, cardMaxWidth, screen.width)
        let height = metrics.lineHeight + cardPadding.height * 2
        var anchorX: CGFloat, below: CGFloat, above: CGFloat
        if let field = geometry.field, !geometry.fieldReadable, field.height > cardWholeWindow, field.intersects(screen) {
            // Not a field but the window (Herdr, Telegram) or a whole terminal: under it there is nothing to see.
            let area = field.intersection(screen)
            if let line = geometry.line, area.contains(CGPoint(x: line.midX, y: line.midY)) {
                // Under the line, as a list of completions stands: over it is the text already typed.
                let below = line.minY - cardGap - height
                return CGRect(x: min(max(line.minX, area.minX), area.maxX - width), y: below >= screen.minY ? below : line.maxY + cardGap, width: width, height: height)
            }
            let x = geometry.centred ? area.midX - width / 2 : area.maxX - width - cardInset.width
            return CGRect(x: min(max(x, area.minX), screen.maxX - width),
                          y: min(area.minY + (geometry.centred ? cardAboveInput : cardInset.height), screen.maxY - height), width: width, height: height)
        }
        if let field = geometry.field, !field.isEmpty, field.intersects(screen) {
            (anchorX, below, above) = (field.minX, field.minY - cardGap - height, field.maxY + cardGap)
        } else if let caret = geometry.caret, screen.contains(CGPoint(x: caret.midX, y: caret.midY)) {
            (anchorX, below, above) = (caret.minX, caret.minY - cardGap - height, caret.maxY + cardGap)
        } else {
            return nil
        }
        let y = below >= screen.minY ? below : above
        return CGRect(x: min(max(anchorX, screen.minX), screen.maxX - width),
                      y: min(max(y, screen.minY), screen.maxY - height), width: width, height: height)
    }
}

/// No flicker: updates are made in place, small caret jitter is not redrawn, a change of form must persist,
/// and a missed read does not hide at once. All times are seconds on one monotonic clock.
struct PresentationGate {
    enum Action: Equatable { case keep, show(ContinuationPresentation), update(ContinuationPresentation), hide }

    /// Unmeasured: from Cotabby's comments (6 pt, 300 ms), see docs/upstream-ideas-session16.md item 11.
    var moveTolerance: CGFloat = 6
    var formDwell = 0.12
    var freezeAfterAcceptance = 0.3
    var missGrace = 0.25
    private(set) var shown: ContinuationPresentation?
    private var candidate: (form: ContinuationForm, since: Double)?
    private var frozenUntil = -Double.infinity
    private var missSince: Double?

    /// `next == nil` is a definite "show nothing".
    mutating func propose(_ next: ContinuationPresentation?, now: Double) -> Action {
        missSince = nil
        guard let next else { return hide() }
        guard let current = shown else {
            shown = next
            candidate = nil
            return .show(next)
        }
        if next.placement.form != current.placement.form {
            if next.text != current.text {
                shown = next
                candidate = nil
                return .update(next)
            }
            if candidate?.form != next.placement.form { candidate = (next.placement.form, now) }
            guard now - candidate!.since >= formDwell else { return .keep }
            shown = next
            candidate = nil
            return .update(next)
        }
        candidate = nil
        if next.text == current.text {
            guard now >= frozenUntil, !close(current.placement.frame, next.placement.frame) else { return .keep }
        }
        shown = next
        return .update(next)
    }

    /// The caret or the field could not be read this time.
    mutating func unavailable(now: Double) -> Action {
        guard shown != nil else { return .keep }
        if missSince == nil { missSince = now }
        return now - missSince! >= missGrace ? hide() : .keep
    }

    /// After an accepted word the caret read lags: frames from reads are ignored for a moment, texts are not.
    mutating func noteAcceptance(now: Double) { frozenUntil = now + freezeAfterAcceptance }

    mutating func hide() -> Action {
        candidate = nil
        missSince = nil
        guard shown != nil else { return .keep }
        shown = nil
        return .hide
    }

    private func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= moveTolerance && abs(a.minY - b.minY) <= moveTolerance
            && abs(a.width - b.width) <= moveTolerance && abs(a.height - b.height) <= moveTolerance
    }
}

/// Reasons to hide at once, not after a grace period. Detection is the caller's: a scroll-wheel observer that
/// lives only while a suggestion is shown (not the key tap), the caret read, the key event, the running apps.
struct HideSignals: Equatable {
    enum Reason: Equatable { case scrolled, screenCapture }
    var scrollWheel = false
    var fieldScrolled = false
    var screenshotShortcut = false
    /// The system screenshot or recording UI is on screen (for example the `com.apple.screencaptureui` process).
    var captureUIVisible = false

    var reason: Reason? {
        if screenshotShortcut || captureUIVisible { return .screenCapture }
        if scrollWheel || fieldScrolled { return .scrolled }
        return nil
    }

    /// ⇧⌘3, ⇧⌘4, ⇧⌘5, ⇧⌘6 (ANSI key codes 20, 21, 23, 22), with or without ⌃; no other modifier.
    static func isScreenshotShortcut(keyCode: Int, flags: ContinuationModifiers) -> Bool {
        guard [20, 21, 22, 23].contains(keyCode) else { return false }
        return flags.subtracting(.control) == [.command, .shift]
    }

    /// The caret moved on screen while its text offset did not: the field scrolled.
    static func caretScrolled(previous: CGRect, now: CGRect, selectionUnchanged: Bool, tolerance: CGFloat = 6) -> Bool {
        selectionUnchanged && (abs(previous.minX - now.minX) > tolerance || abs(previous.minY - now.minY) > tolerance)
    }
}
