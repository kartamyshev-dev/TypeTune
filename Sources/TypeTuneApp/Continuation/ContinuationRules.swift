// Plain rules of continuations that need no AX and no window (T8.1, T8.2); checked in Checks/Continuation.
import Foundation

enum ContinuationRules {
    /// Where the continuation keys differ: terminals and code editors keep Esc for themselves (T8.2).
    static func host(bundle: String?) -> ContinuationHost {
        guard let bundle else { return .regular }
        return HostFieldPolicy.isTerminal(bundle) || HostFieldPolicy.isCodeHost(bundle) ? .terminalOrCode : .regular
    }

    /// Text to the right of the caret must not begin a word: inside a word, nothing is offered. A space, a newline, a
    /// sign or the end of the field are fine (the pill shows under the caret then).
    /// The address bar of a browser (`inToolbar`) is never offered a continuation: its drop-down list is the browser's own
    /// suggestion and Tab belongs to it (review of the move to 30, №2).
    static func mayOffer(right: String, inToolbar: Bool = false) -> Bool {
        guard !inToolbar else { return false }
        guard let next = right.first else { return true }
        return !(next.isLetter || next.isNumber)
    }

    /// The last line of a terminal asks for a secret (sudo, ssh, gpg): nothing is offered there, whatever is typed.
    /// Reads the line the terminal itself printed, not what was typed; a prompt in another wording is not recognised.
    static func asksForSecret(lastLine: String) -> Bool {
        let line = lastLine.lowercased()
        return ["password", "passphrase", "passcode", "пароль", "парол", "секрет", "pin:", "token:"].contains { line.contains($0) }
    }

    /// Right before a card is shown in a terminal: why not (a code of `WhyLog`). The question was asked on a last line up to a second old (`asked`); one that was read then and cannot be
    /// now may be a password prompt.
    static func refusal(asked: String?, now: String?) -> String? {
        guard let now else { return asked == nil ? nil : "no-context" }
        return asksForSecret(lastLine: now) ? "secret-prompt" : nil
    }

    /// Decision 56: where the terminal does not give its text (Herdr) or the app does not (Telegram), nobody can tell a password prompt.
    /// A password is one word: an offer needs two words in the line. Secure Input is checked apart. `typed`: what the tap has of the line.
    static func mayOfferBlind(typed: String) -> Bool {
        let line = typed.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).last ?? ""
        return line.split(separator: " ").filter { $0.contains(where: \.isLetter) }.count >= 2
    }

    /// Review №1, the invariant "the hook is armed only while the suggestion is on the screen": every action that takes the
    /// window away (the gate's grace for unreadable geometry ran out, no room, no frame) also disarms the hook.
    static func disarms(_ action: PresentationGate.Action) -> Bool {
        if case .hide = action { return true }
        return false
    }

    /// What the controller does with a gate's action. `.hide` takes the window away and resets the hook first (review №1), so
    /// that the invariant lives in one place that the checks can drive.
    static func perform(_ action: PresentationGate.Action, hook: ContinuationTapHook,
                        show: (ContinuationPresentation) -> Void, hide: () -> Void) {
        switch action {
        case .show(let presentation), .update(let presentation): show(presentation)
        case .hide:
            hook.reset(.hidden)
            hide()
        case .keep: break
        }
    }

    /// How a suggestion that stood on the screen ended (a code of `WhyLog`), for the recording: by the key, else by why the controller took it away.
    static func ended(_ how: ContinuationTapHook.Ending?, took: Bool, why: String) -> String {
        if how == .taken { return "end-taken" }
        if took { return "end-part" }
        switch how {
        case .typed: return "end-typed"
        case .other: return "end-other"
        case .esc: return "end-esc"
        case .away: return "end-away"
        case .hidden, .taken: return "end-hidden"
        // It stood when the controller took it away: another field, else a reason of our own.
        case nil: return why == "field" ? "end-away" : "end-hidden"
        }
    }

    /// Where the caret must be while the suggestion stands: the anchor plus what was typed or accepted of it.
    static func expectedCaret(anchor: Int, shown: String, remaining: String) -> Int {
        anchor + shown.utf16.count - remaining.utf16.count
    }
}
