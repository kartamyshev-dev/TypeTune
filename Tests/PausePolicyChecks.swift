import Decisions
import Foundation

private struct PausePolicyFailure: Error { let failed: [String] }

/// T4.2 «Пауза»: 15 minutes, an hour, until tomorrow, on stand-in time; daylight saving and zone changes.
/// All assertions run; failures are listed.
func checkPausePolicy() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    let calendar = Calendar(identifier: .gregorian)
    let la = TimeZone(identifier: "America/Los_Angeles")!
    let newYork = TimeZone(identifier: "America/New_York")!
    var utcCalendar = calendar
    utcCalendar.timeZone = TimeZone(identifier: "UTC")!
    /// Expected instants in UTC, worked out by hand: PST is UTC−8, PDT UTC−7.
    func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0, _ second: Int = 0) -> Date {
        utcCalendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute,
                                              second: second))!
    }
    func paused(_ choice: PausePolicy.Choice, at now: Date, in zone: TimeZone = la) -> PausePolicy {
        var pause = PausePolicy()
        pause.pause(choice, at: now, calendar: calendar, timeZone: zone)
        return pause
    }
    func line(_ pause: PausePolicy, at now: Date, in zone: TimeZone = la) -> String? {
        pause.menuLine(at: now, calendar: calendar, timeZone: zone)
    }

    // 2026-12-16 17:30 PST.
    let evening = utc(2026, 12, 17, 1, 30)
    check(!PausePolicy().isPaused(at: evening) && line(PausePolicy(), at: evening) == nil, "not paused at first")
    let quarter = paused(.quarterHour, at: evening)
    check(quarter.until == utc(2026, 12, 17, 1, 45) && line(quarter, at: evening) == "Пауза до 17:45", "15 minutes")
    check(quarter.isPaused(at: utc(2026, 12, 17, 1, 44, 59)) && !quarter.isPaused(at: utc(2026, 12, 17, 1, 45)),
          "it ends on time")
    check(line(quarter, at: utc(2026, 12, 17, 1, 45)) == nil, "no line after it ends")
    check(line(paused(.hour, at: evening), at: evening) == "Пауза до 18:30", "an hour")
    let tomorrow = paused(.tomorrow, at: evening)
    check(tomorrow.until == utc(2026, 12, 17, 8) && line(tomorrow, at: evening) == "Пауза до завтра",
          "until tomorrow: the next local midnight")
    check(tomorrow.isPaused(at: utc(2026, 12, 17, 7, 59, 59)) && !tomorrow.isPaused(at: utc(2026, 12, 17, 8)),
          "it ends at midnight")
    check(line(paused(.hour, at: utc(2026, 12, 17, 7, 30)), at: utc(2026, 12, 17, 7, 30)) == "Пауза до 00:30",
          "an hour from 23:30 ends after midnight")
    var resumed = quarter
    resumed.resume()
    check(!resumed.isPaused(at: evening) && line(resumed, at: evening) == nil && resumed.until == nil,
          "resumed by hand")

    // Daylight saving in Los Angeles: 2026-03-08 02:00 PST → 03:00 PDT, 2026-11-01 02:00 PDT → 01:00 PST.
    let fallBack = paused(.quarterHour, at: utc(2026, 11, 1, 8, 50))
    check(fallBack.until == utc(2026, 11, 1, 9, 5) && line(fallBack, at: utc(2026, 11, 1, 8, 50)) == "Пауза до 01:05",
          "15 real minutes from 01:50 PDT end at 01:05 PST")
    let repeated = paused(.hour, at: utc(2026, 11, 1, 8, 30))
    check(repeated.until == utc(2026, 11, 1, 9, 30) && line(repeated, at: utc(2026, 11, 1, 8, 30)) == "Пауза до 01:30",
          "an hour across the repeated hour: 01:30 PDT to 01:30 PST")
    let springForward = paused(.quarterHour, at: utc(2026, 3, 8, 9, 50))
    check(springForward.until == utc(2026, 3, 8, 10, 5) &&
          line(springForward, at: utc(2026, 3, 8, 9, 50)) == "Пауза до 03:05",
          "15 minutes from 01:50 PST end at 03:05 PDT")
    check(paused(.tomorrow, at: utc(2026, 11, 1, 6)).until == utc(2026, 11, 1, 7) &&
          paused(.tomorrow, at: utc(2026, 11, 1, 20)).until == utc(2026, 11, 2, 8), "until tomorrow around a 25-hour day")
    check(paused(.tomorrow, at: utc(2026, 3, 8, 7)).until == utc(2026, 3, 8, 8) &&
          paused(.tomorrow, at: utc(2026, 3, 8, 19)).until == utc(2026, 3, 9, 7), "until tomorrow around a 23-hour day")
    // São Paulo 2018-11-04: the clocks went from 00:00 −03 to 01:00 −02, there was no midnight.
    let saoPaulo = TimeZone(identifier: "America/Sao_Paulo")!
    let noMidnight = paused(.tomorrow, at: utc(2018, 11, 4, 1), in: saoPaulo)
    check(noMidnight.until == utc(2018, 11, 4, 3) &&
          line(noMidnight, at: utc(2018, 11, 4, 1), in: saoPaulo) == "Пауза до завтра",
          "a day without midnight starts at 01:00")

    // A zone change keeps the instant; the menu names it in the new zone.
    check(line(quarter, at: evening, in: newYork) == "Пауза до 20:45" && quarter.isPaused(at: utc(2026, 12, 17, 1, 44)),
          "15 minutes seen from New York")
    let lateInNewYork = utc(2026, 12, 17, 3)
    check(line(tomorrow, at: lateInNewYork, in: newYork) == "Пауза до 03:00" && tomorrow.isPaused(at: lateInNewYork),
          "until Los Angeles midnight, seen from New York")
    check(line(paused(.tomorrow, at: lateInNewYork, in: newYork), at: lateInNewYork, in: newYork) == "Пауза до завтра",
          "until tomorrow in New York")

    // The wall clock set back: no pause longer than the longest one.
    check(!quarter.isPaused(at: evening.addingTimeInterval(-2 * 86400)) &&
          line(quarter, at: evening.addingTimeInterval(-2 * 86400)) == nil, "the clock set back two days")
    check(quarter.isPaused(at: evening.addingTimeInterval(-600)), "the clock set back 10 minutes lengthens it")
    var setBack = quarter
    check(setBack.expire(at: evening.addingTimeInterval(-2 * 86400)) && setBack.until == nil &&
          !setBack.isPaused(at: evening.addingTimeInterval(-86400)),
          "a pause too long is cleared, so it cannot start a day later")

    // The timer's wait, and a restart: a stored pause that ended while TypeTune was off is cleared at launch.
    check(quarter.remaining(at: evening) == 900 && quarter.remaining(at: evening.addingTimeInterval(899.5)) == 0.5,
          "seconds left")
    check(quarter.remaining(at: evening.addingTimeInterval(900)) == nil && PausePolicy().remaining(at: evening) == nil,
          "no wait when not paused or ended")
    check(quarter.remaining(at: evening.addingTimeInterval(-2 * 86400)) == nil, "no wait for a pause too long")
    var restarted = PausePolicy(stored: quarter.stored)
    check(restarted.isPaused(at: evening.addingTimeInterval(60)) && !restarted.expire(at: evening.addingTimeInterval(60)),
          "a stored pause still on survives a restart")
    check(restarted.expire(at: evening.addingTimeInterval(7200)) && restarted.stored == nil,
          "one that ended while off is cleared and removed from defaults")
    var paused2 = paused(.hour, at: evening)
    check(paused2.expire(at: evening.addingTimeInterval(3600)) && !paused2.isPaused(at: evening.addingTimeInterval(3600)),
          "an hour ends on the tick at its end")
    paused2.resume()
    check(!paused2.isPaused(at: evening) && paused2.stored == nil, "«Снять паузу» ends it at once")

    // Expiry clears the end, so a clock set back later cannot bring the pause back.
    var expiring = quarter
    check(!expiring.expire(at: utc(2026, 12, 17, 1, 44)) && expiring.until != nil, "not yet")
    check(expiring.expire(at: utc(2026, 12, 17, 1, 45)) && expiring.until == nil, "expired and cleared")

    // `defaults`: the end in seconds since 1970, so a pause outlives a restart.
    check(PausePolicy(stored: tomorrow.stored) == tomorrow && tomorrow.stored == 1_797_494_400, "round trip")
    check(PausePolicy().stored == nil && PausePolicy(stored: nil).until == nil, "no pause stored")
    check(PausePolicy(stored: "17:45").until == nil && PausePolicy(stored: Double.infinity).until == nil &&
          PausePolicy(stored: Double.nan).until == nil, "a broken stored value is no pause")
    check(PausePolicy.key == "pauseUntil.v1", "the defaults key ends in .v1")

    check(PausePolicy.Choice.allCases.map(\.menuTitle) == ["На 15 минут", "На час", "До завтра"] &&
          PausePolicy.resumeTitle == "Снять паузу", "the menu items")

    if !failed.isEmpty { throw PausePolicyFailure(failed: failed) }
    return count
}
