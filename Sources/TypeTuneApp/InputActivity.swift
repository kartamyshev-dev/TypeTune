import CoreGraphics

/// A short-lived veto only. No event tap, key codes, text or history.
struct InputActivity: Equatable {
    let keys = count(.keyDown)
    private let left = count(.leftMouseDown)
    private let right = count(.rightMouseDown)
    private let other = count(.otherMouseDown)
    private let modifiers = count(.flagsChanged)

    private static func count(_ type: CGEventType) -> UInt32 {
        CGEventSource.counterForEventType(.combinedSessionState, eventType: type)
    }

    var unchanged: Bool {
        self == Self() && CGEventSource.flagsState(.combinedSessionState)
            .intersection([.maskCommand, .maskControl, .maskAlternate, .maskSecondaryFn]).isEmpty
    }
}
