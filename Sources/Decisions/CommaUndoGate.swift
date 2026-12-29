/// Session 17: when a ⌥Z is taken for the comma undo (decision 49) and why not, and why an armed undo is gone. The
/// reasons are logged (no text of the user), so a ⌥Z that typed its character can be told from an undo that was
/// never armed.
public enum CommaUndoGate {
    /// Why a ⌥Z was not taken: it passes and types its character.
    public enum Skip: String, Sendable, CaseIterable {
        case notArmed = "not-armed"
        case window
        case editsOff = "edits-off"
        case secure
        case noCheck = "no-check"
        case noEdit = "no-edit"
    }

    public enum Verdict: Equatable, Sendable {
        case ignore
        case take
        case later
        case skip(Skip)
    }

    public enum Cleared: Equatable, Sendable {
        case reset(TypedWord.Reset)
        case replaced, command, commasOff, fieldEdit, erased, edited, stopped, used, typedOver

        /// The reason as logged.
        public var why: String {
            switch self {
            case .reset(let reason): reason.rawValue
            case .replaced: "replaced"
            case .command: "command"
            case .commasOff: "commas-off"
            case .fieldEdit: "field-edit"
            case .erased: "erased"
            case .edited: "edited"
            case .stopped: "stop"
            case .used: "used"
            case .typedOver: "typed-over"
            }
        }
    }

    /// - deciding: build 32: the comma of the last space is still being decided (it waits for that space's typo job, then the model):
    ///   a ⌥Z that finds no undo yet is held until the decision ends, as one inside the hold always was (a comma written a moment
    ///   later is then undone; none written: the ⌥Z goes on to the app as typed).
    public static func verdict(kind: KeyEventKind, code: UInt16, modifiers: KeyModifiers, isRepeat: Bool,
                               hasUndo: Bool, windowOpen: Bool, barrierIdle: Bool, editsAllowed: Bool,
                               secure: @autoclosure () -> Bool, canCheck: Bool, deciding: Bool = false) -> Verdict {
        guard kind == .keyDown, !isRepeat, code == CommaUndo.key,
              modifiers.intersection([.shift, .control, .option, .command]) == [.option] else { return .ignore }
        guard hasUndo else {
            if deciding, editsAllowed, canCheck, !secure() { return .later }
            return .skip(.notArmed)
        }
        guard windowOpen else { return .skip(.window) }
        guard editsAllowed else { return .skip(.editsOff) }
        guard !secure() else { return .skip(.secure) }
        guard canCheck else { return .skip(.noCheck) }
        return barrierIdle ? .take : .later
    }
}
