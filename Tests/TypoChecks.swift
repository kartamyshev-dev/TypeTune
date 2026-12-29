import Decisions
import Foundation

/// T6.2: the frozen 0.8B parameters, and the app's decision against the harness (`benchmarks/ortho/ortho.py`) on stored
/// model scores. The fixture `Checks/Ortho/parity-0.8B.jsonl` is made by `Checks/Ortho/make_parity.py` from the open raw scores
/// and `params-0.8B.json`: the expected head is the harness's, not recomputed here.
func checkTypoCalibration() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func lines(_ path: String) -> [[String: Any]] {
        guard let text = try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
        }
    }
    // Literals of params-0.8B.json (SHA-256 23082253…): R1 after the next word, R0 on a pause.
    let r1 = Candidates.Calibration.nextWord, r0 = Candidates.Calibration.pause
    check(r1.priorWeight == 1.5 && r1.knownPenalty == 2 && r1.formPenalty == 2 && r1.threshold == 0.05, "R1 is 1.5/2/2/0.05")
    check(r0.priorWeight == 1 && r0.knownPenalty == 4 && r0.formPenalty == 3 && r0.threshold == 0.35, "R0 is 1/4/3/0.35")
    let rows = lines("Checks/Ortho/parity-0.8B.jsonl")
    check(rows.count >= 60, "the parity fixture is there")
    var fired = 0
    for row in rows {
        guard let cond = row["cond"] as? String, let id = row["id"] as? String, let real = row["real"] as? Bool,
              let scores = row["scores"] as? [Double], let list = row["candidates"] as? [[String: Any]] else {
            check(false, "a fixture row is malformed"); continue
        }
        let candidates = list.map {
            Candidate(head: $0["head"] as! String, kind: Candidate.Kind(rawValue: $0["kind"] as! String)!,
                      edits: $0["edits"] as! Int, cost: ($0["cost"] as! NSNumber).doubleValue)
        }
        let result = Candidates.Result(original: "", real: real, candidates: candidates)
        let chosen = Candidates.choose(result, scores: scores, cond == "R1" ? .nextWord : .pause)?.head
        let expected = row["expected"] as? String
        if expected != nil { fired += 1 }
        check(chosen == expected, "\(id): the app decides as the harness")
    }
    check(fired >= 20, "the sample has corrections")
    if !failed.isEmpty { throw NSError(domain: "TypoChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: failed.joined(separator: "; ")]) }
    return count
}
