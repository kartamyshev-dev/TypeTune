// Window for continuations (T8.1).
// Adapted from KeyType Packages/CompletionUI (GhostTextOverlayWindow.makeWindow, GhostTextView,
// CapsuleCompletionView), 21df2cc1. Copyright (c) 2026 Xi Nai Lai. MIT, see ThirdPartyNotices/KeyType-LICENSE.txt.
import AppKit
import SwiftUI

struct ContinuationTextStyle {
    var font: NSFont
    /// The field's own text colour when known; the grey of the suggestion is derived from it.
    var color: NSColor?
    /// Drawn by a browser's engine, not by TextKit.
    var web = false
}

/// A panel that never takes focus: the field keeps the keyboard.
final class ContinuationPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override var acceptsFirstResponder: Bool { false }
}

@MainActor
final class ContinuationWindow {
    private lazy var panel = makePanel()
    private let hosting = NSHostingView(rootView: AnyView(EmptyView()))
    private var shownText: String?
    private var shownForm: ContinuationForm?
    private static var measured: (key: String, size: (lead: String, metrics: ContinuationMetrics))?
    var isVisible: Bool { panel.isVisible }
    var frame: CGRect { panel.frame }

    /// Width and line height of `text` in `font`; the layout works from these.
    static func metrics(text: String, font: NSFont) -> ContinuationMetrics {
        let width = (text as NSString).size(withAttributes: [.font: font]).width
        return ContinuationMetrics(textWidth: ceil(width), lineHeight: ceil(font.ascender - font.descender))
    }

    /// The width of a card or a pill without its padding, and the words before the caret that fit in it.
    /// Kept for the same words: every look of the poll asks while the suggestion stands.
    static func hud(text: String, lead: String) -> (lead: String, metrics: ContinuationMetrics) {
        let key = lead + "\n" + text
        if let measured, measured.key == key { return measured.size }
        func size(_ lead: String) -> CGSize { NSHostingView(rootView: ContinuationHUD(lead: lead, text: text)).fittingSize }
        var lead = lead, fit = size(lead)
        if !lead.isEmpty, fit.width > ContinuationLayout.cardMaxWidth - ContinuationLayout.cardPadding.width * 2 { (lead, fit) = ("", size("")) }
        let result = (lead, ContinuationMetrics(textWidth: ceil(fit.width), lineHeight: ceil(fit.height)))
        measured = (key, result)
        return result
    }

    /// Shows or updates in place. Never hides first: the same panel is moved and, only if the text or
    /// the form changed, redrawn.
    func show(_ presentation: ContinuationPresentation, style: ContinuationTextStyle) {
        let form = presentation.placement.form
        // The place within a point is a part of the drawing too.
        let shown = [presentation.lead, presentation.text, "\(presentation.placement.start)"].joined(separator: "\n")
        if shownText != shown || shownForm != form {
            switch form {
            case .inline:
                hosting.rootView = AnyView(GhostText(text: presentation.text, style: style, start: presentation.placement.start)
                    .accessibilityRepresentation { Text(presentation.text) })
            case .pill, .card:
                hosting.rootView = AnyView(ContinuationHUD(lead: presentation.lead, text: presentation.text)
                    .padding(.horizontal, form == .card ? ContinuationLayout.cardPadding.width : ContinuationLayout.pillPadding.width)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).modifier(ContinuationBody()))
            }
            shownText = shown
            shownForm = form
        }
        panel.hasShadow = form != .inline
        if panel.frame != presentation.placement.frame { panel.setFrame(presentation.placement.frame, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func hide() {
        panel.orderOut(nil)
        shownText = nil
        shownForm = nil
    }

    private func makePanel() -> NSPanel {
        let panel = ContinuationPanel(contentRect: CGRect(x: 0, y: 0, width: 1, height: 1),
                                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.backgroundColor = .clear
        panel.contentView = hosting
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        // A click is the app's; the key tap hides the suggestion at it.
        panel.ignoresMouseEvents = true
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.isReleasedWhenClosed = false
        panel.isExcludedFromWindowsMenu = true
        panel.animationBehavior = .none
        panel.isRestorable = false
        // Screenshots and screen sharing do not carry the suggestion (T8.1: hide on screen capture).
        panel.sharingType = .none
        return panel
    }
}

/// The word that a tap of the right ⌘ takes, and what comes after it.
private func parts(_ text: String) -> (next: String, rest: String) {
    let next = ContinuationKeyMachine.firstWord(of: text)
    return (next, String(text.dropFirst(next.count)))
}

/// At the caret: the field's own font on the field's own line, dimmed, and the key that takes the next word. Drawn at a baseline we compute: a SwiftUI text would stand by
/// rules of its own, a point off the letters beside it.
private final class GhostLine: NSView {
    var text = "", style = ContinuationTextStyle(font: .systemFont(ofSize: 13), color: nil), start: CGFloat = 0

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let grey = Self.grey(for: style.color, dark: effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        let box = bounds.height - ContinuationLayout.inlineMargin * 2, font = style.font
        let manager = NSLayoutManager(), family = font.familyName ?? ""
        let down = ContinuationLayout.baseline(box: box, ascent: font.ascender, descent: -font.descender,
                                               textKit: style.web ? nil : (manager.defaultLineHeight(for: font), manager.defaultBaselineOffset(for: font)),
                                               raised: ["Times", "Helvetica", "Courier"].contains(family))
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: grey.text]))
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: start, y: bounds.height - ContinuationLayout.inlineMargin - down)
        CTLineDraw(line, context)
        let end = start + ContinuationWindow.metrics(text: text, font: font).textWidth
        guard bounds.width >= end + ContinuationLayout.inlineKey - 1 else { return }
        let height = min(15, bounds.height - 2)
        let key = NSBezierPath(roundedRect: NSRect(x: end + 6.5, y: (bounds.height - height) / 2 + 0.5, width: 16, height: height - 1), xRadius: 3.5, yRadius: 3.5)
        grey.key.setFill()
        key.fill()
        grey.edge.setStroke()
        key.stroke()
        let sign = NSAttributedString(string: "⌘", attributes: [.font: NSFont.systemFont(ofSize: 9.5, weight: .medium), .foregroundColor: grey.sign]), size = sign.size()
        sign.draw(at: NSPoint(x: key.bounds.midX - size.width / 2, y: key.bounds.midY - size.height / 2))
    }

    /// A colour of the field's own is dimmed. Near-white and near-black tell the ground, and the grey is the one that reads on it; without a colour the system's look does.
    static func grey(for color: NSColor?, dark: Bool) -> (text: NSColor, key: NSColor, edge: NSColor, sign: NSColor) {
        var dark = dark, own: NSColor?
        if let color = color?.usingColorSpace(.sRGB) {
            let luminance = 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
            dark = luminance > 0.5
            if (0.08...0.9).contains(luminance) { own = color.withAlphaComponent(0.62) }
        }
        let tone = NSColor(white: dark ? 0.65 : 0.45, alpha: 1)
        return (own ?? tone, NSColor(white: dark ? 0.2 : 0.95, alpha: 1), NSColor(white: dark ? 0.34 : 0.8, alpha: 1), tone)
    }
}

private struct GhostText: NSViewRepresentable {
    var text: String
    var style: ContinuationTextStyle
    var start: CGFloat

    func makeNSView(context: Context) -> GhostLine { GhostLine() }

    func updateNSView(_ view: GhostLine, context: Context) {
        (view.text, view.style, view.start) = (text, style, start)
        view.needsDisplay = true
    }
}

/// Away from the caret (a card, a pill): what was typed, what is offered, and the keys that take it. Dark over any app, so that it reads as TypeTune's and not
/// as the app's own text.
struct ContinuationHUD: View {
    var lead: String
    var text: String

    var body: some View {
        let (next, rest) = parts(text.replacingOccurrences(of: "\n", with: " "))
        HStack(spacing: 0) {
            (Text(lead).foregroundColor(.white.opacity(0.45))
                + Text(next).foregroundColor(.white).fontWeight(.semibold)
                + Text(rest).foregroundColor(.white.opacity(0.72)))
                .font(.system(size: 14))
            key("⌘", "слово").padding(.leading, 14)
            if !rest.isEmpty { key("⌥", "всё").padding(.leading, 8) }
        }
        .lineLimit(1)
        .accessibilityRepresentation { Text(text) }
    }

    private func key(_ sign: String, _ what: String) -> some View {
        HStack(spacing: 4) {
            Text(sign).font(.system(size: 11, weight: .medium)).foregroundColor(.white.opacity(0.85))
                .frame(width: 18, height: 17)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.white.opacity(0.14)))
            Text(what).font(.system(size: 11)).foregroundColor(.white.opacity(0.55))
        }
        .fixedSize()
    }
}

struct ContinuationBody: ViewModifier {
    func body(content: Content) -> some View {
        content.background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(white: 0.13))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 1)))
    }
}
