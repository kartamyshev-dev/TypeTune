import Foundation

/// One question put to another program by its command, off the main thread. It can be called off: what has not begun does not, what runs is stopped.
public final class CommandQuestion: @unchecked Sendable {
    /// Runs `$0 $@` until the input ends: closed by us, or by the system when our app is gone. A program that only draws would stay behind for good otherwise.
    package static let leash = #""$0" "$@" & exec >&-; read -r _; kill -9 $!"#

    private let lock = NSLock()
    private var off = false
    private var stop: (@Sendable () -> Void)?

    public init() {}

    public var isOff: Bool { lock.withLock { off } }

    public func callOff() {
        let stop = lock.withLock {
            off = true
            return self.stop
        }
        stop?()
    }

    /// - until: what has come is enough, and the command is stopped; nil: it is waited for to its end.
    public func run(_ file: URL, _ arguments: [String], limit: Double, until enough: (@Sendable (Data) -> Bool)? = nil) -> Data? {
        guard !isOff, FileManager.default.isExecutableFile(atPath: file.path) else { return nil }
        let process = Process(), out = Pipe(), hold = Pipe(), endless = enough != nil
        (process.executableURL, process.arguments, process.standardOutput, process.standardError) = (file, arguments, out, FileHandle.nullDevice)
        if endless { (process.executableURL, process.arguments, process.standardInput) = (URL(fileURLWithPath: "/bin/sh"), ["-c", Self.leash, file.path] + arguments, hold) }
        guard (try? process.run()) != nil else { return nil }
        let stop = { @Sendable in
            if endless { try? hold.fileHandleForWriting.close() } else if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        // Called off while it was being started.
        if lock.withLock({ self.stop = stop; return off }) { stop() }
        defer { lock.withLock { self.stop = nil } }
        // Read aside: a command that hangs with its pipe open must not stop the ones after it.
        let answer = Answer()
        DispatchQueue.global(qos: .userInitiated).async {
            while case let part = out.fileHandleForReading.availableData, !part.isEmpty {
                answer.data.append(part)
                if enough?(answer.data) == true { break }
            }
            answer.ready.signal()
        }
        let ready = answer.ready.wait(timeout: .now() + limit) == .success
        if !ready || endless { stop() }
        guard ready, !isOff else { return nil }
        process.waitUntilExit()
        return endless || process.terminationStatus == 0 ? answer.data : nil
    }

    /// Written before `ready`, read after it.
    private final class Answer: @unchecked Sendable {
        var data = Data()
        let ready = DispatchSemaphore(value: 0)
    }
}

/// Questions put one at a time. A caller whose task is cancelled takes his back, so that they do not pile up.
public struct CommandQueue: Sendable {
    private let queue: DispatchQueue

    public init(_ label: String) { queue = DispatchQueue(label: label, qos: .userInitiated) }

    public func ask<Answer: Sendable>(_ body: @escaping @Sendable (CommandQuestion) -> Answer?) async -> Answer? {
        let question = CommandQuestion()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { done in queue.async { done.resume(returning: question.isOff ? nil : body(question)) } }
        } onCancel: { question.callOff() }
    }
}
