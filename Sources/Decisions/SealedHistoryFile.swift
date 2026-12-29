import CryptoKit
import Foundation

/// T5.1: typing history on disk (decision 52), sealed with AES-GCM under a key given from outside (the app keeps it in
/// the keychain, `HistoryKeychain`). The file is one version byte, then the 12-byte nonce, the ciphertext and the
/// 16-byte tag; the version byte is authenticated too. A changed or cut file, or another key, is `Failure.damaged`,
/// never garbage. The file is written whole to a 0600 temporary file in the same directory and renamed over the old one.
public struct SealedHistoryFile: Sendable {
    public static let version: UInt8 = 1
    public static let fileName = "TypingHistory.sealed"

    public enum Failure: Error, Equatable {
        case unsupportedVersion(UInt8)
        case damaged
    }

    public let url: URL

    public init(url: URL) { self.url = url }

    /// `~/Library/Application Support/TypeTune/TypingHistory.sealed`, or `<TYPETUNE_SANDBOX>/TypingHistory.sealed` when
    /// the variable is set: synthetic runs never write the owner's history (plan, «Изоляция тестов»). An empty
    /// `TYPETUNE_SANDBOX` gives nil, no history at all: a sandbox was asked for, but no directory was given. The caller
    /// passes `ProcessInfo.processInfo.environment` and the home directory; nothing is created here.
    public static func location(environment: [String: String], home: URL) -> URL? {
        if let sandbox = environment["TYPETUNE_SANDBOX"] {
            guard !sandbox.isEmpty else { return nil }
            return URL(fileURLWithPath: sandbox, isDirectory: true).appendingPathComponent(fileName)
        }
        return home.appendingPathComponent("Library/Application Support/TypeTune", isDirectory: true)
            .appendingPathComponent(fileName)
    }

    public static func seal(_ plaintext: Data, key: SymmetricKey) throws -> Data {
        let box = try AES.GCM.seal(plaintext, using: key, nonce: AES.GCM.Nonce(), authenticating: Data([version]))
        // `combined` is nil only for a nonce that is not 12 bytes.
        guard let combined = box.combined else { throw Failure.damaged }
        return Data([version]) + combined
    }

    public static func unseal(_ sealed: Data, key: SymmetricKey) throws -> Data {
        guard let first = sealed.first else { throw Failure.damaged }
        guard first == version else { throw Failure.unsupportedVersion(first) }
        guard sealed.count >= 1 + 12 + 16 else { throw Failure.damaged }
        do {
            let box = try AES.GCM.SealedBox(combined: Data(sealed.dropFirst()))
            return try AES.GCM.open(box, using: key, authenticating: Data([version]))
        } catch {
            throw Failure.damaged
        }
    }

    /// nil when there is no file yet.
    public func read(key: SymmetricKey) throws -> TypingHistory? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let plaintext = try Self.unseal(Data(contentsOf: url), key: key)
        guard let entries = try? Self.decoder.decode([HistoryEntry].self, from: plaintext) else { throw Failure.damaged }
        return TypingHistory(entries: entries)
    }

    public func write(_ history: TypingHistory, key: SymmetricKey) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let sealed = try Self.seal(Self.encoder.encode(history.entries), key: key)
        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        // Created 0600 from the start: the bytes are never readable by others, not even for a moment.
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Self.posixError() }
        var renamed = false
        defer { if !renamed { unlink(temporary.path) } }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: sealed)
        try handle.synchronize()
        try handle.close()
        guard rename(temporary.path, url.path) == 0 else { throw Self.posixError() }
        renamed = true
    }

    /// A file that cannot be read is moved aside to `<name>.bak`, one copy (a newer one replaces it), so a new history
    /// does not overwrite it silently. Nothing happens when there is no file.
    public func quarantine() throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        guard rename(url.path, url.path + ".bak") == 0 else { throw Self.posixError() }
    }

    /// «Очистить историю»: removes the file and temporary files left by an interrupted write. The key is deleted by the
    /// caller (`HistoryKeychain.clearHistory`): on an SSD a removed file is gone only once its key is.
    public func erase() throws {
        let fm = FileManager.default
        let directory = url.deletingLastPathComponent()
        let prefix = ".\(url.lastPathComponent)."
        for name in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? [] where name.hasPrefix(prefix) {
            try fm.removeItem(at: directory.appendingPathComponent(name))
        }
        if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
        if fm.fileExists(atPath: url.path + ".bak") { try fm.removeItem(atPath: url.path + ".bak") }
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }

    private static func posixError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
