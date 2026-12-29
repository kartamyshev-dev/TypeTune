import Decisions
import Foundation
import Inference

private struct Failure: Error { let name: String }

private struct Sample: Encodable {
    let text: String
    let baseCandidates: Int
    let microseconds: UInt64
}

private func run(_ url: URL) throws {
    let model = try LocalModel(url: url)
    let inputs: [(String, LayoutSource, String)] = [
        ("приввет", .ru, "привет"), ("рудщ", .ru, "hello"),
        ("helo", .en, "hello"), ("ghbddtn", .en, "привет"),
        ("Я отпарвлю", .ru, "отправлю"), ("ghbdtn vbh", .en, "привет мир")
    ]

    func pick(_ index: Int, cancel: () throws -> Void = {}) throws -> Int {
        let (text, source, expected) = inputs[index]
        let input = try LayoutInput(text: text, source: source)
        let options = LayoutOptions(last: input, freshFrom: 0).includingSpelling()
        guard try model.rank(options, checkCancellation: cancel).selected?.alternate == expected
        else { throw Failure(name: text) }
        return options.lines.count
    }

    // Cancel after decoding has started. The next requests must still be independent.
    _ = try pick(0)
    var checks = 0
    do {
        _ = try pick(1) {
            checks += 1
            if checks == 4 { throw CancellationError() }
        }
        throw Failure(name: "Пропущена отмена")
    } catch is CancellationError {}
    // A long common prompt takes the sequence snapshot path. Interrupt a
    // comparison at several points, then interleave an unrelated request.
    let text = "Мне нужно переслать письмо и я решил ещё раз попробовать использовать GitHub отпарвить"
    let options = LayoutOptions(last: try LayoutInput(text: text, source: .ru)).includingSpelling()
    let baseline = try model.rank(options, checkCancellation: {})
    for stop in [1, 3, 7, 21, 24, 34] {
        var index = 0
        do {
            _ = try model.rank(options) {
                index += 1
                if index == stop { throw CancellationError() }
            }
            throw Failure(name: "Пропущена отмена при оценке длинной строки")
        } catch is CancellationError {}
        _ = try pick(0)
        let retry = try model.rank(options, checkCancellation: {})
        guard retry.choice == baseline.choice && retry.selected?.alternate == baseline.selected?.alternate else {
            throw Failure(name: "Повторная оценка после отмены")
        }
    }
    var samples = [Sample]()
    for _ in 0..<3 {
        for i in inputs.indices {
            let start = DispatchTime.now()
            let count = try pick(i)
            let us = (DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1000
            samples.append(Sample(text: inputs[i].0, baseCandidates: count, microseconds: us))
        }
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    for sample in samples { print(String(decoding: try encoder.encode(sample), as: UTF8.self)) }
}

private func milliseconds(_ start: DispatchTime) -> Double {
    Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6
}

private func percentile(_ values: [Double], _ p: Double) -> Double {
    let sorted = values.sorted()
    return sorted[min(sorted.count - 1, Int((Double(sorted.count) * p).rounded(.up)) - 1)]
}

/// G3: the key pipeline's decision, `LocalModel.rank` over the word and its physical alternative
/// (2 lines) or with the previous word as a pair (4 lines), after 0–120 characters of context.
private func boundary(_ url: URL, fixture: URL) throws {
    // Cold: the first decision after loading, without and with the warm-up of one token.
    let probe = try LayoutOptions(last: LayoutInput(text: "Это дело моих her", source: .en))
    for warm in [false, true] {
        var start = DispatchTime.now()
        let model = try LocalModel(url: url)
        let load = milliseconds(start)
        start = DispatchTime.now()
        if warm { try model.warmUp() }
        let warmUp = milliseconds(start)
        start = DispatchTime.now()
        _ = try model.rank(probe, checkCancellation: {})
        print("cold warm_up=\(warm) load_ms=\(Int(load)) warm_up_ms=\(String(format: "%.1f", warmUp)) " +
              "first_decision_ms=\(String(format: "%.1f", milliseconds(start)))")
    }
    let model = try LocalModel(url: url)
    try model.warmUp()
    let contexts = [
        "",
        "Привет, как дела? ",
        "Завтра утром я отправлю тебе отчёт и ",
        "Мы обсудили план на неделю, проверили задачи и решили, что начнём с ",
        "Добрый день! Спасибо за письмо. Я посмотрел черновик договора и хочу уточнить пару моментов по срокам и ",
        "Yesterday we met with the team, reviewed the open issues in the tracker and agreed that the next release should "
    ]
    let words: [(String, LayoutSource)] = [("ghbdtn", .en), ("her", .en), ("руддщ", .ru), ("vjb[", .en)]
    var samples: [(lines: Int, context: Int, ms: Double)] = []
    for round in 0..<6 {
        for context in contexts {
            for (word, source) in words {
                let input = try LayoutInput(text: context + word, source: source)
                for options in [LayoutOptions(last: input), LayoutOptions(last: input, freshFrom: 0)] {
                    let start = DispatchTime.now()
                    _ = try model.rank(options, checkCancellation: {})
                    let ms = milliseconds(start)
                    if round > 0 { samples.append((options.lines.count, context.count, ms)) }
                }
            }
        }
    }
    for lines in Set(samples.map(\.lines)).sorted() {
        for bucket in [0...0, 1...40, 41...80, 81...120] {
            let values = samples.filter { $0.lines == lines && bucket.contains($0.context) }.map(\.ms)
            guard !values.isEmpty else { continue }
            print("lines=\(lines) context=\(bucket.lowerBound)-\(bucket.upperBound) n=\(values.count) " +
                  "p50_ms=\(String(format: "%.1f", percentile(values, 0.5))) p95_ms=\(String(format: "%.1f", percentile(values, 0.95))) " +
                  "max_ms=\(String(format: "%.1f", values.max()!))")
        }
        let values = samples.filter { $0.lines == lines }.map(\.ms)
        print("lines=\(lines) all n=\(values.count) p50_ms=\(String(format: "%.1f", percentile(values, 0.5))) " +
              "p95_ms=\(String(format: "%.1f", percentile(values, 0.95))) max_ms=\(String(format: "%.1f", values.max()!))")
    }

    // As typed: the model idles 100–300 ms between boundaries.
    var idle: [Double] = []
    for round in 0..<4 {
        for context in contexts {
            for (word, source) in words {
                Thread.sleep(forTimeInterval: Double(100 + (round * 37 + idle.count * 53) % 200) / 1000)
                let options = LayoutOptions(last: try LayoutInput(text: context + word, source: source))
                let start = DispatchTime.now()
                _ = try model.rank(options, checkCancellation: {})
                idle.append(milliseconds(start))
            }
        }
    }
    print("lines=2 idle_100_300ms n=\(idle.count) p50_ms=\(String(format: "%.1f", percentile(idle, 0.5))) " +
          "p95_ms=\(String(format: "%.1f", percentile(idle, 0.95))) max_ms=\(String(format: "%.1f", idle.max()!))")

    // In the app the previous word's suggestion (spelling variants) may hold the serial model queue.
    // The boundary cancels it; cancellation lands between batches. Time from the boundary to its decision.
    let spelling = try LayoutOptions(last: LayoutInput(text: contexts[3] + "отпарвить", source: .ru)).includingSpelling()
    var start = DispatchTime.now()
    _ = try model.rank(spelling, checkCancellation: {})
    let spellingMs = milliseconds(start)
    let queue = DispatchQueue(label: "model")
    var queued: [Double] = []
    for index in 0..<30 {
        let cancelled = NSLock()
        var stop = false
        queue.async { _ = try? model.rank(spelling) { if cancelled.withLock({ stop }) { throw CancellationError() } } }
        Thread.sleep(forTimeInterval: Double(index % 6) * 0.008)
        start = DispatchTime.now()
        cancelled.withLock { stop = true }
        let boundary = try LayoutOptions(last: LayoutInput(text: contexts[index % contexts.count] + "ghbdtn", source: .en))
        queue.sync { _ = try? model.rank(boundary, checkCancellation: {}) }
        queued.append(milliseconds(start))
        Thread.sleep(forTimeInterval: 0.15)
    }
    print("spelling_rank_ms=\(String(format: "%.1f", spellingMs)) lines=\(spelling.lines.count) " +
          "boundary_after_cancel n=\(queued.count) p50_ms=\(String(format: "%.1f", percentile(queued, 0.5))) " +
          "p95_ms=\(String(format: "%.1f", percentile(queued, 0.95))) max_ms=\(String(format: "%.1f", queued.max()!))")

    // The same fixture through the existing comparison and through the boundary rules: rules may only
    // turn a decision into "no edit", never create a switch the comparison did not make.
    struct Item: Decodable { let id, context, typed, alternate, expected: String; let source: LayoutSource }
    var counts: [String: Int] = [:]
    for line in try String(contentsOf: fixture, encoding: .utf8).split(whereSeparator: \.isNewline) {
        let item = try JSONDecoder().decode(Item.self, from: Data(line.utf8))
        let input = try LayoutInput(text: item.context + item.typed, source: item.source)
        let before = try model.predict(input).choice == .switch
        var after = false
        if let word = BoundaryWord(word: item.typed, field: .read(item.context + item.typed), history: "",
                                   startsAfterBoundary: false, source: item.source, alternate: item.alternate,
                                   boundary: " ", codeHost: false) {
            let decision = try model.rank(word.options, checkCancellation: {})
            after = word.edit(decision, layout: "other") != nil
        } else {
            counts["filtered", default: 0] += 1
        }
        let truth = item.expected == "switch"
        counts["\(truth ? "switch" : "keep")_predict_switch", default: 0] += before ? 1 : 0
        counts["\(truth ? "switch" : "keep")_boundary_switch", default: 0] += after ? 1 : 0
        counts[truth ? "switch_total" : "keep_total", default: 0] += 1
        if after && !before { counts["boundary_only", default: 0] += 1 }
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    print("fixture " + String(decoding: try encoder.encode(counts), as: UTF8.self))
}

/// G9: commas while typing. Same lines as the app (`TypingComma`), `scores(closed: false)` as G8 `score-open`.
/// Model level only: no tap, no Accessibility, no Workbench queue.
private func commas(_ url: URL, fixture: URL, recorded: URL) throws {
    let model = try LocalModel(url: url)
    try model.warmUp()
    func ms(_ block: () throws -> Void) rethrows -> Double {
        let start = DispatchTime.now()
        try block()
        return milliseconds(start)
    }
    func report(_ name: String, _ values: [Double]) {
        print("\(name) n=\(values.count) p50_ms=\(String(format: "%.1f", percentile(values, 0.5))) " +
              "p95_ms=\(String(format: "%.1f", percentile(values, 0.95))) max_ms=\(String(format: "%.1f", values.max()!))")
    }
    // Units at k = 2 as the app builds them after the space, with gold commas left of the gap (G8 `data.py`).
    var units: [(id: String, comma: TypingComma, typed: String)] = []
    for line in try String(contentsOf: fixture, encoding: .utf8).split(whereSeparator: \.isNewline) {
        guard let row = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let id = row["id"] as? String, var text = row["text"] as? String, row["kind"] as? String != "fragment"
        else { continue }
        while let last = text.last, ".?!".contains(last) { text.removeLast() }
        let raw = text.split(separator: " ").map(String.init)
        let words = raw.map { $0.hasSuffix(",") ? String($0.dropLast()) : $0 }
        for gap in 0..<max(0, words.count - 2) {
            let typed = (0..<(gap + 3)).map { words[$0] + (raw[$0].hasSuffix(",") && $0 < gap ? "," : "") }
                .joined(separator: " ") + " "
            if let comma = TypingComma(left: typed, lag: 2) { units.append(("\(id):\(gap):2", comma, typed)) }
        }
    }
    var scores: [String: [Double]] = [:]
    for line in try String(contentsOf: recorded, encoding: .utf8).split(whereSeparator: \.isNewline) {
        guard let row = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let id = row["id"] as? String, let values = row["scores"] as? [Double] else { continue }
        scores[id] = values
    }
    // Spot check: 20 units spread over the fixture, the app's lines against G8's recorded scores.
    var drift = 0.0, flips = 0, checked = 0
    for index in stride(from: 0, to: units.count, by: max(1, units.count / 20)).prefix(20) {
        let unit = units[index]
        guard let expected = scores[unit.id] else { throw Failure(name: "нет оценки G8 \(unit.id)") }
        let actual = try model.scores(unit.comma.lines, closed: false)
        drift = max(drift, zip(actual, expected).map { abs($0 - $1) }.max() ?? 0)
        if unit.comma.decide(actual) != unit.comma.decide(expected) { flips += 1 }
        checked += 1
    }
    print("spot_check units=\(checked) max_abs_diff=\(String(format: "%.4f", drift)) decision_flips=\(flips)")

    // A comma decision alone (2 lines), as after a space.
    var alone: [Double] = []
    for round in 0..<3 {
        for unit in units.prefix(120) {
            let value = try ms { _ = try model.scores(unit.comma.lines, closed: false) }
            if round > 0 { alone.append(value) }
        }
    }
    report("comma_alone lines=2", alone)

    // The pair at the next space: a comma call for the previous space runs on the serial model queue when the
    // layout decision arrives. The app cancels the comma task first (checked between batches); compared with
    // waiting for the whole comma call. Time from the layout request to its result.
    let queue = DispatchQueue(label: "model")
    let layouts: [LayoutOptions] = try units.prefix(30).map {
        try LayoutOptions(last: LayoutInput(text: $0.typed + "ghbdtn", source: .en))
    }
    for cancel in [true, false] {
        var waited: [Double] = []
        for (index, unit) in units.prefix(30).enumerated() {
            let lock = NSLock()
            var stop = false
            queue.async {
                _ = try? model.scores(unit.comma.lines, closed: false) {
                    if lock.withLock({ stop }) { throw CancellationError() }
                }
            }
            Thread.sleep(forTimeInterval: Double(index % 5) * 0.006)
            let start = DispatchTime.now()
            if cancel { lock.withLock { stop = true } }
            queue.sync { _ = try? model.rank(layouts[index], checkCancellation: {}) }
            waited.append(milliseconds(start))
            Thread.sleep(forTimeInterval: 0.1)
        }
        report("layout_behind_comma cancel=\(cancel)", waited)
    }
    // Both at one space in turn (layout in the hold, then the comma call after the space is released).
    var both: [Double] = []
    for (index, unit) in units.prefix(30).enumerated() {
        both.append(try ms {
            _ = try model.rank(layouts[index], checkCancellation: {})
            _ = try model.scores(unit.comma.lines, closed: false)
        })
    }
    report("layout_then_comma", both)

    // Enter (decision 50): the layout of the last word, then commas in the finished sentence (up to 3 gaps).
    var sentences: [(String, LayoutOptions)] = []
    for unit in units where unit.typed.count > 20 {
        let text = String(unit.typed.dropLast())
        guard let last = text.split(separator: " ").last else { continue }
        let context = String(text.dropLast(last.count))
        sentences.append((text, try LayoutOptions(last: LayoutInput(text: context + "ghbdtn", source: .en))))
        if sentences.count == 40 { break }
    }
    var layoutOnly: [Double] = [], layoutCommas: [Double] = [], gapCounts: [Int] = []
    for round in 0..<3 {
        for (text, options) in sentences {
            let one = try ms { _ = try model.rank(options, checkCancellation: {}) }
            var gaps = 0
            let two = try ms {
                _ = try model.rank(options, checkCancellation: {})
                let found = TypingComma.sentence(left: text, end: .enter) { _ in false }
                gaps = found.count
                for gap in found { _ = try model.scores(gap.lines, closed: false) }
            }
            if round > 0 {
                layoutOnly.append(one)
                layoutCommas.append(two)
                gapCounts.append(gaps)
            }
        }
    }
    report("enter_layout_only", layoutOnly)
    report("enter_layout_and_commas gaps_mean=\(String(format: "%.2f", Double(gapCounts.reduce(0, +)) / Double(gapCounts.count)))",
           layoutCommas)
}

/// G9 after the synthetic run: typing at a steady pace. At each space the layout decision (held, measured from its
/// request to its result) goes first; then every undecided comma gap (k ≥ 2, the oldest first), one pair per job on
/// the serial model queue. The next space cancels the comma jobs not started; one already running finishes first.
private func typing(_ url: URL, fixture: URL) throws {
    let model = try LocalModel(url: url)
    try model.warmUp()
    var sentences: [[String]] = []
    for line in try String(contentsOf: fixture, encoding: .utf8).split(whereSeparator: \.isNewline) {
        guard let row = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              row["lang"] as? String == "ru", row["kind"] as? String == "comma", var text = row["text"] as? String
        else { continue }
        while let last = text.last, ".?!".contains(last) { text.removeLast() }
        let words = text.replacingOccurrences(of: ",", with: "").split(separator: " ").map(String.init)
        if words.count >= 5 { sentences.append(words) }
        if sentences.count == 24 { break }
    }
    let queue = DispatchQueue(label: "model")
    for interval in [80, 100, 120] {
        var layout: [Double] = [], waited = 0, decided = 0, gapsTotal = 0
        for words in sentences {
            let cancelled = NSLock()
            var generation = 0
            var done = Set<String>()
            let doneLock = NSLock()
            var line = ""
            var next = DispatchTime.now()
            for word in words {
                next = next + .milliseconds(interval * (word.count + 1))
                while DispatchTime.now() < next { Thread.sleep(forTimeInterval: 0.002) }
                // The space: comma jobs not started yet are cancelled; the layout decision is queued behind a running one.
                cancelled.withLock { generation += 1 }
                let options = try LayoutOptions(last: LayoutInput(text: line + word, source: .ru))
                let start = DispatchTime.now()
                var busy = false
                queue.sync {
                    busy = milliseconds(start) > 2
                    _ = try? model.rank(options, checkCancellation: {})
                }
                layout.append(milliseconds(start))
                if busy { waited += 1 }
                line += word + " "
                let mine = cancelled.withLock { generation }
                let gaps = TypingComma.candidates(left: line) { prefix in doneLock.withLock { done.contains(prefix) } }
                for gap in gaps {
                    queue.async {
                        guard cancelled.withLock({ generation == mine }) else { return }
                        _ = try? model.scores(gap.lines, closed: false)
                        doneLock.withLock { _ = done.insert(gap.prefix) }
                    }
                }
            }
            queue.sync {}
            let total = max(0, words.count - 2)
            gapsTotal += total
            decided += min(total, done.count)
        }
        print("typing interval_ms=\(interval) layout n=\(layout.count) p50_ms=\(String(format: "%.1f", percentile(layout, 0.5))) " +
              "p95_ms=\(String(format: "%.1f", percentile(layout, 0.95))) max_ms=\(String(format: "%.1f", layout.max()!)) " +
              "behind_comma=\(waited) comma_gaps_decided_while_typing=\(decided)/\(gapsTotal)")
    }
}

do {
    let arguments = CommandLine.arguments
    if arguments.count == 4, arguments[2] == "--typing" {
        try typing(URL(fileURLWithPath: arguments[1]), fixture: URL(fileURLWithPath: arguments[3]))
        exit(0)
    }
    if arguments.count == 5, arguments[2] == "--commas" {
        try commas(URL(fileURLWithPath: arguments[1]), fixture: URL(fileURLWithPath: arguments[3]),
                   recorded: URL(fileURLWithPath: arguments[4]))
        exit(0)
    }
    if arguments.count == 4, arguments[2] == "--boundary" {
        try boundary(URL(fileURLWithPath: arguments[1]), fixture: URL(fileURLWithPath: arguments[3]))
        exit(0)
    }
    guard arguments.count == 2 else { throw Failure(name: "Укажите путь к модели GGUF") }
    try run(URL(fileURLWithPath: arguments[1]))
} catch {
    FileHandle.standardError.write(Data("Ошибка проверки задержки — \(error)\n".utf8))
    exit(1)
}
