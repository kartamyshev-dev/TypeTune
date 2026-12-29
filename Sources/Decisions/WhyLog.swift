import Foundation

/// Build 34: the last decisions for the owner: what was corrected and why something was not, by app and time. Never a word of the text.
/// In memory only.
public struct WhyLog: Sendable {
    /// `line`: what ended the typed line, for the recording alone. `mark`: a dash or a colon inside a phrase.
    public enum Kind: String, Sendable, CaseIterable { case layout, comma, mark, typo, tail, question, continuation, phrase, line }

    public enum Outcome: Sendable, Equatable {
        case done
        /// A reason code of the log (`typo skip=…`).
        case refused(String)
    }

    public struct Entry: Sendable, Identifiable {
        public let id: Int
        public let app: String
        public internal(set) var at: Date
        /// How many times lately.
        public internal(set) var times = 1
        public let text: String
        /// Corrected, not left as typed.
        public let done: Bool
    }

    public static let limit = 100
    private static let near = 10
    /// Newest first.
    public private(set) var entries: [Entry] = []
    private var next = 0

    public init() {}

    public mutating func add(_ kind: Kind, _ outcome: Outcome, app: String, at time: Date) {
        guard let text = Self.text(kind, outcome) else { return }
        // The same line again: it moves up with its count, so that one reason at every word does not push the others out.
        if let index = entries.prefix(Self.near).firstIndex(where: { $0.text == text && $0.app == app }) {
            var entry = entries.remove(at: index)
            entry.at = time
            entry.times += 1
            entries.insert(entry, at: 0)
            return
        }
        entries.insert(Entry(id: next, app: app, at: time, text: text, done: outcome == .done), at: 0)
        next += 1
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
    }

    /// Something for the owner or for the log that is kept: not «nothing to correct».
    public static func isNews(_ outcome: Outcome) -> Bool {
        if case .refused(let code) = outcome { return !silent.contains(code) }
        return true
    }

    /// The reason has words, a quiet one too: the codes are read in the recording.
    public static func knows(_ code: String) -> Bool { reasons[code] != nil }

    /// Could a correction have been needed where none was made: for the layout, a word that reads only in the other one; for the rest also a Russian word nobody
    /// knows. Words typed right are no news to the owner, whatever the reason was.
    /// - other: the word as the same keys give it in the other layout.
    public static func needed(_ kind: Kind, _ words: [String], knows: (String) -> Bool, other: (String) -> String?) -> Bool {
        let bare = { (word: String) in word.trimmingCharacters(in: .letters.inverted) }
        return words.contains { word in
            let core = bare(word)
            guard !core.isEmpty, !knows(core) else { return false }
            if kind != .layout, core.contains(where: TailRules.isCyrillic) { return true }
            return other(word).map(bare).map { !$0.isEmpty && knows($0) } ?? false
        }
    }

    /// Nothing to correct, already looked at, switched off by the owner, or a job a newer key replaced (at almost every word).
    private static let silent: Set<String> = ["no-gap", "no-job", "decided", "retried", "off", "no-change", "no-candidates", "trigger",
                                              "terminal-trigger", "nothing-to-show", "terminal-nothing", "cancelled", "typo-cancelled", "moved",
                                              "moved-meanwhile", "key-meanwhile", "no-context", "other-text",
                                              // Decided at the next space or by the sign itself.
                                              "sign-dot", "sign-again", "lag", "next-space", "after-sign", "replaced",
                                              // What ended the line; the owner is told at its Enter (`lost-…`).
                                              "tab", "another-app", "another-window", "another-element", "another-field", "another-address",
                                              // The way back to it.
                                              "back", "back-key", "back-text", "back-place", "back-window", "back-silent", "back-pane", "back-unread", "back-again", "back-busy",
                                              // As typed on purpose.
                                              // The diary of the suggestions: why none was shown, and how a shown one ended.
                                              "low-confidence", "empty", "unsafe", "short-offer", "long-offer", "one-word",
                                              "end-taken", "end-part", "end-typed", "end-other", "end-away", "end-esc", "end-hidden",
                                              "same-word", "short-list", "code-word", "older-words", "comma-doubt", "comma-removed", "no-model", "other-layout",
                                              "mark-doubt", "mark-removed", "mark-close", "mark-hyphen", "mark-latin", "mark-code"]

    private static let reasons: [String: String] = [
        // Quiet ones.
        "no-gap": "места для запятой нет", "no-job": "проверять нечего", "decided": "уже проверено", "retried": "уже проверено дважды",
        "off": "выключено в настройках", "no-change": "исправлять нечего", "no-candidates": "исправлять нечего",
        "trigger": "продолжать рано", "terminal-trigger": "продолжать рано", "nothing-to-show": "предложить нечего", "terminal-nothing": "предложить нечего",
        "cancelled": "набор пошёл дальше", "typo-cancelled": "набор пошёл дальше", "moved": "набор пошёл дальше", "moved-meanwhile": "набор пошёл дальше",
        "key-meanwhile": "набор пошёл дальше", "no-context": "текст рядом с курсором не читается", "other-text": "модель вернула другой текст",
        "sign-dot": "точка на клавише «ю»: решит пробел", "sign-again": "фраза уже закончена", "lag": "ждёт следующих слов", "next-space": "решит следующий пробел",
        "after-sign": "ответ пришёл после знака, правка догоняет", "replaced": "сменила более новая правка", "tab": "строка закончена клавишей Tab",
        "another-app": "другая программа", "another-window": "другое окно", "another-element": "другая часть окна", "another-field": "другое поле",
        "another-address": "другая страница", "back": "строка продолжена после возврата",
        "back-key": "после ухода была клавиша или щелчок", "back-text": "перед курсором не та строка", "back-place": "не запомнено, где стояла строка",
        "back-window": "вернулись в другое окно или поле", "back-silent": "программа не показала, где курсор", "back-pane": "в Herdr впереди другая панель",
        "back-unread": "поле после возврата не прочитано", "back-again": "пока строку искали, впереди сменилась программа", "back-busy": "в этот миг шла другая правка",
        "same-word": "в другой раскладке то же самое", "short-list": "короткое слово из списка", "code-word": "похоже на код",
        "older-words": "начало строки набрано раньше", "comma-doubt": "модель не уверена", "comma-removed": "вы дважды убирали эту запятую",
        "mark-doubt": "модель не уверена", "mark-removed": "вы дважды убирали этот знак", "mark-close": "прежний знак почти так же вероятен",
        "mark-hyphen": "внутри слова с дефисом знак не ставится", "mark-latin": "рядом латиница или число", "mark-code": "рядом путь, адрес или код",
        "no-model": "нужная модель не установлена", "other-layout": "слово в другой раскладке, а «Раскладка» выключена",
        "low-confidence": "модель не уверена", "empty": "модель ничего не предложила", "unsafe": "в подсказке число, адрес или код",
        "short-offer": "подсказка короче трёх букв", "long-offer": "подсказка слишком длинная",
        "end-taken": "подсказка взята", "end-part": "взята часть подсказки", "end-typed": "то же набрано руками", "end-other": "набрано другое",
        "end-away": "подсказку оставили", "end-esc": "подсказка убрана клавишей Esc", "end-hidden": "подсказку убрала сама TypeTune",
        // The word or the sign was not held.
        "idle": "первое слово после паузы не проверялось", "first-look": "первое слово в новом окне не проверялось",
        "unknown-owner": "не удалось узнать, куда идут клавиши", "cut-word": "слово начато до смены окна", "no-pair": "для этой раскладки нет пары",
        "mixed": "в слове и русские, и латинские буквы", "no-access": "macOS не разрешает TypeTune печатать",
        "sign-mark": "знак стоит после цифры, скобки или кавычки", "sign-short": "знак стоит после одной буквы", "single-word": "в строке одно слово",
        "not-russian": "в строке мало русских слов", "terminal-start": "строка в терминале начинается не с русской буквы",
        "enter": "Enter без знака, последние слова не проверялись",
        // The word or the phrase stayed as typed.
        "short-start": "короткое слово в начале строки", "signs-inside": "внутри слова есть знаки", "layout-changed": "раскладка уже сменилась",
        "model-kept": "модель решила оставить как есть", "no-answer": "модель не ответила", "no-variants": "похожих слов не нашлось",
        "other-words": "модель предложила другие слова", "latin-number": "рядом число или латиница", "known-word": "слово есть в словаре",
        "comma-far": "место запятой слишком далеко от курсора", "mark-far": "место слишком далеко от курсора", "first-word": "начала строки не видно, первое слово не меняется",
        "too-long": "правка слишком длинная",
        // The edit was ready and was not written.
        "modifiers": "была зажата ⌘, ⌥ или ⌃", "interrupted": "помешал щелчок или смена окна", "blocked": "в этот миг печатать было нельзя",
        "reset": "строка сменилась до записи", "pending-typo": "ждала правка опечатки", "undo-pending": "вы отменяли правку", "undo-open-late": "ещё можно отменить прошлую правку",
        "comma-undo": "только что поставлена запятая", "layout-undo": "слово только что переведено", "layout-undo-late": "слово только что переведено",
        "symbols": "рядом значки, которые программа могла заменить", "busy": "записывалась другая правка", "mismatch": "в поле уже другой текст",
        "layout-failed": "слово исправлено, а раскладка не переключилась",
        "lost-source": "начало забыто после смены раскладки", "lost-tap": "начало забыто: macOS ненадолго отключила TypeTune",
        "lost-length": "начало забыто: слово длиннее 64 знаков",
        "lost-edit": "начало забыто: правка не сошлась с набранным", "lost-foreign": "начало забыто: клавиши забирало другое окно",
        "lost-unknown": "начало забыто: не удалось узнать, куда идут клавиши",
        "deadline": "решение не успело, слово ушло как набрано",
        "lost-shortcut": "начало забыто после сочетания клавиш", "lost-navigation": "начало забыто после стрелки",
        "lost-click": "начало забыто после щелчка", "lost-focus": "начало забыто после смены окна",
        "typo-pending": "проверка опечатки не закончилась вовремя", "typo-written": "отложена: только что исправлена опечатка",
        "typo-undo": "отложено: только что исправлена опечатка", "unwritten": "текст изменился до записи",
        "stale": "текст изменился до записи", "late": "после паузы прошло больше 1,5 с",
        "personal": "слово в личном словаре", "dictionary": "слово в личном словаре", "short": "слово из одной-двух букв",
        "refused": "такую правку вы отменяли", "yo": "отличие только в «ё»",
        "blind-start": "не видно начала слова", "field-text": "поле не показало набранный текст", "no-field": "поле не читается",
        "focus": "окно сменилось", "foreign": "клавиши забирает другое окно", "policy": "правки сейчас запрещены: пароль, пауза или нет доступа",
        "power": "энергосбережение или перегрев", "pause": "TypeTune на паузе", "excluded": "приложение в исключениях",
        "code-host": "в редакторе кода запятых нет",
        "one-word": "пока набрано одно слово", "field-has-list": "у поля свой список подсказок",
        "no-geometry": "не видно место курсора", "terminal-geometry": "не видно место поля", "app-suggestion": "уступило подсказке приложения",
        "secret-prompt": "похоже на запрос пароля", "inside-word": "курсор внутри слова"
    ]

    private static func text(_ kind: Kind, _ outcome: Outcome) -> String? {
        let name = switch kind {
        case .layout: ("раскладка", "раскладка исправлена")
        case .comma: ("запятая", "запятая поставлена")
        case .mark: ("тире или двоеточие", "тире или двоеточие поставлено")
        case .typo: ("опечатка", "опечатка исправлена")
        case .tail: ("заглавная или знак", "заглавная или знак исправлены")
        case .question: ("вопросительный знак", "вопросительный знак поставлен")
        case .continuation: ("продолжение", "продолжение показано")
        case .phrase: ("фраза", "фраза исправлена")
        case .line: ("строка", "строка закончена")
        }
        switch outcome {
        case .done: return name.1
        case .refused(let code): return silent.contains(code) ? nil : name.0 + ": " + (reasons[code] ?? code)
        }
    }
}
