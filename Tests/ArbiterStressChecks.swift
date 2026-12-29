import Decisions
import Foundation

/// T6.3, review Д3-1: the arbiter with real tasks. Many requests of all ranks are asked at once and about a third are cancelled
/// at random moments from other threads, while the stand-in for the model preempts, puts back and expires them. Every request
/// must be answered (done or cancelled) within the watchdog span, and a deadlock ends the process (exit 3). `legacy` runs the
/// first three rounds' locking, which Swift forbids (answering under the lock the cancellation handler takes): the check that
/// the stress can fail. Run it again and again: `ARBITER_STRESS=20 .build/debug/TypeTuneChecks`.
func checkArbiterStress(legacy: Bool = false, rounds: Int = 6, tasks: Int = 300, seconds: Double = 60) async -> (answered: Int, expected: Int) {
    final class Count: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func add() { lock.withLock { value += 1 } }
        var total: Int { lock.withLock { value } }
    }
    let kinds = ModelRequestKind.allCases
    let model = DispatchQueue(label: "stress.model")
    let arbiter = ModelArbiter(start: { entry in model.async(execute: entry.run) })
    arbiter.legacyLocking = legacy
    let watchdog = DispatchWorkItem {
        print("Взаимоблокировка: запросы не получили ответа за \(Int(seconds)) с (legacy=\(legacy))")
        exit(3)
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: watchdog)
    let answered = Count()
    for _ in 0..<rounds {
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<tasks {
                group.addTask {
                    let kind = kinds[index % kinds.count]
                    let request = Task { () -> Void in
                        do {
                            _ = try await arbiter.request(kind: kind, scope: "s\(index % 7)", useful: index % 5 == 0 ? 0.002 : 5) { entry in
                                for _ in 0..<(1 + index % 4) {
                                    try entry.check()
                                    usleep(UInt32(100 + (index % 3) * 300))
                                }
                                return index
                            }
                        } catch {}
                    }
                    if index % 3 == 0 {
                        try? await Task.sleep(nanoseconds: UInt64.random(in: 0...3_000_000))
                        request.cancel()
                    }
                    await request.value
                    answered.add()
                }
            }
        }
    }
    watchdog.cancel()
    return (answered.total, rounds * tasks)
}
