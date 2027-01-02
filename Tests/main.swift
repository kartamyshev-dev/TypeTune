import Foundation

// T6.3 review Д3-1: `ARBITER_STRESS_LEGACY=1` runs the forbidden locking alone (it may deadlock: exit 3, the red run);
// `ARBITER_STRESS=n` repeats the stress of the arbiter n times alone.
if ProcessInfo.processInfo.environment["ARBITER_STRESS_LEGACY"] != nil {
    let result = await checkArbiterStress(legacy: true)
    print("legacy: \(result.answered) из \(result.expected)")
    exit(result.answered == result.expected ? 0 : 1)
}
if let repeats = ProcessInfo.processInfo.environment["ARBITER_STRESS"].flatMap(Int.init) {
    for round in 1...repeats {
        let result = await checkArbiterStress()
        print("стресс \(round): \(result.answered) из \(result.expected)")
        if result.answered != result.expected { exit(1) }
    }
    exit(0)
}

do {
    print("Прежний путь убран: \(try checkOldPathGone())")
    print("Ввод и выбор раскладки: \(try checkLayout())")
    print("Метрики: \(try checkEvaluation())")
    print("Предложения и отмена: \(try checkEditSession())")
    print("Набранное слово: \(try checkTypedWord())")
    print("Почему не исправлено: \(try checkWhyLog())")
    print("Большая клавиша окна: \(try checkBoardState())")
    print("Поле, которое молчит: \(try checkBlindField())")
    print("Начало строки: \(try checkLineStarts())")
    print("Поле агента: \(try checkAgentField())")
    print("Команды Herdr: \(try await checkCommandQuestion())")
    print("Правка фразы: \(try checkPhraseFix())")
    print("Слово в другой раскладке при выключенной правке: \(try checkOtherLayout())")
    print("Словоформы: \(try checkWordForms())")
    print("Знак завершает фразу, строка не забывается: \(try checkPhraseEnd())")
    print("Запись набора: \(try checkTypingRecord())")
    print("Опечатки в конце фразы: \(try checkEnterTypo())")
    print("Удержание и повтор: \(try checkEditBarrier())")
    print("Смена окна под удержанием: \(try checkHoldGuard())")
    print("Ревью удержания: \(try checkHoldGuardReview())")
    print("Решение на границе слова: \(try checkBoundary())")
    print("Ревью G3: \(try checkReview())")
    print("Двойной Shift: \(try checkDoubleShift())")
    print("Запятые отдельной модели: \(try checkOwnCommas())")
    print("Запятые при наборе: \(try checkTypingComma())")
    print("Запятые в конце фразы: \(try checkSentenceComma())")
    print("Отмена запятой и места: \(try checkCommaUndo())")
    print("Отмена после Enter и ⌥Z: \(try checkKeyUndo())")
    print("⌥Z при удержании и причины отмены: \(try checkCommaUndoGate())")
    print("Смена окна и набранная история: \(try checkFocusChange())")
    print("Окно без чтения текста и места запятых: \(try checkFocusWatch())")
    print("Поле при запятой: \(try checkCommaField())")
    print("Отмена после Enter в Chromium: \(try checkEnterUndoField())")
    print("Ревью T1.2: \(try checkReviewT12())")
    print("Кандидаты орфографии: \(try checkCandidates())")
    print("Параметры 0.8B и решение орфографии: \(try checkTypoCalibration())")
    print("Правка опечатки, отмена, память отказов: \(try checkTypoFix())")
    print("Заглавная, типографика и «?»: \(try checkTailRules())")
    print("Чужая панель поверх: \(try checkForeignFocus())")
    print("Готовность: \(try checkReadiness())")
    print("Частота опроса поля: \(try checkPollCadence())")
    print("Энергосбережение и перегрев: \(try checkPowerPolicy())")
    print("Исключённые приложения: \(try checkAppExclusions())")
    print("Пауза: \(try checkPausePolicy())")
    print("Вердикт границы для опроса: \(try checkBoundaryVerdict())")
    print("Очистка секретов: \(try checkSecretScrubber())")
    print("Фильтр команд в истории: \(try checkHistoryLineFilter())")
    print("Раннее переключение: \(try checkEarlySwitch())")
    print("Первое короткое слово: \(try checkShortFirst())")
    print("Личный словарь и места хранения: \(try checkPersonalDictionary())")
    print("Хранение и загрузка моделей: \(try await checkModelStore())")
    print("Очередь модели и слияние правок: \(try checkModelQueue())")
    print("Модель после сбоя: \(try checkModelHealth())")
    print("Доступ к полям Chromium и Electron: \(try checkChromiumAccess())")
    print("Очередь модели: по умолчанию включена (сборка 32), при выключенной — путь 29: \(try checkQueueOff())")
    let stress = await checkArbiterStress()
    print("Арбитр под нагрузкой: \(stress.answered) из \(stress.expected)")
    if stress.answered != stress.expected { exit(1) }
} catch {
    print("Ошибка проверки: \(error)")
    exit(1)
}
