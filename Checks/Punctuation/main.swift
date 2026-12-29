import Decisions
import Foundation
import Inference

private struct Example: Decodable {
    let id, text, expected: String
    let trigger: SignEdits.Trigger
}

private struct Result: Encodable {
    let id, actual, leader: String
    let count: Int
    let gap: Double?
    let milliseconds: Double
}

private enum Failure: Error { case arguments, fixture, prediction }

private func compare(_ input: SignEdits, model: LocalModel) throws -> (count: Int, rank: SignEdits.Ranking?) {
    let rank = try model.rank(input, checkCancellation: {})
    if let change = rank?.preview {
        guard let after = change.applying(to: input.text),
              change.applying(to: after, undo: true)?.utf16.elementsEqual(input.text.utf16) == true
        else { throw Failure.prediction }
    }
    return (input.candidates.count, rank)
}

private func run() throws {
    let args = CommandLine.arguments
    guard args.count == 3 else { throw Failure.arguments }
    if args[2] == "--preview" {
        let model = try LocalModel(url: URL(fileURLWithPath: args[1]))
        while let line = readLine() {
            let input = SignEdits(text: line, trigger: .command)
            let (_, rank) = try compare(input, model: model)
            print(rank?.leader ?? line)
        }
        return
    }
    var seen = Set<String>()
    let rows = try String(contentsOfFile: args[2], encoding: .utf8).split(whereSeparator: \.isNewline).map {
        let row = try JSONDecoder().decode(Example.self, from: Data($0.utf8))
        guard !row.id.isEmpty, !row.text.isEmpty, seen.insert(row.id).inserted,
              SignEdits(text: row.text, trigger: row.trigger).candidates.contains(where: {
                  $0.utf16.elementsEqual(row.expected.utf16)
              }) else { throw Failure.fixture }
        return row
    }
    guard !rows.isEmpty else { throw Failure.fixture }
    let model = try LocalModel(url: URL(fileURLWithPath: args[1]))
    _ = try model.rank(SignEdits(text: "Hello Jane.", trigger: .sentence), checkCancellation: {})
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    for row in rows {
        let start = DispatchTime.now()
        let input = SignEdits(text: row.text, trigger: row.trigger)
        let (count, rank) = try compare(input, model: model)
        let result = Result(id: row.id, actual: rank?.suggested?.after ?? row.text,
                            leader: rank?.leader ?? row.text, count: count, gap: rank?.gap,
                            milliseconds: Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds)/1e6)
        FileHandle.standardOutput.write(try encoder.encode(result) + Data([10]))
    }
}

do {
    try autoreleasepool { try run() }
} catch {
    FileHandle.standardError.write(Data("Не удалось проверить пунктуацию. Проверьте файл GGUF, разметку и оценки.\n".utf8))
    exit(1)
}
