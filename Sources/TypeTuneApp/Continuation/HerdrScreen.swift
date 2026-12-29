import AppKit
import Decisions

/// Decision 67: the text of the terminal in front in Herdr, by its own commands (a remote terminal too). Asked at the first letters of a message and when it is old, never on
/// the way of a key: 0.25 s. Nothing of it is kept but the last turns, in memory.
@MainActor
final class HerdrScreen {
    static let bundle = "dev.herdr.app"
    private static let reader = DispatchQueue(label: "dev.typetune.workbench.herdr", qos: .userInitiated)
    private static let old: Duration = .seconds(25)

    private(set) var conversation: Conversation?
    /// The conversation is another one now: the model may read it ahead.
    var landed: (() -> Void)?
    private var asked: ContinuousClock.Instant?
    private var task: Task<Void, Never>?

    /// - fresh: a new message has begun: the one before may be of another pane.
    func refresh(fresh: Bool) {
        if fresh { conversation = nil } else if let asked, ContinuousClock.now - asked < Self.old { return }
        guard fresh || task == nil else { return }
        asked = .now
        task?.cancel()
        task = Task { [weak self] in
            // Not on Swift's shared threads: the commands wait for a server, and the corrections go on there.
            let screen = await withCheckedContinuation { done in Self.reader.async { done.resume(returning: Self.read()) } }
            guard !Task.isCancelled, let self else { return }
            let found = screen.flatMap { Conversation(screen: $0, agent: true) }
            let changed = found != self.conversation
            self.conversation = found
            self.task = nil
            if changed { self.landed?() }
        }
    }

    func forget() {
        let known = conversation != nil
        task?.cancel()
        (task, conversation, asked) = (nil, nil, nil)
        // The model lets it go too.
        if known { landed?() }
    }

    /// The input field of the agent in the pane in front, as it stands now: 0.25–0.35 s from a server. Nil: no agent, or not understood. On a queue of its own, the conversation may
    /// be being read. A caller that is cancelled stops it.
    nonisolated static func field() async -> (pane: String, field: AgentField)? {
        await fields.ask { question in
            guard let front = front(question, limit: 1) else { return nil }
            // It goes on drawing until it is stopped: the first picture is enough.
            return run(question, "herdr-core", ["attach", "--observe", front.terminal], limit: 1.5, until: { AgentField.isDrawn(String(decoding: $0, as: UTF8.self)) })
                .flatMap { AgentField(frame: String(decoding: $0, as: UTF8.self)) }.map { (front.pane, $0) }
        }
    }
    /// The pane in front in Herdr's window, whatever app has the keys.
    nonisolated static func pane() async -> String? {
        await fields.ask { object(run($0, "herdr-app", ["status"], limit: 1))?["focused_pane"] as? String }
    }
    nonisolated private static let fields = CommandQueue("dev.typetune.workbench.herdr-field")

    nonisolated private static func read() -> String? {
        let question = CommandQuestion()
        return front(question).flatMap { run(question, "herdr-core", ["read", $0.terminal]) }.flatMap { String(data: $0, encoding: .utf8) }
    }

    /// The pane in front and its terminal, if an agent runs there.
    nonisolated private static func front(_ question: CommandQuestion, limit: Double = 3) -> (pane: String, terminal: String)? {
        guard let status = object(run(question, "herdr-app", ["status"], limit: limit)), let pane = status["focused_pane"] as? String,
              let spaces = object(run(question, "herdr-app", ["ls"], limit: limit))?["spaces"] as? [[String: Any]] else { return nil }
        let terminals = spaces.flatMap { $0["tabs"] as? [[String: Any]] ?? [] }.flatMap { $0["terminals"] as? [[String: Any]] ?? [] }
        // `app`: the agent that runs there; none in a shell, where a password may be typed.
        guard let front = terminals.first(where: { $0["pane"] as? String == pane }), let agent = front["app"] as? String, !agent.isEmpty,
              let terminal = front["terminal"] as? String else { return nil }
        return (pane, terminal)
    }

    nonisolated private static func object(_ data: Data?) -> [String: Any]? { data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } }

    nonisolated private static func run(_ question: CommandQuestion, _ name: String, _ arguments: [String], limit: Double = 3, until enough: (@Sendable (Data) -> Bool)? = nil) -> Data? {
        question.run(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/" + name), arguments, limit: limit, until: enough)
    }
}
