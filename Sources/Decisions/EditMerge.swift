import Foundation

/// T6.3, «одна правка на одни и те же слова»: edits of the same words at the same space are one write and one undo. Before,
/// they were two writes: the layout edit and the capital (the capital was dropped under the layout's double-Shift undo,
/// `layout-undo`), the typo fix and a tail fix (the tail was dropped under the typo's ⌥Z, `typo-undo`).
public enum EditMerge {
    /// The tail fix (capital, dash, quotes, ellipsis) the rules make at the space that follows `edit`, the layout edit of the
    /// held word, if it lies inside the text `edit` types: then it is folded into that text (`fold`) and the edit stays as long
    /// as it was. `left`: the typed text up to the held word (the space is not delivered yet).
    public static func layoutTail(after edit: KeystrokeEdit, left: String, capitals: Bool, typography: Bool,
                                  keepsAsTyped: @escaping (String) -> Bool) -> TypoFix.Change? {
        guard edit.layout != nil, edit.skip == 0, capitals || typography, left.count >= edit.deleteCount else { return nil }
        let corrected = String(left.dropLast(edit.deleteCount)) + edit.text + " "
        guard let change = TailRules.change(left: corrected, capitals: capitals, typography: typography,
                                            keepsAsTyped: keepsAsTyped),
              !change.old.isEmpty, edit.text.hasSuffix(change.old) else { return nil }
        return change
    }

    /// `edit` with `change` made in the text it types.
    public static func fold(_ change: TypoFix.Change, into edit: KeystrokeEdit) -> KeystrokeEdit? {
        guard edit.text.hasSuffix(change.old) else { return nil }
        return KeystrokeEdit(deleteCount: edit.deleteCount, text: String(edit.text.dropLast(change.old.count)) + change.new,
                             layout: edit.layout, skip: edit.skip)
    }

    /// The tail fix of the space at which the typo fix `change` is made (`right`: the word after the fixed one with its space
    /// before it, as `TypoFix.Job`), found in the text the typo fix leaves, if it lies in the text the typo fix retypes. `left`:
    /// the text up to and including the space just delivered. Returns the tail fix (its pair is kept for the refusals, `Fix.also`)
    /// and the one change from the typed text to the final one, with the typo's pair.
    public static func typoTail(after change: TypoFix.Change, right: String, left: String, capitals: Bool, typography: Bool,
                                keepsAsTyped: @escaping (String) -> Bool) -> (tail: TypoFix.Change, merged: TypoFix.Change)? {
        guard capitals || typography else { return nil }
        let typed = change.old + right + " "
        guard left.hasSuffix(typed) else { return nil }
        let corrected = String(left.dropLast(typed.count)) + change.new + right + " "
        guard let tail = TailRules.change(left: corrected, capitals: capitals, typography: typography,
                                          keepsAsTyped: keepsAsTyped),
              !tail.old.isEmpty else { return nil }
        let fixed = change.new + right
        guard fixed.hasSuffix(tail.old) else { return nil }
        let merged = TypoFix.Change(old: change.old + right, new: String(fixed.dropLast(tail.old.count)) + tail.new,
                                    pair: change.pair)
        return (tail, merged)
    }
}

/// T6.3: where our own edits began, so that a fix decided on an earlier text is still written after edits that moved nothing at
/// its place (the layout switch or the capital of a word typed after it). The tap keeps the log with its `TapStamp.edits`.
public struct OwnEdits: Sendable {
    private static let kept = 8
    private var log: [(count: Int, start: Int)] = []

    public init() {}

    /// An edit of ours was made. `count`: the stamp's `edits` after it; `start`: its first character in the typed text, counting
    /// what the history dropped.
    public mutating func record(count: Int, start: Int) {
        log.append((count, start))
        if log.count > Self.kept { log.removeFirst(log.count - Self.kept) }
    }

    /// The typed history was cut or rebuilt by the last edit (`TypedWord.reset(.length)`): positions before it mean nothing.
    public mutating func invalidateLast() {
        if !log.isEmpty { log[log.count - 1].start = .min }
    }

    /// Every edit since the stamp `requested` (`edits` then; `now`: `edits` now) began at or after `end`, the end of the typed
    /// text the fix was decided on. False if the log no longer holds one of them.
    public func allBegan(atOrAfter end: Int, since requested: Int, now: Int) -> Bool {
        let since = log.filter { $0.count > requested }
        return since.count == now - requested && since.allSatisfy { $0.start >= end }
    }
}

/// T6.3: may a fix decided on an earlier text be written now, and under which undo. Pure, so that the tap's rule is checked.
public enum LateWrite {
    /// The typed text is the one the places were decided on (`sameText`), or — late write, `modelQueue.v1`, a typo or tail fix in
    /// a readable field — it moved only by edits of ours that began at or after `end`, the end of the places' tail, and no reset.
    public static func kept(sameText: Bool, allowed: Bool, readable: Bool, isFix: Bool, sameResets: Bool, end: Int,
                            log: OwnEdits, since requested: Int, now: Int) -> Bool {
        if sameText { return true }
        guard allowed, readable, isFix, sameResets else { return false }
        return log.allBegan(atOrAfter: end, since: requested, now: now)
    }

    /// Why a fix written late is held back by an open undo (nil: not). A late write took place long after its request, so what
    /// the owner sees at the caret is newer: a tail fix or «?» waits for an open comma undo as a typo does (it would take that ⌥Z
    /// from the comma the owner sees), and a typo does not take away the double-Shift undo of a switch made after its request.
    /// `commaUndo`: the open ⌥Z of a comma or an Enter edit, not of a typo or tail fix.
    /// - commaUndoOpen: the open ⌥Z of a comma or an Enter edit (not of a typo or tail fix).
    /// - anyUndoOpen: any open ⌥Z, a typo's or a tail fix's too. A late typo waits for all of them: it is invisible, and taking the
    ///   ⌥Z of a newer capital would make the owner's ⌥Z undo the typo and teach the personal dictionary the typo (review Д2-2).
    public static func blocked(pair: String, commaUndoOpen: Bool, anyUndoOpen: Bool, layoutUndoOpen: Bool) -> String? {
        if TailRules.isPhrase(pair: pair) { return nil }
        if TailRules.isTail(pair: pair) { return commaUndoOpen ? "comma-undo" : layoutUndoOpen ? "layout-undo" : nil }
        return layoutUndoOpen ? "layout-undo-late" : anyUndoOpen ? "undo-open-late" : nil
    }
}
