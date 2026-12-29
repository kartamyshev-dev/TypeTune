/// The pieces a BERT model reads a word in: its vocabulary, the longest piece that fits first. Lower case, «ё» and «й» as they are, a sign apart.
public struct WordPiece: Sendable {
    public let begin: Int32, end: Int32
    private let numbers: [String: Int32], unknown: Int32

    /// - vocabulary: one piece a line, in the order of its number.
    public init?(vocabulary: String) {
        var numbers: [String: Int32] = [:]
        for (number, piece) in vocabulary.split(separator: "\n", omittingEmptySubsequences: false).enumerated() where numbers[String(piece)] == nil { numbers[String(piece)] = Int32(number) }
        guard let begin = numbers["[CLS]"], let end = numbers["[SEP]"], let unknown = numbers["[UNK]"] else { return nil }
        (self.numbers, self.begin, self.end, self.unknown) = (numbers, begin, end, unknown)
    }

    public func pieces(_ word: String) -> [Int32] {
        var result: [Int32] = [], run: [Character] = []
        func close() {
            if !run.isEmpty { result += longest(run) }
            run = []
        }
        for character in word.lowercased() {
            if character.isLetter || character.isNumber { run.append(character) } else {
                close()
                if !character.isWhitespace { result.append(numbers[String(character)] ?? unknown) }
            }
        }
        close()
        return result
    }

    private func longest(_ word: [Character]) -> [Int32] {
        guard word.count <= 100 else { return [unknown] }
        var result: [Int32] = [], start = 0
        while start < word.count {
            var stop = word.count
            while stop > start, numbers[(start > 0 ? "##" : "") + String(word[start..<stop])] == nil { stop -= 1 }
            guard stop > start, let number = numbers[(start > 0 ? "##" : "") + String(word[start..<stop])] else { return [unknown] }
            result.append(number)
            start = stop
        }
        return result
    }
}
