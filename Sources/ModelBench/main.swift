import BenchMetrics
import Decisions
import Foundation
import Inference

private struct Fixture: Decodable {
    let id, group, category, context, typed, alternate, expectedText: String
    let source, expectedSource: LayoutSource
    let expected: LayoutChoice

    func input() throws -> LayoutInput {
        let input = try LayoutInput(text: context + typed, source: source)
        let change = expected == .switch
        guard ["ru", "en", "mixed"].contains(group), !id.isEmpty, !category.isEmpty,
              input.context == context, input.typed == typed, input.alternate == alternate,
              expectedText == (change ? alternate : typed),
              expectedSource == (change ? source.other : source)
        else { throw Failure.fixture }
        return input
    }
}

private enum Failure: Error { case arguments, fixture, noPredictions }
private struct Sample: Encodable {
    let id: String
    let prediction: Prediction?
    let milliseconds: Double
}

private struct Benchmark: Encodable {
    let model: String
    let loadMs, firstDecisionMs, margin: Double
    let metrics: Evaluation.Report
    let samples: [Sample]
}

private func measure<T>(_ f: () throws -> T) rethrows -> (T, Double) {
    let start = DispatchTime.now().uptimeNanoseconds
    let value = try f()
    return (value, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
}

private func benchmark(modelURL: URL, fixtures: URL) throws -> Benchmark {
    let lines = try String(contentsOf: fixtures, encoding: .utf8).split(whereSeparator: \.isNewline)
    var ids = Set<String>()
    let cases = try lines.enumerated().map { index, line in
        do {
            let item = try JSONDecoder().decode(Fixture.self, from: Data(line.utf8))
            guard ids.insert(item.id).inserted else { throw Failure.fixture }
            return (item, try item.input())
        } catch {
            FileHandle.standardError.write(Data("Некорректный пример в строке \(index + 1).\n".utf8))
            throw Failure.fixture
        }
    }
    guard !cases.isEmpty else { throw Failure.fixture }
    let (model, loadMs) = try measure { try LocalModel(url: modelURL) }
    let warmup = try LayoutInput(text: "Hello world", source: .en)
    let (_, firstMs) = try measure { try model.predict(warmup) }
    var score = Evaluation()
    var samples = [Sample]()
    for (item, input) in cases {
        let (prediction, ms) = measure { try? model.predict(input) }
        score.record(group: item.group, source: item.source.rawValue, expected: item.expected.rawValue,
                     actual: prediction?.choice.rawValue, milliseconds: ms)
        samples.append(Sample(id: item.id, prediction: prediction, milliseconds: ms))
    }
    guard samples.contains(where: { $0.prediction != nil }) else { throw Failure.noPredictions }
    return Benchmark(model: modelURL.lastPathComponent, loadMs: loadMs, firstDecisionMs: firstMs,
                     margin: LayoutChoice.margin, metrics: score.report(), samples: samples)
}

/// One output line per input line as soon as it is ready, so a long run keeps its partial results.
private func stream(_ body: (String, [String: Any]) throws -> [String: Any]) throws {
    while let line = readLine(), !line.isEmpty {
        guard let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let id = object["id"] as? String else { throw Failure.fixture }
        var row = try body(id, object)
        row["id"] = id
        let data = try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys, .withoutEscapingSlashes])
        FileHandle.standardOutput.write(data + Data([10]))
    }
}

private func run() throws {
    let args = CommandLine.arguments
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let result: Data
    switch (args.count, args.dropFirst().first) {
    case (4, "evaluate"):
        let report = try benchmark(modelURL: URL(fileURLWithPath: args[2]), fixtures: URL(fileURLWithPath: args[3]))
        result = try encoder.encode(report)
    case (4, "check"):
        guard let source = LayoutSource(rawValue: args[3]), let text = readLine() else { throw Failure.arguments }
        let input = try LayoutInput(text: text, source: source)
        let model = try LocalModel(url: URL(fileURLWithPath: args[2]))
        result = try encoder.encode(model.predict(input))
    case (3, "score"), (3, "score-open"):
        // JSON lines: {"id": "...", "lines": ["candidate", ...]} -> {"id", "scores", "ms"}
        // score: "\n" + line + "\n" as in the app; score-open: no final "\n" (unfinished line).
        let closed = args[1] == "score"
        let model = try LocalModel(url: URL(fileURLWithPath: args[2]))
        _ = try? model.scores(["Hello world", "Hello, world"], closed: closed)
        var rows = [String]()
        while let line = readLine(), !line.isEmpty {
            guard let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let id = object["id"] as? String, let lines = object["lines"] as? [String] else { throw Failure.fixture }
            let (scores, ms) = measure { try? model.scores(lines, closed: closed) }
            var row: [String: Any] = ["id": id, "ms": ms]
            row["scores"] = scores ?? NSNull()
            rows.append(String(decoding: try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]), as: UTF8.self))
        }
        result = Data(rows.joined(separator: "\n").utf8)
    case (3, "score-early"):
        // T3.1: the app's own early rule (`EarlyWord`) on whole words typed in the wrong layout or the right one.
        // JSON lines: {"id", "context", "typed", "alternate", "source"} -> {"id", "deltas": {"3": Δ | null, ...}, "ms"}.
        // For each of the 3rd to 5th letter (not past the word): the prefix against its other-layout keys in the open
        // frame, left context from the line as the field would show it. null: the rule declines that prefix.
        let model = try LocalModel(url: URL(fileURLWithPath: args[2]))
        _ = try? model.scores(["Hello world", "Hello, world"], closed: false)
        try stream { _, object in
            guard let context = object["context"] as? String, let typed = object["typed"] as? String,
                  let alternate = object["alternate"] as? String, let name = object["source"] as? String,
                  let source = LayoutSource(rawValue: name), typed.count == alternate.count else { throw Failure.fixture }
            var deltas: [String: Any] = [:]
            var total = 0.0
            for length in EarlyWord.lengths where length <= typed.count {
                let prefix = String(typed.prefix(length))
                guard let word = EarlyWord(prefix: prefix, field: .read(context + prefix), history: "",
                                           startsAfterBoundary: true, source: source,
                                           alternate: String(alternate.prefix(length)), codeHost: false) else {
                    deltas[String(length)] = NSNull()
                    continue
                }
                let (scores, ms) = measure { try? model.scores(word.lines, closed: false) }
                total += ms
                deltas[String(length)] = scores.map { $0[1] - $0[0] } ?? NSNull()
            }
            return ["deltas": deltas, "ms": total]
        }
        return
    case (3, "score-pair"):
        // T3.2: the app's own two stages on a phrase typed in one layout: the second word's decision (BoundaryWord and
        // the model's rank, margin 2), or, for a short first word with no context, the four readings of both words in one call (PairWord).
        // JSON lines: {"id", "first", "second", "source"} -> {"id", "outcome": "none" | "second" | "both" | "declined"}.
        let model = try LocalModel(url: URL(fileURLWithPath: args[2]))
        _ = try? model.scores(["Hello world", "Hello, world"], closed: false)
        try stream { _, object in
            guard let first = object["first"] as? String, let second = object["second"] as? String,
                  let name = object["source"] as? String, let source = LayoutSource(rawValue: name) else { throw Failure.fixture }
            func other(_ word: String) throws -> String { try LayoutInput(text: word, source: source).alternate }
            guard let word = BoundaryWord(word: second, field: .read(first + " " + second), history: "",
                                          startsAfterBoundary: true, source: source, alternate: try other(second),
                                          boundary: " ", codeHost: false) else { return ["outcome": "declined"] }
            // The app's `BoundaryDecision.decide`: with a pair, one call of four lines; without, the word's own options.
            guard let pair = word.pair(firstAlternate: { try? other($0) }) else {
                let decision = try model.rank(word.options) {}
                return ["outcome": word.edit(decision, layout: "x") == nil ? "none" : "second"]
            }
            if pair.listed { return ["outcome": "both", "listed": true] }
            let scores = try model.scores(pair.lines, closed: true)
            let gap = scores[scores.count - 1] - scores.dropLast().max()!
            if pair.decide(scores: scores) { return ["outcome": "both", "gap": gap] }
            let own = word.options.decide(scores: pair.own(scores: scores)).flatMap { word.edit($0, layout: "x") }
            return ["outcome": own == nil ? "none" : pair.firstFollows ? "both" : "second", "gap": gap]
        }
        return
    case (4, "split-check"):
        // T6.3 (typo batch in parts): JSON lines {"id", "head", "right"}; the 16 cheapest candidates are scored as the app scores a typo job
        // (`lines`, closed frame), in one go and in parts of `maxRows` lines; prints per line the largest score difference and
        // whether the best candidate (and the margin over the original) is the same, and the time of both.
        let model = try LocalModel(url: URL(fileURLWithPath: args[2]))
        guard let parts = Int(args[3]), parts > 0 else { throw Failure.arguments }
        let system = systemSpeller()
        let speller = Speller(isWord: { word, language in system.isWord(word, language) },
                              guesses: { word, language in system.guesses(word, language) })
        _ = try? model.scores(["Hello world", "Hello, world"])
        try stream { id, object in
            guard let head = object["head"] as? String, let right = object["right"] as? String,
                  let found = Candidates.generate(head: head, speller: speller), found.candidates.count >= 2
            else { return ["skipped": true] }
            let lines = [head + right] + found.candidates.map { $0.head + right }
            let (whole, wholeMs) = try measure { try model.scores(lines) }
            let (split, splitMs) = try measure { try model.scores(lines, maxRows: parts) }
            func best(_ s: [Double]) -> Int { (1..<s.count).max { s[$0] < s[$1] }! }
            let drift = zip(whole, split).map { abs($0 - $1) }.max() ?? 0
            // A comparison stopped after its first decode and asked again with the same progress ends with the same scores.
            let progress = LocalModel.ScoreProgress()
            // Stopped right after its first part (and a foreign request in between), then asked again.
            _ = try? model.scores(lines, maxRows: parts, progress: progress) { if progress.done >= min(parts, lines.count) { throw CancellationError() } }
            let resumedFrom = progress.done
            _ = try? model.scores(["Hello world", "Hello, world"])
            let resumed = try model.scores(lines, maxRows: parts, progress: progress)
            let chosenWhole = Candidates.choose(found, scores: whole, .nextWord)?.head
            let chosenSplit = Candidates.choose(found, scores: split, .nextWord)?.head
            var row: [String: Any] = ["lines": lines.count, "drift": drift, "sameBest": best(whole) == best(split),
                                      "sameChoice": chosenWhole == chosenSplit, "resumeSame": resumed == split, "resumedFrom": resumedFrom, "chosen": chosenWhole != nil,
                                      "wholeMs": wholeMs, "splitMs": splitMs]
            row["choiceWhole"] = chosenWhole ?? NSNull()
            row["choiceSplit"] = chosenSplit ?? NSNull()
            return row
        }
        return
    case (3, "score-stream"):
        // One request per line, answered at once (for decisions that depend on earlier answers):
        // {"id", "lines", "closed": true|false} -> {"id", "scores", "ms"}
        let model = try LocalModel(url: URL(fileURLWithPath: args[2]))
        _ = try? model.scores(["Hello world", "Hello, world"], closed: false)
        while let line = readLine(), !line.isEmpty {
            guard let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let id = object["id"] as? String, let lines = object["lines"] as? [String] else { throw Failure.fixture }
            let closed = object["closed"] as? Bool ?? true
            let (scores, ms) = measure { try? model.scores(lines, closed: closed) }
            var row: [String: Any] = ["id": id, "ms": ms]
            row["scores"] = scores ?? NSNull()
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]) + Data([10]))
        }
        return
    case (3, "question"):
        // T7.1 parity with the harness: JSON lines {"id", "text"} (a typed sentence ending with «.») -> {"id", "job",
        // "lines", "scores", "replace", "ms"}. The lines are made by the app's `QuestionMark.job`, scored as the app
        // scores them (closed frame, `scores(lines)`), decided by `QuestionMark.replaces` (t2 = 0).
        let model = try LocalModel(url: URL(fileURLWithPath: args[2]))
        _ = try? model.scores(["Hello world", "Hello, world"], closed: false)
        while let line = readLine(), !line.isEmpty {
            guard let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let id = object["id"] as? String, let text = object["text"] as? String else { throw Failure.fixture }
            var row: [String: Any] = ["id": id]
            if let job = QuestionMark.job(left: text + " ") {
                let (scores, ms) = measure { try? model.scores(job.lines, closed: true) }
                row["job"] = true
                row["lines"] = job.lines
                row["ms"] = ms
                row["scores"] = scores ?? NSNull()
                row["replace"] = scores.map(QuestionMark.replaces(scores:)) ?? NSNull()
            } else {
                row["job"] = false
            }
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]) + Data([10]))
        }
        return
    case (3, "continue"):
        // JSON lines: {"id", "text", "samples", "words", "seed"} -> {"id", "continuations", "ms"}
        let model = try LocalModel(url: URL(fileURLWithPath: args[2]))
        _ = try? model.continuations("Hello world", samples: 1, words: 2)
        while let line = readLine(), !line.isEmpty {
            guard let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let id = object["id"] as? String, let text = object["text"] as? String else { throw Failure.fixture }
            let samples = object["samples"] as? Int ?? 2, words = object["words"] as? Int ?? 6
            let seed = UInt64(object["seed"] as? Int ?? 1)
            let (out, ms) = measure { try? model.continuations(text, samples: samples, words: words, seed: seed) }
            var row: [String: Any] = ["id": id, "ms": ms]
            row["continuations"] = out ?? NSNull()
            let data = try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])
            FileHandle.standardOutput.write(data + Data([10]))
        }
        return
    case (2, "candidates"), (3, "candidates") where args.count == 2 || args[2] == "words" || args[2].hasSuffix(".bin"):
        // JSON lines: {"id", "head"} -> {"id", "real", "ms", "wordMs", "guessMs", "checks", "candidates": [...]}.
        // `words`: the system checker only filters variants by membership, without its guesses.
        // FILE.bin: the app's word forms beside the system's dictionary (build 35).
        // only:FILE.bin: those forms alone, as at Enter (`EnterTypo`).
        let alone = args.count == 3 && args[2].hasPrefix("only:")
        let forms = args.count == 3 && args[2] != "words" ? WordForms(contentsOf: URL(fileURLWithPath: alone ? String(args[2].dropFirst(5)) : args[2])) : nil
        if args.count == 3, args[2] != "words", forms == nil { throw Failure.arguments }
        let none = Speller(isWord: { _, _ in false }, guesses: { _, _ in [] })
        let whole = forms?.extending(systemSpeller()) ?? systemSpeller()
        let system = alone ? Speller(isWord: forms!.extending(none).isWord, guesses: none.guesses, isRare: whole.isRare) : whole
        let words = args.count == 3 && args[2] == "words"
        var wordMs = 0.0, guessMs = 0.0, checks = 0
        let speller = Speller(isWord: { word, language in
            checks += 1
            let (known, ms) = measure { system.isWord(word, language) }
            wordMs += ms
            return known
        }, guesses: { word, language in
            guard !words else { return [] }
            let (found, ms) = measure { system.guesses(word, language) }
            guessMs += ms
            return found
        }, isRare: system.isRare)
        try stream { id, object in
            guard let head = object["head"] as? String else { throw Failure.fixture }
            (wordMs, guessMs, checks) = (0, 0, 0)
            let (found, ms) = measure { Candidates.generate(head: head, speller: speller) }
            let spent: [String: Any] = ["ms": ms, "wordMs": wordMs, "guessMs": guessMs, "checks": checks]
            guard let found else { return spent.merging(["skipped": true]) { a, _ in a } }
            return spent.merging(["real": found.real, "candidates": found.candidates.map {
                ["head": $0.head, "kind": $0.kind.rawValue, "edits": $0.edits, "cost": $0.cost] as [String: Any]
            }]) { a, _ in a }
        }
        return
    case (4, "candidates"):
        // Ablation without the system spell checker: every edit, ranked by prior cost plus
        // WEIGHT nats per extra model token against the original, the cheapest 16 kept.
        let model = try LocalModel(url: URL(fileURLWithPath: args[2]))
        guard let weight = Double(args[3]) else { throw Failure.arguments }
        let any = Speller(isWord: { _, _ in true }, guesses: { _, _ in [] })
        try stream { id, object in
            guard let head = object["head"] as? String else { throw Failure.fixture }
            let (found, ms) = try measure { () throws -> [[String: Any]]? in
                guard let all = Candidates.generate(head: head, speller: any, limit: .max) else { return nil }
                let base = try model.tokenCount(head)
                return try all.candidates.map { ($0.cost + weight * Double(try model.tokenCount($0.head) - base), $0) }
                    .sorted { ($0.0, $0.1.head) < ($1.0, $1.1.head) }.prefix(Candidates.limit).map {
                        ["head": $0.1.head, "kind": $0.1.kind.rawValue, "edits": $0.1.edits, "cost": $0.1.cost, "rank": $0.0]
                    }
            }
            guard let found else { return ["skipped": true, "ms": ms] }
            return ["ms": ms, "candidates": found]
        }
        return
    case (4, "completion-base"): try CompletionEval.base(model: args[2], fixture: args[3]); return
    case (4, "completion-raw"): try CompletionEval.raw(model: args[2], fixture: args[3], stop: 0); return
    case (5, "completion-raw"): try CompletionEval.raw(model: args[2], fixture: args[3], stop: Double(args[4]) ?? 0); return
    case (3, "completion-long"): try CompletionEval.longContext(model: args[2], stop: 0); return
    case (4, "completion-long"): try CompletionEval.longContext(model: args[2], stop: Double(args[3]) ?? 0); return
    case (_, "completion-score"): try CompletionEval.scoreFiles(args.dropFirst(2).filter { !$0.contains("=") }, args); return
    default: throw Failure.arguments
    }
    FileHandle.standardOutput.write(result + Data([10]))
}

do {
    try autoreleasepool { try run() }
} catch {
    let message: String
    switch error {
    case Failure.arguments: message = "ModelBench evaluate MODEL.gguf DATA.jsonl | ModelBench check MODEL.gguf ru|en < phrase.txt | ModelBench score MODEL.gguf < lines.jsonl | ModelBench candidates [words | MODEL.gguf WEIGHT] < heads.jsonl"
    case Failure.fixture: message = "Проверьте входные данные."
    case let failure as InferenceError: message = failure.localizedDescription
    default: message = "Не удалось выполнить оценку. Проверьте файлы и длину фразы."
    }
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}
