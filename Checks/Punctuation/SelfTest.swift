import Foundation

@main
struct SelfTest {
    static func main() {
        var count = 0
        func check(_ ok: Bool, _ label: String) {
            guard ok else {
                FileHandle.standardError.write(Data("Ошибка: \(label)\n".utf8))
                exit(1)
            }
            count += 1
        }
        let sentence = SignEdits(text: "Я знаю что он придёт.", trigger: .sentence)
        check(sentence.candidates.contains("Я знаю, что он придёт."), "вставка запятой перед придаточным")
        let request = SignEdits(text: "Привет Анна я отправлю отчёт", trigger: .command)
        let corrected = "Привет, Анна, я отправлю отчёт."
        check(request.candidates.contains(corrected), "две запятые и точка в одной правке")
        for text in ["Пока я пишу", "Сегодня 12.10.2026.", "Сумма 12,25.", "См. https://test.ru.",
                     "Пиши name@example.org.", "Здесь две\nстроки.", "One two three four five six seven eight.",
                     "Keep foo_bar.", "Привет 🙂.", "Иди сюда..."] {
            check(SignEdits(text: text, trigger: .sentence).candidates == [text], "пропуск рискованного фрагмента \(text)")
        }
        let scores = request.candidates.map { $0 == corrected ? 4.0 : 0.0 }
        let change = request.rank(scores: scores)?.suggested
        check(change?.applying(to: request.text) == corrected &&
              change?.applying(to: corrected, undo: true) == request.text, "вся правка и возврат за один шаг")
        check(change?.applying(to: request.text + " ") == nil &&
              change?.applying(to: corrected + " ", undo: true) == nil, "устаревшая строка")
        let close = request.rank(scores: scores.map { $0 / 2 })
        check(close?.preview?.after == corrected && close?.suggested == nil, "только просмотр при малом отрыве")
        check(request.rank(scores: scores.map { _ in 1.0 })?.preview == nil, "при равных оценках нет правки")
        check(request.rank(scores: scores + [1]) == nil, "неверное число оценок")
        check(request.rank(scores: scores.map { $0 == 0 ? .nan : $0 }) == nil, "неопределённая оценка")
        let withComma = SignEdits(text: "Hello, are you there", trigger: .command)
        check(withComma.candidates.contains("Hello, are you there?") &&
              withComma.candidates.allSatisfy { $0.hasPrefix("Hello, ") }, "вопрос и сохранение исходной запятой")
        check(SignEdits(text: "Код 2026", trigger: .command).candidates == ["Код 2026"], "защита чисел по команде")
        print("Проверок пунктуации: \(count)")
    }
}
