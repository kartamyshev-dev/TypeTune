/// A model that failed (a file that does not load, Metal in error) is left alone for a while, and what does without it takes the work: the word rules for the phrase
/// model, the phrase model for the comma model. Then it is asked again.
public struct ModelHealth: Sendable {
    public static let rest: Duration = .seconds(30)
    private var until: ContinuousClock.Instant?

    public init() {}

    public func isDown(at now: ContinuousClock.Instant = .now) -> Bool { until.map { now < $0 } ?? false }
    public mutating func failed(at now: ContinuousClock.Instant = .now) { until = now + Self.rest }
    public mutating func answered() { until = nil }
}
