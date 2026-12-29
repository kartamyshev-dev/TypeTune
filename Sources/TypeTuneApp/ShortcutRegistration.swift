import Foundation

/// A retry of a registration (the key tap) at most every 5 s.
struct ShortcutRegistration {
    private var retryAfter: ContinuousClock.Instant?

    mutating func shouldAttempt(registered: Bool, now: ContinuousClock.Instant = .now) -> Bool {
        guard !registered, retryAfter.map({ now >= $0 }) ?? true else { return false }
        retryAfter = now.advanced(by: .seconds(5))
        return true
    }
}
