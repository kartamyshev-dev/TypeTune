/// Scores layout decisions only. Text replacement and the OS input source are measured separately.
public struct Evaluation {
    public struct Report: Codable {
        public let deadlineMs: Double
        public let units: String
        public let overall: Slice
        public let byGroup: [String: Slice]
        public let byDirection: [String: Slice]
    }

    public struct Slice: Codable {
        public let total: Int
        public let p50Ms, p95Ms: Double?
        public let onTime: Scores
        public let raw: Scores
    }

    public struct Scores: Codable {
        public let matrix: [String: [String: Int]]
        public let correct, wrongDecision, invalid, noResponse, timeout: Int
        public let keep, `switch`, review: Int
        public let expectedKeep, expectedSwitch, expectedReview: Int
        public let recovered, falseSwitches, switchesOnReview: Int
        public let switchRecall: Double?
        public let falseSwitchesPer100k: Double?
        public let switchRateOnReview: Double?

        fileprivate init(matrix: [String: [String: Int]]) {
            self.matrix = matrix
            func received(_ result: String) -> Int {
                matrix.values.reduce(0) { $0 + $1[result, default: 0] }
            }
            func expected(_ decision: String) -> Int {
                matrix[decision, default: [:]].values.reduce(0, +)
            }
            keep = received("keep")
            self.switch = received("switch")
            review = received("review")
            correct = matrix.reduce(0) { $0 + $1.value[$1.key, default: 0] }
            wrongDecision = keep + self.switch + review - correct
            invalid = received("invalid")
            noResponse = received("noResponse")
            timeout = received("timeout")
            expectedKeep = expected("keep")
            expectedSwitch = expected("switch")
            expectedReview = expected("review")
            recovered = matrix["switch"]?["switch"] ?? 0
            falseSwitches = matrix["keep"]?["switch"] ?? 0
            switchesOnReview = matrix["review"]?["switch"] ?? 0
            switchRecall = expectedSwitch > 0 ? Double(recovered) / Double(expectedSwitch) : nil
            falseSwitchesPer100k = expectedKeep > 0 ? 100_000 * Double(falseSwitches) / Double(expectedKeep) : nil
            switchRateOnReview = expectedReview > 0 ? Double(switchesOnReview) / Double(expectedReview) : nil
        }
    }

    private struct Sample {
        let group: String
        let direction: String
        let expected: String
        let outcome: String
        let milliseconds: Double
    }

    private let deadlineMs = 150.0
    private var samples: [Sample] = []

    public init() {}

    public mutating func record(group: String, source: String, expected: String, actual: String?, milliseconds: Double) {
        let outcome = actual.map { ["keep", "switch", "review"].contains($0) ? $0 : "invalid" } ?? "noResponse"
        samples.append(Sample(group: group, direction: source == "en" ? "en->ru" : "ru->en",
                              expected: expected, outcome: outcome, milliseconds: milliseconds))
    }

    public func report() -> Report {
        let units = """
        Задержки в мс по всем попыткам, p50 и p95 по ближайшему рангу. В onTime превышение deadlineMs \
        считается timeout, в raw учитывается фактический ответ. Направление задано исходной раскладкой. \
        Матрица содержит число случаев по эталону и результату, отсутствующие ячейки равны нулю. \
        switchRecall и switchRateOnReview — доли среди эталонных switch и review соответственно. \
        falseSwitchesPer100k — ложные смены на 100 000 эталонных keep. Без примеров доля отсутствует.
        """
        return Report(deadlineMs: deadlineMs, units: units, overall: summarize(samples),
                      byGroup: Dictionary(grouping: samples, by: \.group).mapValues(summarize),
                      byDirection: Dictionary(grouping: samples, by: \.direction).mapValues(summarize))
    }

    private func summarize(_ trials: [Sample]) -> Slice {
        func scores(enforceDeadline: Bool) -> Scores {
            var matrix: [String: [String: Int]] = [:]
            for trial in trials {
                let result = enforceDeadline && trial.milliseconds > deadlineMs ? "timeout" : trial.outcome
                matrix[trial.expected, default: [:]][result, default: 0] += 1
            }
            return Scores(matrix: matrix)
        }
        let times = trials.map(\.milliseconds).sorted()
        func nearestRank(_ percentile: Int) -> Double? {
            guard !times.isEmpty else { return nil }
            // ceil(N × percentile / 100) - 1, using integer arithmetic.
            return times[(times.count * percentile - 1) / 100]
        }
        return Slice(total: trials.count, p50Ms: nearestRank(50), p95Ms: nearestRank(95),
                     onTime: scores(enforceDeadline: true), raw: scores(enforceDeadline: false))
    }
}
