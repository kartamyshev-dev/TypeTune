import Foundation

/// The caller binds field to a process, window, document and editor, and
/// advances revision on every mutation, including a change back to the same text.
public struct EditSnapshot: Sendable, Equatable {
    public var field: String
    public var revision: Int
    public var text: String
    public var selection: NSRange
    /// Pilot input languages are "en" and "ru". The host tracks the actual OS source.
    public var source: String
    public var secure: Bool
    public var paused: Bool

    public init(field: String, revision: Int, text: String, selection: NSRange,
                source: String, secure: Bool = false, paused: Bool = false) {
        self.field = field
        self.revision = revision
        self.text = text
        self.selection = selection
        self.source = source
        self.secure = secure
        self.paused = paused
    }

    // Canonically equivalent strings can have different editor offsets.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.revision == rhs.revision && lhs.selection == rhs.selection &&
        lhs.secure == rhs.secure && lhs.paused == rhs.paused &&
        lhs.field.utf16.elementsEqual(rhs.field.utf16) &&
        lhs.source.utf16.elementsEqual(rhs.source.utf16) &&
        lhs.text.utf16.elementsEqual(rhs.text.utf16)
    }

    fileprivate func indices(_ range: NSRange) -> Range<String.Index>? {
        guard range.location >= 0, range.length >= 0,
              range.location <= text.utf16.count, range.length <= text.utf16.count - range.location else {
            return nil
        }
        // Foundation can convert a scalar boundary inside a grapheme cluster.
        guard let indices = Range(range, in: text),
              indices.lowerBound == text.endIndex || text.indices.contains(indices.lowerBound),
              indices.upperBound == text.endIndex || text.indices.contains(indices.upperBound) else {
            return nil
        }
        return indices
    }
}

public enum EditKind: Sendable {
    case layout, typo, combined, punctuation, completion
}

public struct EditProposal: Sendable {
    public let kind: EditKind
    public let original: String
    public let replacement: String
    public let targetSource: String?

    public init(kind: EditKind, original: String, replacement: String, targetSource: String? = nil) {
        self.kind = kind
        self.original = original
        self.replacement = replacement
        self.targetSource = targetSource
    }
}

/// Computes expected states only. The editor must independently verify each write.
public struct EditSession: Sendable {
    private struct Request: Sendable {
        let id = UUID()
        let snapshot: EditSnapshot
        let range: Range<String.Index>
        let kind: EditKind
        let physical: String?

        func permits(_ proposal: EditProposal) -> Bool {
            let original = snapshot.text[range]
            let replacement = proposal.replacement
            guard proposal.kind == kind,
                  original.utf16.elementsEqual(proposal.original.utf16),
                  !replacement.isEmpty, replacement != original,
                  kind == .punctuation ||
                  replacement.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
                return false
            }
            if let target = proposal.targetSource, target != snapshot.source {
                guard kind == .layout || kind == .combined,
                      original.split(whereSeparator: \.isWhitespace).count == 1,
                      range.lowerBound == snapshot.text.startIndex ||
                      snapshot.text[snapshot.text.index(before: range.lowerBound)].isWhitespace,
                      snapshot.text[range.upperBound...].allSatisfy(\.isWhitespace),
                      (snapshot.source == "en" && target == "ru") ||
                      (snapshot.source == "ru" && target == "en") else { return false }
            }
            switch kind {
            case .layout:
                // Only the caller supplies the physical mapping, never the model.
                guard let physical, replacement.utf16.elementsEqual(physical.utf16),
                      !original.isEmpty, original.count == replacement.count else { return false }
                return zip(original, replacement).allSatisfy {
                    (!$0.isWhitespace && !$1.isWhitespace) || $0 == $1
                }
            case .typo, .combined:
                // Only one whole word. Keep title case and skip identifiers / initials.
                func boundary(_ c: Character?) -> Bool {
                    guard let c else { return true }
                    return !c.isLetter && !c.isNumber && c != "_"
                }
                guard boundary(snapshot.text[..<range.lowerBound].last),
                      boundary(snapshot.text[range.upperBound...].first),
                      let source = LayoutSource(rawValue: snapshot.source),
                      let word = try? LayoutInput(text: String(original), source: source),
                      word.typed.utf16.elementsEqual(original.utf16), word.isEditableWord else { return false }
                let reference: String
                if kind == .combined {
                    guard proposal.targetSource == source.other.rawValue,
                          LayoutOptions.eligible(word.typed, in: source) ||
                              (source == .en && WordCorrection.hasInteriorComma(word.typed)),
                          LayoutOptions.eligible(word.alternate, in: source.other) else { return false }
                    if let physical {
                        guard word.alternate.utf16.elementsEqual(physical.utf16) else { return false }
                    } else if original.contains(",") || original.utf16.count != replacement.utf16.count {
                        return false
                    }
                    reference = word.alternate
                } else {
                    guard LayoutOptions.eligible(word.typed, in: .ru) ||
                          LayoutOptions.eligible(word.typed, in: .en) else { return false }
                    reference = word.typed
                }
                if WordCorrection.variants(reference).contains(where: { $0.utf16.elementsEqual(replacement.utf16) }) {
                    return true
                }
                let language = kind == .combined ? source.other : source
                let context = String(snapshot.text[..<range.lowerBound])
                guard WordCorrection.canExtend(reference, source: language, context: context),
                      kind != .combined || physical != nil else { return false }
                return WordCorrection.singleEdits(reference, source: language).contains {
                    $0.utf16.elementsEqual(replacement.utf16)
                }
            case .punctuation:
                // Consume existing characters exactly. New signs can only appear
                // immediately before whitespace or at the end of the field.
                let text = snapshot.text
                var position = range.lowerBound
                for character in replacement {
                    if position < range.upperBound,
                       String(text[position]).utf16.elementsEqual(String(character).utf16) {
                        position = text.index(after: position)
                    } else {
                        guard ".,!?;:…—".contains(character),
                              position > text.startIndex, !text[text.index(before: position)].isWhitespace,
                              position == text.endIndex || text[position].isWhitespace else { return false }
                    }
                }
                return position == range.upperBound
            case .completion:
                guard original.isEmpty, replacement.contains(where: { !$0.isWhitespace }),
                      snapshot.indices(snapshot.selection) == range else { return false }
                // A leading combining mark could mutate the preceding grapheme.
                var extended = snapshot
                extended.text.insert(contentsOf: replacement, at: range.lowerBound)
                return extended.indices(NSRange(location: snapshot.selection.location,
                                                length: replacement.utf16.count)) != nil
            }
        }
    }

    private var pending: Request?
    private var last: (before: EditSnapshot, after: EditSnapshot)?
    private var prepared: EditSnapshot?
    private var suppressed: (state: EditSnapshot, text: String)?
    public private(set) var visible: EditProposal?
    public init() {}

    public mutating func begin(_ snapshot: EditSnapshot, range: NSRange, kind: EditKind,
                               physical: String? = nil, protectedRanges: [NSRange] = []) -> UUID? {
        clearRequest()
        if last?.after != snapshot { last = nil }
        if suppressed?.state != snapshot { suppressed = nil }
        guard !snapshot.paused, !snapshot.secure, !snapshot.field.isEmpty,
              snapshot.source == "en" || snapshot.source == "ru",
              snapshot.revision >= 0, snapshot.revision < Int.max - 1,
              !snapshot.text.contains(where: \.isNewline),
              snapshot.selection.length == 0, let caret = snapshot.indices(snapshot.selection),
              let indices = snapshot.indices(range), indices.upperBound <= caret.lowerBound else {
            return nil
        }
        for protected in protectedRanges {
            guard let blocked = snapshot.indices(protected),
                  !blocked.overlaps(indices), !blocked.contains(indices.lowerBound) else { return nil }
        }
        let request = Request(snapshot: snapshot, range: indices, kind: kind, physical: physical)
        pending = request
        return request.id
    }

    @discardableResult
    public mutating func offer(_ proposal: EditProposal, for request: UUID, current: EditSnapshot) -> Bool {
        guard let pending, pending.id == request else { return false }
        guard current == pending.snapshot else {
            invalidate()
            return false
        }
        guard visible == nil else { return false }
        guard pending.permits(proposal) else {
            clearRequest()
            return false
        }
        var after = pending.snapshot
        after.text.replaceSubrange(pending.range, with: proposal.replacement)
        after.selection.location += proposal.replacement.utf16.count - proposal.original.utf16.count
        after.source = proposal.targetSource ?? current.source
        after.revision += 1
        guard suppressed?.text != after.text else {
            clearRequest()
            return false
        }
        prepared = after
        visible = proposal
        return true
    }

    public mutating func accept(_ current: EditSnapshot) -> EditSnapshot? {
        guard let pending, let prepared else { return nil }
        invalidate()
        guard pending.snapshot == current else { return nil }
        last = (current, prepared)
        return prepared
    }

    public mutating func undo(_ current: EditSnapshot) -> EditSnapshot? {
        guard let last else { return nil }
        invalidate()
        guard last.after == current else { return nil }
        var restored = last.before
        restored.revision = current.revision + 1
        suppressed = (restored, current.text)
        return restored
    }

    public mutating func dismiss() {
        if let pending, let prepared { suppressed = (pending.snapshot, prepared.text) }
        clearRequest()
    }

    private mutating func clearRequest() {
        pending = nil
        visible = nil
        prepared = nil
    }

    public mutating func invalidate() {
        clearRequest()
        last = nil
        suppressed = nil
    }
}
