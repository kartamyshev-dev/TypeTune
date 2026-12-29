import Foundation

/// T9.1: gets bytes of a file into `file` starting at `offset`. The real one (URLSession, a `Range` request) lives in the
/// app; the checks give a stand-in. Contract: the bytes from `offset` on are written at `offset` of `file`; a server that
/// cannot resume sends the whole file and the downloader writes it from the start (truncating). Either way the hash decides.
public protocol ModelDownloader: Sendable {
    func fetch(_ url: URL, into file: URL, from offset: Int64, progress: @Sendable (Int64) -> Void) async throws
}

/// T9.1: download by command with the hash checked. The state of one call goes to `progress`.
public enum ModelInstaller {
    public enum State: Sendable, Equatable {
        case downloading(received: Int64, total: Int64)
        case verifying
        case ready
    }

    public enum Failure: Error, Equatable {
        /// The finished file is not the pinned one. It is removed; one retry from zero was made already.
        case hashMismatch
        case cannotCreateFolder
    }

    /// Download `spec` into `store`, resuming a part, and return the file's URL. A ready model is returned as it is. The
    /// final name appears only by an atomic rename of a file whose SHA-256 matched. A failed or cancelled download leaves
    /// its part for the next call. A part longer than the model is dropped; a part that gives a wrong hash is dropped and
    /// the download starts again from zero once; a second wrong hash throws `hashMismatch`.
    public static func install(_ spec: ModelSpec, into store: ModelStore, downloader: ModelDownloader,
                               progress: @Sendable (State) -> Void) async throws -> URL {
        let fm = FileManager.default
        let final = store.url(for: spec)
        let part = store.partialURL(for: spec)
        if store.status(spec) == .ready { progress(.ready); return final }
        do { try fm.createDirectory(at: store.root, withIntermediateDirectories: true) } catch { throw Failure.cannotCreateFolder }
        var attempts = 0
        while true {
            attempts += 1
            var offset = ModelStore.size(of: part) ?? 0
            if offset > spec.size { try? fm.removeItem(at: part); offset = 0 }
            if offset == 0 { guard fm.createFile(atPath: part.path, contents: nil) else { throw Failure.cannotCreateFolder } }
            progress(.downloading(received: offset, total: spec.size))
            if offset < spec.size {
                try await downloader.fetch(spec.url, into: part, from: offset) { progress(.downloading(received: $0, total: spec.size)) }
            }
            try Task.checkCancellation()
            progress(.verifying)
            if ModelStore.size(of: part) == spec.size, ModelStore.sha256(of: part) == spec.sha256 {
                if fm.fileExists(atPath: final.path) {
                    _ = try fm.replaceItemAt(final, withItemAt: part)
                } else {
                    try fm.moveItem(at: part, to: final)
                }
                progress(.ready)
                return final
            }
            try? fm.removeItem(at: part)
            if attempts >= 2 { throw Failure.hashMismatch }
        }
    }
}
