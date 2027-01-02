import Foundation

/// What stands in the input field of an agent in a terminal, and where its caret is, from the first picture `herdr-core attach --observe` draws: the plain text of a screen tells
/// neither the grey hint of an empty field from typed words nor the caret. Read for a moment, compared with what was typed, never kept or logged.
///
/// Known by the shape of Claude Code's box alone (checked on a real one, 2026-12-29: empty, typed, wrapped, two lines, the caret inside): `❯` between two rules, the caret in it.
/// Another agent, a search or a question over the box: nil, and nothing changes.
public struct AgentField: Sendable, Equatable {
    /// The text by its rows on the screen, without the hint and the spaces at their ends.
    let rows: [String]
    /// The caret: its row, and the cells before it there.
    let row: Int, column: Int

    /// The longest field that is looked through, in rows.
    private static let most = 16

    /// - frame: what was drawn since the beginning. Nil too while the picture is not complete.
    public init?(frame: String) {
        guard let (screen, caret) = Self.screen(frame), caret.column >= 2 else { return nil }
        func plain(_ row: Int) -> String { String(String.UnicodeScalarView(screen[row].map(\.scalar))) }
        // The caret is in the box: up to its prompt and the rule over it, down to the rule under it, and nothing between but the field's own indented rows.
        guard screen.indices.contains(caret.row), let first = (max(1, caret.row - Self.most)...max(1, caret.row)).last(where: { $0 <= caret.row && !plain($0).hasPrefix("  ") }),
              ["❯ ", "❯\u{a0}"].contains(String(plain(first).prefix(2))), Self.isRule(plain(first - 1)),
              let end = screen.indices[caret.row...].dropFirst().prefix(Self.most).first(where: { !plain($0).hasPrefix("  ") }), Self.isRule(plain(end)) else { return nil }
        rows = (first..<end).map { row in
            var text = String(String.UnicodeScalarView(screen[row].dropFirst(2).filter { !$0.grey }.map(\.scalar))).replacingOccurrences(of: "\u{a0}", with: " ")
            while text.last == " " { text.removeLast() }
            return text
        }
        (row, column) = (caret.row - first, caret.column - 2)
    }

    private static func isRule(_ line: String) -> Bool {
        let body = line.trimmingCharacters(in: .whitespaces)
        return body.count >= 10 && body.filter { $0 == "─" }.count * 10 >= body.count * 8
    }

    /// The first picture is here, to its end.
    public static func isDrawn(_ frame: String) -> Bool { screen(frame) != nil }

    /// Nothing is typed in it.
    var isEmpty: Bool { rows == [""] && column == 0 }

    /// All that stands in the field is `typed`, the caret at its end: the line begins where `typed` does.
    public func isWhole(_ typed: String) -> Bool { rows.count == 1 && !typed.isEmpty && shown == typed }

    /// `typed` stands right before the caret, and nothing after it.
    public func ends(with typed: String) -> Bool {
        guard typed.contains(where: { !$0.isWhitespace }), let shown else { return false }
        if rows.count == 1 { return shown.hasSuffix(typed) }
        // The space a row was broken at is not on the screen: the letters are compared, and the spaces after the last of them.
        func letters(_ text: String) -> String { text.filter { !$0.isWhitespace } }
        func tail(_ text: String) -> Int { text.reversed().prefix { $0 == " " }.count }
        return tail(shown) == tail(typed) && letters(rows.joined()).hasSuffix(letters(typed))
    }

    /// The row the caret ends, with the spaces typed at its end. Nil: something stands after the caret, or below it.
    private var shown: String? {
        guard row == rows.count - 1, column >= rows[row].count else { return nil }
        return rows[row] + String(repeating: " ", count: column - rows[row].count)
    }

    /// The rows of the first picture, grey or not, and the caret, from zero. The picture: the rows; where the caret is put after them; if the program has a screen of its own, the same
    /// once more for that one; at the end what the program is (OSC 7501). What it draws later is not looked at.
    private static func screen(_ frame: String) -> (rows: [[(scalar: Unicode.Scalar, grey: Bool)]], caret: (row: Int, column: Int))? {
        var rows: [[(scalar: Unicode.Scalar, grey: Bool)]] = [[]], grey = false, caret: (row: Int, column: Int)?
        var rest = frame.unicodeScalars.makeIterator()
        while let scalar = rest.next() {
            switch scalar {
            case "\n": rows.append([])
            case "\u{1b}":
                switch rest.next() {
                case "[":
                    var parameters = "", final = rest.next()
                    while let next = final, !(0x40...0x7e).contains(next.value) { parameters.unicodeScalars.append(next); final = rest.next() }
                    let numbers = parameters.split(separator: ";", omittingEmptySubsequences: false).map { Int($0) }
                    if final == "m" { grey = shade(numbers.map { $0 ?? 0 }, grey) }
                    // Before the first row the caret only goes home.
                    if final == "H", rows.count > 1, numbers.count == 2, let row = numbers[0], let column = numbers[1] { caret = (row - 1, column - 1) }
                    if final == "h", parameters == "?1049" { (rows, grey, caret) = ([[]], false, nil) }
                case "]":
                    var command = ""
                    while let next = rest.next(), next != "\u{7}" {
                        if next == "\u{1b}" { _ = rest.next(); break }
                        command.unicodeScalars.append(next)
                    }
                    if command.hasPrefix("7501;"), let caret { return (rows, caret) }
                case "(", ")": _ = rest.next()
                default: break
                }
            default: if scalar.value >= 0x20 { rows[rows.count - 1].append((scalar, grey)) }
            }
        }
        return nil
    }

    /// Whether the text goes on grey (faint) after these attributes. The numbers of a colour are not attributes.
    private static func shade(_ numbers: [Int], _ grey: Bool) -> Bool {
        var grey = grey, index = 0
        while index < numbers.count {
            switch numbers[index] {
            case 0, 22: grey = false
            case 2: grey = true
            case 38, 48, 58: index += numbers.dropFirst(index + 1).first == 2 ? 4 : 2
            default: break
            }
            index += 1
        }
        return grey
    }
}
