import Foundation

/// T9.1: a model file that is already on this Mac goes into the store: copied to `<name>.part`, hashed there, and
/// renamed over the final name only when the SHA-256 is the catalog's. The source is never changed or removed.
public enum ModelImport {
    public enum Outcome: Sendable, Equatable {
        case copied(URL)
        /// The store already has this model.
        case alreadyThere
        /// No such file, or not of the model's size: nothing was done.
        case absent
        /// The size matched, the hash did not: the part was removed, the store is as it was.
        case refused
    }

    public static func install(_ spec: ModelSpec, from source: URL, into store: ModelStore) throws -> Outcome {
        let fm = FileManager.default
        if store.status(spec) == .ready { return .alreadyThere }
        // `size(of:)` is nil for a link: a link is not a source.
        guard ModelStore.size(of: source) == spec.size else { return .absent }
        do { try fm.createDirectory(at: store.root, withIntermediateDirectories: true) } catch { throw ModelInstaller.Failure.cannotCreateFolder }
        let part = store.partialURL(for: spec)
        let final = store.url(for: spec)
        try? fm.removeItem(at: part)
        // On APFS this is a clone: no second copy of the bytes until one of them changes.
        try fm.copyItem(at: source, to: part)
        guard ModelStore.size(of: part) == spec.size, ModelStore.sha256(of: part) == spec.sha256 else {
            try? fm.removeItem(at: part)
            return .refused
        }
        if fm.fileExists(atPath: final.path) { _ = try fm.replaceItemAt(final, withItemAt: part) }
        else { try fm.moveItem(at: part, to: final) }
        return .copied(final)
    }

    /// The catalog's model that a file of this size and hash is, or nil. A file of a known size with another hash is nil too.
    public static func identify(_ file: URL, in specs: [ModelSpec]) -> ModelSpec? {
        guard let size = ModelStore.size(of: file) else { return nil }
        let sized = specs.filter { $0.size == size }
        guard !sized.isEmpty, let hash = ModelStore.sha256(of: file) else { return nil }
        return sized.first { $0.sha256 == hash }
    }

    /// First start with an empty store: copies one model from the development folder (`<bundle>/../../.models`): the
    /// stored choice if it is there, else `preferred`, else the first. Not both models. Nil when the store has a model
    /// already, when there is nothing to copy or when the copy was refused.
    public static func migrate(into store: ModelStore, development: URL?, specs: [ModelSpec], stored: String?,
                               preferred: String?) throws -> ModelSpec? {
        guard let development, !specs.contains(where: { store.status($0) == .ready }) else { return nil }
        let there = specs.filter { ModelStore.size(of: development.appendingPathComponent($0.fileName)) == $0.size }
        guard let pick = ModelChoice.pick(stored: stored, available: there, preferred: preferred) else { return nil }
        guard case .copied = try install(pick, from: development.appendingPathComponent(pick.fileName), into: store) else { return nil }
        return pick
    }
}
