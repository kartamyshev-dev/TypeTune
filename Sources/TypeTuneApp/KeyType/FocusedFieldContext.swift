// Adapted from KeyType/MacContextCapture, TextCursorSplitter.split and
// FocusedFieldReader.snapshot, 21df2cc1. Only request the bounded AX range.
// Copyright (c) 2026 Xi Nai Lai. MIT, see ThirdPartyNotices/KeyType-LICENSE.txt.
import Foundation

struct FocusedFieldContext {
    // During readback the selected span ends at the original caret.
    var left: String
    let right: String
    let selectedText: String
    let isAtEndOfLine: Bool

    static func word(count: Int, selection: NSRange, read: (NSRange) -> String?) -> Self? {
        let caret = selection.location
        guard selection.length == 0, caret > 1, caret <= count, count != NSNotFound,
              read(NSRange(location: caret - 1, length: 1)) == " " else { return nil }
        let size = min(caret, 512)
        guard var context = Self(count: count, selection: selection, leftLength: size, read: read),
              context.left.last == " " else { return nil }
        if size < caret {
            // The first partial word, including any cut surrogate, isn't context.
            guard let boundary = context.left.firstIndex(where: { $0.isWhitespace }) else { return nil }
            context.left = String(context.left[context.left.index(after: boundary)...])
        }
        return context
    }

    init?(count: Int, selection: NSRange, leftLength: Int, read: (NSRange) -> String?) {
        // A 512-unit excerpt may be followed by up to 24 manually typed letters.
        // Never clamp stale AX offsets or infer a missing selection.
        guard count != NSNotFound, selection.location >= 0, selection.location <= count,
              selection.length >= 0, selection.length <= count - selection.location,
              (1...536).contains(leftLength), selection.length <= leftLength else { return nil }
        let end = NSMaxRange(selection)
        guard leftLength <= end else { return nil }
        let range = NSRange(location: end - leftLength, length: leftLength + min(16, count - end))
        let local = NSRange(location: leftLength - selection.length, length: selection.length)
        guard let text = read(range), text.utf16.count == range.length,
              let split = Range(local, in: text),
              split.lowerBound.samePosition(in: text) != nil,
              split.upperBound.samePosition(in: text) != nil else { return nil }
        let nsText = text as NSString
        left = nsText.substring(to: leftLength)
        right = nsText.substring(from: leftLength)
        selectedText = local.length > 0 ? nsText.substring(with: local) : ""
        isAtEndOfLine = right.isEmpty || (right.unicodeScalars.first.map { CharacterSet.newlines.contains($0) } ?? false)
    }
}
