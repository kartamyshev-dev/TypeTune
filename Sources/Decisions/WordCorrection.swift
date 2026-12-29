// Case and identifier checks from KeyType CorrectionTargeting.swift, 21df2cc1.
// Copyright (c) 2026 Xi Nai Lai. MIT, see ThirdPartyNotices/KeyType-LICENSE.txt.
enum WordCorrection {
    // In the US layout one interior comma can be the Russian letter б.
    static func hasInteriorComma(_ word: String) -> Bool {
        let parts = word.split(separator: ",", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { part in
            !part.isEmpty && part.allSatisfy { $0.isASCII && $0.isLetter }
        }
    }

    static func protected(_ word: String) -> Bool {
        looksLikeAcronym(word) || looksLikeCamelCase(word) || word.dropFirst().first?.isUppercase == true
    }

    // Broader edits need context. Keep names and isolated short words out of this search.
    static func canExtend(_ word: String, source: LayoutSource, context: String) -> Bool {
        guard (4...12).contains(word.count), word.first?.isLowercase == true,
              LayoutOptions.eligible(word, in: source),
              let previous = context.split(separator: " ").last else { return false }
        // A brand, acronym or language boundary is weak evidence for guessing
        // another letter. The physical layout comparison still runs as usual.
        return LayoutOptions.eligible(String(previous), in: source)
    }

    static func singleEdits(_ word: String, source: LayoutSource) -> [String] {
        let alphabet = source == .ru ? "абвгдеёжзийклмнопрстуфхцчшщъыьэюя" : "abcdefghijklmnopqrstuvwxyz"
        let letters = Array(word)
        var choices = [String]()
        for i in 0...letters.count {
            let prefix = String(letters[..<i])
            let suffix = String(letters[i...])
            if letters.count < 12 {
                for c in alphabet where prefix.last != c && suffix.first != c {
                    choices.append(prefix + String(c) + suffix)
                }
            }
            guard let c = suffix.first else { continue }
            let tail = String(suffix.dropFirst())
            if letters.count > 4 && prefix.last != c && tail.first != c {
                choices.append(prefix + tail)
            }
            for other in alphabet where other != c {
                choices.append(prefix + String(other) + tail)
            }
        }
        return choices
    }

    /// One edit per candidate. The model compares complete strings, including the original.
    static func variants(_ word: String) -> [String] {
        let letters = Array(word.lowercased())
        guard (4...12).contains(letters.count) else { return [] }
        var result: [String] = []
        for i in 1..<letters.count {
            var changed = letters
            if letters[i - 1] == letters[i] {
                changed.remove(at: i)
            } else {
                changed.swapAt(i - 1, i)
            }
            result.append(preservesCase(String(changed), like: word))
        }
        if letters.count < 12 {
            for i in letters.indices {
                if i > 0 && letters[i - 1] == letters[i] { continue }
                if i + 1 < letters.count && letters[i + 1] == letters[i] { continue }
                var changed = letters
                changed.insert(letters[i], at: i)
                result.append(preservesCase(String(changed), like: word))
            }
        }
        return result
    }

    private static func preservesCase(_ replacement: String, like original: String) -> String {
        guard !replacement.isEmpty else { return replacement }
        if original.allSatisfy({ !$0.isLetter || $0.isUppercase }) {
            return replacement.uppercased()
        }
        if let first = original.first,
           first.isUppercase,
           original.dropFirst().allSatisfy({ !$0.isLetter || $0.isLowercase }) {
            return replacement.prefix(1).uppercased() + replacement.dropFirst().lowercased()
        }
        return replacement.lowercased()
    }

    private static func looksLikeAcronym(_ word: String) -> Bool {
        let letters = word.filter(\.isLetter)
        return letters.count > 1 && letters.allSatisfy(\.isUppercase)
    }

    private static func looksLikeCamelCase(_ word: String) -> Bool {
        var hasLowercase = false
        for character in word.dropFirst() {
            if character.isLowercase { hasLowercase = true }
            if hasLowercase && character.isUppercase { return true }
        }
        return false
    }
}
