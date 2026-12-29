import Foundation

/// Build 31 (review T6.3): the model queue is a switch, `modelQueue.v1` (build 32: ON by default; this file keeps checking what the
/// flag OFF means, which stays the build-29 path). With the flag off every model
/// call goes the way of build 29 (`WorkbenchModel.withModelDirect`, straight on the model queue, no `ModelArbiter`), the tap writes
/// no fix late, and a boundary cancels the jobs in flight. The merge of edits (`editMerge.v1`) does not depend on the queue.
/// (Source checks: what the flag off means is read from the code that decides it; the behaviour is in the synthetic scenarios.)
func checkQueueOff() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    let root = FileManager.default.currentDirectoryPath + "/Sources/"
    func source(_ path: String) -> String { (try? String(contentsOfFile: root + path, encoding: .utf8)) ?? "" }
    let model = source("Workbench/WorkbenchModel.swift"), mode = source("TypeTuneApp/SystemMode.swift")
    let session = source("Workbench/WorkbenchSession.swift")
    let tap = source("TypeTuneApp/KeyTap.swift")
    check(!model.isEmpty && !mode.isEmpty && !session.isEmpty && !tap.isEmpty, "sources found")
    check(model.contains("OSAllocatedUnfairLock(initialState: false)"), "the model starts unranked: no queue until the mode says so")
    check(model.contains("guard ranked.withLock({ $0 }) else { return try await withModelDirect"), "flag off: every call goes direct")
    check(model.contains("private func withModelDirect") && model.contains("queue.async { [self] in"),
          "the direct path is build 29's: on the model queue at once")
    check(model.contains("arbiter.request(") && model.components(separatedBy: "arbiter.request(").count == 2, "the arbiter is used in one place only")
    check(model.contains("let queued = ranked.withLock { $0 }") && model.contains("queued ? Self.typoRows : nil") && model.contains("queued ? LocalModel.ScoreProgress() : nil"), "flag off: the typo batch is one call, as in build 29")
    check(mode.contains("\"modelQueue.v1\") as? Bool ?? true") && !mode.contains("\"modelQueue.v1\") as? Bool ?? false"),
          "build 32: modelQueue.v1 is on by default (no switch: `defaults` only)")
    check(mode.contains("session.setModelQueue(queueOn)") && mode.contains("keys?.setLateFixes(value)") &&
          mode.contains("tap.setLateFixes(modelQueue)"), "the flag reaches the model and the tap")
    check(tap.contains("private var lateFixes = false"), "the tap writes no fix late until it is told to")
    check(mode.contains("if !modelQueue { cancelTypos() }") && mode.contains("if !modelQueue {"),
          "flag off: a boundary and a new space cancel the jobs in flight, as in build 29")
    check(!session.contains("LowRankGate") && !model.contains("LowRankGate") && !mode.contains("LowRankGate"), "no gate (rounds 2 and 3 dropped it)")
    // Review 30 №2: the merged edits take the typography switch of the app in front (terminals and code: `typographyInCode.v1`).
    check(!mode.contains("typography: typography,") && !mode.contains("typography: self.typography,") &&
          !mode.contains("enabled: capitals || typography,"), "merged edits use typographyOn(bundle:)")
    check(mode.contains("\"editMerge.v1\""), "the merge of edits stays on, without the queue")
    if !failed.isEmpty { throw NSError(domain: "QueueOffChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: failed.joined(separator: "; ")]) }
    return count
}
