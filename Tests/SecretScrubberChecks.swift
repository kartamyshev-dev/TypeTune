import Decisions

private struct SecretScrubberFailure: Error { let failed: [String] }

/// T5.1: secrets are hidden before a line enters typing history; a line that is mostly secret is refused.
/// Expected texts are written by hand. All assertions run; failures are listed.
func checkSecretScrubber() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    func expect(_ text: String, _ expected: String?, _ rule: String) {
        let actual = SecretScrubber.scrub(text)
        check(actual == expected, rule + (actual == expected ? "" : " → \(actual.map { "«\($0)»" } ?? "отказ")"))
    }
    func unchanged(_ text: String, _ rule: String) { expect(text, text, rule) }

    check(SecretScrubber.mask == "•••", "the mask has no letters or digits")

    // Tokens with a known prefix.
    expect("Вставь в конфиг ключ sk-ant-api03-AbCdEfGhIjKlMnOp0123456789 и перезапусти сервер сегодня вечером после обеда",
           "Вставь в конфиг ключ ••• и перезапусти сервер сегодня вечером после обеда", "sk- key")
    expect("токен ghp_AbCdEfGhIjKlMnOpQrStUvWxYz0123456789 лежит в менеджере паролей, не в заметках на рабочем столе",
           "токен ••• лежит в менеджере паролей, не в заметках на рабочем столе", "ghp_ token")
    expect("Slack бот работает с токеном xoxb-1234567890-abcdefghij, проверь права",
           "Slack бот работает с токеном •••, проверь права", "xoxb- token")
    expect("AWS ключ доступа AKIAIOSFODNN7EXAMPLE, секрет храню отдельно",
           "AWS ключ доступа •••, секрет храню отдельно", "AKIA key id")
    expect("Пример запроса к API с токеном eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.c2lnbmF0dXJlX2hlcmU мы отправим "
           + "завтра утром вместе с подробной документацией",
           "Пример запроса к API с токеном ••• мы отправим завтра утром вместе с подробной документацией", "JWT")
    unchanged("Это risk-free план для task-oriented команды", "sk- inside a word is not a key")

    // Long hex and base64.
    expect("коммит a3f5c9e1b2d4f6a8c0e2b4d6f8a0c2e4b6d8f0a2 уже в main, можно собирать релиз и выкладывать владельцу",
           "коммит ••• уже в main, можно собирать релиз и выкладывать владельцу", "40 hex digits")
    expect("секрет вебхука dGhpc0lzQVNlY3JldFZhbHVlMTIzNDU2 надо заменить до пятницы",
           "секрет вебхука ••• надо заменить до пятницы", "base64 with digits")
    expect("строка QWxhZGRpbjpvcGVuIHNlcFtZQWxhZGRpbjpvcGVu ушла в лог по ошибке, удали её из файла и перезапусти сборку",
           "строка ••• ушла в лог по ошибке, удали её из файла и перезапусти сборку", "base64 without digits")
    unchanged("Слово Donaudampfschifffahrtsgesellschaft длиннее, чем Превысокомногорассмотрительствующий",
              "long words in Latin and Cyrillic stay")

    // A value after its label.
    expect("password: hunter2", "password: •••", "password:")
    expect("Новый сотрудник выходит в понедельник, доступ к почте выдадим сразу, пароль: Kot2024!",
           "Новый сотрудник выходит в понедельник, доступ к почте выдадим сразу, пароль: •••", "пароль:")
    expect("ПАРОЛЬ: qwerty", "ПАРОЛЬ: •••", "the label in capitals")
    expect("Напиши Пете, что пароль от вайфая: Kot2024 и что роутер теперь стоит на кухне у окна",
           "Напиши Пете, что пароль от вайфая: ••• и что роутер теперь стоит на кухне у окна",
           "words between the label and the colon")
    expect("curl отдаёт 401, хотя в запросе user=admin&pass=hunter2&debug=1, посмотри логи",
           "curl отдаёт 401, хотя в запросе user=admin&pass=••• посмотри логи", "pass=")
    expect("в .env поменяли DB_PASSWORD=s3cr3t, перезапусти контейнер",
           "в .env поменяли DB_PASSWORD=••• перезапусти контейнер", "DB_PASSWORD=")
    expect("Напомни, что token: \"abc def ghi\" нужно обновить до конца недели, иначе сборка упадёт",
           "Напомни, что token: ••• нужно обновить до конца недели, иначе сборка упадёт", "a quoted value whole")
    unchanged("паролем не делюсь ни с кем, даже с тобой", "a label without a colon")
    unchanged("Пароль — это секретное слово, его не записывают", "a definition is not a secret")
    unchanged("passport и Passwords — обычные слова", "label words inside other words")

    // SMS and 2FA codes next to their word.
    expect("Ваш код подтверждения: 482913. Никому его не сообщайте.",
           "Ваш код подтверждения: •••. Никому его не сообщайте.", "код … 6 digits")
    expect("Your verification code is 4821, it expires in 10 minutes",
           "Your verification code is •••, it expires in 10 minutes", "code is 4 digits")
    expect("482 913 — код для входа в Госуслуги", "••• — код для входа в Госуслуги", "digits before the word")
    expect("пришла смс 5531, введи её в приложении банка", "пришла смс •••, введи её в приложении банка", "смс")
    expect("🙂🙂 КОД: 77881234, никому не говори 🙂", "🙂🙂 КОД: •••, никому не говори 🙂", "emoji before, capitals")
    unchanged("код ошибки 404 при входе в личный кабинет", "three digits are not a code")
    unchanged("кодировка UTF-8 и 2048 символов в строке", "a word that starts with код")

    // Long runs of digits: 9 and more.
    expect("Переведи на карту 4276 1234 5678 9012 до вечера пятницы, пожалуйста",
           "Переведи на карту ••• до вечера пятницы, пожалуйста", "card number")
    expect("мой новый номер +7 (912) 345-67-89, звони после шести", "мой новый номер •••, звони после шести",
           "Russian phone")
    expect("call me at (415) 555-0132 tomorrow after lunch", "call me at ••• tomorrow after lunch", "US phone")
    expect("my SSN is 123-45-6789, keep it private please", "my SSN is •••, keep it private please", "SSN")
    unchanged("1 500 000 рублей за квартиру, встреча 16.12.2026 в 15:30", "sums under 9 digits, dates and times")
    unchanged("встреча в 15:30", "встреча в 15:30")
    unchanged("Купи 3 яблока и 2 груши, в 2024 году они были дешевле", "3 яблока and a year")
    unchanged("версия 0.2.0 (25) вышла в 19:41, сборка 24 откатывается", "a version and a build")

    // Letters mixed with digits.
    expect("временный пароль для гостя P4ssw0rd, поменяй после входа",
           "временный пароль для гостя •••, поменяй после входа", "letters and digits interleaved")
    expect("логин admin, пароль от роутера Tr0ub4dor&3 — не забудь", "логин admin, пароль от роутера ••• — не забудь",
           "a password with a sign")
    expect("id заказа 7f3a9c2e-41b8-4d6f-9e0a-2c5b8d1f4a7e приложи к письму в поддержку и напиши, когда ответят",
           "id заказа ••• приложи к письму в поддержку и напиши, когда ответят", "a long generated id")
    unchanged("Купил iPhone15 и монитор 1920x1080, на x86_64 собирать не буду", "products, sizes, architectures")
    unchanged("после COVID-19 модель Qwen3.5-0.8B на macOS14 и Windows11 работает на 100-процентной загрузке",
              "names with digits and Russian words with digits")
    unchanged("T5.1 и v0.2.0, 3D-печать и H264", "short names")
    unchanged("Привет! Как дела? Давай созвонимся завтра в 15:30, обсудим 3 пункта плана.", "ordinary text")

    // Refusals.
    expect("sk-proj-AbCdEfGhIjKlMnOpQrSt0123456789xyz", nil, "a key alone")
    expect("мой ключ sk-proj-AbCdEfGhIjKlMnOpQrSt0123456789xyz", nil, "more than half is secret")
    expect("Вот ключ, держи:\n-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAA\n-----END OPENSSH PRIVATE KEY-----",
           nil, "a private key")
    expect("карта 4276 1234 5678 9012, телефон +7 912 345 67 89, СНИЛС 123-456-789 01 и паспорт 4510 123456 — это "
           + "всё для анкеты на визу в консульство, заполни, пожалуйста, до пятницы, мне некогда", nil,
           "three secrets and more")
    expect("карта 4276 1234 5678 9012 и телефон +7 912 345 67 89 — это всё для анкеты на визу, заполни до пятницы",
           "карта ••• и телефон ••• — это всё для анкеты на визу, заполни до пятницы", "two secrets are hidden")

    // The thresholds are per line: one phone on each line of a note is not a form.
    expect("Позвонить маме: +7 912 345-67-89 вечером после работы\nПозвонить брату: +7 912 765-43-21 в выходные днём\n"
           + "Записаться к врачу по номеру +7 495 123-45-67 до пятницы",
           "Позвонить маме: ••• вечером после работы\nПозвонить брату: ••• в выходные днём\n"
           + "Записаться к врачу по номеру ••• до пятницы", "one phone on each of three lines")
    expect("Купить хлеб и молоко по дороге домой\nsk-proj-AbCdEfGhIjKlMnOpQrSt0123456789xyz\nПозвонить в банк завтра утром",
           "Купить хлеб и молоко по дороге домой\nПозвонить в банк завтра утром", "a line that is a key is left out")
    expect("sk-proj-AbCdEfGhIjKlMnOpQrSt0123456789xyz\n\n", nil, "nothing left but empty lines")

    if !failed.isEmpty { throw SecretScrubberFailure(failed: failed) }
    return count
}
