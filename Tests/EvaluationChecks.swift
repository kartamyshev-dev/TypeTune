import BenchMetrics
import Foundation

private struct EvaluationFailure: Error {
    let rule: String
}

public func checkEvaluation() throws -> Int {
    var count = 0
    func check(_ condition: Bool, _ rule: String) throws {
        guard condition else { throw EvaluationFailure(rule: rule) }
        count += 1
    }

    var benchmark = Evaluation()
    benchmark.record(group: "ru", source: "en", expected: "switch", actual: "switch", milliseconds: 150)
    benchmark.record(group: "ru", source: "en", expected: "switch", actual: "switch", milliseconds: 150.01)
    let pair = benchmark.report().overall
    try check(pair.total == 2, "one trial per observation")
    try check(pair.onTime.switchRecall == 0.5, "150 ms inclusive, late switches remain in the denominator")
    try check(pair.raw.switchRecall == 1, "raw recall ignores the deadline")
    try check(pair.onTime.matrix["switch"]?["timeout"] == 1, "late decision is a timeout")

    benchmark.record(group: "mixed", source: "en", expected: "keep", actual: nil, milliseconds: 2)
    benchmark.record(group: "mixed", source: "en", expected: "keep", actual: "other", milliseconds: 3)
    benchmark.record(group: "mixed", source: "ru", expected: "switch", actual: nil, milliseconds: 300)
    let failed = benchmark.report().overall
    try check(failed.onTime.matrix["keep"]?["noResponse"] == 1, "no reply is not a keep")
    try check(failed.onTime.matrix["keep"]?["invalid"] == 1, "unrecognized output is an invalid reply")
    try check(failed.raw.matrix["switch"]?["noResponse"] == 1, "raw report preserves missing late answer")
    try check(failed.onTime.matrix["switch"]?["timeout"] == 2, "one outcome per trial even when late and missing")
    try check(failed.onTime.switchRecall == 1.0 / 3, "missing answers lower recall")

    benchmark.record(group: "en", source: "ru", expected: "switch", actual: "keep", milliseconds: 4)
    let grouped = benchmark.report()
    try check(grouped.byDirection["ru->en"]?.total == 2, "direction follows source, including mixed text")
    try check(grouped.byDirection["ru->en"]?.raw.switchRecall == 0, "always keeping a switch earns zero")
    try check(grouped.byDirection["en->ru"]?.onTime.switchRecall == 0.5, "recall is independent per source")
    try check(grouped.byGroup["mixed"]?.total == 3, "mixed group combines both directions")
    try check(grouped.byGroup["ru"]?.raw.switchRecall == 1, "Russian group")
    try check(grouped.byGroup["en"]?.onTime.matrix["switch"]?["keep"] == 1, "English group")

    var oracle = Evaluation()
    var unchanged = Evaluation()
    for action in ["keep", "switch", "review"] {
        oracle.record(group: "mixed", source: "en", expected: action, actual: action, milliseconds: 5)
        unchanged.record(group: "mixed", source: "en", expected: action, actual: "keep", milliseconds: 5)
    }
    try check(oracle.report().overall.onTime.correct == 3, "perfect control matches all choices")
    try check(unchanged.report().overall.onTime.switchRecall == 0, "always keeping text never repairs it")

    var kinds = Evaluation()
    for (expected, actual, elapsed) in [("keep", "switch", 1.0), ("keep", "switch", 151),
                                         ("keep", "review", 3), ("keep", "keep", 4),
                                         ("review", "switch", 5), ("review", "review", 6)] {
        kinds.record(group: "mixed", source: "en", expected: expected, actual: actual, milliseconds: elapsed)
    }
    let scores = kinds.report().overall
    try check(scores.onTime.falseSwitches == 1 && scores.raw.falseSwitches == 2, "false switches affect keep only")
    try check(scores.onTime.falseSwitchesPer100k == 25_000, "rate among all expected keep decisions")
    try check(scores.onTime.switchesOnReview == 1 && scores.onTime.switchRateOnReview == 0.5,
              "switches on ambiguous text reported separately")
    try check(scores.onTime.switchRecall == nil, "recall is undefined without expected switches")
    try check(scores.onTime.correct == 2 && scores.onTime.wrongDecision == 3, "distinguish mistakes from failures")
    try check(scores.onTime.review == 2 && scores.onTime.timeout == 1, "review and timeout remain distinct")
    try check(failed.onTime.noResponse == 1 && failed.onTime.invalid == 1 && failed.onTime.wrongDecision == 0,
              "invalid replies and absent replies are distinct from wrong decisions")

    var latencies = Evaluation()
    let empty = latencies.report().overall
    try check(empty.total == 0 && empty.p50Ms == nil && empty.p95Ms == nil, "no invented empty percentiles")
    for i in (1...20).reversed() {
        latencies.record(group: "ru", source: "en", expected: "keep", actual: i > 18 ? nil : "keep",
                         milliseconds: Double(i) * 10)
    }
    let latency = latencies.report().overall
    try check(latency.p50Ms == 100 && latency.p95Ms == 190, "nearest rank over all trials including misses")
    try check(grouped.byGroup["en"]?.p95Ms == 4 && grouped.byDirection["ru->en"]?.p50Ms == 4,
              "per-group and per-direction percentiles")
    try check(pair.p50Ms == 150 && pair.p95Ms == 150.01, "fractional times are not truncated")

    let data = try JSONEncoder().encode(grouped)
    let published = try JSONDecoder().decode(Evaluation.Report.self, from: data)
    try check(published.deadlineMs == 150 && published.units.contains("мс"), "deadline and units in JSON")
    try check(published.overall.onTime.recovered == 1 && published.overall.raw.recovered == 2,
              "round trip retains both kinds of recovery")
    try check(!String(decoding: data, as: UTF8.self).contains("other"), "exclude malformed model output from JSON")
    try check(published.byGroup["en"]?.raw.falseSwitchesPer100k == nil,
              "undefined rates remain absent after decoding")
    return count
}
