import Foundation

/// Decision 54: Chromium and Electron apps keep their page's accessibility tree closed until a helper technology asks for
/// it (ChatGPT: 11 elements and no field; an ordinary Chrome: the browser's own interface only). TypeTune asks, once per
/// process, when such an app becomes frontmost (`chromiumAccess.v1`). This file is the pure part: which bundles are
/// Chromium, which processes are touched, and what was switched on by us (so that the switch off puts back only that).
public enum ChromiumAccess {
    public static let key = "chromiumAccess.v1"

    /// Browsers by bundle id, lower case; the variants (beta, dev, canary, nightly) share the prefix.
    private static let browserPrefixes = [
        "com.google.chrome", "org.chromium.chromium", "com.microsoft.edgemac", "com.brave.browser",
        "company.thebrowser.browser", "ru.yandex.desktop.yandex-browser", "com.vivaldi.vivaldi", "com.operasoftware.opera"
    ]

    /// Frameworks that are a Chromium by their name.
    private static let frameworkNames = [
        "electron framework.framework", "chromium embedded framework.framework", "google chrome framework.framework"
    ]

    /// A bundle is Chromium by its id (a browser), or by what it holds: one of the known frameworks, or a helper app of
    /// Chromium's process types: «Name Helper (Renderer).app», «Name (Aperitif Renderer).app», «… (GPU).app». The ChatGPT
    /// app's framework is called «Codex Framework», so the name of the helper decides, not the name of the framework.
    /// - frameworks: the entries of `Contents/Frameworks`.
    /// - helpers: the entries of the `Helpers` folders of the framework bundles (`Versions/*/Helpers`) and of
    ///   `Contents/Frameworks` itself.
    public static func isChromium(bundleIdentifier: String?, frameworks: [String], helpers: [String]) -> Bool {
        if let id = bundleIdentifier?.lowercased(), browserPrefixes.contains(where: id.hasPrefix) { return true }
        if frameworks.contains(where: { frameworkNames.contains($0.lowercased()) }) { return true }
        let process = { (name: String) -> Bool in
            let lower = name.lowercased()
            return lower.hasSuffix(".app") && (lower.contains("renderer).app") || lower.contains("(gpu).app"))
        }
        return helpers.contains(where: process) || frameworks.contains(where: process)
    }

    /// Reads the bundle's folders (file names only; no file is opened) and decides by `isChromium`.
    public static func isChromium(bundleURL: URL, bundleIdentifier: String?, fileManager: FileManager = .default) -> Bool {
        let frameworksURL = bundleURL.appendingPathComponent("Contents/Frameworks", isDirectory: true)
        let frameworks = (try? fileManager.contentsOfDirectory(atPath: frameworksURL.path)) ?? []
        var helpers: [String] = []
        for framework in frameworks where framework.hasSuffix(".framework") {
            let versions = frameworksURL.appendingPathComponent(framework + "/Versions", isDirectory: true)
            for version in (try? fileManager.contentsOfDirectory(atPath: versions.path)) ?? [] {
                let folder = versions.appendingPathComponent(version + "/Helpers", isDirectory: true)
                helpers += (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []
            }
        }
        return isChromium(bundleIdentifier: bundleIdentifier, frameworks: frameworks, helpers: helpers)
    }

    /// Apps never touched: this app, Herdr, and where nothing may be inspected (password managers: `canInspect`).
    /// - inspectable: `HostFieldPolicy.canInspect` of the bundle.
    public static func eligible(bundleIdentifier: String?, own: String?, inspectable: Bool) -> Bool {
        guard let id = bundleIdentifier?.lowercased(), !id.isEmpty, inspectable else { return false }
        if id == own?.lowercased() { return false }
        return !["dev.herdr.app"].contains(id)
    }

    /// How the access was switched on.
    public enum Method: String, Sendable, Equatable {
        /// `AXManualAccessibility` (Chrome and Chromium accept it).
        case manual
        /// `AXEnhancedUserInterface`, where the app does not support the first. Its side effect: window managers cannot
        /// animate the windows of such an app.
        case enhanced

        public var attribute: String { self == .manual ? "AXManualAccessibility" : "AXEnhancedUserInterface" }
    }

    /// What reading the two attributes of an application said.
    public enum Reading: Sendable, Equatable {
        /// Supported, off.
        case off
        /// Supported, on: someone else (VoiceOver, a flag, another tool) has it on; it is not ours to switch off.
        case on
        /// The application does not have the attribute, or did not answer.
        case unsupported
    }
}

/// What was switched on by us, on disk (`ChromiumAccessController`): found again after a stop by a signal, a crash or a kill, so
/// that the next start puts it back. A process is the same only with the same start time (a pid is reused).
public struct ChromiumAccessRecord: Codable, Sendable, Equatable, Hashable {
    public let bundle: String
    public let pid: Int32
    /// Start of the process, seconds since 1970 (`proc_bsdinfo.pbi_start_tvsec`).
    public let started: Int64
    public let methods: [String]

    public init(bundle: String, pid: Int32, started: Int64, methods: [String]) {
        self.bundle = bundle
        self.pid = pid
        self.started = started
        self.methods = methods
    }

    public static func encode(_ records: [ChromiumAccessRecord]) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(records.sorted { $0.pid < $1.pid })) ?? Data("[]".utf8)
    }

    public static func decode(_ data: Data) -> [ChromiumAccessRecord] {
        (try? JSONDecoder().decode([ChromiumAccessRecord].self, from: data)) ?? []
    }

    /// The records to put back at start: processes alive now with the recorded start time.
    public static func stillOurs(_ records: [ChromiumAccessRecord], started: (Int32) -> Int64?) -> [ChromiumAccessRecord] {
        records.filter { started($0.pid) == $0.started }
    }
}

/// The processes handled and what was switched on by us (`ChromiumAccess`). One owner, one queue.
public struct ChromiumAccessLedger: Sendable, Equatable {
    /// At most this many attempts per process. A failed one is repeated by the controller after `retryAfter`, while the process
    /// lives: a browser that has just started does not answer Accessibility at once (and a short-lived process that hands a
    /// window to the running browser never does).
    public static let attempts = 8
    public static let retryAfter: Double = 1.0

    /// Per process, what we switched on (from off, verified by a read-back).
    public private(set) var ours: [Int32: [ChromiumAccess.Method]] = [:]
    private var closed: Set<Int32> = []
    private var tries: [Int32: Int] = [:]

    public init() {}

    /// Whether this process still needs a look: not handled, not given up.
    public func wants(pid: Int32) -> Bool { !closed.contains(pid) && tries[pid, default: 0] < Self.attempts }

    /// Another technology (VoiceOver, a flag, another tool) has the access on already: it is not ours to touch or put back.
    public static func isForeign(manual: ChromiumAccess.Reading, enhanced: ChromiumAccess.Reading) -> Bool {
        manual == .on || enhanced == .on
    }

    /// An attempt's end. `switchedOn`: the attributes that read on after our write, from off. A process whose access is on by
    /// another technology (`foreign`) is closed and not ours.
    public mutating func settle(pid: Int32, switchedOn: [ChromiumAccess.Method], verified: Bool, foreign: Bool = false) {
        tries[pid, default: 0] += 1
        if foreign { closed.insert(pid); return }
        if !switchedOn.isEmpty { ours[pid] = switchedOn }
        if verified { closed.insert(pid) }
    }

    /// A process that is not Chromium, or not eligible: never looked at again.
    public mutating func close(pid: Int32) { closed.insert(pid) }

    /// The process ended: nothing to put back.
    public mutating func forget(pid: Int32) {
        ours[pid] = nil
        closed.remove(pid)
        tries[pid] = nil
    }

    /// One process is to be put back (an excluded app, a suspended TypeTune): the methods, and it is looked at again later.
    public mutating func release(pid: Int32) -> [ChromiumAccess.Method] {
        let methods = ours[pid] ?? []
        forget(pid: pid)
        return methods
    }

    /// The switch off: what we switched on, to be put back; the ledger forgets it, and the processes are looked at again
    /// when the switch is on again.
    public mutating func release() -> [(pid: Int32, methods: [ChromiumAccess.Method])] {
        let list = ours.map { (pid: $0.key, methods: $0.value) }.sorted { $0.pid < $1.pid }
        ours = [:]
        closed = []
        tries = [:]
        return list
    }
}
