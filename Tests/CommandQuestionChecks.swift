import Decisions
import Foundation

private struct CommandQuestionFailure: Error { let failed: [String] }

/// The commands Herdr is asked by (review of build 52): one at a time, none for a question that is not needed any more, and nothing left running behind, also when our app is killed.
func checkCommandQuestion() async throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    let sh = URL(fileURLWithPath: "/bin/sh"), clock = ContinuousClock()
    /// A `sleep` of its own length tells its process from any other.
    func length(_ number: Int) -> String { "4\(number).\(ProcessInfo.processInfo.processIdentifier)" }
    func running(_ number: Int) -> Bool {
        let list = CommandQuestion().run(URL(fileURLWithPath: "/bin/ps"), ["-Ao", "args="], limit: 5) ?? Data()
        return String(decoding: list, as: UTF8.self).split(separator: "\n").contains { $0.hasSuffix("sleep \(length(number))") }
    }
    func gone(_ number: Int) -> Bool {
        for _ in 0..<40 { if !running(number) { return true }; usleep(50_000) }
        return false
    }
    let drawing = { (number: Int) in ["-c", "echo first; exec /bin/sleep \(length(number))"] }
    let first = { @Sendable (data: Data) in String(decoding: data, as: UTF8.self).contains("first") }

    check(CommandQuestion().run(sh, ["-c", "echo $0 a"], limit: 5) == Data("/bin/sh a\n".utf8), "an answer")
    check(CommandQuestion().run(sh, ["-c", "echo no; exit 3"], limit: 5) == nil && CommandQuestion().run(URL(fileURLWithPath: "/no/such"), [], limit: 5) == nil, "a command that fails, or is not there")
    let late = clock.measure { check(CommandQuestion().run(sh, drawing(1), limit: 0.3) == nil, "too late") }
    check(late < .seconds(2) && gone(1), "and stopped")
    let soon = clock.measure { check(CommandQuestion().run(sh, drawing(2), limit: 5, until: first) == Data("first\n".utf8), "one that goes on drawing: the first picture") }
    check(soon < .seconds(2) && gone(2), "and stopped")
    check(CommandQuestion().run(sh, ["-c", "echo other"], limit: 5, until: first) == Data("other\n".utf8), "one that ends before that is not waited for")
    check(CommandQuestion().run(sh, ["-c", "echo $1; echo first", "x", "a b"], limit: 5, until: first) == Data("a b\nfirst\n".utf8), "its arguments as they are")

    // Called off.
    let off = CommandQuestion()
    off.callOff()
    check(off.isOff && off.run(sh, ["-c", "echo a"], limit: 5) == nil, "called off before it began: not started")
    let going = CommandQuestion()
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { going.callOff() }
    let cut = clock.measure { check(going.run(sh, ["-c", "exec /bin/sleep \(length(3))"], limit: 3, until: first) == nil, "called off while it runs") }
    check(cut < .seconds(2) && gone(3), "it is stopped at once")

    // Ten questions behind a slow one, nine of them not needed any more.
    let queue = CommandQueue("checks.command"), marks = FileManager.default.temporaryDirectory.appendingPathComponent("TypeTuneChecks-questions-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: marks, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: marks) }
    let slow = Task { await queue.ask { $0.run(sh, ["-c", "/bin/sleep 0.5; echo slow"], limit: 5) } }
    try await Task.sleep(for: .milliseconds(100))
    let asked = (0..<10).map { number in Task { await queue.ask { $0.run(sh, ["-c", "echo > \(marks.path)/\(number); echo \(number)"], limit: 5) } } }
    try await Task.sleep(for: .milliseconds(100))
    for task in asked.dropLast() { task.cancel() }
    let answers = [await slow.value] + [await asked[9].value]
    for task in asked { _ = await task.value }
    check(answers == [Data("slow\n".utf8), Data("9\n".utf8)], "what is still needed is answered")
    check(try FileManager.default.contentsOfDirectory(atPath: marks.path) == ["9"], "what is not needed is not asked")

    // Our app is killed while a program draws for it: here another process holds the end of the pipe that we hold.
    let app = Process()
    (app.executableURL, app.arguments, app.standardOutput) = (sh, ["-c", "/bin/sleep \(length(4)) | /bin/sh -c '\(CommandQuestion.leash)' /bin/sleep \(length(5))"], FileHandle.nullDevice)
    try app.run()
    usleep(400_000)
    check(running(4) && running(5), "both run")
    _ = CommandQuestion().run(URL(fileURLWithPath: "/usr/bin/pkill"), ["-9", "-f", "^/bin/sleep \(length(4))"], limit: 5)
    check(gone(4) && gone(5), "the app is gone, and so is the program")
    app.terminate()
    if !failed.isEmpty { throw CommandQuestionFailure(failed: failed) }
    return count
}
