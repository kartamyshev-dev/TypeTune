import CryptoKit
import Foundation

/// T9.1: a model the app can download and use. `sha256` and `size` are those of the file at the pinned `url`
/// (`scripts/fetch-model.sh` pins the same revision and hash).
public struct ModelSpec: Sendable, Equatable {
    public let id: String
    public let fileName: String
    public let url: URL
    public let sha256: String
    public let size: Int64

    public init(id: String, fileName: String, url: URL, sha256: String, size: Int64) {
        (self.id, self.fileName, self.url, self.sha256, self.size) = (id, fileName, url, sha256, size)
    }
}

/// The models the app offers. The revisions and hashes are those of `scripts/fetch-model.sh`; the sizes are those of the
/// files in `.models` that match the hashes. Change them together.
public enum ModelCatalog {
    public static let all: [ModelSpec] = [
        make("0.8B", revision: "0adcee13f1a32c38fdbdb93e21d57e76b5640836",
             sha256: "9acb4d284d936bb7f03e618d79f10bc002a4c2087c785b69e696ff7205fffc43", size: 529_297_792),
        make("2B", revision: "209c5e51cc8ceee9b70facbcf36c57d7968ba543",
             sha256: "e3daa3f6e5ed8de264fc6e4128713ae1eb0c2649ad69b83f97bfc6a6ddca3da8", size: 1_274_397_056)
    ]
    /// The model the app starts with when the owner has not chosen one.
    public static let preferred = "0.8B"

    /// Decision 59: the model that corrects whole phrases, beside the chosen one. Apache-2.0.
    public static let phrase = ModelSpec(
        id: "Gemma 4 E2B", fileName: "gemma-4-E2B-it-Q4_K_M.gguf",
        url: URL(string: "https://huggingface.co/unsloth/gemma-4-E2B-it-GGUF/resolve/0314792d7f1f7e229411f620751375812bb9faf2/gemma-4-E2B-it-Q4_K_M.gguf")!,
        sha256: "740185b21d22ceb83a11c3aa62ad5842ef32c70f6096d756bbee85a1e4ec34b8", size: 3_106_738_272)

    public static func spec(id: String) -> ModelSpec? { all.first { $0.id == id } }

    private static func make(_ id: String, revision: String, sha256: String, size: Int64) -> ModelSpec {
        let name = "Qwen3.5-\(id)-Base.i1-Q4_K_M.gguf"
        return ModelSpec(id: id, fileName: name,
                         url: URL(string: "https://huggingface.co/mradermacher/Qwen3.5-\(id)-Base-i1-GGUF/resolve/\(revision)/\(name)")!,
                         sha256: sha256, size: size)
    }
}

/// Where a model file to load comes from.
public enum ModelSource: Sendable, Equatable {
    /// `~/Library/Application Support/TypeTune/Models`: what the app downloaded.
    case store(URL)
    /// `<bundle>/../../.models`: the developer's copy, used only when the store has no such model.
    case development(URL)

    public var url: URL {
        switch self {
        case .store(let url), .development(let url): url
        }
    }
}

/// T9.1: the folder of downloaded models. A model is its file under its final name and of the exact size; a download
/// goes to `<name>.part` and is renamed over only after its hash was checked, so a part is never loaded. Nothing is
/// created by the reading calls.
public struct ModelStore: Sendable {
    public enum Status: Sendable, Equatable {
        case missing
        /// A download that stopped; it is resumed, never used.
        case partial(bytes: Int64)
        /// The final file is there but its size is not the model's.
        case damaged
        case ready
    }

    public let root: URL

    public init(root: URL) { self.root = root }

    /// `~/Library/Application Support/TypeTune/Models`, or `<TYPETUNE_SANDBOX>/Models` when the variable is set
    /// (synthetic runs never touch the owner's folder). An empty `TYPETUNE_SANDBOX` gives nil: no store at all.
    public static func location(environment: [String: String], home: URL) -> URL? {
        if let sandbox = environment["TYPETUNE_SANDBOX"] {
            guard !sandbox.isEmpty else { return nil }
            return URL(fileURLWithPath: sandbox, isDirectory: true).appendingPathComponent("Models", isDirectory: true)
        }
        return home.appendingPathComponent("Library/Application Support/TypeTune/Models", isDirectory: true)
    }

    /// The developer's folder next to the build: `<bundle>/../../.models`.
    public static func developmentDirectory(bundle: URL) -> URL {
        bundle.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".models", isDirectory: true)
    }

    public func url(for spec: ModelSpec) -> URL { root.appendingPathComponent(spec.fileName) }
    public func partialURL(for spec: ModelSpec) -> URL { root.appendingPathComponent(spec.fileName + ".part") }

    public func status(_ spec: ModelSpec) -> Status {
        if let size = Self.size(of: url(for: spec)) { return size == spec.size ? .ready : .damaged }
        if let bytes = Self.size(of: partialURL(for: spec)) { return .partial(bytes: bytes) }
        return .missing
    }

    /// The whole file against the hash: after a download and when the owner asks. Reading 0.5 to 1.3 GB, not for every start.
    public func verify(_ spec: ModelSpec) -> Bool {
        status(spec) == .ready && Self.sha256(of: url(for: spec)) == spec.sha256
    }

    /// The file to load: the store's, else the development folder's, else nil. A development file is taken by name and
    /// size, as a store file is.
    public func resolve(_ spec: ModelSpec, development: URL?) -> ModelSource? {
        if status(spec) == .ready { return .store(url(for: spec)) }
        guard let development else { return nil }
        let file = development.appendingPathComponent(spec.fileName)
        return Self.size(of: file) == spec.size ? .development(file) : nil
    }

    /// One source per model that can be loaded now, in the catalog's order.
    public func candidates(in specs: [ModelSpec], development: URL?) -> [ModelSource] {
        specs.compactMap { resolve($0, development: development) }
    }

    static func size(of url: URL) -> Int64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular else { return nil }
        return (attributes[.size] as? NSNumber)?.int64Value
    }

    /// Streamed, 1 MiB at a time. Nil when the file cannot be read.
    static func sha256(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hash = SHA256()
        while true {
            // `read(upToCount:)` gives nil, not empty data, at the end of the file.
            let chunk: Data?
            do { chunk = try handle.read(upToCount: 1 << 20) } catch { return nil }
            guard let chunk, !chunk.isEmpty else { break }
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// The owner's choice of model, kept in `defaults` under `key`. A stored id that is no longer available gives way to
/// the first model that is.
public enum ModelChoice {
    public static let key = "modelChoice.v1"

    /// `preferred`: the model to start with when nothing is stored (the catalog's `preferred`).
    public static func pick(stored: String?, available: [ModelSpec], preferred: String? = nil) -> ModelSpec? {
        if let stored, !stored.isEmpty, let found = available.first(where: { $0.id == stored }) { return found }
        if let preferred, let found = available.first(where: { $0.id == preferred }) { return found }
        return available.first
    }
}

extension ModelChoice {
    public static let fileKey = "modelFile.v1"

    public enum Remembered: Sendable, Equatable {
        case catalog(String)
        case file(URL)
        case none
    }

    /// What the owner chose last: a catalog model by id, or a file of their own by path. A file wins when both were set.
    public static func remembered(in defaults: UserDefaults) -> Remembered {
        if let path = defaults.string(forKey: fileKey), !path.isEmpty { return .file(URL(fileURLWithPath: path)) }
        if let id = defaults.string(forKey: key), !id.isEmpty { return .catalog(id) }
        return .none
    }

    /// Kept by the menu command that chooses a model, not by every `selectModel`: the checks and the driver call that.
    /// - known: the files of the catalog's models that are found by themselves at the next start. A file of the same name elsewhere is remembered by its path.
    public static func remember(_ url: URL, specs: [ModelSpec], known: [URL], in defaults: UserDefaults) {
        if known.contains(url), let spec = specs.first(where: { $0.fileName == url.lastPathComponent }) {
            defaults.set(spec.id, forKey: key)
            defaults.removeObject(forKey: fileKey)
        } else {
            defaults.set(url.path, forKey: fileKey)
            defaults.removeObject(forKey: key)
        }
    }
}
