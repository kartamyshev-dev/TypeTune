import Decisions

private struct ConversationFailure: Error { let failed: [String] }

/// Decision 67: the conversation above an agent's box. The screens are made up.
func checkConversation() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    let rule = String(repeating: "─", count: 60)
    let screen = """
      ...конец прежнего ответа о настройке почты.

    ❯ сайт вчера упал, посмотри
      почему

    ● Bash(systemctl status nginx)
      ⎿  Active: failed since Mon
         много строк вывода на русском языке тоже

    ● Нашёл причину: на диске закончилось место.
      Журналы заняли 40 ГБ.

      Могу настроить ротацию журналов. Что выбираете?

    ✻ Working… (12s · ↓ 1.2k tokens)

    \(rule)
    ❯ давай настр
    \(rule)
      [Opus] │ проект git:(main)
    """
    let talk = Conversation(screen: screen)
    let want: [Conversation.Turn] = [.init(mine: false, text: "...конец прежнего ответа о настройке почты."), .init(mine: true, text: "сайт вчера упал, посмотри почему"),
                                     .init(mine: false, text: "Нашёл причину: на диске закончилось место. Журналы заняли 40 ГБ. Могу настроить ротацию журналов. Что выбираете?")]
    check(talk?.turns == want, "turns without commands, output and the working line: \(talk?.turns.map(\.text) ?? [])")
    check(talk?.prompt(typed: "давай настр").hasSuffix("Что выбираете?\nПользователь: давай настр") == true, "ends at the caret")
    check(Conversation(screen: "user@host ~ % ls\nфайлы лежат здесь рядом\nuser@host ~ % ") == nil && Conversation(screen: "") == nil, "a shell has no box")
    check(Conversation(screen: "\(rule)\n❯ \n\(rule)") == nil, "nothing above it")
    check(Conversation(screen: "● Your token is ready to use now\n\n\(rule)\n❯ a\n\(rule)") == nil, "not Russian prose: no conversation")
    let long = "● " + String(repeating: "Очень длинный ответ про настройку сервера. ", count: 60) + "Последний вопрос?\n\n\(rule)\n❯ да\n\(rule)"
    let cut = Conversation(screen: long)?.turns.first?.text ?? ""
    check(cut.count <= 720 && cut.hasPrefix("…") && cut.hasSuffix("Последний вопрос?"), "the end of a long answer \(cut.count)")
    let left = "● Готово, можно проверять сборку.\n\n\(rule)\n❯ \n\(rule)\n"
    check(Conversation(screen: left + "  ? for shortcuts\n") != nil, "an empty box with the agent's line under it")
    check(Conversation(screen: left + "user@host ~ % sudo ls\nPassword:") == nil, "a box left above a shell is not one's box")
    check(Conversation(screen: left + "Gemini 3 (high)", agent: true) != nil, "Herdr says that an agent runs there")
    check(Conversation(screen: "● Готово, можно проверять сборку.\n\n\(rule)\n❯ да\nкакая-то строка") == nil, "a box without its lower rule")
    let notice = Conversation(screen: "● Готово, можно проверять сборку.\n※ recap: старая сводка разговора здесь\n" + String(repeating: " ", count: 100) + "Осталось мало места в памяти\n\(rule)\n❯ \n\(rule)\n")
    check(notice?.turns.map(\.text) == ["Готово, можно проверять сборку."], "no notices of the agent's interface: \(notice?.turns.map(\.text) ?? [])")
    let list = "● Есть два пути:\n  · сначала почистить журналы\n  · потом увеличить диск\n· Думаю…\n  и ещё служебное\n\n\(rule)\n❯ \n\(rule)\n"
    check(Conversation(screen: list)?.turns.map(\.text) == ["Есть два пути: · сначала почистить журналы · потом увеличить диск"], "a list with dots is the answer, the working line is not: \(Conversation(screen: list)?.turns.map(\.text) ?? [])")
    check(Conversation(screen: left + String(repeating: "  строка другой программы\n", count: 20), agent: true) == nil, "an old box high above another program")
    if !failed.isEmpty { throw ConversationFailure(failed: failed) }
    return count
}
