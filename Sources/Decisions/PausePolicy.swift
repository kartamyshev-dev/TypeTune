import Foundation

/// T4.2 «Пауза» (decision 52): for 15 minutes, an hour or until tomorrow, then TypeTune resumes by itself; the owner
/// can resume sooner. The end is one instant: a pause lasts its real 15 minutes or hour across a daylight-saving
/// change, and «до завтра» ends at the next local midnight of the zone it began in (on a day without midnight, at
/// that day's first moment). The menu names the end in the calendar and zone it is given at the time, so after a
/// zone change it shows the same instant in local time. Stored in `defaults` under `key` (seconds since 1970): a
/// pause outlives a restart.
public struct PausePolicy: Sendable, Equatable {
    public enum Choice: Sendable, CaseIterable {
        case quarterHour, hour, tomorrow

        public var menuTitle: String {
            switch self {
            case .quarterHour: "На 15 минут"
            case .hour: "На час"
            case .tomorrow: "До завтра"
            }
        }
    }

    public static let key = "pauseUntil.v1"
    public static let resumeTitle = "Снять паузу"
    /// The longest pause: until tomorrow from just after midnight on a 25-hour day. A pause that would last longer
    /// (the wall clock was set back, a broken stored value) does not pause.
    public static let longest: TimeInterval = 25 * 3600

    public private(set) var until: Date?

    public init() {}

    /// From `UserDefaults.object(forKey: key)`: seconds since 1970. Anything else is no pause.
    public init(stored: Any?) {
        guard let seconds = stored as? Double, seconds.isFinite else { return }
        until = Date(timeIntervalSince1970: seconds)
    }

    /// For `UserDefaults.set(_:forKey: key)`; nil removes it.
    public var stored: Double? { until?.timeIntervalSince1970 }

    public mutating func pause(_ choice: Choice, at now: Date, calendar: Calendar, timeZone: TimeZone) {
        switch choice {
        case .quarterHour: until = now.addingTimeInterval(15 * 60)
        case .hour: until = now.addingTimeInterval(60 * 60)
        case .tomorrow: until = Self.midnight(after: now, calendar: calendar, timeZone: timeZone)
        }
    }

    public mutating func resume() { until = nil }

    /// Clears a pause that is not active: it ended, or it would last longer than `longest` (the clock was set back),
    /// so it cannot start again later. True when it did: the caller removes the stored value and starts the key path.
    @discardableResult
    public mutating func expire(at now: Date) -> Bool {
        guard until != nil, !isPaused(at: now) else { return false }
        until = nil
        return true
    }

    /// Seconds until the pause ends, for the timer; nil when not paused.
    public func remaining(at now: Date) -> TimeInterval? {
        guard isPaused(at: now), let until else { return nil }
        return until.timeIntervalSince(now)
    }

    public func isPaused(at now: Date) -> Bool {
        guard let until else { return false }
        let left = until.timeIntervalSince(now)
        return left > 0 && left <= Self.longest
    }

    /// «Пауза до 17:45», «Пауза до завтра»; nil when not paused.
    public func menuLine(at now: Date, calendar: Calendar, timeZone: TimeZone) -> String? {
        guard isPaused(at: now), let until else { return nil }
        if until == Self.midnight(after: now, calendar: calendar, timeZone: timeZone) { return "Пауза до завтра" }
        var local = calendar
        local.timeZone = timeZone
        let time = local.dateComponents([.hour, .minute], from: until)
        return "Пауза до \(Self.twoDigits(time.hour ?? 0)):\(Self.twoDigits(time.minute ?? 0))"
    }

    /// The next local midnight: the start of the next calendar day.
    static func midnight(after now: Date, calendar: Calendar, timeZone: TimeZone) -> Date {
        var local = calendar
        local.timeZone = timeZone
        let later = local.date(byAdding: .day, value: 1, to: now) ?? now.addingTimeInterval(86_400)
        return local.startOfDay(for: later)
    }

    private static func twoDigits(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }
}
