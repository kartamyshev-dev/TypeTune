import AppKit

// TypeTune's launch policy. A conflicting switcher disables only the system mode.
enum SwitcherConflict: Equatable {
    case none
    case duplicate
    case other(String)

    struct Application {
        let pid: pid_t
        let bundle: String?
        let name: String?
        var terminated = false
    }

    var blockingName: String? {
        switch self {
        case .none: return nil
        case .duplicate: return "TypeTune"
        case .other(let name): return name
        }
    }

    @MainActor
    static func current() -> Self {
        let applications = NSWorkspace.shared.runningApplications.lazy.map {
            Application(pid: $0.processIdentifier, bundle: $0.bundleIdentifier,
                        name: $0.localizedName, terminated: $0.isTerminated)
        }
        return evaluate(applications, excluding: getpid())
    }

    private static let conflictingNames: Set<String> = [
        "Lang Switcher", "LangSwitcher", "Caramba Switcher", "Caramba Switcher Pro", "TypeTune", "LayoutPilot"
    ]

    static func evaluate(_ applications: some Sequence<Application>, excluding currentPID: pid_t) -> Self {
        var result = Self.none
        for app in applications where !app.terminated && app.pid != currentPID {
            // Only the workbench bundle identifies a duplicate. The legacy app
            // shares its display name but should only prevent system suggestions.
            if app.bundle == "dev.typetune.workbench" { return .duplicate }
            guard result == .none else { continue }
            if app.bundle == "com.devdanpro.LangSwitcher" || app.bundle == "dev.layoutpilot.mac" ||
                conflictingNames.contains(app.name ?? "") {
                result = .other(app.name ?? "другой переключатель")
            }
        }
        return result
    }
}
