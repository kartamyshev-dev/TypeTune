import Decisions

private struct ModelHealthFailure: Error { let rule: String }

/// Review 2027-01-01 №2: a model that failed is left alone for half a minute, then asked again.
func checkModelHealth() throws -> Int {
    var count = 0
    func check(_ condition: Bool, _ rule: String) throws {
        guard condition else { throw ModelHealthFailure(rule: rule) }
        count += 1
    }
    let now = ContinuousClock.now
    var health = ModelHealth()
    try check(!health.isDown(at: now), "nothing has failed yet")
    health.failed(at: now)
    try check(health.isDown(at: now) && health.isDown(at: now + .seconds(29)), "left alone")
    try check(!health.isDown(at: now + .seconds(30)), "asked again after a rest")
    health.failed(at: now + .seconds(31))
    try check(health.isDown(at: now + .seconds(32)), "failed again")
    health.answered()
    try check(!health.isDown(at: now + .seconds(32)), "an answer clears it at once")
    return count
}
