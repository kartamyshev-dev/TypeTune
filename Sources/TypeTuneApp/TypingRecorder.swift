import Carbon.HIToolbox
import Decisions
import Foundation
import os

/// Decision 62: writes `TypingRecord` to one file on this Mac, readable by its owner only and left out of backups. It stops by itself (`until`), and the file goes 14 days
/// later. Called on the tap thread; the file is written elsewhere.
final class TypingRecorder: @unchecked Sendable {
    static let key = "recordUntil.v1"
    private let lock = OSAllocatedUnfairLock<TypingRecord?>(initialState: nil)
    private let queue = DispatchQueue(label: "dev.typetune.recording", qos: .utility)
    private let file: URL
    let until: Date
    /// A sandbox asked for with no directory: nothing is written (`PersonalStorage`).
    private static let nowhere = ProcessInfo.processInfo.environment["TYPETUNE_SANDBOX"]?.isEmpty == true

    static func location(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let root = environment["TYPETUNE_SANDBOX"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/TypeTune", isDirectory: true)
        return root.appendingPathComponent("Recording/typing.ndjson")
    }

    /// Nil: no recording was asked for, or its time is over; then an old file is deleted.
    init?(defaults: UserDefaults = .standard, now: Date = Date()) {
        file = Self.location()
        guard !Self.nowhere, let until = defaults.object(forKey: Self.key) as? Date else { return nil }
        self.until = until
        Self.expire(defaults: defaults, now: now)
        guard now < until else { return nil }
        var folder = file.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            if !FileManager.default.fileExists(atPath: file.path) {
                guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return nil }
            }
        } catch { return nil }
    }

    /// The file of a recording that ended long ago.
    static func expire(defaults: UserDefaults = .standard, now: Date = Date()) {
        if let until = defaults.object(forKey: key) as? Date, now > until.addingTimeInterval(TypingRecord.kept) { delete() }
    }

    static var exists: Bool { !nowhere && FileManager.default.fileExists(atPath: location().path) }
    static func delete() { if !nowhere { try? FileManager.default.removeItem(at: location().deletingLastPathComponent()) } }

    func add(_ event: TypingRecord.Event) {
        let now = Date()
        lock.withLock { record in
            if record == nil { record = TypingRecord(start: now) }
            record?.add(event, at: now)
        }
    }

    /// The keys of the piece in progress went to a password window (`TypingRecord.hide`).
    func hide() { lock.withLock { $0?.hide() } }

    /// The typed text was reset: the piece is over.
    func close(app: String?, end: String, text: String, secure: Bool) {
        guard let record = lock.withLock({ let record = $0; $0 = nil; return record }), let app, Date() < until,
              app != Bundle.main.bundleIdentifier, HostFieldPolicy.canInspect(app) || HostFieldPolicy.isTerminal(app), !BlindField.isRemote(app),
              !AppExclusions(stored: UserDefaults.standard.stringArray(forKey: AppExclusions.key)).contains(app) else { return }
        queue.async { [file] in
            let keeps = TypingRecord.keepsText(text, secure: secure, code: HostFieldPolicy.isTerminal(app) || HostFieldPolicy.isCodeHost(app), app: app)
            guard let line = record.line(app: app, end: end, text: text, keepsText: keeps, secure: secure), let handle = try? FileHandle(forWritingTo: file) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        }
    }
}
