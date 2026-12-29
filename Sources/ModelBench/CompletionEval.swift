import Decisions
import Foundation
import Inference

/// T8.3/T8.5: evaluation of the continuation engine on fixtures/completion-dev.jsonl and
/// fixtures/completion-s8-dev.jsonl. Three modes:
///   completion-base  MODEL FIXTURE        the old path: `LocalModel.continuation` after `Continuation`
///   completion-raw   MODEL FIXTURE [STOP] the new engine, words with probabilities, no thresholds applied
///   completion-score RAW... [key=value]   thresholds and the 1.0 / 0.3 / 0 scale, off the model
/// Row: {"id", "category": next|protected|word|phrase, "source", "text", "expected", "app"?, "history"?: [..]}.
enum CompletionEval {
    struct Row: Decodable {
        let id, category, text, expected: String
        let source: LayoutSource
        let app: String?
        let history: [String]?
    }

    static func rows(_ path: String) throws -> [Row] {
        try String(contentsOfFile: path, encoding: .utf8).split(whereSeparator: \.isNewline).map {
            try JSONDecoder().decode(Row.self, from: Data($0.utf8))
        }
    }

    static func write(_ object: [String: Any]) throws {
        FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) + Data([10]))
    }

    static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

    // MARK: old path

    static func base(model path: String, fixture: String) throws {
        let model = try LocalModel(url: URL(fileURLWithPath: path))
        _ = try model.continuation("Once upon a ", checkCancellation: {})
        for row in try rows(fixture) {
            var out: [String: Any] = ["id": row.id, "mode": "base", "category": row.category, "expected": row.expected, "text": row.text]
            let start = now()
            var shown = ""
            if let input = Continuation(context: row.text, source: row.source) {
                shown = try model.continuation(input.context, checkCancellation: {}) ?? ""
            }
            out["ms"] = Double(now() - start) / 1e6
            out["shown"] = shown
            try write(out)
        }
    }

    // MARK: new engine, raw

    static func raw(model path: String, fixture: String, stop: Double) throws {
        let model = try LocalModel(url: URL(fileURLWithPath: path))
        _ = try model.phrase(prompt: "Once upon a ", trigger: .nextWord(.en), maxWords: 2)
        for row in try rows(fixture) {
            var variants = [(id: String, text: String)]([(row.id, row.text)])
            // Typing the word letter by letter: 2 and 3 letters of the expected word.
            if row.category == "next", !row.expected.isEmpty {
                for k in 2...3 where row.expected.count > k { variants.append(("\(row.id)#\(k)", row.text + row.expected.prefix(k))) }
            }
            for variant in variants {
                try write(generate(model, row: row, id: variant.id, text: variant.text, stop: stop))
            }
        }
    }

    static func generate(_ model: LocalModel, row: Row, id: String, text: String, stop: Double) throws -> [String: Any] {
        var out: [String: Any] = ["id": id, "row": row.id, "mode": "raw", "category": row.category, "text": text,
                                  "expected": row.expected]
        guard let trigger = CompletionTrigger.analyze(left: text, minPrefix: 2) else {
            out["trigger"] = NSNull()
            return out
        }
        let history = row.history ?? []
        var typedPrefix = ""
        switch trigger {
        case .nextWord: out["trigger"] = "next"
        case let .completeWord(prefix, _): out["trigger"] = "word"; typedPrefix = prefix
        }
        out["prefix"] = typedPrefix
        if !history.isEmpty {
            out["ngram"] = FrequentPhrases(lines: history).suggest(left: text, maxWords: 6) ?? NSNull()
        }
        let examples = CompletionPrompt.examples(history: history, field: text)
        let prompt = CompletionPrompt.build(field: text, app: row.app, examples: examples)
        var timing = LocalModel.PhraseTiming()
        let words = try model.phrase(prompt: prompt, trigger: trigger, maxWords: 6, stopBelow: stop, timing: &timing)
        out["words"] = words.map { ["text": $0.text, "logprob": $0.logprob] }
        out["ms"] = timing.totalMs
        out["promptMs"] = timing.promptMs
        out["promptTokens"] = timing.promptTokens
        out["generatedTokens"] = timing.generatedTokens
        out["examples"] = examples.count
        return out
    }

    // MARK: scoring

    struct Settings {
        var policy = CompletionPolicy.standard(.balanced)
        var relabel = false
    }

    static func settings(_ args: [String]) -> Settings {
        var s = Settings()
        for arg in args {
            let pair = arg.split(separator: "=", maxSplits: 1).map(String.init)
            guard pair.count == 2 else { continue }
            switch pair[0] {
            case "level": if let level = CompletionLevel(rawValue: pair[1]) { s.policy = .standard(level) }
            case "first": s.policy.firstWordMin = Double(pair[1]) ?? s.policy.firstWordMin
            case "next": s.policy.nextWordMin = Double(pair[1]) ?? s.policy.nextWordMin
            case "max": s.policy.maxWords = Int(pair[1]) ?? s.policy.maxWords
            case "prefix": s.policy.minPrefix = Int(pair[1]) ?? s.policy.minPrefix
            case "relabel": s.relabel = pair[1] == "1"
            default: break
            }
        }
        return s
    }

    /// The text the engine would offer after the field text of the row (nil: nothing is shown).
    static func shown(raw: [String: Any], policy: CompletionPolicy) -> String? {
        guard raw["trigger"] is String, let text = raw["text"] as? String,
              CompletionTrigger.analyze(left: text, minPrefix: policy.minPrefix) != nil else { return nil }
        if let phrase = raw["ngram"] as? String, !phrase.isEmpty {
            return phrase.split(separator: " ").prefix(policy.maxWords).joined(separator: " ")
        }
        let words = (raw["words"] as? [[String: Any]] ?? []).compactMap { entry -> GeneratedWord? in
            guard let t = entry["text"] as? String, let p = entry["logprob"] as? Double else { return nil }
            return GeneratedWord(text: t, logprob: p)
        }
        if case let .show(text) = CompletionGate.decide(words, policy: policy) { return text }
        return nil
    }

    /// 1.0 / 0.3 / 0 as in KeyType's benchmark scoring: right offer or right silence 1.0, silence where an
    /// offer was possible 0.3, a wrong offer 0. A phrase is right when each shown word equals the word of the
    /// expected phrase at the same place (a shorter phrase counts, 1 word at least).
    static func score(row: [String: Any], shown: String?, prefix: String) -> (score: Double, right: Int, wrong: Bool) {
        let expected = row["expected"] as? String ?? ""
        let category = row["category"] as? String ?? ""
        guard let shown else { return (expected.isEmpty ? 1.0 : 0.3, 0, false) }
        if expected.isEmpty { return (0, 0, true) }
        // A word completion shows the rest of the typed word: put the typed letters back.
        func bare(_ text: String) -> [String] {
            text.split(separator: " ").map { $0.trimmingCharacters(in: CharacterSet.letters.inverted) }
        }
        let full = bare(prefix + shown), want = bare(expected)
        let matches = zip(full, want).prefix { $0 == $1 }.count
        let right = category == "phrase" ? matches == full.count && full.count <= want.count : matches >= 1 && full[0] == want[0]
        return right ? (1.0, matches, false) : (0, 0, true)
    }

    static func percentile(_ values: [Double], _ p: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int((p * Double(sorted.count - 1)).rounded()))]
    }

    static func scoreFiles(_ files: [String], _ args: [String]) throws {
        if args.contains("sweep=1") {
            for first in stride(from: 0.05, through: 0.951, by: 0.05) {
                for next in [0.3, 0.4, 0.5, 0.6, 0.7] {
                    try scoreFiles(files, args.filter { $0 != "sweep=1" } + ["first=\(first)", "next=\(next)", "line=1"])
                }
            }
            return
        }
        let s = settings(args)
        var total = ["next": [Double](), "protected": [], "word": [], "phrase": [], "typed": []]
        var shownCount = 0, offers = 0, wrong = 0, words = 0, correctWords = 0
        var ms = [Double]()
        var perRow = [[String: Any]]()
        for file in files {
            for line in try String(contentsOfFile: file, encoding: .utf8).split(whereSeparator: \.isNewline) {
                guard var row = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
                let id = row["id"] as? String ?? ""
                let typed = id.contains("#")
                var category = row["category"] as? String ?? ""
                if s.relabel, category == "protected", (row["text"] as? String).map({ !$0.hasSuffix(" ") }) == true {
                    // Mid-word rows of completion-dev: the new engine completes the word, the label of the old
                    // path asked for silence. Expected words are the first words of the "next" rows.
                    let map = ["completion-ru-15": "встречи", "completion-ru-16": "курсе",
                               "completion-en-15": "touch", "completion-en-16": "much"]
                    if let word = map[id] { row["expected"] = word; row["category"] = "word"; category = "word" }
                }
                let shownText = row["mode"] as? String == "base" ? (row["shown"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    : shown(raw: row, policy: s.policy)
                let (value, right, isWrong) = score(row: row, shown: shownText, prefix: row["prefix"] as? String ?? "")
                let key = typed ? "typed" : category
                total[key, default: []].append(value)
                if !typed { offers += 1 }
                if shownText != nil, !typed { shownCount += 1; words += shownText!.split(separator: " ").count; correctWords += right }
                if isWrong, !typed { wrong += 1 }
                if let t = row["ms"] as? Double { ms.append(t) }
                row["shown"] = shownText ?? NSNull()
                row["score"] = value
                row.removeValue(forKey: "words")
                perRow.append(row)
            }
        }
        func sum(_ key: String) -> Double { (total[key] ?? []).reduce(0, +) }
        var out: [String: Any] = [:]
        for key in total.keys.sorted() { out[key] = ["rows": total[key]!.count, "score": (sum(key) * 100).rounded() / 100] }
        out["totalScore"] = ((total.filter { $0.key != "typed" }.values.joined().reduce(0, +)) * 100).rounded() / 100
        out["rows"] = total.filter { $0.key != "typed" }.values.map(\.count).reduce(0, +)
        out["shown"] = shownCount
        out["shownShare"] = Double(shownCount) / Double(max(1, out["rows"] as? Int ?? 1))
        out["wrongShown"] = wrong
        out["meanWordsShown"] = shownCount == 0 ? 0 : Double(words) / Double(shownCount)
        out["correctWordsShown"] = correctWords
        out["msP50"] = percentile(ms, 0.5)
        out["msP95"] = percentile(ms, 0.95)
        out["policy"] = "\(s.policy.level.rawValue) first=\(s.policy.firstWordMin) next=\(s.policy.nextWordMin) max=\(s.policy.maxWords) prefix=\(s.policy.minPrefix)"
        if args.contains("rows=1") {
            for row in perRow { try write(row) }
        }
        if args.contains("line=1") {
            func n(_ key: String) -> String { String(describing: (out[key] as? [String: Any])?["score"] ?? 0) }
            print(String(format: "first=%.2f next=%.2f total=%.1f next:%@ prot:%@ word:%@ phrase:%@ typed:%@ shown=%d wrong=%d",
                         s.policy.firstWordMin, s.policy.nextWordMin, out["totalScore"] as? Double ?? 0, n("next"), n("protected"),
                         n("word"), n("phrase"), n("typed"), shownCount, wrong))
            return
        }
        try write(["summary": out])
        _ = offers
    }

    // MARK: long context latency

    /// A field of 512 characters, an application name and two examples; 40 requests with different last letters.
    static func longContext(model path: String, stop: Double) throws {
        let model = try LocalModel(url: URL(fileURLWithPath: path))
        _ = try model.phrase(prompt: "Once upon a ", trigger: .nextWord(.en), maxWords: 2)
        let sentence = "Мы обсудили план работ на следующую неделю, и я думаю, что нам нужно заранее согласовать сроки с командой. "
        var field = ""
        while field.count < 600 { field += sentence }
        let history = ["Я отправил отчёт по продажам вчера вечером, посмотри пожалуйста.",
                       "Давай созвонимся завтра утром и обсудим сроки по проекту."]
        for i in 0..<40 {
            let tails = ["Давай созвонимся ", "Нужно согласовать сро", "Хорошо, я пришлю ", "Спасибо за помо", "Посмотри пожалуйста на "]
            let text = String(field.prefix(470)) + " " + tails[i % tails.count]
            let row = Row(id: "long-\(i)", category: "next", text: text, expected: "", source: .ru, app: "Telegram", history: history)
            try write(generate(model, row: row, id: row.id, text: text, stop: stop))
        }
        // Typing a letter of the offer: no model, only the shortening.
        let start = now()
        var sink = 0
        for i in 0..<100_000 { sink &+= CompletionShortening.remaining(suggestion: "завтра утром, как договорились", typed: i % 2 == 0 ? "завт" : "завтра у")?.count ?? 0 }
        try write(["id": "shortening", "microsecondsPerCall": Double(now() - start) / 1e3 / 100_000, "sink": sink])
    }
}
