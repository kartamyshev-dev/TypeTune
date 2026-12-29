import AppKit
import Decisions
import OSLog
import Workbench

/// The model's decision at a held word boundary. Checks/Pipeline links this file too, so the
/// synthetic stand runs the same field checks, options, model call and edit as the app.
@MainActor
enum BoundaryDecision {
    private static let timing = Logger(subsystem: "dev.typetune.workbench", category: "SuggestionTiming")
    /// How long keys after a boundary may wait for the decision; later, they are released as typed.
    /// Measured on M4 with 0.8B: model p95 47 ms for 2 lines and up to 120 characters of context. 250 ms and not 150 (live run 2026-12-27):
    /// an answer 4 ms late at the first words left a whole phrase in the other layout. Felt only when the model is slow.
    static let holdLimit: Duration = .milliseconds(250)
    /// The owner's sign (decision 61): the layout of the last word, then the end of the phrase. An Enter typed right after the sign waits behind it, never
    /// longer than this; later, all goes as typed.
    static let returnLimit: Duration = .milliseconds(500)

    /// The language the tap may hold a space in: the current layout, if it has a RU/EN pair.
    static func language() -> LayoutSource? {
        guard let source = InputSources.current(), InputSources.target(for: source, preferredID: nil) != nil else {
            return nil
        }
        return LayoutSource(rawValue: source.language)
    }

    /// Double Shift: the word in the other layout of the RU/EN pair, and that layout. The word's letters name
    /// the layout it was typed in, so a repeated command converts back.
    static func convert(_ word: String) -> (text: String, layout: String)? {
        guard let current = InputSources.current(), let other = InputSources.target(for: current, preferredID: nil),
              let language = LayoutSource(rawValue: current.language) else { return nil }
        for (from, to, source) in [(current, other, language), (other, current, language.other)]
        where BoundaryWord.script(word, source) {
            guard let text = InputSources.alternate(for: word, from: from, preferredID: to.id), text != word else {
                return nil
            }
            return (text, to.id)
        }
        return nil
    }

    /// The system dictionary (NSSpellChecker), for terminals and code editors. A missing language counts as
    /// no word, so nothing is edited there. Called on the main thread, from `decide`.
    nonisolated static func isWord(_ word: String, _ language: LayoutSource) -> Bool {
        let checker = NSSpellChecker.shared
        guard checker.availableLanguages.contains(where: { $0.hasPrefix(language.rawValue) }) else { return false }
        let miss = checker.checkSpelling(of: word, startingAt: 0, language: language.rawValue, wrap: false,
                                         inSpellDocumentWithTag: 0, wordCount: nil)
        return miss.location == NSNotFound
    }

    struct Field {
        let text: FieldText
        /// Nil where the text cannot be read.
        let position: FieldPosition?
        let codeHost: Bool
    }

    /// The focused field as a key edit may use it: its text left of the caret, or no text (then only
    /// plain letter words from the typed history). Nil where no key edit is allowed.
    static func field(_ policy: FieldPolicy) -> Field? {
        let codeHost = HostFieldPolicy.isCodeHost(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "")
        if let position = FieldPosition.focused(policy) {
            guard let left = position.leftOfCaret else { return nil }
            return Field(text: .read(left), position: position, codeHost: codeHost)
        }
        return FieldPosition.unreadableAllowed(policy) ? Field(text: .unreadable, position: nil, codeHost: codeHost) : nil
    }

    /// After the model. Keys are held, so a readable field must still end with the word at the same caret.
    static func unchanged(_ field: Field, word: String, policy: FieldPolicy) -> Bool {
        guard let position = field.position else { return FieldPosition.unreadableAllowed(policy) }
        return policy.allowed && position.stillEnds(with: word)
    }

    /// Before an undo: a readable field must still end with what our edit and the keys after it wrote.
    /// - readable: only a field whose text can be read (В3, after Enter).
    /// - count: after Enter, the field's length the Enter left (`EnterUndo.count`): Chromium reports the caret on the
    ///   new empty line at the line break (`UndoField`).
    static func undoable(ending text: String, readable: Bool = false, count: Int? = nil, policy: FieldPolicy) -> Bool {
        if let position = FieldPosition.focused(policy) {
            // With a selection the first Backspace would erase it instead (К2).
            let caret = position.selection.location
            guard position.selection.length == 0 else { return false }
            guard caret > 0 else { return text.isEmpty }
            guard let context = position.completionContext(leftLength: min(caret, 512)) else { return false }
            return UndoField.ends(with: text, left: context.left, right: context.right, caret: caret,
                                  length: position.count, count: count, chromium: position.chromium)
        }
        return !readable && FieldPosition.unreadableAllowed(policy)
    }

    /// В4: the same, after waiting up to `limit` for a readable field to show the last keys (Chromium is late).
    static func settledUndoable(ending text: String, readable: Bool, count: Int? = nil, policy: FieldPolicy,
                                limit: Duration = .milliseconds(60)) async -> Bool {
        let end = ContinuousClock.now + limit
        while true {
            if undoable(ending: text, readable: readable, count: count, policy: policy) { return true }
            // Only a readable field may lag; an unreadable one has nothing to wait for.
            guard FieldPosition.focused(policy) != nil, ContinuousClock.now < end,
                  (try? await Task.sleep(for: .milliseconds(10))) != nil else { return false }
        }
    }

    /// The word before a held boundary, if the model may decide it, and the other layout.
    /// - skip: told why not (a code of `WhyLog`), right before nil.
    static func word(_ boundary: KeyTap.Boundary, field: FieldText, codeHost: Bool, skip: (String) -> Void = { _ in }) -> (BoundaryWord, String)? {
        let dictionary: ((String, LayoutSource) -> Bool)? = codeHost ? { isWord($0, $1) } : nil
        guard let source = InputSources.current(), source.id == boundary.layout,
              let language = LayoutSource(rawValue: source.language) else { skip("layout-changed"); return nil }
        guard let target = InputSources.target(for: source, preferredID: nil),
              let alternate = InputSources.alternate(for: boundary.word, from: source, preferredID: target.id) else { skip("no-pair"); return nil }
        guard let word = BoundaryWord(word: boundary.word, field: field, history: boundary.history,
                                      startsAfterBoundary: boundary.startsAfterBoundary, source: language,
                                      alternate: alternate, boundary: boundary.character, codeHost: codeHost,
                                      dictionary: dictionary, skip: skip)
        else { return nil }
        return (word, target.id)
    }

    /// - field: what the caller read from the focused field. `codeHost` limits edits to plain letter words.
    /// - pairs: `pairWord.v1`, the short first word is decided with the second (T3.2); off, the word is decided alone.
    /// - stillValid: checked again after the model, right before the edit is handed to the tap. It gets the text the edit
    ///   replaces: the word, or (T3.2) its short first word, the space and the word.
    /// - verdict: the model's lines and answer, for the field poll to use instead of asking again (`BoundaryVerdict`).
    /// - kept: right after `reply(nil)`, why the word stays (a code of `WhyLog`; `stale`: `stillValid` said no).
    static func decide(_ boundary: KeyTap.Boundary, field: FieldText, codeHost: Bool, session: WorkbenchSession,
                       pairs: Bool = true,
                       keeps: @escaping (String) -> Bool = { _ in false },
                       stillValid: @escaping @MainActor (_ replaced: String) -> Bool,
                       verdict: @escaping @MainActor ([String], LayoutDecision) -> Void = { _, _ in },
                       kept: @escaping @MainActor (String) -> Void = { _ in },
                       reply: @escaping @MainActor (KeystrokeEdit?) -> Void) -> Task<Void, Never>? {
        var why = ""
        guard let found = Self.word(boundary, field: field, codeHost: codeHost, skip: { why = $0 }) else {
            reply(nil)
            kept(why)
            return nil
        }
        let (word, target) = found
        return Task {
            var edit: KeystrokeEdit?
            var replaced = boundary.word
            var answered = true
            // T5.2: a short first word of the personal dictionary is not made part of a pair.
            if let pair = pairOf(word, source: boundary.layout, target: target, enabled: pairs, known: boundary.originKnown, typed: boundary.history),
               !keeps(pair.firstWord) {
                // T3.2: a short first word with no context and the second word, read together in one model call. Both
                // are one edit only if both converted clearly wins; otherwise the second word's own two lines decide as
                // they always did.
                // Both are words of the list in the other layout only: nothing to ask.
                let scores = pair.listed ? nil : try? await session.lineScores(pair.lines, closed: true)
                guard pair.listed || scores?.count == pair.lines.count else {
                    reply(nil)
                    return kept(Task.isCancelled ? "deadline" : "no-answer")
                }
                if scores.map(pair.decide) ?? true, let both = pair.edit(layout: target) {
                    edit = both
                    replaced = pair.replaced
                    timing.debug("pair edit erase=\(both.deleteCount, privacy: .public)")
                } else if let scores {
                    let own = word.options.decide(scores: pair.own(scores: scores))
                    if let own, !Task.isCancelled { verdict(word.options.lines, own) }
                    edit = own.flatMap { word.edit($0, layout: target) }
                    if edit != nil, pair.firstFollows, let both = pair.edit(layout: target) { (edit, replaced) = (both, pair.replaced) }
                }
            } else if let listed = word.listedEdit(layout: target) {
                edit = listed
            } else {
                let decision = try? await session.decision(word.options, origin: "boundary")
                if let decision, !Task.isCancelled { verdict(word.options.lines, decision) }
                answered = decision != nil
                edit = decision.flatMap { word.edit($0, layout: target) }
            }
            guard let edit, !Task.isCancelled else {
                reply(nil)
                // Cancelled is late: the next word is decided only after this one was let go.
                return kept(Task.isCancelled ? "deadline" : answered ? "model-kept" : "no-answer")
            }
            guard stillValid(replaced) else {
                reply(nil)
                return kept("stale")
            }
            reply(edit)
        }
    }

    /// T3.2: the pair of the word and the short first word before it, if the line has exactly that.
    private static func pairOf(_ word: BoundaryWord, source layout: String?, target: String, enabled: Bool, known: Bool, typed: String) -> PairWord? {
        guard let source = InputSources.current(), source.id == layout else { return nil }
        return word.pair(firstAlternate: { InputSources.alternate(for: $0, from: source, preferredID: target) }, enabled: enabled, known: known, typed: typed)
    }

    /// T3.1: the word typed so far, if the model may decide it early, and the other layout. Nil: not now.
    static func early(_ request: KeyTap.EarlyRequest, field: FieldText, codeHost: Bool) -> (EarlyWord, String)? {
        guard let source = InputSources.current(), source.id == request.layout,
              let language = LayoutSource(rawValue: source.language),
              let target = InputSources.target(for: source, preferredID: nil),
              let alternate = InputSources.alternate(for: request.word, from: source, preferredID: target.id),
              let word = EarlyWord(prefix: request.word, field: field, history: request.history,
                                   startsAfterBoundary: request.startsAfterBoundary, source: language,
                                   alternate: alternate, codeHost: codeHost)
        else { return nil }
        return (word, target.id)
    }

    /// Enter: the layout edit of the last word, decided as at a space. Nil keeps the word.
    static func layoutEdit(_ boundary: KeyTap.Boundary, field: FieldText, codeHost: Bool,
                           session: WorkbenchSession, kept: (String) -> Void = { _ in }) async -> KeystrokeEdit? {
        guard let found = Self.word(boundary, field: field, codeHost: codeHost, skip: kept) else { return nil }
        if let listed = found.0.listedEdit(layout: found.1) { return listed }
        guard let decision = try? await session.decision(found.0.options, origin: "boundary") else { kept(Task.isCancelled ? "deadline" : "no-answer"); return nil }
        let edit = found.0.edit(decision, layout: found.1)
        if edit == nil { kept("model-kept") }
        return edit
    }
}
