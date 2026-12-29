import Decisions
import Foundation
import Inference

private struct Example: Decodable {
    let id, category, text, expected: String
    let source, next: LayoutSource

    func valid(singleLetters: Bool) throws -> Bool {
        guard let last = try? LayoutInput(text: text, source: source),
              let target = try? LayoutInput(text: expected, source: next),
              last.context == target.context, !id.isEmpty,
              text == last.context + last.typed, expected == target.context + target.typed else { return false }
        if singleLetters && category != "keep" && category != "protected" {
            let word = source == next ? last.typed : last.alternate
            let after = target.typed
            guard !last.context.isEmpty, (category == "combined") == (source != next),
                  word.allSatisfy(\.isLetter), after.allSatisfy(\.isLetter) else { return false }
            if word.count == after.count {
                return ["substitution", "combined"].contains(category) &&
                    zip(word, after).filter { $0 != $1 }.count == 1
            }
            let missing = word.count < after.count
            let (long, short) = missing ? (after, word) : (word, after)
            guard long.count == short.count + 1,
                  category == "combined" || category == (missing ? "missing" : "extra") else { return false }
            return long.indices.contains { i in
                let c = long[i]
                let left = long[..<i], right = long[long.index(after: i)...]
                return left.last != c && right.first != c && left + right == short
            }
        }
        switch category {
        case "protected", "keep": return text == expected && source == next
        case "extra", "missing":
            let base = source == next ? last.typed : last.alternate
            let (long, short) = category == "extra" ? (base, target.typed) : (target.typed, base)
            guard long.count == short.count + 1, long.allSatisfy(\.isLetter) else { return false }
            return long.indices.dropFirst().contains { index in
                guard long[index].lowercased() == long[long.index(before: index)].lowercased() else { return false }
                var shortened = long
                shortened.remove(at: index)
                return shortened.utf16.elementsEqual(short.utf16)
            }
        case "typo", "combined":
            let both = category == "combined"
            guard both == (source != next), text != expected else { return false }
            let word = Array(both ? last.alternate : last.typed)
            return word.indices.dropFirst().contains { index in
                var changed = word
                changed.swapAt(index-1, index)
                return String(changed) == target.typed
            }
        default: return false
        }
    }
}

private struct Result: Encodable {
    let id, category, actual: String
    let source, next: LayoutSource
    let correct, offered: Bool
    let milliseconds: Double
}

private enum Failure: Error { case arguments, fixture }

private func run() throws {
    let args = CommandLine.arguments
    guard args.count == 3 || (args.count == 4 && args[3] == "--letters") else { throw Failure.arguments }
    var seen = Set<String>()
    let rows = try String(contentsOfFile: args[2], encoding: .utf8).split(whereSeparator: \.isNewline).map { line in
        let row = try JSONDecoder().decode(Example.self, from: Data(line.utf8))
        guard try row.valid(singleLetters: args.count == 4), seen.insert(row.id).inserted else { throw Failure.fixture }
        return row
    }
    guard !rows.isEmpty else { throw Failure.fixture }
    let model = try LocalModel(url: URL(fileURLWithPath: args[1]))
    _ = try model.predict(LayoutInput(text: "Hello world", source: .en))
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    for row in rows {
        let start = DispatchTime.now()
        let input = try LayoutInput(text: row.text, source: row.source)
        var actual = row.text
        var next = row.source
        if input.isEditableWord {
            let options = LayoutOptions(last: input).includingSpelling()
            if let selected = try model.rank(options, checkCancellation: {}).selected {
                guard let replacement = selected.replacingWord(in: row.text) else { throw Failure.fixture }
                actual = replacement
                if selected.changesSource { next = row.source.other }
            }
        }
        let result = Result(id: row.id, category: row.category, actual: actual, source: row.source, next: next,
                            correct: actual == row.expected && next == row.next, offered: actual != row.text,
                            milliseconds: Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds)/1e6)
        FileHandle.standardOutput.write(try encoder.encode(result) + Data([10]))
    }
}

do {
    try autoreleasepool { try run() }
} catch {
    FileHandle.standardError.write(Data("Не удалось проверить опечатки. Укажите модель GGUF и корректный файл JSONL.\n".utf8))
    exit(1)
}
