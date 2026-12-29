import Foundation

/// T5.1: whether a finished piece of typing may enter history, from facts the app gathers: the switch
/// (`typingHistory.v1`), a pause, Secure Input at some key of it, the app (a password manager or the login window,
/// «Не исправлять», TypeTune's own window). Terminals and code editors are recorded as such: `TypingHistory.record`
/// keeps only phrases there.
public enum HistoryGate {
    public static let key = "typingHistory.v1"

    public enum Reason: Sendable, Equatable { case off, paused, secure, unknownApp, ownApp, excluded, passwordManager }

    public enum Verdict: Sendable, Equatable {
        case record(HistoryField)
        case skip(Reason)
    }

    public static func verdict(enabled: Bool, paused: Bool, secure: Bool, app: String?, ownApp: String?,
                               excluded: AppExclusions, blocked: Bool, terminal: Bool, code: Bool) -> Verdict {
        guard enabled else { return .skip(.off) }
        guard !paused else { return .skip(.paused) }
        guard !secure else { return .skip(.secure) }
        guard let app, !app.isEmpty else { return .skip(.unknownApp) }
        guard app.lowercased() != ownApp?.lowercased() else { return .skip(.ownApp) }
        guard !excluded.contains(app) else { return .skip(.excluded) }
        guard !blocked else { return .skip(.passwordManager) }
        return .record(terminal ? .terminal : code ? .code : .text)
    }
}
