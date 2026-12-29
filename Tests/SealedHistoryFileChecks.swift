import CryptoKit
import Decisions
import Foundation

private struct SealedHistoryFileFailure: Error { let failed: [String] }

/// T5.1: typing history on disk, AES-GCM with a key given from outside. Files are written only to a new directory in
/// `FileManager.temporaryDirectory`, removed at the end; the owner's home and keychain are not touched.
/// All assertions run; failures are listed.
func checkSealedHistoryFile() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("TypeTuneChecks-history-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    let directory = root.appendingPathComponent("TypeTune", isDirectory: true)
    let file = SealedHistoryFile(url: directory.appendingPathComponent(SealedHistoryFile.fileName))
    let key = SymmetricKey(size: .bits256)
    func mode(_ url: URL) -> Int? { (try? fm.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int }
    func failure(_ body: () throws -> Any?) -> SealedHistoryFile.Failure? {
        do { _ = try body(); return nil } catch let error as SealedHistoryFile.Failure { return error } catch { return nil }
    }

    // The format: version, nonce, ciphertext, tag.
    let plain = Data("привет".utf8)
    let sealed = try SealedHistoryFile.seal(plain, key: key)
    check(sealed.first == SealedHistoryFile.version && SealedHistoryFile.version == 1, "the first byte is version 1")
    check(sealed.count == 1 + 12 + plain.count + 16, "1 + 12 nonce + ciphertext + 16 tag bytes")
    check(try SealedHistoryFile.unseal(sealed, key: key) == plain, "unseal gives the plaintext back")
    check(try SealedHistoryFile.seal(plain, key: key) != sealed, "a new nonce each time")
    check(sealed.range(of: plain) == nil, "the plaintext is not in the sealed bytes")

    // A missing file is not an error.
    check(try file.read(key: key) == nil, "no file yet: nil")

    // Round trip; nothing readable in the file.
    let phrase = "Секретная фраза для проверки шифрования истории"
    let wednesday = Date(timeIntervalSince1970: 1_797_444_000)
    var history = TypingHistory()
    history.record(phrase, app: "com.apple.TextEdit", field: .text, at: wednesday)
    history.record("почему сборка падает только на Mac, объясни", app: "dev.herdr.app", field: .terminal, at: wednesday)
    try file.write(history, key: key)
    let bytes = try Data(contentsOf: file.url)
    let opened = try SealedHistoryFile.unseal(bytes, key: key)
    check(opened.range(of: Data(phrase.utf8)) != nil, "the phrase is inside once unsealed")
    check(bytes.range(of: Data(phrase.utf8)) == nil, "no phrase bytes in the file")
    check(bytes.range(of: Data("Секретная".utf8)) == nil && bytes.range(of: Data("сборка".utf8)) == nil,
          "no word of it either")
    check(bytes.range(of: Data("com.apple.TextEdit".utf8)) == nil && bytes.range(of: Data("dev.herdr.app".utf8)) == nil
          && bytes.range(of: Data("terminal".utf8)) == nil, "no app or field in the file")
    check(try file.read(key: key) == history, "read gives the same history back")

    // Permissions and an atomic replace.
    check(mode(file.url) == 0o600, "the file is 0600")
    check(mode(directory) == 0o700, "a new directory is 0700")
    try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.url.path)
    history.record("Вторая запись появилась после первой записи", app: "com.apple.TextEdit", field: .text, at: wednesday)
    try file.write(history, key: key)
    check(mode(file.url) == 0o600, "a rewrite is 0600 again")
    check(try file.read(key: key)?.entries.count == 3, "the rewrite is read back")
    check((try? fm.contentsOfDirectory(atPath: directory.path)) == [SealedHistoryFile.fileName],
          "no temporary file is left")

    // Tampering is an error, never garbage.
    let good = try Data(contentsOf: file.url)
    func tampered(_ change: (inout Data) -> Void) -> SealedHistoryFile.Failure? {
        var data = good
        change(&data)
        try? data.write(to: file.url)
        return failure { try file.read(key: key) }
    }
    check(tampered { $0[0] = 2 } == .unsupportedVersion(2), "another version")
    check(tampered { $0[1] ^= 0x01 } == .damaged, "a nonce byte")
    check(tampered { $0[13 + 5] ^= 0x80 } == .damaged, "a ciphertext byte")
    check(tampered { $0[$0.count - 1] ^= 0x01 } == .damaged, "a tag byte")
    check(tampered { $0.removeLast() } == .damaged, "a cut file")
    check(tampered { $0 = $0.prefix(20) } == .damaged, "shorter than nonce and tag")
    check(tampered { $0 = Data() } == .damaged, "an empty file")
    try? good.write(to: file.url)
    check(failure { try file.read(key: SymmetricKey(size: .bits256)) } == .damaged, "another key")
    let notJSON = try SealedHistoryFile.seal(Data("not a history".utf8), key: key)
    try? notJSON.write(to: file.url)
    check(failure { try file.read(key: key) } == .damaged, "sealed bytes that are not a history")

    // «Очистить историю» erases the file and anything left from an interrupted write.
    try good.write(to: file.url)
    let leftover = directory.appendingPathComponent(".\(SealedHistoryFile.fileName).interrupted")
    try Data([1, 2, 3]).write(to: leftover)
    try file.erase()
    check(!fm.fileExists(atPath: file.url.path) && !fm.fileExists(atPath: leftover.path), "erase removes the file")
    check(try file.read(key: key) == nil, "after erase: nil")
    check(failure { try file.erase() } == nil && fm.fileExists(atPath: directory.path), "erase twice is fine")

    // The path: the sandbox first, so synthetic runs never write the real history.
    let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
    check(SealedHistoryFile.location(environment: [:], home: home)?.path ==
          "/Users/someone/Library/Application Support/TypeTune/TypingHistory.sealed", "the default path")
    check(SealedHistoryFile.location(environment: ["TYPETUNE_SANDBOX": "/tmp/app-check/sandbox"], home: home)?.path ==
          "/tmp/app-check/sandbox/TypingHistory.sealed", "the sandbox path")
    check(SealedHistoryFile.location(environment: ["TYPETUNE_SANDBOX": ""], home: home) == nil,
          "an empty sandbox: no history at all")
    check(SealedHistoryFile.location(environment: ["HOME": "/Users/other"], home: home)?.path.hasPrefix("/Users/someone/")
          == true, "other variables do not matter")

    if !failed.isEmpty { throw SealedHistoryFileFailure(failed: failed) }
    return count
}
