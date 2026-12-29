import Decisions
import Foundation

/// T8.3: the pure part of the continuation engine. No model, no app.
func checkCompletionEngine() throws -> Int {
    struct Failure: Error { let message: String }
    var count = 0
    func expect(_ value: Bool, _ message: String) throws {
        guard value else { throw Failure(message: message) }
        count += 1
    }
    func word(_ text: String, _ p: Double) -> GeneratedWord { GeneratedWord(text: text, logprob: log(p)) }

    // Trigger: the next word after a finished one, or the end of a word from 2 letters.
    try expect(CompletionTrigger.analyze(left: "С днём ", minPrefix: 2) == .nextWord(.ru), "next word, ru")
    try expect(CompletionTrigger.analyze(left: "Keep in ", minPrefix: 2) == .nextWord(.en), "next word, en")
    try expect(CompletionTrigger.analyze(left: "Привет, ", minPrefix: 2) == .nextWord(.ru), "after a comma")
    try expect(CompletionTrigger.analyze(left: "До скорой встр", minPrefix: 2)
               == .completeWord(prefix: "встр", source: .ru), "word completion, ru")
    try expect(CompletionTrigger.analyze(left: "Keep in tou", minPrefix: 2)
               == .completeWord(prefix: "tou", source: .en), "word completion, en")
    try expect(CompletionTrigger.analyze(left: "Thank you very mu", minPrefix: 2)
               == .completeWord(prefix: "mu", source: .en), "two letters")
    try expect(CompletionTrigger.analyze(left: "Thank you very m", minPrefix: 2) == nil, "one letter is too few")
    try expect(CompletionTrigger.analyze(left: "Thank you very mu", minPrefix: 3) == nil, "careful level waits for 3")
    for text in ["", " ", "Встреча в 15 ", "Ссылка на https://example.org ", "Значение поля user_name ",
                 "Напиши на user@example.org ", "Hello\n", "Кажется что  ", "Код a1b2 ", "Open GitHub ",
                 "Текст text ", "Это конец. ", "Really? ", "Файл foo/ba", "Почта user@exa", "Номер 12", "Привет!"] {
        try expect(CompletionTrigger.analyze(left: text, minPrefix: 2) == nil, "no offer after: " + text)
    }

    // Levels are ordered: the more eager one shows more.
    let careful = CompletionPolicy.standard(.careful)
    let balanced = CompletionPolicy.standard(.balanced)
    let eager = CompletionPolicy.standard(.eager)
    try expect(careful.firstWordMin > balanced.firstWordMin && balanced.firstWordMin > eager.firstWordMin,
               "first-word threshold falls with the level")
    try expect(careful.nextWordMin >= balanced.nextWordMin && balanced.nextWordMin >= eager.nextWordMin,
               "next-word threshold does not rise")
    try expect(careful.minPrefix >= eager.minPrefix && (2...3).contains(careful.minPrefix)
               && (2...3).contains(eager.minPrefix), "prefix length 2 or 3")
    try expect(CompletionLevel.allCases.count == 3 && CompletionLevel.allCases.allSatisfy {
        (2...12).contains(CompletionPolicy.standard($0).maxWords)
    }, "three levels, at most 6 words")

    // The three user settings: length, delay, within words.
    let user = CompletionUserSettings()
    let base = CompletionPolicy.standard(.balanced).forBaseModel
    try expect(base.firstWordMin == 0.1 && base.nextWordMin == 0.07 && base.maxWords == balanced.maxWords, "a base model has thresholds of its own")
    try expect(user.length == .medium && user.policy().maxWords == 8 && user.minPrefix() == 2, "defaults")
    try expect(CompletionUserSettings(length: .short).policy().maxWords == 3, "short")
    try expect(CompletionUserSettings(length: .long).policy().maxWords == 12, "long")
    try expect(CompletionUserSettings(delayMilliseconds: -5).delayMilliseconds == 0 &&
               CompletionUserSettings(delayMilliseconds: 9_000).delayMilliseconds == 500, "delay is clamped")
    let off = CompletionUserSettings(completeWithinWords: false)
    try expect(off.minPrefix() == nil && CompletionTrigger.analyze(left: "Keep in tou", minPrefix: off.minPrefix()) == nil,
               "no word completion when off")
    try expect(CompletionTrigger.analyze(left: "Keep in ", minPrefix: off.minPrefix()) == .nextWord(.en),
               "the next word stays when word completion is off")

    // Gate: show only when sure; grow the phrase while every word is likely; stop at the end of a phrase.
    let policy = CompletionPolicy(level: .balanced, minPrefix: 2, maxWords: 6, firstWordMin: 0.5, nextWordMin: 0.4)
    try expect(CompletionGate.decide([], policy: policy) == .hide(.empty), "nothing generated")
    try expect([CompletionHide.empty, .lowConfidence, .unsafe].map(\.code) == ["empty", "low-confidence", "unsafe"], "each reason has its code")
    try expect(CompletionGate.decide([word("рождения", 0.49)], policy: policy) == .hide(.lowConfidence),
               "first word below the threshold")
    try expect(CompletionGate.decide([word("рождения", 0.5)], policy: policy) == .show("рождения"),
               "first word at the threshold")
    try expect(CompletionGate.decide([word("до", 0.9), word(" скорой", 0.8), word(" встречи", 0.3), word(" друзья", 0.9)],
                                     policy: policy) == .show("до скорой"), "phrase ends before an unsure word")
    let long = ["а", " б", " в", " г", " д", " е", " ж", " з"].map { word($0 + "ъ", 0.99) }
    try expect(CompletionGate.decide(long, policy: policy) == .show("аъ бъ въ гъ дъ еъ"), "six words at most")
    try expect(CompletionGate.decide(long, policy: CompletionPolicy(level: .eager, minPrefix: 2, maxWords: 3,
                                                                    firstWordMin: 0.1, nextWordMin: 0.1))
               == .show("аъ бъ въ"), "the level limits the words")
    try expect(CompletionGate.decide([word("дня.", 0.9), word(" Пока", 0.9)], policy: policy) == .show("дня"),
               "not past the end of the phrase, and without its sign")
    try expect(CompletionGate.decide([word("хорошо", 0.9), word("!", 0.9), word(" Пока", 0.9)], policy: policy)
               == .show("хорошо"), "a lone mark is not a word")
    try expect(CompletionGate.decide([word("спасибо", 0.9), word("\nНовая", 0.9)], policy: policy) == .show("спасибо"),
               "not past a line break")
    try expect(CompletionGate.decide([word("видимся", 0.9), word(" в", 0.9), word(" на", 0.45)], policy: policy)
               == .show("видимся"), "a phrase does not end on a preposition")
    try expect(CompletionGate.withoutDangling("встретимся на") == "встретимся" && CompletionGate.withoutDangling(" и на") == " и" &&
               CompletionGate.withoutDangling(" в центре города") == " в центре города", "a phrase cut to its line does not end on a preposition")
    for unsafe in ["см. 12", "a@b", "x/y", "foo_bar", "два слова", " пробел", "123", "a\nb", ""] {
        try expect(CompletionGate.decide([word(unsafe, 0.99)], policy: policy) == .hide(.unsafe), "unsafe: " + unsafe)
    }

    // Typing letters of the offer shortens it; a different letter or a full match removes it.
    try expect(CompletionShortening.remaining(suggestion: "рождения", typed: "") == "рождения", "nothing typed")
    try expect(CompletionShortening.remaining(suggestion: "рождения", typed: "рож") == "дения", "typed 3 letters")
    try expect(CompletionShortening.remaining(suggestion: "курсе дел", typed: "курсе д") == "ел", "across a space")
    try expect(CompletionShortening.remaining(suggestion: "курсе", typed: "кув") == nil, "another letter")
    try expect(CompletionShortening.remaining(suggestion: "курсе", typed: "Курс") == nil, "case must match")
    try expect(CompletionShortening.remaining(suggestion: "курсе", typed: "курсе") == "", "fully typed")
    try expect(CompletionShortening.remaining(suggestion: "курсе", typed: "курсее") == nil, "typed more than offered")

    // Prompt: field up to 512 characters, app name, up to 2 history examples; nothing else.
    try expect(CompletionPrompt.build(field: "Давай созвонимся ", app: nil, examples: []) == "Давай созвонимся ",
               "bare field is the whole prompt")
    let tail = String(repeating: "слово ", count: 200)
    let built = CompletionPrompt.build(field: tail, app: nil, examples: [])
    try expect(built.count <= CompletionPrompt.fieldLimit && built.hasSuffix("слово ") && built.hasPrefix("слово "),
               "field cut to 512 characters on a word boundary")
    let marked = String(repeating: "а", count: 600) + " конец "
    try expect(CompletionPrompt.build(field: marked, app: nil, examples: []) == "конец ", "no partial word at the cut")
    let withApp = CompletionPrompt.build(field: "Привет ", app: "  Telegram\n", examples: ["Я приду завтра утром."])
    try expect(withApp.contains("Telegram") && withApp.contains("Я приду завтра утром.") && withApp.hasSuffix("Привет ")
               && !withApp.contains("\n\n\n") && !withApp.contains("\u{202e}"),
               "app name and example precede the field")
    let huge = CompletionPrompt.build(field: tail, app: String(repeating: "A", count: 500),
                                      examples: [String(repeating: "я ", count: 500), "два", "три"])
    try expect(huge.count <= CompletionPrompt.fieldLimit + 2 * (CompletionPrompt.exampleLimit + 1) + 80,
               "bounded: app name and at most 2 examples")
    try expect(CompletionPrompt.build(field: "Привет ", app: "App\u{202e}\u{0}", examples: []).unicodeScalars
        .allSatisfy { ($0.value >= 32 || $0.value == 10) && $0.value != 0x202e }, "control characters are removed from the app name")

    // Examples from history: at most 2, by IDF overlap with the field.
    let history = ["Я отправил отчёт по продажам вчера вечером.",
                   "Я думаю что я приду завтра.",
                   "Отчёт по продажам за квартал готов.",
                   "Я хочу чтобы я знал что я делаю.",
                   "Погода сегодня хорошая, пойдём гулять."]
    let picked = CompletionPrompt.examples(history: history, field: "Привет, пришли мне отчёт по продажам ")
    try expect(picked.count == 2 && picked.contains(history[0]) && picked.contains(history[2]),
               "rare shared words win over common ones")
    try expect(CompletionPrompt.examples(history: history, field: "Qwerty zxcv ").isEmpty, "no overlap, no examples")
    try expect(CompletionPrompt.examples(history: [], field: "отчёт ").isEmpty, "empty history")
    try expect(CompletionPrompt.examples(history: history, field: "отчёт по продажам ", limit: 1).count == 1, "limit")
    try expect(CompletionPrompt.examples(history: history, field: "отчёт ", limit: 9).count <= 2, "never more than 2")
    try expect(CompletionPrompt.examples(history: [String(repeating: "отчёт ", count: 100)], field: "отчёт ")
        .allSatisfy { $0.count <= CompletionPrompt.exampleLimit }, "long example is cut")
    try expect(CompletionPrompt.examples(history: ["Отчёт по продажам за квартал готов."],
                                         field: "Отчёт по продажам за квартал готов.").isEmpty,
               "the field itself is not an example")

    // Frequent phrases without the model: a 3-word sequence seen at least 3 times, at least 60 % of the time.
    var lines = [String](repeating: "Спасибо большое за помощь, до связи.", count: 3)
    lines += ["Спасибо большое за внимание."]
    lines += [String](repeating: "Хорошего вам дня", count: 2)
    let phrases = FrequentPhrases(lines: lines)
    try expect(phrases.suggest(left: "Тогда спасибо большое ", maxWords: 6) == "за помощь до связи", "a chain, 3 of 3 then 3 of 4")
    try expect(phrases.suggest(left: "Тогда спасибо большое ", maxWords: 1) == "за", "limit of words")
    try expect(phrases.suggest(left: "Хорошего вам ", maxWords: 6) == nil, "seen twice is too few")
    try expect(phrases.suggest(left: "Тогда большое за ", maxWords: 6) == "помощь до связи", "second context")
    try expect(phrases.suggest(left: "спасибо большое за пом", maxWords: 6) == "ощь до связи", "the rest of the word, then the chain")
    try expect(phrases.suggest(left: "спасибо большое за вн", maxWords: 6) == nil, "prefix of the rare branch (25 %)")
    let even = FrequentPhrases(lines: ["один два три", "один два три", "один два три", "один два пять", "один два пять"])
    try expect(even.suggest(left: "один два ", maxWords: 3) == "три", "3 of 5 is exactly 60 %")
    let split = FrequentPhrases(lines: ["один два три", "один два три", "один два пять", "один два пять", "один два шесть"])
    try expect(split.suggest(left: "один два ", maxWords: 3) == nil, "2 of 5 is below 60 %")
    let chain = FrequentPhrases(lines: [String](repeating: "Позвони мне завтра утром пожалуйста.", count: 4))
    try expect(chain.suggest(left: "Позвони мне ", maxWords: 6) == "завтра утром пожалуйста", "a chain to the end of the phrase")
    let across = FrequentPhrases(lines: [String](repeating: "Это важно. Позвони мне завтра", count: 4))
    try expect(across.suggest(left: "Это важно. ", maxWords: 3) == nil, "no trigram across sentences")
    try expect(chain.suggest(left: "Позвони ", maxWords: 3) == nil, "needs two words of context")
    try expect(chain.suggest(left: "Позвони мне завтра утром пожалуйста. ", maxWords: 3) == nil, "after the end of a phrase")
    // Review №11: a phrase from the owner's history is tested as the model's words are.
    try expect(CompletionGate.isSafePhrase("завтра утром пожалуйста"), "plain phrase")
    try expect(!CompletionGate.isSafePhrase("напиши user@mail.com"), "an address")
    try expect(!CompletionGate.isSafePhrase("см. a/b"), "a path")
    try expect(!CompletionGate.isSafePhrase("в 2025"), "a number")
    return count
}
