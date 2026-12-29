import Decisions
import Foundation

private struct TypingHistoryFailure: Error { let failed: [String] }

/// T5.1: what enters typing history, rotation at 20 000 entries and the selections for T8.3 and T5.2.
/// Moments are fixed UTC seconds, checked against Python `zoneinfo`. All assertions run; failures are listed.
func checkTypingHistory() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    let lateMonday = Date(timeIntervalSince1970: 1_797_319_800)    // 2026-12-14 23:30 PST = 12-15 07:30 UTC
    let earlyTuesday = Date(timeIntervalSince1970: 1_797_323_400)  // 2026-12-15 00:30 PST = 12-15 08:30 UTC
    let wednesday = Date(timeIntervalSince1970: 1_797_444_000)     // 2026-12-16 10:00 PST = 12-16 18:00 UTC
    let textEdit = "com.apple.TextEdit", herdr = "dev.herdr.app", telegram = "ru.keepcoder.Telegram"

    check(TypingHistory.capacity == 20_000 && TypingHistory.minimumLength == 20, "20 000 entries of 20 characters")

    // The minimum length.
    var history = TypingHistory()
    check(history.record("Встреча завтра в 15", app: textEdit, field: .text, at: wednesday) == .tooShort,
          "19 characters are refused")
    check(history.record("   Встреча завтра в 15  \n", app: textEdit, field: .text, at: wednesday) == .tooShort,
          "spaces around do not count")
    check(history.record("код: 482913, спасибо", app: telegram, field: .text, at: wednesday) == .tooShort,
          "the mask does not count toward 20")
    check(history.entries.isEmpty, "nothing recorded yet")
    check(history.record("Встреча завтра в 15.", app: textEdit, field: .text, at: wednesday) == .recorded,
          "20 characters are recorded")
    check(history.entries == [HistoryEntry(text: "Встреча завтра в 15.", date: wednesday, app: textEdit, field: .text)],
          "the entry keeps text, time, app and field")

    // Secrets.
    check(history.record("Переведи на карту 4276 1234 5678 9012 до вечера пятницы, пожалуйста", app: telegram,
                         field: .text, at: wednesday) == .recorded, "a line with a card is recorded")
    check(history.entries.last?.text == "Переведи на карту ••• до вечера пятницы, пожалуйста", "the card is hidden")
    check(history.record("мой ключ sk-proj-AbCdEf0123456789xyz", app: telegram, field: .text, at: wednesday) == .refused,
          "a line that is mostly a key is refused")

    // Telegram Desktop has a passcode of its own, and Secure Input is not known to be on there: one or two words may be it.
    let desktop = "com.tdesktop.Telegram"
    for text in ["выдуманныйкодблокировки", "correcthorsebatterystaple", "выдуманный кодблокировки", "correcthorse batterystaple"] {
        let outcome = history.record(text, app: desktop, field: .text, at: wednesday)
        check(outcome == .command, "\(text) in Telegram: \(outcome)")
    }
    check(history.record("я приеду завтра после обеда", app: desktop, field: .text, at: wednesday) == .recorded && history.entries.last?.field == .text, "a message in Telegram is recorded")
    check(history.record("договорились, перезвоню", app: textEdit, field: .text, at: wednesday) == .recorded, "two words elsewhere are")

    // Terminals and code editors: only phrases.
    check(history.record("git push origin main --force-with-lease", app: herdr, field: .terminal, at: wednesday)
          == .command, "a command in Herdr")
    check(history.record("let total = items.reduce(0, +) // сумма всех позиций", app: "com.microsoft.VSCode", field: .code,
                         at: wednesday) == .command, "code in an editor")
    check(history.record("git status\nпочему ветка отстаёт от main, объясни", app: herdr, field: .terminal,
                         at: wednesday) == .recorded, "a phrase among commands")
    check(history.entries.last == HistoryEntry(text: "почему ветка отстаёт от main, объясни", date: wednesday, app: herdr,
                                               field: .terminal), "only the phrase is kept")
    check(history.record("git push origin main --force-with-lease", app: textEdit, field: .text, at: wednesday)
          == .recorded, "an ordinary field is not filtered")

    // Repeats and long lines.
    check(history.record("почему ветка отстаёт от main, объясни", app: herdr, field: .terminal, at: wednesday)
          == .repeated, "the same line again in the same app")
    check(history.record("почему ветка отстаёт от main, объясни", app: telegram, field: .text, at: wednesday)
          == .recorded, "the same line in another app")
    check(history.record(String(repeating: "слово ", count: 500) + "конец", app: textEdit, field: .text, at: wednesday)
          == .recorded && history.entries.last?.text.count == 2_000 && history.entries.last?.text.hasSuffix("конец")
          == true, "a long line keeps its last 2 000 characters")

    // Rotation.
    let full = (0..<20_000).map {
        HistoryEntry(text: "Запись номер \($0) для проверки", date: lateMonday, app: textEdit, field: .text)
    }
    var rotating = TypingHistory(entries: full)
    check(rotating.entries.count == 20_000, "20 000 entries are kept")
    check(rotating.record("Самая новая запись в истории", app: textEdit, field: .text, at: wednesday) == .recorded,
          "the 20 001st is recorded")
    check(rotating.entries.count == 20_000 && rotating.entries.first?.text == "Запись номер 1 для проверки" &&
          rotating.entries.last?.text == "Самая новая запись в истории", "the oldest is dropped")
    let overfull = TypingHistory(entries: full + full.prefix(5))
    check(overfull.entries.count == 20_000 && overfull.entries.first?.text == "Запись номер 5 для проверки",
          "loading more than 20 000 keeps the newest")

    // Selections.
    var words = TypingHistory()
    words.record("Herdr показывает вкладки агентов", app: herdr, field: .terminal, at: lateMonday)
    words.record("в Herdr снова открылась вкладка агента", app: herdr, field: .terminal, at: earlyTuesday)
    words.record("Herdr и TypeTune работают вместе, код: 482913", app: textEdit, field: .text, at: wednesday)
    words.record("TypeTune исправил раскладку в Herdr ещё раз", app: textEdit, field: .text, at: wednesday)
    check(words.recent(2).map(\.text) == ["TypeTune исправил раскладку в Herdr ещё раз",
                                          "Herdr и TypeTune работают вместе, код: •••"], "recent: newest first")
    check(words.recent(5, app: herdr).map(\.date) == [earlyTuesday, lateMonday], "recent in one app")
    check(words.recent(0).isEmpty, "no entries asked")

    var pacific = Calendar(identifier: .gregorian)
    pacific.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(identifier: "UTC")!
    let local = words.wordDays(calendar: pacific)
    check(local["herdr"] == 3, "Herdr on Monday, Tuesday and Wednesday in Los Angeles")
    check(words.wordDays(calendar: utc)["herdr"] == 2, "the same moments are two days in UTC")
    check(local["typetune"] == 1, "two entries on one day count once")
    check(local["агентов"] == 1 && local["агента"] == 1, "word forms are separate words")
    check(local["•••"] == nil && local["482913"] == nil && local["в"] == nil, "no masks, numbers or one-letter words")

    if !failed.isEmpty { throw TypingHistoryFailure(failed: failed) }
    return count
}
