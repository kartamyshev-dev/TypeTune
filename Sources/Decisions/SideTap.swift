/// Decision 63: the right ⌘ or the right ⌥ pressed alone and released, quickly or not (the owner: no tap to aim at), takes a suggestion: ⌘ its next word,
/// ⌥ all of it. Held for longer than `limit` it was for something else: dictation, a link looked at, a shortcut given up. At the release, since a key or a click in between makes it a shortcut: ⌘C and ⌥→ stay as they are. Alone they type nothing and mean nothing to
/// an app, on either layout. Their events are only observed.
public struct SideTap: Sendable {
    public static let limit: Duration = .seconds(2)

    public enum Side: Sendable, Equatable { case command, option }

    private var pressed: (side: Side, offer: String, at: ContinuousClock.Instant)?

    public init() {}

    /// A modifier change: the key and everything held after it. The side pressed alone, when it is released. `offer`: the suggestion on the screen, if any; one that
    /// comes after the press was not seen when the owner decided.
    public mutating func flags(code: UInt16, modifiers: KeyModifiers, offer: String?, at time: ContinuousClock.Instant) -> Side? {
        let held = modifiers.intersection([.shift, .control, .option, .command]), before = pressed
        pressed = nil
        let side: Side
        switch code {
        case 54: side = .command
        case 61: side = .option
        default: return nil
        }
        if held == (side == .command ? .command : .option) {
            // The left key of the pair held too: its press came before.
            if before == nil, let offer { pressed = (side, offer, time) }
            return nil
        }
        guard held.isEmpty, let before, before.side == side, before.offer == offer, time - before.at <= Self.limit else { return nil }
        return side
    }

    /// A key pressed or a click: it was a shortcut.
    public mutating func interrupt() { pressed = nil }
}
