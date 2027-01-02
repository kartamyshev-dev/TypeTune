import Decisions
import Foundation

/// Decision 59: what of the model's answer reaches the text.
func checkPhraseFix() throws -> Int {
    var checks = 0
    var failed: [String] = []
    func check(_ got: String?, _ want: String?, _ name: String) {
        checks += 1
        if got != want { failed.append("\(name): \(got ?? "nil") != \(want ?? "nil")") }
    }
    func done(_ typed: String, _ model: String, _ allowed: PhraseFix.Allowed = .init()) -> String? {
        PhraseFix.merge(typed: typed, model: model, upTo: nil, allowed: allowed)
    }
    func typing(_ typed: String, _ model: String, _ upTo: Int) -> String? { PhraseFix.merge(typed: typed, model: model, upTo: upTo) }

    // Enter: everything at once.
    check(done("привте маш ты сегодня придеш", "Привет, Маш, ты сегодня придёшь?"), "Привет, Маш, ты сегодня придешь?", "typos, commas, capital, question; no ё of ours")
    check(done("вобщем незнаю", "В общем, не знаю."), "В общем, не знаю.", "words split")
    check(done("я уже дома ты скоро", "Я уже дома. Ты скоро?"), "Я уже дома. Ты скоро?", "two sentences")
    check(done("посмотри почему падает build в Chrome", "Посмотри, почему падает билд в Chrome."), "Посмотри, почему падает build в Chrome.", "a Latin word is not rewritten")
    check(done("да", "Да."), "Да", "one word gets no full stop")
    check(done("готово", "Готово?"), "Готово?", "a question of one word is marked")
    // The owner's own signs and letters.
    check(done("ну и ладно!", "Ну и ладно."), "Ну и ладно!", "the owner's end mark")
    check(done("привет - это я", "Привет, это я."), "Привет - это я.", "the owner's dash")
    check(done("он учится в МГУ ещё год", "Он учится в мгу ещё год."), "Он учится в МГУ ещё год.", "the owner's capitals and ё")
    // Decision 69: a dash and a colon of ours (`OwnCommas`) stand in the line at the next step: neither lost nor doubled, whatever the model writes there.
    for (sign, answer) in [" — ", ": "].flatMap({ sign in ["", ",", " —", " -", ":", "."].map { (sign, $0) } }) {
        let line = "Лучшее решение\(sign)вообще убрать кнопку совсем ", want = "Лучшее решение\(sign)вообще убрать кнопку совсем"
        for settled in [0, 1, 2, 3] {
            guard let job = PhraseFix.job(line: line, settled: settled) else { check(nil, "job", "a step over a sign of ours"); continue }
            let rest = "Лучшее решение\(answer) вообще убрать кнопку совсем".dropFirst(settled == 0 ? 0 : settled == 1 ? 6 : settled == 2 ? 14 : 15 + answer.count + 6)
            check(PhraseFix.apply(String(rest), to: job, allowed: .init(commas: false))?.line, want + " ", "«\(sign)» at the next step, \(settled) settled, the answer has «\(answer)»")
        }
        check(done("Лучшее решение\(sign)вообще убрать кнопку совсем", "Лучшее решение\(answer) вообще убрать кнопку совсем", .init(commas: false, marks: false)), want, "«\(sign)» at the sign, the answer has «\(answer)»")
    }
    check(done("кто — то звонил", "Кто-то звонил.", .init(marks: false)), "Кто-то звонил", "a hyphenated word torn by a dash is put together")
    check(done("лучшее решение убрать", "Лучшее решение — убрать.", .init(marks: false)), "Лучшее решение убрать", "the phrase model puts no dash itself")
    // Review 52 №2: no capital after a dash or a colon of ours: the model may begin a sentence there. The owner's own capital stays, and so does what follows his own sign.
    var signs = PhraseFix.Allowed(commas: false, marks: false)
    signs.dashes = true
    check(done("две вещи ссылку на макет", "Две вещи: Ссылку на макет.", signs), "Две вещи ссылку на макет", "the model's own colon is not taken, nor its capital")
    check(done("самое главное это результат", "Самое главное — Это результат.", signs), "Самое главное это результат", "nor after its dash")
    check(done("автор: маша", "Автор: Маша.", signs), "Автор: Маша", "a name after the owner's colon, no sign of ours in the line")
    check(done("позови машу домой", "Позови Машу домой.", signs), "Позови Машу домой", "a name with no sign before it")
    signs.marked = true
    for sign in [": ", " — "] {
        for answer in [sign, ", ", " "] {
            check(done("две вещи\(sign)ссылку на макет", "Две вещи\(answer)Ссылку на макет.", signs), "Две вещи\(sign)ссылку на макет", "after ours «\(sign)», the answer has «\(answer)»")
        }
        check(done("две вещи\(sign)Ссылку на макет", "Две вещи\(sign)Ссылку на макет.", signs), "Две вещи\(sign)Ссылку на макет", "the owner's own capital")
        check(done("две вещи\(sign)ссылк на макет", "Две вещи\(sign)Ссылку на макет.", signs), "Две вещи\(sign)ссылку на макет", "a slip there is still corrected")
    }
    check(done("да. две вещи: ссылку", "Да. Две вещи: Ссылку.", signs), "Да. Две вещи: ссылку", "a new sentence has its capital")
    check(done("две вещи: ссылку и две ссылку", "Две вещи: Ссылку и две: Ссылку.", .init(commas: false, marks: false)), "Две вещи: Ссылку и две Ссылку", "switched off: as before")
    // The answer is not trusted.
    check(done("он пришел домой", "Он ушёл домой."), "Он пришел домой.", "another word is not taken")
    check(done("оля не забудь поздавить бабушку", "Оля, не забудь поздороваться с бабушкой."), "Оля, не забудь поздавить бабушку.", "a rewritten run stays as typed")
    check(done("сделай отчет", "Конечно! Вот подробный отчёт за месяц:"), nil, "an answer instead of a correction")
    check(done("нужно 15 штук", "Нужно 50 штук."), "Нужно 15 штук.", "numbers stay")
    // Review 2027-01-01 №4, 5: figures, and the owner's signs and letters between joined or split words, outlive any answer.
    let quiet = PhraseFix.Allowed(marks: false)
    check(done("жду 1-2 дня", "Жду 12 дня.", quiet), "Жду 1-2 дня", "a range is not a number")
    check(done("позвони 8-800 завтра", "Позвони 8800 завтра.", quiet), "Позвони 8-800 завтра", "a phone number keeps its hyphens")
    check(done("из-за дождя", "Изза дождя.", quiet), "Из-за дождя", "a hyphen does not vanish")
    check(done("кто-то пришёл", "Кто то пришёл.", quiet), "Кто-то пришёл", "nor tears a word apart")
    check(done("по-русски пиши", "По русски пиши.", quiet), "По-русски пиши", "nor after its prefix")
    check(done("что-бы успеть", "Чтобы успеть.", quiet), "Чтобы успеть", "a hyphen that is a slip goes")
    check(done("то-есть завтра", "То есть завтра.", quiet), "То есть завтра", "and one that should be a space")
    check(done("вот на, счет оплаты", "Вот насчет оплаты", quiet), "Вот на, счет оплаты", "the owner's comma stays, the words are not joined")
    check(done("вот на 😀 счет оплаты", "Вот насчет оплаты", quiet), "Вот на 😀 счет оплаты", "nor over an emoji")
    check(done("это место - тоже самое", "Это место-тоже самое", quiet), "Это место - тоже самое", "nor over a dash")
    check(done("это потомучто так", "Это потому, что так", .init(commas: false, marks: false)), "Это потому что так", "a split brings no comma of its own while commas are off")
    check(done("это потомучто так", "Это потому, что так", quiet), "Это потому, что так", "and brings it while they are on")
    check(done("всёравно приду", "Всё равно приду", quiet), "Всё равно приду", "the owner's ё in a split word")
    check(done("В Место того", "Вместо того", quiet), "Вместо того", "no capital inside a joined word")
    // Decision 76: «тся» and «ться» are both words, and taken for each other. No other word that exists becomes another one.
    let real: Set<String> = ["встретится", "встретиться", "хочет", "кот", "код", "верный", "не"]
    func another(_ old: String, _ new: String) -> Bool { PhraseFix.isAnotherWord(old, new, knows: real.contains) }
    check(another("встретится", "встретиться") || another("встретиться", "встретится") ? "kept" : "corrected", "corrected", "тся and ться, both ways")
    check(another("кот", "код") && another("встретится", "встретилась") ? "kept" : "corrected", "kept", "another word")
    check(another("не верный", "неверный") || another("кажеться", "кажется") ? "kept" : "corrected", "corrected", "joined, or no word at all")
    // While typing: only what is behind the lag, no end of a sentence.
    check(typing("я думаю что он ", "Я думаю, что он", 2), "Я думаю что он ", "the comma belongs to the word after it, which is not settled yet")
    check(typing("я думаю что он прав ", "Я думаю, что он прав.", 3), "Я думаю, что он прав ", "with the word settled the comma comes")
    check(typing("я уже дома ты скоро придешь ", "Я уже дома. Ты скоро придёшь?", 4), "Я уже дома ты скоро придешь ", "sentences are not ended while typing")
    // Switches.
    check(done("привте маш ты где", "Привет, Маш, ты где?", .init(typos: false)), "Привте, Маш, ты где?", "typos off")
    check(done("привте маш ты где", "Привет, Маш, ты где?", .init(commas: false)), "Привет Маш ты где?", "commas off")
    check(done("привет маш ты где", "Привет, Маш, ты где?", .init(marks: false)), "Привет, Маш, ты где", "end marks off")

    // Following a line and its edit.
    let first = PhraseFix.job(line: "я думаю что он ", settled: 0)
    check(first.map { "\($0.begun)|\($0.upTo ?? -1)" }, "|2", "two words behind")
    check(PhraseFix.job(line: "я думаю ", settled: 0).map { _ in "job" }, nil, "nothing behind the lag yet")
    check(PhraseFix.job(line: "git status --short now ", settled: 0).map { _ in "job" }, nil, "not Russian")
    if let first, let step = PhraseFix.apply("Я думаю, что он прав.", to: first, allowed: .init()) {
        check("\(step.line)|\(step.settled)", "Я думаю что он |2", "the first step")
        let next = PhraseFix.job(line: step.line + "прав ", settled: step.settled)
        check(next?.begun, "Я думаю", "the settled words begin the next answer")
        if let next, let step = PhraseFix.apply(", что он прав.", to: next, allowed: .init()) {
            check("\(step.line)|\(step.settled)", "Я думаю, что он прав |3", "the second step")
            let change = PhraseFix.change(from: "Я думаю что он прав ", to: step.line)
            check(change.map { "\($0.change.old)|\($0.change.new)|\($0.right)" }, "думаю|думаю,| что он прав", "whole words, up to the first space of the kept end")
        } else { check(nil, "step", "the second step") }
    } else { check(nil, "step", "the first step") }
    check(PhraseFix.job(line: "ивет как у тебя дела ", settled: 0, cut: true).map { "\($0.before)|\($0.begun)|\($0.midway)" }, "|ивет|true",
          "an unknown beginning is seen by the model and left alone")
    check(PhraseFix.job(line: "ивет как дела", settled: 0, cut: true, final: true).flatMap { PhraseFix.apply(" как дела?", to: $0, allowed: .init()) }?.line,
          "ивет как дела?", "its first word gets no capital, the phrase its mark")
    // Review of build 37.
    check(done("купил iphone15 вчера", "Купил iPhone 15 вчера."), "Купил iphone15 вчера.", "a name with a number is not split")
    check(done("спроси у Open AI про это", "Спроси у OpenAI про это."), "Спроси у Open AI про это.", "nor joined")
    check(done("звони 8 900 123", "Звони 8900123."), "Звони 8 900 123.", "a phone number")
    check(done("я пошел магазин", "Я пошёл в магазин."), "Я пошел магазин.", "a word the owner did not type is left out")
    check(done("зайду в магазин", "Зайду магазине."), "Зайду в магазин.", "a short word does not vanish")
    check(done("как на счет пицы сегодня", "Как насчет пиццы сегодня?"), "Как насчет пиццы сегодня?", "a joined word beside a slip")
    check(done("вобщем скажи", "В общем, скажи."), "В общем, скажи.", "one slip in a split word")
    check(PhraseFix.merge(typed: "скажи соннету привет", model: "Скажи сонету: привет.", upTo: nil, keeps: { old, _ in old == "соннету" }), "Скажи соннету привет.", "a word the owner keeps")
    check(done("Иван Петров", "Иван Петров.", .init(stopFrom: 4)), "Иван Петров", "a name in a form")
    check(PhraseFix.replaced(in: "я незнаю, где", by: "Я не знаю, где").map { "\($0.old)→\($0.new)" }.joined(separator: "|"), "незнаю→не знаю", "words for a refusal")
    check(PhraseFix.replaced(in: "какойто дом", by: "Какой-то дом").map { "\($0.old)→\($0.new)" }.joined(), "какойто→какой-то", "a hyphen is remembered too")
    for token in ["я незнаю :) что", "да -- нет", "ну... ладно", "(c) все", "a->b", "<3", "я :D тут", ":smile: да", ";P ок"] { check(PhraseFix.canRetype(token) ? "yes" : "no", "no", "an app may change it: " + token) }
    for token in ["Привет, как дела?", "в 10:30 - 5%", "«да», сказал он.", "и т.д. (потом)", "ну ладно!!"] { check(PhraseFix.canRetype(token) ? "yes" : "no", "yes", "ordinary text: " + token) }
    check("\(PhraseFix.untouchable(in: "я незнаю :) что думаешь "))", "2", "words before a smile stay")
    // The line it follows: new, settled, changed by the owner, taken back.
    var line = PhraseLine()
    func begin(_ text: String, run: Int = 1, older: Int = 0) -> String { let (s, l) = line.begin(key: "f", run: run, line: text, older: older); return "\(s)|\(l)" }
    check(begin("я думаю что "), "0|0", "a new line")
    line.stepped(line: "Я думаю что ", settled: 1)
    check(begin("Я думаю что он "), "1|0", "typed on")
    check(begin("Я думаю кот "), "1|0", "the owner changed a word that is not settled")
    line.stepped(line: "Я думаю, что он прав ", settled: 3)
    check(begin("Я думаю что он прав да "), "4|4", "the owner took our comma out: his words stay")
    _ = begin("скажи плз ", run: 5)
    line.stepped(line: "Скажи плиз где это ", settled: 2)
    check(begin("Скажи плз где", run: 5), "2|2", "a settled word corrected by hand is not corrected again, at Enter either")
    check(begin("Я думаю что он прав да ", run: 2), "0|0", "after a click it is another line")
    let long = "Это очень длинное сообщение которое я пишу уже давно и никак не могу закончить потому что мысль ускользает "
    line.stepped(line: long, settled: 15)
    check(begin(String(long.dropFirst(10)) + "опять ", run: 2), "13|0", "a long line that lost its front goes on")
    check(begin("тут уже было ну и вот ", run: 3, older: 3), "3|3", "what stood there before is not ours")
    line.stepped(line: "тут уже было ну и вот ", settled: 4)
    line.takenBack()
    check(begin("тут уже было ну и вот так ", run: 3, older: 3), "7|7", "⌥Z: all of it stays")
    check(begin("тут уже было ну и вот так что же теперь ", run: 3, older: 3), "7|7", "and the phrase goes on after it")
    check(done("ты придеш", "Ты придёшь?", .init()), "Ты придешь?", "a slip in a word with ё")
    check(PhraseFix.merge(typed: "ты придеш", model: "Ты придёшь?", upTo: nil, keeps: { $0 + "→" + $1 == "придеш→придешь" }), "Ты придеш?", "its refusal is named without ё")
    check(PhraseFix.job(line: "тут уже было ну и вот так", settled: 7, locked: 7, final: true).map { _ in "job" }, nil, "at Enter too")
    // What the model proposed and the rules did not take.
    func refused(_ typed: String, _ model: String, _ allowed: PhraseFix.Allowed = .init(), keeps: Bool = false) -> String {
        guard let job = PhraseFix.job(line: typed, settled: 0, final: true) else { return "no job" }
        var codes: [String] = []
        let step = PhraseFix.apply(model, to: job, allowed: allowed, keeps: { _, _ in keeps }, refused: { codes.append($0 + ":" + $1) })
        return step == nil ? "nil " + codes.joined(separator: " ") : codes.joined(separator: " ")
    }
    check(refused("ты придеш сегодня", "Ты придёшь сегодня."), "", "taken: no reason")
    check(refused("ну щас приду", "Ну, сейчас приду."), "other-words:щас", "another word")
    check(refused("купи 5 яблок", "Купи 6 яблок."), "latin-number:5", "a number")
    check(refused("открой хром сегодня", "Открой Chrome сегодня."), "latin-number:хром", "across the alphabets")
    check(refused("ты придеш сегодня", "Ты придёшь сегодня.", keeps: true), "", "the owner's own word: the caller knows why")
    check(refused("ты придеш сегодня", "Ты придёшь сегодня.", .init(typos: false)), "", "switched off")
    check(refused("щас ну хорошо", "Сейчас, ну я очень рад, хорошо."), "nil ", "another text has one reason of its own")
    guard failed.isEmpty else { throw NSError(domain: "PhraseFixChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: failed.joined(separator: "\n  ")]) }
    return checks
}
