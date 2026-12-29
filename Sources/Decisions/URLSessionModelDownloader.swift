import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// T9.1: the real `ModelDownloader`: one URLSession request, a `Range` header when resuming, the body written where the
/// response says it starts. The hash, not this class, decides whether the file is the model.
public final class URLSessionModelDownloader: ModelDownloader, @unchecked Sendable {
    public struct BadStatus: Error, Equatable { public let code: Int }

    private enum Event { case response(status: Int, contentRange: String?), data(Data) }

    private final class Receiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let events: AsyncThrowingStream<Event, Error>.Continuation
        init(_ events: AsyncThrowingStream<Event, Error>.Continuation) { self.events = events }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            let http = response as? HTTPURLResponse
            events.yield(.response(status: http?.statusCode ?? 200, contentRange: http?.value(forHTTPHeaderField: "Content-Range")))
            completionHandler(.allow)
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) { events.yield(.data(data)) }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error { events.finish(throwing: error) } else { events.finish() }
        }
    }

    private let configuration: URLSessionConfiguration

    public init(configuration: URLSessionConfiguration = .default) { self.configuration = configuration }

    /// "bytes 1000-4999/5000" gives 1000.
    static func start(ofContentRange value: String?) -> Int64? {
        guard let value, value.hasPrefix("bytes ") else { return nil }
        return Int64(value.dropFirst(6).prefix { $0.isNumber })
    }

    public func fetch(_ url: URL, into file: URL, from offset: Int64, progress: @Sendable (Int64) -> Void) async throws {
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        let (events, continuation) = AsyncThrowingStream<Event, Error>.makeStream()
        let session = URLSession(configuration: configuration, delegate: Receiver(continuation), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: request)
        continuation.onTermination = { _ in task.cancel() }
        task.resume()

        var handle: FileHandle?
        defer { try? handle?.close() }
        var position = offset
        var reported = offset
        do {
            for try await event in events {
                switch event {
                case .response(let status, let range):
                    switch status {
                    case 200:
                        position = 0   // no ranges: the whole file, from the start
                    case 206:
                        guard let start = Self.start(ofContentRange: range), start <= offset else { throw BadStatus(code: 206) }
                        position = start
                    default:
                        throw BadStatus(code: status)
                    }
                    let opened = try FileHandle(forWritingTo: file)
                    if position == 0 { try opened.truncate(atOffset: 0) }
                    try opened.seek(toOffset: UInt64(position))
                    handle = opened
                case .data(let data):
                    guard let handle else { throw BadStatus(code: 0) }
                    try handle.write(contentsOf: data)
                    position += Int64(data.count)
                    if position - reported >= 1 << 20 { reported = position; progress(position) }
                }
            }
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }
        try Task.checkCancellation()
        progress(position)
    }
}
