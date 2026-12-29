import Foundation

/// Build 35: Russian words in all their forms (`Words/ru.bin`, `scripts/build_words.py`: Hunspell ru_RU and the project's own list). The macOS
/// dictionary does not know «раскладку», «чата» or «промпт», and a word it does not know could not be offered: «раскадку» became
/// «раскачку». Only membership: 40-bit keys, sorted, searched in the mapped file. A wrong «yes» comes about once in 800 000 lookups.
public struct WordForms: Sendable {
    private static let magic = Data("TTWF2\n".utf8)
    private static let width = 5
    private let keys: Data
    /// The keys at the front that come from the project's own list, sorted apart from the rest.
    private let own: Int

    /// Nil: no such file or another format; the caller then has the system's dictionary alone.
    public init?(contentsOf url: URL) {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        self.init(data: data)
    }

    init?(data: Data) {
        let header = Self.magic.count + 4
        guard data.starts(with: Self.magic), data.count >= header, (data.count - header) % Self.width == 0 else { return nil }
        own = data.dropFirst(Self.magic.count).prefix(4).reduce(0) { $0 << 8 | Int($1) }
        keys = data.dropFirst(header)
        guard own <= keys.count / Self.width else { return nil }
    }

    public var count: Int { keys.count / Self.width }

    /// A capital at the start does not hide a word; names are not in the list (the system's dictionary has them).
    public func contains(_ word: String) -> Bool {
        let key = Self.key(word.lowercased())
        return contains(key, in: 0..<own) || contains(key, in: own..<count)
    }

    /// From the project's own list: «раскладку», «промпт».
    public func isOwn(_ word: String) -> Bool { contains(Self.key(word.lowercased()), in: 0..<own) }

    private func contains(_ key: UInt64, in range: Range<Int>) -> Bool {
        var low = range.lowerBound, high = range.upperBound
        while low < high {
            let middle = (low + high) / 2
            let found = self[middle]
            if found == key { return true }
            if found < key { low = middle + 1 } else { high = middle }
        }
        return false
    }

    private subscript(index: Int) -> UInt64 {
        let start = keys.startIndex + index * Self.width
        return keys[start..<(start + Self.width)].reduce(0) { $0 << 8 | UInt64($1) }
    }

    /// As `key` in `scripts/build_words.py`: FNV-1a, mixed, the low 40 bits.
    static func key(_ word: String) -> UInt64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in word.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01B3 }
        hash ^= hash >> 32
        hash = hash &* 0xFF51_AFD7_ED55_8CCD
        hash ^= hash >> 32
        return hash & ((1 << 40) - 1)
    }

    /// The system's checker and these forms together, for Russian words; its guesses stay the system's. A word only the big dictionary has is
    /// `rare`: «приброшен» exists, and the model liked it more than «проброшен» for «пррброшен».
    public func extending(_ speller: Speller) -> Speller {
        Speller(isWord: { word, language in language == .ru && contains(word) || speller.isWord(word, language) }, guesses: speller.guesses,
                isRare: { word, language in language == .ru && !isOwn(word) && !speller.isWord(word, language) })
    }
}
