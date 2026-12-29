import Foundation

/// T2.3: the model's verdict at a word boundary, kept so that the field poll does not ask the model the same question
/// again. At a space the key pipeline scores two lines (the word as typed and in the other layout); the poll then
/// built the same two lines again, with the neighbouring words and spelling candidates added. With the key pipeline
/// running, the poll's layout answer is never used (the pipeline decided it), and its `keep` only lets the next word
/// be offered. So when the poll's request has no spelling candidates and starts with the pipeline's two lines (or the
/// same two lines over a shorter or longer stretch of the text before the word), the pipeline's verdict stands in for it. A replacement is never reused: the poll asks again, as before.
public struct BoundaryVerdict: Sendable {
    /// How long a verdict may stand in: the poll runs within a moment of the space.
    public static let lifetime: Duration = .seconds(2)

    private var lines: [String] = []
    private var decision: LayoutDecision?
    private var at: ContinuousClock.Instant?

    public init() {}

    /// The pipeline's own request: its lines and the model's verdict.
    public mutating func record(lines: [String], decision: LayoutDecision, at time: ContinuousClock.Instant) {
        guard decision.selected == nil, lines.count >= 2 else { return forget() }
        self.lines = Array(lines.prefix(2))
        self.decision = decision
        self.at = time
    }

    public mutating func forget() {
        lines = []
        decision = nil
        at = nil
    }

    /// The verdict for a poll request, or nil: the poll asks the model itself.
    /// - spelling: the request carries spelling candidates, which the pipeline did not score.
    public func known(for requested: [String], spelling: Bool, at time: ContinuousClock.Instant) -> LayoutDecision? {
        guard !spelling, let decision, let at, time - at < Self.lifetime, requested.count >= 2,
              Self.sameEnd(requested[0], lines[0]), Self.sameEnd(requested[1], lines[1]) else { return nil }
        return decision
    }

    /// The same word after the same words: the two paths read different amounts of the text before it (the pipeline the
    /// field up to the caret, the poll a window of it), so one line is the other's tail.
    /// The shorter must begin where a word begins in the longer (nothing, or not a letter or digit, before it): `to` is
    /// not the tail of `tto`.
    static func sameEnd(_ a: String, _ b: String) -> Bool {
        let (short, long) = a.count <= b.count ? (a, b) : (b, a)
        guard long.hasSuffix(short) else { return false }
        guard short.count < long.count, let first = short.first, first.isLetter || first.isNumber else { return true }
        guard let before = long.dropLast(short.count).last else { return true }
        return !(before.isLetter || before.isNumber)
    }
}
