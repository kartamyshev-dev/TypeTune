import AppKit
import SwiftUI

/// The panel's material: a solid body, wells cut into it and one amber light. Graphite at night, aluminium by day.
enum Look {
    static let body = [color(0xF8F8FA, night: 0x38393D), color(0xEEEFF1, night: 0x2A2B2E), color(0xE4E5E8, night: 0x222326)]
    static let rim = color(0xFFFFFF, night: 0xFFFFFF, alpha: 0.95, nightAlpha: 0.2)
    static let well = [color(0xD9DADE, night: 0x151618), color(0xE0E1E4, night: 0x1A1B1D)]
    static let wellShade = color(0x000000, night: 0x000000, alpha: 0.22, nightAlpha: 0.65)
    static let glint = color(0xFFFFFF, night: 0xFFFFFF, alpha: 0.9, nightAlpha: 0.075)
    static let line = color(0x000000, night: 0xFFFFFF, alpha: 0.08, nightAlpha: 0.055)

    static let title = color(0x000000, night: 0xFFFFFF)
    static let ink = color(0x1D1D1F, night: 0xE9EAEC)
    static let soft = color(0x54575D, night: 0x9A9CA1)

    static let chip = [color(0xFFFFFF, night: 0x54565B), color(0xF1F1F3, night: 0x44464A)]
    static let lampOn = [color(0xC46417, night: 0xB8641F), color(0xDE8230, night: 0xD47C30)]
    static let lampOff = [color(0xA9ABB1, night: 0x303135), color(0xBCBEC3, night: 0x3F4045)]
    static let warning = color(0xA84E08, night: 0xF0A060)

    static let small = Font.system(size: 11.5)

    static func down(_ colors: [Color]) -> LinearGradient { LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom) }

    private static func color(_ day: Int, night: Int, alpha: Double = 1, nightAlpha: Double = 1) -> Color {
        func make(_ hex: Int, _ alpha: Double) -> NSColor {
            NSColor(srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: alpha)
        }
        let (light, dark) = (make(day, alpha), make(night, nightAlpha))
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
    }
}

extension View {
    /// A recess of the body with rows in it.
    func well() -> some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        return frame(maxWidth: .infinity, alignment: .leading).background {
            shape.fill(Look.glint).offset(y: 1)
            shape.fill(Look.down(Look.well).shadow(.inner(color: Look.wellShade, radius: 1.5, y: 1)))
        }
    }

    /// The line between this row and the one above it.
    func divided(_ shown: Bool = true) -> some View { overlay(alignment: .top) { if shown { Look.line.frame(height: 1) } } }

    func row(_ height: CGFloat = 36) -> some View { padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: height, alignment: .leading) }
}

/// A switch with an amber lamp; the whole row is its target.
struct LampSwitch: ToggleStyle {
    var height: CGFloat = 36

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 12) {
                configuration.label.lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Capsule()
                    .fill(Look.down(configuration.isOn ? Look.lampOn : Look.lampOff).shadow(.inner(color: .black.opacity(0.4), radius: 1.2, y: 1)))
                    .frame(width: 36, height: 20)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(Look.down([.white, Color(white: 0.8)])).shadow(color: .black.opacity(0.45), radius: 1.2, y: 1)
                            .frame(width: 16, height: 16).padding(2)
                    }
            }
            .frame(minHeight: height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.12), value: configuration.isOn)
    }
}

/// A small raised button in a well; `flat`: only its words until the pointer is over it.
struct ChipStyle: ButtonStyle {
    var flat = false
    /// Written out: the Command Line Tools have no plugin for the `@State` macro.
    private let over = State(initialValue: false)
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        configuration.label
            .font(.system(size: 12))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 9)
            .frame(minHeight: 24)
            .background { if !flat || over.wrappedValue { shape.fill(Look.down(Look.chip)).shadow(color: .black.opacity(0.3), radius: 1, y: 0.5) } }
            .contentShape(shape)
            .onHover { over.wrappedValue = $0 }
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.6 : 1)
    }
}

/// Words that open a page or act.
struct WordsStyle: ButtonStyle {
    var color = Look.ink
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(color).frame(minHeight: 32).contentShape(Rectangle()).opacity(configuration.isPressed ? 0.6 : 1)
    }
}
