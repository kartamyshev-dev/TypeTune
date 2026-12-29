import Foundation

/// T4.1 «Не исправлять в ‹приложении›» (decision 52): apps where TypeTune holds and edits nothing. Bundle ids are
/// compared without regard to case and kept as first written, for the window's list. Stored in `defaults` under
/// `key` as an array of strings, sorted. There are no per-feature settings per app (decision 52).
public struct AppExclusions: Sendable, Equatable {
    public static let key = "excludedApps.v1"

    /// Lowercased id → the id as first written.
    private var ids: [String: String] = [:]

    /// From `UserDefaults.stringArray(forKey: key)`. Empty ids and repeats in another case are dropped.
    public init(stored: [String]?) {
        for id in stored ?? [] { exclude(id) }
    }

    /// For `UserDefaults.set(_:forKey: key)`: sorted, one per app.
    public var stored: [String] { ids.keys.sorted().compactMap { ids[$0] } }

    public func contains(_ bundle: String?) -> Bool {
        guard let id = Self.normalized(bundle) else { return false }
        return ids[id.lowercased()] != nil
    }

    /// True when it was not excluded before.
    @discardableResult
    public mutating func exclude(_ bundle: String?) -> Bool {
        guard let id = Self.normalized(bundle), ids[id.lowercased()] == nil else { return false }
        ids[id.lowercased()] = id
        return true
    }

    /// True when it was excluded.
    @discardableResult
    public mutating func restore(_ bundle: String?) -> Bool {
        guard let id = Self.normalized(bundle) else { return false }
        return ids.removeValue(forKey: id.lowercased()) != nil
    }

    /// Whether TypeTune may hold keys and edit in the app in front. A manual command (double Shift) is the owner's
    /// own request and is always allowed.
    public func permitsEdits(in bundle: String?, manual: Bool = false) -> Bool { manual || !contains(bundle) }

    /// The menu item for the app the owner last typed in, by its display name.
    public static func menuTitle(app: String) -> String { "Не исправлять в «\(app)»" }

    private static func normalized(_ bundle: String?) -> String? {
        guard let id = bundle?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return nil }
        return id
    }
}

/// The app the owner typed in last, other than TypeTune: the menu item and the window name it.
public struct LastExternalApp: Sendable, Equatable {
    public struct App: Sendable, Equatable {
        public let bundle: String
        public let name: String

        public init(bundle: String, name: String) {
            self.bundle = bundle
            self.name = name
        }
    }

    public private(set) var app: App?

    public init() {}

    /// An app came to the front. TypeTune's own windows and menu, and apps without a bundle id (nothing to store),
    /// leave the last app as it was.
    public mutating func activated(bundle: String?, name: String?, pid: Int32, own: Int32) {
        guard pid != own, let id = bundle?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return }
        let shown = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        app = App(bundle: id, name: shown.isEmpty ? id : shown)
    }
}
