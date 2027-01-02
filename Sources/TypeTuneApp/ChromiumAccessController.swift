import AppKit
import ApplicationServices
import Darwin
import Decisions
import os

/// Decision 54 (`chromiumAccess.v1`, on by default; «Открывать поля в Chromium и Electron» in the menu): a Chromium or
/// Electron app keeps the tree of its page closed until a helper technology asks for it, so TypeTune sees no field there.
/// When such an app becomes frontmost, once per process, `AXManualAccessibility` is written (the app that does not have
/// it answers with an error); then `AXEnhancedUserInterface`. The write may return an error on success: the answer is the
/// read-back. The side effect of the second attribute: window managers cannot animate the windows of that app.
///
/// What we switched on is put back, always: at the switch off, in an excluded app, while TypeTune is paused or off, at quit and
/// at SIGTERM (`AppDelegate`), and after a kill or a crash at the next start, from the record on disk (pid, bundle id, start time
/// of the process). Not touched: an app that has the access on already (VoiceOver, a flag), this app, Herdr, password managers,
/// apps of «Не исправлять в …». Under `TYPETUNE_SANDBOX` (a test build) only the driver's own Chrome (its profile under
/// `.build/app-check`): never the owner's apps or another agent's browser.
///
/// All Accessibility calls run on `queue`, never on the main thread or the poll: a call to an app that does not answer waits for
/// its timeout. The ledger and the records belong to that queue.
@MainActor
final class ChromiumAccessController: ObservableObject {
    @Published private(set) var enabled: Bool
    /// Set by the app: TypeTune is paused or its corrections are off. Asked on the main thread at each activation.
    var suspended: () -> Bool = { false }

    private let queue = DispatchQueue(label: "dev.typetune.chromium-access", qos: .utility)
    private nonisolated(unsafe) var ledger = ChromiumAccessLedger()
    private nonisolated(unsafe) var meta: [Int32: (bundle: String, started: Int64)] = [:]
    /// On the queue: the switch, as the queue saw it last (a retry planned before the switch off must not undo it).
    private nonisolated(unsafe) var allowed = true
    /// On the queue: `start` was called. A second copy of the app quits at once, and must not clear the record of the first.
    private nonisolated(unsafe) var started = false
    private var observers: [NSObjectProtocol] = []
    private let own = Bundle.main.bundleIdentifier
    private nonisolated let log = Logger(subsystem: "dev.typetune.input", category: "ChromiumAccess")
    private nonisolated let sandbox = ProcessInfo.processInfo.environment["TYPETUNE_SANDBOX"]

    init() {
        enabled = UserDefaults.standard.object(forKey: ChromiumAccess.key) as? Bool ?? true
    }

    func start() {
        queue.async { (self.allowed, self.started) = (true, true); self.recover() }
        let center = NSWorkspace.shared.notificationCenter
        observers = [
            center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                MainActor.assumeIsolated { self?.activated(app) }
            },
            center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                guard let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
                else { return }
                MainActor.assumeIsolated {
                    self?.queue.async {
                        self?.ledger.forget(pid: pid)
                        self?.meta[pid] = nil
                        self?.persist()
                    }
                }
            }
        ]
        activated(NSWorkspace.shared.frontmostApplication)
    }

    /// At quit and at SIGTERM: puts back what was switched on, and waits for it (a few calls).
    func stop() {
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
        let voiceOver = NSWorkspace.shared.isVoiceOverEnabled
        queue.sync {
            self.allowed = false
            if self.started { self.putBack(voiceOver: voiceOver) }
        }
    }

    func setEnabled(_ value: Bool) {
        guard value != enabled else { return }
        enabled = value
        UserDefaults.standard.set(value, forKey: ChromiumAccess.key)
        if value {
            queue.async { self.allowed = true }
            activated(NSWorkspace.shared.frontmostApplication)
        } else {
            let voiceOver = NSWorkspace.shared.isVoiceOverEnabled
            queue.async { self.allowed = false; self.putBack(voiceOver: voiceOver) }
        }
    }

    /// TypeTune was switched on or off, a pause began or ended, or an app was excluded: nothing waits for its next activation.
    func refresh() {
        if enabled, suspended() {
            let voiceOver = NSWorkspace.shared.isVoiceOverEnabled
            queue.async { self.putBack(voiceOver: voiceOver) }
        }
        activated(NSWorkspace.shared.frontmostApplication)
    }

    private func activated(_ app: NSRunningApplication?) {
        guard let app, !app.isTerminated, app.processIdentifier != getpid() else { return }
        let pid = app.processIdentifier, bundle = app.bundleIdentifier, url = app.bundleURL, own = own
        let excluded = AppExclusions(stored: UserDefaults.standard.stringArray(forKey: AppExclusions.key)).contains(bundle)
        let off = !enabled || suspended() || excluded
        let voiceOver = NSWorkspace.shared.isVoiceOverEnabled
        queue.async { [weak self] in
            guard let self else { return }
            if off {
                // Off, paused or excluded: what we switched on in this process is put back now.
                if self.ledger.ours[pid] != nil { self.putBack(pid: pid, voiceOver: voiceOver) }
                return
            }
            guard self.allowed, self.ledger.wants(pid: pid) else { return }
            guard ChromiumAccess.eligible(bundleIdentifier: bundle, own: own,
                                          inspectable: bundle.map { HostFieldPolicy.canInspect($0) } ?? false),
                  self.permittedHere(pid: pid, bundle: bundle),
                  let url, ChromiumAccess.isChromium(bundleURL: url, bundleIdentifier: bundle) else {
                self.ledger.close(pid: pid)
                return
            }
            self.enable(pid: pid, bundle: bundle)
        }
    }

    // MARK: On `queue`

    /// A test build (`TYPETUNE_SANDBOX`) switches on only the driver's own Chrome; and, by an explicit knob of one run
    /// (`TYPETUNE_CHROMIUM_ALLOW=<bundle id>[,…]`, for the check of ChatGPT without input), the apps named in it.
    private nonisolated func permittedHere(pid: pid_t, bundle: String?) -> Bool {
        guard sandbox != nil else { return true }
        if let bundle, let allow = ProcessInfo.processInfo.environment["TYPETUNE_CHROMIUM_ALLOW"],
           allow.split(separator: ",").contains(where: { $0.lowercased() == bundle.lowercased() }) { return true }
        return Self.arguments(pid).contains { $0.hasPrefix("--user-data-dir=") && $0.contains("/.build/app-check/chrome-profile-") }
    }

    /// Arguments of a process (KERN_PROCARGS2); empty if they cannot be read.
    private nonisolated static func arguments(_ pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return [] }
        let argc = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        var index = 4
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        var result: [String] = []
        while result.count < argc, index < size {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            result.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return result
    }

    private nonisolated static func startTime(_ pid: pid_t) -> Int64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Int64(info.pbi_start_tvsec)
    }

    private nonisolated static func element(_ pid: pid_t) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        return app
    }

    nonisolated static func read(_ app: AXUIElement, _ method: ChromiumAccess.Method) -> ChromiumAccess.Reading {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, method.attribute as CFString, &value) == .success,
              let flag = value as? Bool else { return .unsupported }
        return flag ? .on : .off
    }

    private nonisolated func enable(pid: pid_t, bundle: String?) {
        guard allowed else { return }
        let app = Self.element(pid)
        let before = (manual: Self.read(app, .manual), enhanced: Self.read(app, .enhanced))
        if ChromiumAccessLedger.isForeign(manual: before.manual, enhanced: before.enhanced) {
            ledger.settle(pid: pid, switchedOn: [], verified: false, foreign: true)
            log.info("chromium access pid=\(pid, privacy: .public) app=\(bundle ?? "?", privacy: .public) left as it is: access already on manual=\(String(describing: before.manual), privacy: .public) enhanced=\(String(describing: before.enhanced), privacy: .public)")
            return
        }
        // `AXManualAccessibility` is written first, whatever the read says (Chrome and Electron do not answer a read);
        // the app without it answers the write with an error, then `AXEnhancedUserInterface`. Each is judged by its read-back.
        var switchedOn: [ChromiumAccess.Method] = []
        var answers: [String] = []
        for method in [ChromiumAccess.Method.manual, .enhanced] {
            let result = AXUIElementSetAttributeValue(app, method.attribute as CFString, kCFBooleanTrue)
            let after = Self.read(app, method)
            answers.append("\(method.rawValue):\(result.rawValue)/\(after)")
            if after == .on { switchedOn.append(method); break }
        }
        let done = !switchedOn.isEmpty
        ledger.settle(pid: pid, switchedOn: switchedOn, verified: done)
        if done, let bundle, let started = Self.startTime(pid) {
            meta[pid] = (bundle, started)
            persist()
        }
        if !done { retry(pid: pid, bundle: bundle) }
        log.info("chromium access pid=\(pid, privacy: .public) app=\(bundle ?? "?", privacy: .public) on=\(done, privacy: .public) via=\(switchedOn.first?.rawValue ?? "-", privacy: .public) answers=\(answers.joined(separator: " "), privacy: .public)")
    }

    /// A failed attempt is repeated while the process lives (`ChromiumAccessLedger.attempts`) and the switch is on.
    private nonisolated func retry(pid: pid_t, bundle: String?) {
        guard allowed, ledger.wants(pid: pid), NSRunningApplication(processIdentifier: pid) != nil else { return }
        queue.asyncAfter(deadline: .now() + ChromiumAccessLedger.retryAfter) { [weak self] in
            // By way of the main thread: a pause or an exclusion since the first try is seen there.
            guard let self, self.allowed, self.ledger.wants(pid: pid) else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.activated(NSRunningApplication(processIdentifier: pid)) } }
        }
    }

    /// Sets the attributes back to 0 in a process that is still the one we switched on. Not while VoiceOver is on: the
    /// browser may then turn off the accessibility the reader needs.
    private nonisolated func setBack(pid: pid_t, methods: [ChromiumAccess.Method], voiceOver: Bool, why: String) {
        guard NSRunningApplication(processIdentifier: pid) != nil else { return }
        if voiceOver {
            log.info("chromium access pid=\(pid, privacy: .public) kept: VoiceOver is on (\(why, privacy: .public))")
            return
        }
        let app = Self.element(pid)
        for method in methods {
            _ = AXUIElementSetAttributeValue(app, method.attribute as CFString, kCFBooleanFalse)
            log.info("chromium access pid=\(pid, privacy: .public) put back (\(why, privacy: .public)) via=\(method.rawValue, privacy: .public) now=\(String(describing: Self.read(app, method)), privacy: .public)")
        }
    }

    private nonisolated func putBack(pid: pid_t, voiceOver: Bool) {
        setBack(pid: pid, methods: ledger.release(pid: pid), voiceOver: voiceOver, why: "paused, off or excluded")
        meta[pid] = nil
        persist()
    }

    private nonisolated func putBack(voiceOver: Bool) {
        for item in ledger.release() { setBack(pid: item.pid, methods: item.methods, voiceOver: voiceOver, why: "switch off or quit") }
        meta = [:]
        persist()
    }

    // MARK: On disk

    private nonisolated var recordFile: URL? {
        if let sandbox { return sandbox.isEmpty ? nil : URL(fileURLWithPath: sandbox, isDirectory: true).appendingPathComponent("chromium-access.json") }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("TypeTune", isDirectory: true).appendingPathComponent("chromium-access.json")
    }

    private nonisolated func persist() {
        guard let file = recordFile else { return }
        let records = ledger.ours.compactMap { pid, methods -> ChromiumAccessRecord? in
            guard let item = meta[pid] else { return nil }
            return ChromiumAccessRecord(bundle: item.bundle, pid: pid, started: item.started, methods: methods.map(\.rawValue))
        }
        if records.isEmpty { try? FileManager.default.removeItem(at: file); return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? ChromiumAccessRecord.encode(records).write(to: file, options: .atomic)
    }

    /// At start: what an earlier run switched on and did not put back (a kill, a crash) is put back in the processes that are
    /// still the same, then the record is cleared.
    private nonisolated func recover() {
        guard let file = recordFile, let data = try? Data(contentsOf: file) else { return }
        let alive = ChromiumAccessRecord.stillOurs(ChromiumAccessRecord.decode(data), started: Self.startTime)
        for record in alive {
            let methods = record.methods.compactMap { name in [ChromiumAccess.Method.manual, .enhanced].first { $0.rawValue == name } }
            setBack(pid: record.pid, methods: methods, voiceOver: NSWorkspace.shared.isVoiceOverEnabled, why: "left by an earlier run")
        }
        try? FileManager.default.removeItem(at: file)
    }
}
