import Foundation

/// T2.4 (decision 52, upstream-ideas п. 12): in Low Power Mode, or when the Mac runs hot (`thermalState` serious or
/// critical), the costly features pause: typo corrections and continuations, model calls on top of the layout. The
/// layout and commas keep working. They come back by themselves; the menu says what is paused and why.
/// The caller passes `ProcessInfo.isLowPowerModeEnabled` and `thermalState`, re-read on
/// `NSProcessInfoPowerStateDidChange` and `ProcessInfo.thermalStateDidChangeNotification`.
public struct PowerPolicy: Sendable, Equatable {
    /// `ProcessInfo.ThermalState`, in its order.
    public enum Thermal: Int, Sendable, Comparable {
        case nominal, fair, serious, critical

        /// From `ProcessInfo.processInfo.thermalState.rawValue`. An unknown (newer) state counts as critical.
        public init(level: Int) { self = Thermal(rawValue: level) ?? .critical }

        public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public enum Feature: Sendable, CaseIterable { case layout, commas, typos, continuations
        /// T7.1: «.» → «?» is a model call too.
        case question
        /// T7.2, T7.3: rules without a model, never paused.
        case rules
    }

    public let lowPower: Bool
    public let thermal: Thermal

    /// `NSProcessInfoPowerStateDidChange` and `ProcessInfo.thermalStateDidChangeNotification`, posted on any thread:
    /// the caller reads both values again on each.
    public static let notifications: [Notification.Name] = [
        Notification.Name("NSProcessInfoPowerStateDidChangeNotification"),
        Notification.Name("NSProcessInfoThermalStateDidChangeNotification")
    ]

    public init(lowPower: Bool, thermal: Thermal) {
        self.lowPower = lowPower
        self.thermal = thermal
    }

    private var hot: Bool { thermal >= .serious }

    public func allows(_ feature: Feature) -> Bool {
        switch feature {
        case .layout, .commas, .rules: true
        case .typos, .continuations, .question: !lowPower && !hot
        }
    }

    /// What is paused and why; nil when nothing is.
    public var menuLine: String? {
        let reason: String
        switch (lowPower, hot) {
        case (false, false): return nil
        case (true, false): reason = "режим энергосбережения"
        case (false, true): reason = "Mac перегрет"
        case (true, true): reason = "энергосбережение и перегрев"
        }
        return "Опечатки и продолжения на паузе: \(reason)"
    }
}
