import AppKit
import CryptoKit
import Decisions
import Foundation
import OSLog

/// T5.1: typing history on disk (decision 52). Pieces of typing come from the key tap (`KeyTap.Fragment`) to the main
/// thread, which only decides whether they may be kept (`HistoryGate`); scrubbing, encryption and the disk belong to one
/// serial background queue, so the tap and the held space never wait for them. The file is written 2 s after the last
/// change and when the app ends normally (SIGTERM ends it with no chance to write: the last 2 s may be lost).
///
/// Where it lives (`PersonalStorage.history`): the owner's file and keychain key, or, under `TYPETUNE_SANDBOX`, a file
/// in the sandbox with the key in memory only: no keychain call is made then, not even by «Очистить историю». The
/// sandbox also gets `TypingHistory.readback.txt`, the lines as the app read them back from the sealed file (synthetic
/// data only): the driver proves the round trip with it, since it has no key. Reasons are logged, never text.
final class HistoryRecorder: @unchecked Sendable {
    static let delay: DispatchTimeInterval = .seconds(2)
    static let readbackName = "TypingHistory.readback.txt"

    private let storage: PersonalStorage
    private let queue = DispatchQueue(label: "dev.typetune.history", qos: .utility)
    private let log = Logger(subsystem: "dev.typetune.input", category: "History")
    // Queue state.
    private var history: TypingHistory?
    private var key: SymmetricKey?
    private var failed = false
    private var pending: DispatchWorkItem?
    private var dirty = false
    private var scanned: Date?

    /// Called on the main thread after a write with the days each word was typed on, at most every 10 minutes: the
    /// personal dictionary takes words from them (T5.2).
    var onWordDays: (@MainActor ([String: Int]) -> Void)?

    init(environment: [String: String] = ProcessInfo.processInfo.environment,
         home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        storage = PersonalStorage.history(environment: environment, home: home)
    }

    private var file: SealedHistoryFile? {
        switch storage {
        case .owner(let url), .sandbox(let url): SealedHistoryFile(url: url)
        case .system, .none: nil
        }
    }

    private var isSandbox: Bool { if case .sandbox = storage { true } else { false } }

    func record(_ text: String, app: String, field: HistoryField, at date: Date) {
        guard file != nil else { return }
        queue.async { [self] in
            guard load(), var current = history else { return }
            history = nil
            let outcome = current.record(text, app: app, field: field, at: date)
            history = current
            guard outcome == .recorded else { return }
            dirty = true
            schedule()
        }
    }

    /// T8.3: the newest lines (scrubbed text only), for the examples of a continuation and for frequent phrases. Called on any
    /// thread, answers on the history's queue; nothing if there is no history yet.
    func recentTexts(limit: Int, _ done: @escaping @Sendable ([String]) -> Void) {
        guard file != nil else { return done([]) }
        queue.async { [self] in
            guard load(), let current = history else { return done([]) }
            // Oldest first, as `CompletionPrompt.examples` and `FrequentPhrases` read them.
            done(current.recent(limit).reversed().map(\.text))
        }
    }

    /// «Очистить историю»: the file and the key, and what is waiting to be written. Another piece after it starts a new
    /// history with a new key.
    func clear() {
        guard let file else { return }
        queue.async { [self] in
            pending?.cancel()
            pending = nil
            dirty = false
            history = nil
            key = nil
            failed = false
            do {
                try file.erase()
                if !isSandbox, case .owner = storage { try HistoryKeychain.delete(service: HistoryKeychain.service) }
                if isSandbox { try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent()
                    .appendingPathComponent(Self.readbackName)) }
                log.info("history cleared")
            } catch {
                log.error("history clear failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// At quit: writes what is waiting.
    func flush() { queue.sync { write() } }

    // MARK: Queue

    /// The key and the history from disk, once. False when no key can be had: the history is then off until restart.
    private func load() -> Bool {
        if history != nil { return true }
        guard !failed, let file else { return false }
        do {
            switch storage {
            case .owner: key = try HistoryKeychain.loadOrCreate(service: HistoryKeychain.service)
            default: key = key ?? SymmetricKey(size: .bits256)
            }
        } catch {
            failed = true
            log.error("history key unavailable: \(String(describing: error), privacy: .public)")
            return false
        }
        guard let key else { return false }
        do {
            history = try file.read(key: key) ?? TypingHistory()
        } catch {
            // Another key or a damaged file: its text cannot be read by anyone; a new history replaces it.
            // Kept as `.bak`, one copy: not overwritten silently.
            try? file.quarantine()
            log.error("history file unreadable, moved to .bak, started anew")
            history = TypingHistory()
            dirty = true
        }
        return true
    }

    private func schedule() {
        pending?.cancel()
        let item = DispatchWorkItem { [self] in write() }
        pending = item
        queue.asyncAfter(deadline: .now() + Self.delay, execute: item)
    }

    private func write() {
        pending?.cancel()
        pending = nil
        guard dirty, let file, let key, let history else { return }
        do {
            try file.write(history, key: key)
            dirty = false
        } catch {
            log.error("history write failed: \(String(describing: error), privacy: .public)")
            return
        }
        if isSandbox { writeReadback(file: file, key: key) }
        scanWords(history)
    }

    /// Sandbox only: the sealed file opened again with the key in memory.
    private func writeReadback(file: SealedHistoryFile, key: SymmetricKey) {
        guard let reread = try? file.read(key: key) else { return }
        let text = reread.entries.map(\.text).joined(separator: "\n") + "\n"
        try? text.write(to: file.url.deletingLastPathComponent().appendingPathComponent(Self.readbackName),
                        atomically: true, encoding: .utf8)
    }

    private func scanWords(_ history: TypingHistory) {
        guard let onWordDays, scanned.map({ Date().timeIntervalSince($0) > 600 }) ?? true else { return }
        scanned = Date()
        let days = history.wordDays(calendar: .current)
        DispatchQueue.main.async { MainActor.assumeIsolated { onWordDays(days) } }
    }
}
