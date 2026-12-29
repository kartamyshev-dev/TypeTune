import Decisions
import Foundation

private struct PowerPolicyFailure: Error { let failed: [String] }

/// T2.4: in Low Power Mode or when hot, typos and continuations pause; the layout and commas keep working.
/// All assertions run; failures are listed.
func checkPowerPolicy() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    typealias Thermal = PowerPolicy.Thermal

    // Low Power Mode × thermal state → the menu line; a line means typos and continuations are paused.
    let table: [(Bool, Thermal, String?)] = [
        (false, .nominal, nil),
        (false, .fair, nil),
        (false, .serious, "Опечатки и продолжения на паузе: Mac перегрет"),
        (false, .critical, "Опечатки и продолжения на паузе: Mac перегрет"),
        (true, .nominal, "Опечатки и продолжения на паузе: режим энергосбережения"),
        (true, .fair, "Опечатки и продолжения на паузе: режим энергосбережения"),
        (true, .serious, "Опечатки и продолжения на паузе: энергосбережение и перегрев"),
        (true, .critical, "Опечатки и продолжения на паузе: энергосбережение и перегрев")
    ]
    for (lowPower, thermal, line) in table {
        let policy = PowerPolicy(lowPower: lowPower, thermal: thermal)
        let name = "low power \(lowPower), \(thermal)"
        check(policy.allows(.layout) && policy.allows(.commas), "\(name): layout and commas work")
        check(policy.allows(.typos) == (line == nil) && policy.allows(.continuations) == (line == nil),
              "\(name): typos and continuations")
        check(policy.allows(.question) == (line == nil) && policy.allows(.rules), "\(name): «?» pauses, the rules do not")
        check(policy.menuLine == line, "\(name): menu line")
    }

    // `ProcessInfo.thermalState` raw values, in order; an unknown newer state counts as critical.
    check(Thermal(level: ProcessInfo.ThermalState.nominal.rawValue) == .nominal &&
          Thermal(level: ProcessInfo.ThermalState.fair.rawValue) == .fair &&
          Thermal(level: ProcessInfo.ThermalState.serious.rawValue) == .serious &&
          Thermal(level: ProcessInfo.ThermalState.critical.rawValue) == .critical, "ProcessInfo thermal states")
    check(Thermal(level: 9) == .critical, "an unknown state counts as critical")
    check(Thermal.fair < .serious && Thermal.serious < .critical, "ordered as in ProcessInfo")

    // Wiring (SystemMode): the state is read again on both of ProcessInfo's notifications.
    #if canImport(Darwin)
    check(PowerPolicy.notifications == [.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification],
          "re-read on Low Power Mode and thermal state changes")
    #endif
    check(PowerPolicy.notifications.count == 2, "two notifications")

    if !failed.isEmpty { throw PowerPolicyFailure(failed: failed) }
    return count
}
