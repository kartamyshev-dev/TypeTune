/// Build 35: typos in the last words of a message, at the held Enter. While typing, a word is checked after the next one is typed, so the
/// last two were never checked («Изучи проблему и преложи решение.» + Enter), and in a terminal none typed without a pause.
/// Only words nobody knows are looked at, so an ordinary message waits for nothing; the model decides as while typing, with the
/// same frozen parameters (`Candidates.Calibration`).
public enum EnterTypo {
    /// Unknown words looked at, the nearest to Enter first.
    public static let limit = 2
    /// How far the corrected word must lead, in natural log units: far more than while typing (0.05), because after Enter a messenger takes
    /// nothing back, and an unknown word is often talk, not a typo («нейронка» is not «нейрона»). Open part, 304 errors in unknown words, and
    /// 103 words of talk that the dictionaries lacked: at 0.35 58 of those were changed at least once, at 6 12, with 222 errors still
    /// corrected (benchmarks/b35).
    static let margin = 6.0
    private static func calibration(last: Bool) -> Candidates.Calibration {
        let typing = last ? Candidates.Calibration.pause : .nextWord
        return Candidates.Calibration(priorWeight: typing.priorWeight, knownPenalty: typing.knownPenalty, formPenalty: typing.formPenalty, threshold: margin)
    }

    public struct Job: Sendable {
        /// Where the word stands in the line, with its signs.
        let start, end: Int
        let head, right: String
        /// The first place an edit may touch: past a first token that may be the end of a word.
        let floor: Int
        let result: Candidates.Result
        /// The line as typed, then with every candidate, up to the next word: what the model scores.
        public var lines: [String] { [head + right] + result.candidates.map { $0.head + right } }
        /// The line up to the word, for the memory of decided words.
        public var place: String { head }
    }

    /// - text: the line up to the caret, the layout of its last word already corrected.
    /// - wholeStart: the line begins where the text does. Else its first token may be the end of a word and is left alone.
    /// - forms: the word forms; Russian words only (the owner's messages).
    /// - keeps: the word stays as typed: known to the system, in the personal dictionary.
    /// - decided: `Job.place` was decided while typing.
    /// - common: the system's dictionary has the word; asked for the few variants found.
    public static func jobs(text: String, wholeStart: Bool, forms: WordForms, common: @escaping (String) -> Bool, keeps: (String) -> Bool,
                            decided: (String) -> Bool) -> [Job] {
        let speller = Speller(isWord: { word, language in language == .ru && forms.contains(word) }, guesses: { _, _ in [] },
                              isRare: { word, _ in !forms.isOwn(word) && !common(word) })
        let line = Array(FieldEdit.currentLine(in: text))
        let floor = wholeStart ? 0 : (line.firstIndex(of: " ").map { $0 + 1 } ?? line.count)
        var jobs: [Job] = []
        var end = line.count
        var right = ""
        // One edit erases at most a typed word's length; two letters more may come in.
        while end > 0, line.count - end < TypedWord.limit - 2, jobs.count < limit {
            let start = line[..<end].lastIndex(of: " ").map { $0 + 1 } ?? 0
            defer {
                right = " " + String(line[start..<end])
                end = max(0, start - 1)
            }
            guard start < end else { continue }
            // The edit erases everything up to the caret: not over a sign an app may have replaced while it was typed (`--`, `:-)`, `...`), or
            // the count would be wrong (review of build 35; the same rule as for commas).
            let token = String(line[start..<end])
            guard TypingComma.isText(token.trimmingSentenceSign()), !token.contains("..") else { break }
            guard start >= floor, line.count - start <= TypedWord.limit else { continue }
            let head = TypingComma.trimmed(String(line[..<end]))
            let word = TypingComma.bare(token.trimmingSentenceSign())
            // Short and stretched words are talk («щас», «дааа»), not typos; at Enter nothing takes a false fix back in a messenger.
            guard word.count > 3, !zip(word, zip(word.dropFirst(), word.dropFirst(2))).contains(where: { $0 == $1.0 && $0 == $1.1 }),
                  BoundaryWord.script(word, .ru), word.allSatisfy({ $0.isLetter || $0 == "-" }), !forms.contains(word), !keeps(word),
                  !decided(head), let result = Candidates.generate(head: head, speller: speller), !result.real, !result.candidates.isEmpty
            else { continue }
            jobs.append(Job(start: start, end: end, head: head, right: right, floor: floor, result: result))
        }
        return jobs
    }

    /// The corrected line and the pairs of its fixes (`TypoFix.Change.pair`). `scores`: per job, as `lines`; nil: not scored in time.
    /// - admits: the pair was not undone before.
    public static func apply(_ jobs: [Job], scores: [[Double]?], to text: String, admits: (String) -> Bool) -> (text: String, pairs: [String]) {
        let line = FieldEdit.currentLine(in: text)
        var characters = Array(line)
        var pairs: [String] = []
        // Where the last applied change begins: a join with the word before it has used that word up.
        var taken = Int.max
        // From the end, so that the places further left stay.
        for (job, scores) in zip(jobs, scores).sorted(by: { $0.0.start > $1.0.start }) {
            guard job.end < taken, let scores, let chosen = Candidates.choose(job.result, scores: scores, calibration(last: job.right.isEmpty)),
                  let change = TypoFix.change(head: job.head, candidate: chosen.head),
                  TypoFix.permits(original: job.result.original, kind: chosen.kind), admits(change.pair), job.end <= characters.count,
                  job.end - change.old.count >= job.floor
            else { continue }
            taken = job.end - change.old.count
            characters.replaceSubrange((job.end - change.old.count)..<job.end, with: Array(change.new))
            pairs.append(change.pair)
        }
        return (String(text.dropLast(line.count)) + String(characters), pairs)
    }

    /// One edit from the text as typed to the final one, from the first difference to the caret. Nil: nothing changed, or too long.
    public static func edit(from original: String, to final: String, layout: String?, limit: Int = TypedWord.limit) -> KeystrokeEdit? {
        let a = Array(original), b = Array(final)
        let same = zip(a, b).prefix { $0 == $1 }.count
        guard same < a.count || same < b.count else { return nil }
        return KeystrokeEdit(deleteCount: a.count - same, text: String(b[same...]), layout: layout, limit: limit)
    }
}

private extension String {
    /// Without the signs that end a sentence.
    func trimmingSentenceSign() -> String { String(reversed().drop { ".?!…".contains($0) }.reversed()) }
}
