import CryptoKit
import Decisions
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private struct ModelStoreFailure: Error { let failed: [String] }

/// T9.1: where the models live, the download with a hash check, the owner's choice. Files only in a new directory of
/// `FileManager.temporaryDirectory`; the downloader is a stand-in, no network.
/// All assertions run; failures are listed.
private final class StandInDownloader: ModelDownloader, @unchecked Sendable {
    let content: Data
    /// Stop after this many bytes of the file (a dropped connection), once.
    var dropAt: Int?
    /// Serve these bytes instead of the content (a wrong file).
    var corrupt = false
    /// Ignore the offset and send the file from the start (a server without ranges).
    var ignoresRange = false
    private(set) var offsets: [Int64] = []
    private(set) var urls: [URL] = []

    init(_ content: Data) { self.content = content }

    struct Dropped: Error {}

    func fetch(_ url: URL, into file: URL, from offset: Int64, progress: @Sendable (Int64) -> Void) async throws {
        offsets.append(offset)
        urls.append(url)
        var start = Int(offset)
        if ignoresRange { start = 0; try Data().write(to: file) }
        var data = content
        if corrupt { data[data.count / 2] ^= 0xFF }
        let end = dropAt.map { min($0, data.count) } ?? data.count
        dropAt = nil
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(start))
        try handle.write(contentsOf: data[start..<end])
        progress(Int64(end))
        if end < data.count { throw Dropped() }
    }
}

private final class StateLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [ModelInstaller.State] = []
    func add(_ state: ModelInstaller.State) { lock.withLock { items.append(state) } }
    var all: [ModelInstaller.State] { lock.withLock { items } }
}

func checkModelStore() async throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("TypeTuneChecks-models-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    func fresh(_ name: String) -> ModelStore { ModelStore(root: root.appendingPathComponent(name, isDirectory: true)) }
    func hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    // SHA-256 of "abc" is a published vector, not computed here.
    check(hex(Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "sha vector")

    let content = Data((0..<5000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
    let spec = ModelSpec(id: "test", fileName: "Test-Q4.gguf", url: URL(string: "https://example.invalid/Test-Q4.gguf")!,
                         sha256: hex(content), size: Int64(content.count))

    // Catalog: the two models of `scripts/fetch-model.sh`, hashes and sizes from there and from the files.
    check(ModelCatalog.all.map(\.id) == ["0.8B", "2B"], "catalog ids")
    check(ModelCatalog.spec(id: "0.8B")?.sha256 == "9acb4d284d936bb7f03e618d79f10bc002a4c2087c785b69e696ff7205fffc43",
          "0.8B hash")
    check(ModelCatalog.spec(id: "2B")?.sha256 == "e3daa3f6e5ed8de264fc6e4128713ae1eb0c2649ad69b83f97bfc6a6ddca3da8",
          "2B hash")
    check(ModelCatalog.spec(id: "0.8B")?.size == 529_297_792 && ModelCatalog.spec(id: "2B")?.size == 1_274_397_056, "sizes")
    check(ModelCatalog.all.allSatisfy { $0.url.scheme == "https" && $0.url.absoluteString.contains("/resolve/") &&
        $0.url.lastPathComponent == $0.fileName && $0.fileName == "Qwen3.5-\($0.id)-Base.i1-Q4_K_M.gguf" }, "catalog urls")
    check(ModelCatalog.spec(id: "4B") == nil, "unknown id")

    // Places.
    let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
    check(ModelStore.location(environment: [:], home: home)?.path ==
          "/Users/someone/Library/Application Support/TypeTune/Models", "default location")
    check(ModelStore.location(environment: ["TYPETUNE_SANDBOX": "/tmp/sb"], home: home)?.path == "/tmp/sb/Models",
          "sandbox location")
    check(ModelStore.location(environment: ["TYPETUNE_SANDBOX": ""], home: home) == nil, "empty sandbox: no store")
    let a = fresh("a")
    check(a.url(for: spec).lastPathComponent == "Test-Q4.gguf" &&
          a.partialURL(for: spec).lastPathComponent == "Test-Q4.gguf.part" &&
          a.partialURL(for: spec).deletingLastPathComponent() == a.url(for: spec).deletingLastPathComponent(), "file names")
    check(a.status(spec) == .missing, "nothing yet")
    check(a.resolve(spec, development: nil) == nil, "nothing to use")

    // A full download: hash checked, atomic, progress reported, the part is gone.
    let down = StandInDownloader(content)
    let log = StateLog()
    let installed = try await ModelInstaller.install(spec, into: a, downloader: down) { log.add($0) }
    check(installed == a.url(for: spec) && a.status(spec) == .ready, "installed and ready")
    check(!fm.fileExists(atPath: a.partialURL(for: spec).path), "no part left")
    check((try? Data(contentsOf: installed)) == content, "content intact")
    check(down.offsets == [0] && down.urls == [spec.url], "one request from zero to the catalog url")
    let states = log.all
    check(states.last == .ready && states.contains(.verifying) &&
          states.contains(where: { if case .downloading(_, let total) = $0 { total == spec.size } else { false } }), "states")
    check(a.resolve(spec, development: nil) == .store(installed), "resolves to the store")
    // Already there: no second download.
    _ = try await ModelInstaller.install(spec, into: a, downloader: down) { _ in }
    check(down.offsets.count == 1, "ready model is not fetched again")

    // A dropped connection leaves a part that is never used; the next call resumes from its end.
    let b = fresh("b")
    let drop = StandInDownloader(content)
    drop.dropAt = 1234
    do {
        _ = try await ModelInstaller.install(spec, into: b, downloader: drop) { _ in }
        check(false, "a dropped download must throw")
    } catch {}
    check(b.status(spec) == .partial(bytes: 1234), "part of 1234 bytes")
    check(b.resolve(spec, development: nil) == nil, "a part is not a model")
    _ = try await ModelInstaller.install(spec, into: b, downloader: drop) { _ in }
    check(drop.offsets == [0, 1234] && b.status(spec) == .ready, "resumed from the end of the part")
    check((try? Data(contentsOf: b.url(for: spec))) == content, "resumed file intact")

    // A server that ignores the range still gives a good file (the hash decides, not the offset).
    let c = fresh("c")
    let ranged = StandInDownloader(content)
    ranged.dropAt = 700
    _ = try? await ModelInstaller.install(spec, into: c, downloader: ranged) { _ in }
    ranged.ignoresRange = true
    _ = try await ModelInstaller.install(spec, into: c, downloader: ranged) { _ in }
    check(c.status(spec) == .ready && (try? Data(contentsOf: c.url(for: spec))) == content, "server without ranges")

    // A wrong file never becomes the model, and a damaged part is thrown away, then tried once from zero.
    let d = fresh("d")
    let bad = StandInDownloader(content)
    bad.corrupt = true
    do {
        _ = try await ModelInstaller.install(spec, into: d, downloader: bad) { _ in }
        check(false, "a wrong hash must throw")
    } catch let error as ModelInstaller.Failure {
        check(error == .hashMismatch, "hash mismatch is named")
    }
    check(d.status(spec) == .missing && !fm.fileExists(atPath: d.partialURL(for: spec).path), "wrong file removed")
    check(bad.offsets == [0, 0], "one retry from zero after a bad hash")

    // A part from an earlier broken resume: bad hash after resume, restart from zero succeeds.
    let e = fresh("e")
    try fm.createDirectory(at: e.root, withIntermediateDirectories: true)
    try Data(repeating: 0x55, count: 100).write(to: e.partialURL(for: spec))
    let good = StandInDownloader(content)
    _ = try await ModelInstaller.install(spec, into: e, downloader: good) { _ in }
    check(good.offsets == [100, 0] && e.status(spec) == .ready, "garbage part: resume, mismatch, restart, ready")

    // A part longer than the file is not resumed.
    let f = fresh("f")
    try fm.createDirectory(at: f.root, withIntermediateDirectories: true)
    try Data(repeating: 1, count: content.count + 10).write(to: f.partialURL(for: spec))
    let longer = StandInDownloader(content)
    _ = try await ModelInstaller.install(spec, into: f, downloader: longer) { _ in }
    check(longer.offsets == [0] && f.status(spec) == .ready, "too long part starts again")

    // A final file of the wrong size (a copy cut short) is not used; the download replaces it atomically.
    let g = fresh("g")
    try fm.createDirectory(at: g.root, withIntermediateDirectories: true)
    try content.prefix(10).write(to: g.url(for: spec))
    check(g.status(spec) == .damaged && g.resolve(spec, development: nil) == nil, "short final file is not used")
    _ = try await ModelInstaller.install(spec, into: g, downloader: StandInDownloader(content)) { _ in }
    check(g.status(spec) == .ready && (try? Data(contentsOf: g.url(for: spec))) == content, "replaced by a good file")
    // Same size, other bytes: only the full check sees it.
    var flipped = content
    flipped[10] ^= 1
    try flipped.write(to: g.url(for: spec))
    check(g.status(spec) == .ready && !(g.verify(spec)), "verify catches what the size cannot")

    // Failure of the downloader after a good part leaves the old good file alone.
    let h = fresh("h")
    _ = try await ModelInstaller.install(spec, into: h, downloader: StandInDownloader(content)) { _ in }
    try Data("junk".utf8).write(to: h.partialURL(for: spec))
    check(h.status(spec) == .ready, "a ready model beats a stray part")

    // Choice of the source: store first, `.models` for development, nothing otherwise.
    let dev = root.appendingPathComponent("dev", isDirectory: true)
    try fm.createDirectory(at: dev, withIntermediateDirectories: true)
    try content.write(to: dev.appendingPathComponent(spec.fileName))
    check(fresh("i").resolve(spec, development: dev) == .development(dev.appendingPathComponent(spec.fileName)),
          "development folder when the store has none")
    check(a.resolve(spec, development: dev) == .store(a.url(for: spec)), "the store wins over development")
    check(fresh("j").resolve(spec, development: dev.appendingPathComponent("nope")) == nil, "missing development folder")
    check(ModelStore.developmentDirectory(bundle: URL(fileURLWithPath: "/repo/dist/TypeTune.app")).path == "/repo/.models",
          "development folder is <bundle>/../../.models")
    check(ModelStore.developmentDirectory(bundle: URL(fileURLWithPath: "/Applications/TypeTune.app")).path == "/.models",
          "from Applications the folder does not exist, which is fine")
    check(fresh("k").candidates(in: ModelCatalog.all, development: nil).isEmpty, "no candidates in an empty store")
    let both = fresh("l")
    _ = try await ModelInstaller.install(spec, into: both, downloader: StandInDownloader(content)) { _ in }
    check(both.candidates(in: [spec], development: dev) == [.store(both.url(for: spec))], "one candidate per model")

    // The owner's choice.
    let small = spec
    let large = ModelSpec(id: "big", fileName: "Big.gguf", url: spec.url, sha256: spec.sha256, size: spec.size)
    check(ModelChoice.key == "modelChoice.v1", "defaults key")
    check(ModelChoice.pick(stored: "big", available: [small, large])?.id == "big", "stored choice kept")
    check(ModelChoice.pick(stored: "big", available: [small])?.id == "test", "stored choice gone: first available")
    check(ModelChoice.pick(stored: nil, available: [large, small])?.id == "big", "no choice: first available")
    check(ModelChoice.pick(stored: nil, available: []) == nil, "no model: nil")
    check(ModelChoice.pick(stored: "", available: [small])?.id == "test", "empty stored value")
    check(ModelChoice.pick(stored: nil, available: [small], preferred: "test")?.id == "test", "preferred default")
    check(ModelChoice.pick(stored: nil, available: [large, small], preferred: "test")?.id == "test", "preferred beats order")

    // Import: a copy into `.part`, the hash on the copy, a rename; the source is left alone.
    let src = root.appendingPathComponent("src", isDirectory: true)
    try fm.createDirectory(at: src, withIntermediateDirectories: true)
    let srcFile = src.appendingPathComponent("Test-Q4.gguf")
    try content.write(to: srcFile)
    let m1 = fresh("m1")
    let copied = try ModelImport.install(spec, from: srcFile, into: m1)
    check(copied == .copied(m1.url(for: spec)) && m1.status(spec) == .ready && m1.verify(spec), "import copies and verifies")
    check((try? Data(contentsOf: srcFile)) == content && fm.fileExists(atPath: srcFile.path), "import leaves the source")
    check(!fm.fileExists(atPath: m1.partialURL(for: spec).path), "import leaves no part")
    check(try ModelImport.install(spec, from: srcFile, into: m1) == .alreadyThere, "import of a model that is there")
    // Same size, other bytes: refused, nothing under the final name, no part.
    let wrong = src.appendingPathComponent("Wrong.gguf")
    try flipped.write(to: wrong)
    let m2 = fresh("m2")
    check(try ModelImport.install(spec, from: wrong, into: m2) == .refused, "wrong hash is refused")
    check(m2.status(spec) == .missing && !fm.fileExists(atPath: m2.partialURL(for: spec).path) &&
          !fm.fileExists(atPath: m2.url(for: spec).path), "refused import leaves nothing")
    check((try? Data(contentsOf: wrong)) == flipped, "refused import leaves the source")
    // A refusal does not touch a damaged final file's neighbours, and a good copy replaces a short final file.
    let m3 = fresh("m3")
    try fm.createDirectory(at: m3.root, withIntermediateDirectories: true)
    try content.prefix(10).write(to: m3.url(for: spec))
    check(try ModelImport.install(spec, from: srcFile, into: m3) == .copied(m3.url(for: spec)) && m3.verify(spec),
          "import replaces a short final file")
    // Missing source, a source of another size, a link.
    check(try ModelImport.install(spec, from: src.appendingPathComponent("nope.gguf"), into: fresh("m4")) == .absent, "missing source")
    let short = src.appendingPathComponent("Short.gguf")
    try content.prefix(100).write(to: short)
    let m5 = fresh("m5")
    check(try ModelImport.install(spec, from: short, into: m5) == .absent && !fm.fileExists(atPath: m5.root.path),
          "other size: nothing done, no folder made")
    let link = src.appendingPathComponent("Link.gguf")
    try fm.createSymbolicLink(at: link, withDestinationURL: srcFile)
    check(try ModelImport.install(spec, from: link, into: fresh("m6")) == .absent, "a link is not a source")
    // A stale part from an earlier run is replaced, not extended.
    let m7 = fresh("m7")
    try fm.createDirectory(at: m7.root, withIntermediateDirectories: true)
    try Data(repeating: 9, count: 77).write(to: m7.partialURL(for: spec))
    check(try ModelImport.install(spec, from: srcFile, into: m7) == .copied(m7.url(for: spec)) && m7.verify(spec), "stale part replaced")

    // Identify a file the owner picked.
    check(ModelImport.identify(srcFile, in: [spec]) == spec, "identify by size and hash")
    check(ModelImport.identify(wrong, in: [spec]) == nil, "same size, other hash: not identified")
    check(ModelImport.identify(short, in: [spec]) == nil, "other size: not identified")

    // Migration from the development folder: the first start with an empty store copies one model.
    let bigContent = Data((0..<7000).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 5) })
    let bigSpec = ModelSpec(id: "big", fileName: "Big.gguf", url: spec.url, sha256: hex(bigContent), size: Int64(bigContent.count))
    let devDir = root.appendingPathComponent("dev2", isDirectory: true)
    try fm.createDirectory(at: devDir, withIntermediateDirectories: true)
    try content.write(to: devDir.appendingPathComponent(spec.fileName))
    try bigContent.write(to: devDir.appendingPathComponent(bigSpec.fileName))
    let n1 = fresh("n1")
    let moved = try ModelImport.migrate(into: n1, development: devDir, specs: [spec, bigSpec], stored: nil, preferred: "test")
    check(moved == spec && n1.status(spec) == .ready && n1.status(bigSpec) == .missing, "migrates the preferred model only")
    check(fm.fileExists(atPath: devDir.appendingPathComponent(spec.fileName).path) &&
          fm.fileExists(atPath: devDir.appendingPathComponent(bigSpec.fileName).path), "development folder untouched")
    check(try ModelImport.migrate(into: n1, development: devDir, specs: [spec, bigSpec], stored: nil, preferred: "test") == nil,
          "a store with a model is left alone")
    let n2 = fresh("n2")
    check(try ModelImport.migrate(into: n2, development: devDir, specs: [spec, bigSpec], stored: "big", preferred: "test") == bigSpec &&
          n2.status(bigSpec) == .ready && n2.status(spec) == .missing, "migrates the stored choice")
    check(try ModelImport.migrate(into: fresh("n3"), development: nil, specs: [spec], stored: nil, preferred: nil) == nil, "no development folder")
    check(try ModelImport.migrate(into: fresh("n4"), development: devDir.appendingPathComponent("nope"), specs: [spec], stored: nil,
                                  preferred: nil) == nil, "missing development folder")
    // A development file with the right size and the wrong bytes is never put in the store.
    let badDev = root.appendingPathComponent("dev3", isDirectory: true)
    try fm.createDirectory(at: badDev, withIntermediateDirectories: true)
    try flipped.write(to: badDev.appendingPathComponent(spec.fileName))
    let n5 = fresh("n5")
    check(try ModelImport.migrate(into: n5, development: badDev, specs: [spec], stored: nil, preferred: nil) == nil &&
          n5.status(spec) == .missing && !fm.fileExists(atPath: n5.partialURL(for: spec).path), "wrong hash is not migrated")
    // The stored choice is not there: falls back to what is.
    let n6 = fresh("n6")
    check(try ModelImport.migrate(into: n6, development: devDir, specs: [spec], stored: "big", preferred: nil) == spec, "choice not in the folder")

    // Remembering the choice.
    let suite = "TypeTuneChecks-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    check(ModelChoice.remembered(in: defaults) == .none, "nothing remembered")
    let known = [URL(fileURLWithPath: "/x/\(large.fileName)"), URL(fileURLWithPath: "/y/\(small.fileName)")]
    ModelChoice.remember(known[0], specs: [small, large], known: known, in: defaults)
    check(ModelChoice.remembered(in: defaults) == .catalog("big"), "a catalog model is remembered by id")
    check(defaults.string(forKey: ModelChoice.key) == "big", "under the choice key")
    let own = URL(fileURLWithPath: "/Users/someone/own.gguf")
    ModelChoice.remember(own, specs: [small, large], known: known, in: defaults)
    check(ModelChoice.remembered(in: defaults) == .file(own) && defaults.string(forKey: ModelChoice.key) == nil,
          "a file of their own replaces the id")
    let same = URL(fileURLWithPath: "/downloads/\(small.fileName)")
    ModelChoice.remember(same, specs: [small, large], known: known, in: defaults)
    check(ModelChoice.remembered(in: defaults) == .file(same), "a file of a catalog model's name in another folder is remembered by its path")
    ModelChoice.remember(known[1], specs: [small, large], known: known, in: defaults)
    check(ModelChoice.remembered(in: defaults) == .catalog("test") && defaults.string(forKey: ModelChoice.fileKey) == nil,
          "a catalog model replaces the file")

    // The real downloader against a stand-in server (URLProtocol): ranges, a server without ranges, errors.
    func session(_ handler: @escaping @Sendable (URLRequest) -> (Int, [String: String], Data)) -> URLSessionModelDownloader {
        StubServer.handler = handler
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubServer.self]
        return URLSessionModelDownloader(configuration: configuration)
    }
    let all = content
    let net = fresh("net")
    let full = session { _ in (200, [:], all) }
    check((try? await ModelInstaller.install(spec, into: net, downloader: full) { _ in }) == net.url(for: spec) && net.verify(spec),
          "real downloader: full body")
    let netPart = fresh("netpart")
    try fm.createDirectory(at: netPart.root, withIntermediateDirectories: true)
    try content.prefix(1000).write(to: netPart.partialURL(for: spec))
    let seenRange = RangeLog()
    let ranged206 = session { request in
        let header = request.value(forHTTPHeaderField: "Range") ?? ""
        seenRange.add(header)
        guard header == "bytes=1000-" else { return (200, [:], all) }
        return (206, ["Content-Range": "bytes 1000-\(all.count - 1)/\(all.count)"], all.dropFirst(1000))
    }
    check((try? await ModelInstaller.install(spec, into: netPart, downloader: ranged206) { _ in }) != nil && netPart.verify(spec) &&
          seenRange.all == ["bytes=1000-"], "real downloader: resumes with a Range request")
    let netIgnore = fresh("netignore")
    try fm.createDirectory(at: netIgnore.root, withIntermediateDirectories: true)
    try content.prefix(1000).write(to: netIgnore.partialURL(for: spec))
    check((try? await ModelInstaller.install(spec, into: netIgnore, downloader: session { _ in (200, [:], all) }) { _ in }) != nil &&
          netIgnore.verify(spec), "real downloader: a server that ignores Range sends the whole file")
    let net404 = fresh("net404")
    var statusCode = 0
    do { _ = try await ModelInstaller.install(spec, into: net404, downloader: session { _ in (404, [:], Data()) }) { _ in } }
    catch let error as URLSessionModelDownloader.BadStatus { statusCode = error.code } catch {}
    check(statusCode == 404 && net404.status(spec) != .ready, "real downloader: an HTTP error is not a model")
    let netBad = fresh("netbad")
    var corruptBody = content
    corruptBody[100] ^= 1
    let wrongBody = corruptBody
    do {
        _ = try await ModelInstaller.install(spec, into: netBad, downloader: session { _ in (200, [:], wrongBody) }) { _ in }
        check(false, "a wrong body must throw")
    } catch let error as ModelInstaller.Failure { check(error == .hashMismatch, "real downloader: wrong bytes fail the hash") }
    check(netBad.status(spec) == .missing, "real downloader: wrong bytes leave nothing")
    let netMisaligned = fresh("netmis")
    try fm.createDirectory(at: netMisaligned.root, withIntermediateDirectories: true)
    try content.prefix(1000).write(to: netMisaligned.partialURL(for: spec))
    // A 206 that starts elsewhere than asked would shift the file: the hash catches it, the retry from zero repairs.
    let shifted = session { request in
        if request.value(forHTTPHeaderField: "Range") != nil {
            return (206, ["Content-Range": "bytes 500-\(all.count - 1)/\(all.count)"], all.dropFirst(500))
        }
        return (200, [:], all)
    }
    check((try? await ModelInstaller.install(spec, into: netMisaligned, downloader: shifted) { _ in }) != nil && netMisaligned.verify(spec),
          "real downloader: a misaligned 206 is not trusted")

    guard failed.isEmpty else { throw ModelStoreFailure(failed: failed) }
    return count
}

private final class RangeLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ value: String) { lock.withLock { items.append(value) } }
    var all: [String] { lock.withLock { items } }
}

/// A server in the process: answers every request with what `handler` returns.
private final class StubServer: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> (Int, [String: String], Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let handler = Self.handler else { client?.urlProtocol(self, didFailWithError: URLError(.unknown)); return }
        let (status, headers, body) = handler(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        // Two pieces, so that the writer sees more than one chunk.
        let half = body.count / 2
        if half > 0 { client?.urlProtocol(self, didLoad: body.prefix(half)) }
        if body.count > half { client?.urlProtocol(self, didLoad: body.dropFirst(half)) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
