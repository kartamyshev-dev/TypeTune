import Decisions
import Foundation

private enum CandidateFailure: Error { case check(String) }

func checkCandidates() throws -> Int {
    var count = 0
    func expect(_ success: Bool, _ name: String) throws {
        guard success else { throw CandidateFailure.check(name) }
        count += 1
    }
    let words: Set<String> = ["не", "знаю", "учится", "учиться", "течение", "течении", "чтобы", "кто-то", "ещё", "еще",
                              "father-in-law", "всё-таки", "Извините", "здесь", "апеллировать", "вследствие", "a", "lot",
                              "a lot", "в", "что", "бы", "кто", "то", "все", "всё"]
    let speller = Speller(isWord: { word, _ in words.contains(word) },
                          guesses: { word, _ in word == "Извените" ? ["Извините", "Изведите"] : [] })
    func generate(_ head: String) -> Candidates.Result? { Candidates.generate(head: head, speller: speller) }
    func heads(_ head: String) -> [String] { generate(head)?.candidates.map(\.head) ?? [] }
    for (typed, expected, kind) in [
        ("Честно говоря, я незнаю,", "Честно говоря, я не знаю,", Candidate.Kind.split),
        ("Мой брат учиться", "Мой брат учится", .tsya),
        ("Он очень хочет учится.", "Он очень хочет учиться.", .tsya),
        ("Мы работали в течении", "Мы работали в течение", .confusion),
        ("Я пришёл, что бы", "Я пришёл, чтобы", .join),
        ("Мне кто то", "Мне кто-то", .hyphen),
        ("Подожди еще", "Подожди ещё", .yo),
        ("My father in law", "My father-in-law", .hyphen),
        ("Он все таки", "Он всё-таки", .hyphen),
        ("Я подожду тебя сдесь,", "Я подожду тебя здесь,", .confusion),
        ("«Извените", "«Извините", .confusion),
        ("Матч отменили в следствии", "Матч отменили вследствие", .join),
        ("Thanks alot", "Thanks a lot", .split)
    ] {
        let found = generate(typed)?.candidates.first { $0.head == expected }
        try expect(found?.kind == kind, "candidate \(expected) as \(kind)")
    }
    try expect(generate("Мы работали в течении")?.real == true, "a known original is marked real")
    try expect(generate("Я подожду тебя сдесь")?.real == false, "an unknown original is not real")
    // Window edits stop at punctuation and keep the case of the first word.
    try expect(!heads("Ну что, бы").contains("Ну чтобы"), "no join across a comma")
    try expect(heads("Что бы").contains("Чтобы"), "capital of the first window word")
    let edits = generate("Мы работали в течении")!.candidates
    try expect(!edits.contains { $0.head == "Мы работали в течении" }, "the original is not a candidate")
    try expect(Set(edits.map(\.head)).count == edits.count, "no duplicate candidates")
    try expect(zip(edits, edits.dropFirst()).allSatisfy { $0.cost <= $1.cost }, "cheapest edits first")
    let two = generate("Нужно аппелировать")!.candidates.first { $0.head.hasSuffix("апеллировать") }
    try expect(two?.edits == 2 && two?.cost == 3, "two frequent edits cost their sum")
    for protected in ["Используй API", "Открой GitHub", "Проверь mornng2", "const ghbdtn", "Привет ", "",
                      "Смотри example.org", "Глянь мой PR"] {
        try expect(generate(protected) == nil, "protected " + protected)
    }
    try expect(Candidate.Kind.allCases.allSatisfy { Candidates.costs[$0] != nil }, "every kind has a prior")
    // The model margin must pay for the edit prior and, for a known original, the known-word penalty.
    let known = generate("Мы работали в течении")!
    let index = known.candidates.firstIndex { $0.head == "Мы работали в течение" }!
    var scores = Array(repeating: -50.0, count: known.candidates.count + 1)
    scores[0] = -20
    scores[index + 1] = -20 + 1.5 * 1.5 + 2 + 0.1
    try expect(Candidates.choose(known, scores: scores, .nextWord)?.head == "Мы работали в течение", "a margin above the prior wins")
    scores[index + 1] -= 0.2  // 0.1 above the threshold 0.05 before, 0.1 below it now
    try expect(Candidates.choose(known, scores: scores, .nextWord) == nil, "below the margin the original stays")
    let yo = generate("Подожди еще")!
    var yoScores = Array(repeating: -50.0, count: yo.candidates.count + 1)
    yoScores[0] = -20
    yoScores[yo.candidates.firstIndex { $0.kind == .yo }! + 1] = -20 + 1.5 * 0.5 + 2 + 0.1
    try expect(yo.real && Candidates.choose(yo, scores: yoScores, .nextWord)?.head == "Подожди ещё",
               "a known word does not block a spelling norm")
    try expect(Candidates.choose(yo, scores: [0], .nextWord) == nil, "a score per candidate is required")
    // T6.4: «тунель» was «fixed» to «турель» (a neighbour key) although «туннель» (the doubled consonant) is the known slip. When a
    // doubled-letter insertion exists, a same-length letter swap of a word of five letters or more is not offered to the model's vote.
    let tunnel = Speller(isWord: { word, _ in ["туннель", "турель", "туфель"].contains(word) }, guesses: { _, _ in [] })
    let tunnelResult = Candidates.generate(head: "до мини пк пррброшен тунель", speller: tunnel)!
    let tunnelKinds = Dictionary(uniqueKeysWithValues: tunnelResult.candidates.map { ($0.head.split(separator: " ").last!, $0.kind) })
    try expect(tunnelKinds["туннель"] == .double && tunnelKinds["турель"] == .keyboard, "«тунель»: the doubled consonant and the neighbour key")
    func tunnelScores(_ doubled: Double, _ turret: Double) -> [Double] {
        [-30] + tunnelResult.candidates.map { $0.head.hasSuffix("туннель") ? -30 + doubled : $0.head.hasSuffix("турель") ? -30 + turret : -90 }
    }
    // The model loves «турель» (+7.9) and barely «туннель» (+0.25): the neighbour key must not win.
    try expect(Candidates.choose(tunnelResult, scores: tunnelScores(0.25, 7.9), .nextWord) == nil, "no neighbour key over a doubled consonant")
    try expect(Candidates.choose(tunnelResult, scores: tunnelScores(0.25, 7.9), .pause) == nil, "the same on a pause")
    try expect(Candidates.choose(tunnelResult, scores: tunnelScores(6, 1), .nextWord)?.head.hasSuffix("туннель") == true,
               "the doubled consonant still wins when the model backs it")
    let noDouble = Candidates.generate(head: "до мини пк пррброшен тунель",
                                       speller: Speller(isWord: { word, _ in word == "турель" }, guesses: { _, _ in [] }))!
    try expect(Candidates.choose(noDouble, scores: [-30] + noDouble.candidates.map { $0.head.hasSuffix("турель") ? -22 : -90 }, .nextWord)?
        .head.hasSuffix("турель") == true, "without a doubled-letter candidate the neighbour key is as before")
    // A short word keeps the old decision: the rule covers five letters and more.
    let short = Candidates.generate(head: "Это хорошо чоо", speller: Speller(isWord: { word, _ in ["что", "чо"].contains(word) }, guesses: { _, _ in [] }))!
    try expect(short.candidates.contains { $0.kind == .double } && Candidates.choose(short, scores: [-30] + short.candidates.map {
        $0.head.hasSuffix(" что") ? -15 : -90 }, .nextWord)?.head.hasSuffix(" что") == true, "a short word is not covered by the rule")
    // Review №16: the owner's «ё» is kept when a neighbour slip is fixed («нащёл» → «нашёл», not «нашел»).
    // The checker's guess comes without «ё»; the variant carries the typed «ё» when that form is a word too («нашёл»).
    let yoSpeller = Speller(isWord: { word, _ in ["нашёл", "нашел"].contains(word) }, guesses: { word, _ in word == "нащёл" ? ["нашел"] : [] })
    let yoFound = Candidates.generate(head: "Брат нащёл", speller: yoSpeller)!.candidates
    try expect(yoFound.map(\.head).contains("Брат нашёл") && !yoFound.map(\.head).contains("Брат нашел"), "«ё» of the typed word is kept in a variant")
    // Review О3: a «ё» is not grafted onto a guess of another word: «привёт» and «пришёй» are no words.
    let graft = Candidates.generate(head: "Мой ассистент пришёт", speller: Speller(isWord: { word, _ in word == "привет" },
                                                                                 guesses: { _, _ in ["привет"] }))!.candidates.map(\.head)
    try expect(graft.contains("Мой ассистент привет") && !graft.contains("Мой ассистент привёт"), "no «ё» grafted onto a guess that is another word")
    // The «нащёл» → «надел» case (c33 synthetic): the model likes «надел» more (+6.55) than «нашёл» (+4.59); the typed «ё» is not a slip, so a variant
    // that drops it pays one more edit and «нашёл» wins.
    let dropped = Candidates.generate(head: "Брат нащёл", speller: Speller(isWord: { word, _ in ["нашёл", "надел"].contains(word) },
                                                                          guesses: { _, _ in ["надел"] }))!
    let droppedScores = [-30.0] + dropped.candidates.map { $0.head.hasSuffix("нашёл") ? -30 + 4.59 : $0.head.hasSuffix("надел") ? -30 + 6.55 : -90 }
    try expect(Candidates.choose(dropped, scores: droppedScores, .nextWord)?.head == "Брат нашёл", "a variant that drops the typed «ё» pays for it")
    try expect(dropped.candidates.first { $0.head.hasSuffix("надел") }?.cost == 3.5, "dropping «ё» is one more edit in the prior")
    // Review О1: a «ё» that the fix moves is not given back to its old place: «нёе» → «неё», not «нёё».
    let moved = Candidates.generate(head: "Это для нёе", speller: Speller(isWord: { word, _ in ["неё", "нее"].contains(word) },
                                                                          guesses: { _, _ in [] }))!.candidates.map(\.head)
    try expect(moved.contains("Это для неё") && !moved.contains("Это для нёё"), "«ё» moved by a transposition stays where the fix put it")
    let many = Candidates.generate(head: "Мы ждали дома", speller: Speller(isWord: { _, _ in true }, guesses: { _, _ in [] }))!
    try expect(many.candidates.count == Candidates.limit && many.candidates.last!.cost >= many.candidates.first!.cost,
               "only the cheapest variants reach the model")
    return count
}
