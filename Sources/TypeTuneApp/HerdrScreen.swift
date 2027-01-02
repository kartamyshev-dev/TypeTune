import AppKit
import Decisions

/// The agent's input field in the terminal in front in Herdr, by its own commands (a remote terminal too): for the capital at the start of a line and for a line given
/// back (decision 70). Compared in memory, never kept.
enum HerdrScreen {
    static let bundle = "dev.herdr.app"

    /// The input field of the agent in the pane in front, as it stands now: 0.25–0.35 s from a server. Nil: no agent, or not understood. A caller that is
    /// cancelled stops it.
    static func field() async -> (pane: String, field: AgentField)? {
        await fields.ask { question in
            guard let front = front(question, limit: 1) else { return nil }
            // It goes on drawing until it is stopped: the first picture is enough.
            return run(question, "herdr-core", ["attach", "--observe", front.terminal], limit: 1.5, until: { AgentField.isDrawn(String(decoding: $0, as: UTF8.self)) })
                .flatMap { AgentField(frame: String(decoding: $0, as: UTF8.self)) }.map { (front.pane, $0) }
        }
    }
    /// The pane in front in Herdr's window, whatever app has the keys.
    static func pane() async -> String? {
        await fields.ask { object(run($0, "herdr-app", ["status"], limit: 1))?["focused_pane"] as? String }
    }
    private static let fields = CommandQueue("dev.typetune.workbench.herdr-field")

    /// The pane in front and its terminal, if an agent runs there.
    private static func front(_ question: CommandQuestion, limit: Double = 3) -> (pane: String, terminal: String)? {
        guard let status = object(run(question, "herdr-app", ["status"], limit: limit)), let pane = status["focused_pane"] as? String,
              let spaces = object(run(question, "herdr-app", ["ls"], limit: limit))?["spaces"] as? [[String: Any]] else { return nil }
        let terminals = spaces.flatMap { $0["tabs"] as? [[String: Any]] ?? [] }.flatMap { $0["terminals"] as? [[String: Any]] ?? [] }
        // `app`: the agent that runs there; none in a shell, where a password may be typed.
        guard let front = terminals.first(where: { $0["pane"] as? String == pane }), let agent = front["app"] as? String, !agent.isEmpty,
              let terminal = front["terminal"] as? String else { return nil }
        return (pane, terminal)
    }

    private static func object(_ data: Data?) -> [String: Any]? { data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } }

    private static func run(_ question: CommandQuestion, _ name: String, _ arguments: [String], limit: Double = 3, until enough: (@Sendable (Data) -> Bool)? = nil) -> Data? {
        question.run(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/" + name), arguments, limit: limit, until: enough)
    }
}
