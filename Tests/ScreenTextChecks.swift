import CoreGraphics
import Decisions
import Foundation

private struct ScreenTextFailure: Error { let failed: [String] }

/// Decision 68: the conversation out of a picture of a window. The lines are made up.
func checkScreenText() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    func line(_ text: String, _ confidence: Float = 1) -> ScreenText.Reading { .init(text: text, confidence: confidence, box: .zero) }
    let chat = [line("Привет, ты завтра будешь на встрече? 19:47"), line("да"), line("В 15:00 у меня, адрес тот же 20:01 //"), line("ГЛАВНОЕ МЕНЮ"), line("мутное слово", 0.3), line("https://example.com/a"), line("смогу только")]
    check(ScreenText.sift(chat, typed: "смогу только к четырём", chat: true) == "Привет, ты завтра будешь на встрече?\nда\nВ 15:00 у меня, адрес тот же", "a chat: no times, capitals, links, unsure lines and typed text")
    check(ScreenText.sift(chat, typed: "", chat: false)?.contains("да\n") == false, "a page: a line of one or two words is an interface")
    check(ScreenText.sift([line("пароль: Qw7!xK92pLm4zT"), line("жду ответа сегодня")], typed: "", chat: true)?.contains("Qw7!xK92pLm4zT") != true, "no secret of the screen")
    check(ScreenText.sift([], typed: "", chat: true) == nil, "nothing read")
    let long = ScreenText.sift((1...60).map { line("Это строка разговора под номером \($0)") }, typed: "", chat: true) ?? ""
    check(long.count <= ScreenText.limit && long.hasSuffix("номером 60") && long.hasPrefix("Это"), "the end of a long chat, whole lines: \(long.count)")
    check(ScreenText.prompt(block: "Ты завтра будешь?", typed: "да, буду к ") == "Ты завтра будешь?\n\nда, буду к ", "no labels")

    check(ScreenText.isChat(host: "web.telegram.org") && ScreenText.isChat(host: "Claude.ai") && ScreenText.isChat(host: "www.perplexity.ai") && !ScreenText.isChat(host: "notclaude.ai") && !ScreenText.isChat(host: nil), "chats by site")
    let size = CGSize(width: 1200, height: 800)
    check(ScreenText.area(window: size, field: CGRect(x: 400, y: 740, width: 700, height: 40), caret: nil, top: 90) == CGRect(x: 360, y: 90, width: 780, height: 650), "a chat: its column above the box, under the tabs")
    check(ScreenText.area(window: size, field: CGRect(x: 400, y: 740, width: 60, height: 40), caret: nil, top: 90) == nil, "a narrow field is no column")
    check(ScreenText.area(window: size, field: nil, caret: CGRect(x: 300, y: 400, width: 1, height: 20), top: 90) == CGRect(x: 0, y: 150, width: 1200, height: 500), "a page: near the caret")
    check(ScreenText.area(window: size, field: nil, caret: nil, top: 0) == nil, "no place, nothing read")
    let window = CGRect(x: 100, y: 50, width: 1000, height: 800)
    check(ScreenText.telegramField(mark: CGRect(x: 420, y: 805, width: 1, height: 24), window: window) == CGRect(x: 420, y: 797, width: 680, height: 53), "Telegram: from the caret to the window's edge")
    check(ScreenText.telegramField(mark: CGRect(x: 180, y: 70, width: 1, height: 24), window: window) == nil, "Telegram: the search field")
    check(ScreenText.telegramField(mark: CGRect(x: 20, y: 805, width: 1, height: 24), window: window) == nil, "Telegram: a mark of another window")

    let two = [ScreenText.Window(frame: window, title: "а"), .init(frame: window, title: "б"), .init(frame: CGRect(x: 0, y: 0, width: 500, height: 400), title: "в")]
    check(ScreenText.focusedWindow(among: two, focused: .init(frame: window, title: "б"), caret: nil) == 1, "two windows on one frame: by title")
    check(ScreenText.focusedWindow(among: two, focused: .init(frame: window, title: "г"), caret: nil) == nil, "in doubt nothing is read")
    check(ScreenText.focusedWindow(among: two, focused: .init(frame: CGRect(x: 5, y: 60, width: 90, height: 90)), caret: CGRect(x: 10, y: 10, width: 1, height: 20)) == nil, "the window in focus is not among them")
    check(ScreenText.focusedWindow(among: two, focused: nil, caret: CGRect(x: 10, y: 10, width: 1, height: 20)) == 2, "by the caret")
    check(ScreenText.focusedWindow(among: [.init(frame: window), .init(frame: window, title: "а")], focused: .init(frame: window), caret: nil) == nil, "two windows on one frame, the one in focus without a known title")

    // The bundles as their own Info.plist names them (the owner's Mac, 2026-12-28; the App Store's Telegram: CMakeLists.txt of tdesktop).
    check(ScreenText.app("com.tdesktop.Telegram") == .telegram && ScreenText.app("org.telegram.desktop") == .telegram, "Telegram Desktop of the site and of the App Store")
    check(ScreenText.app("com.google.Chrome") == .chrome && ScreenText.app("com.google.Chrome.app.jbbeoapeinjjhlhmgefcoghkalcglgca") == .site, "Chrome and a site installed from it")
    check([nil, "com.google.Chrome.helper", "com.google.Chrome.application", "ru.keepcoder.Telegram", "com.apple.Safari", "dev.herdr.app"].allSatisfy { ScreenText.app($0) == nil }, "no other app is read")
    check(ScreenText.reads(.site, host: "claude.ai") && !ScreenText.reads(.site, host: "tasks.example.com") && !ScreenText.reads(.site, host: nil) && ScreenText.reads(.chrome, host: "example.com"),
          "an installed site is read only where it is a chat: nothing tells its columns elsewhere")

    // Telegram, in window points: the caret of an empty message at 420, the list of the chats to the left of 360.
    let mark = CGRect(x: 420, y: 755, width: 1, height: 24)
    func at(_ text: String, _ x: CGFloat, _ y: CGFloat) -> ScreenText.Reading { .init(text: text, confidence: 1, box: CGRect(x: x, y: y, width: 200, height: 14)) }
    let talk = [at("Привет, ты завтра будешь на встрече?", 400, 640), at("Захвати образцы плитки", 400, 690)]
    func above(_ row: ScreenText.Reading?, typed: String) -> [ScreenText.Reading]? { ScreenText.above(mark, typed: typed, read: talk + (row.map { [$0] } ?? []), width: size.width) }
    check(ScreenText.area(window: size, field: CGRect(x: 420, y: 747, width: 780, height: 53), caret: nil, top: 56, mark: mark) == CGRect(x: 380, y: 56, width: 820, height: 727), "Telegram: the column down to the caret's line")
    check(above(at("буду, захвачу", 421, 760), typed: "буду, захвачу") == talk, "the typed text on the caret's line: the talk above it, without it")
    check(above(at("буду, захвачу обр", 421, 760), typed: "буду, захвачу") == talk, "the picture is a few letters ahead")
    check(above(at("буду, захва", 421, 760), typed: "буду, захвачу") == talk, "the picture is a few letters behind")
    check(above(at("чера черновик, буду ещё", 384, 760), typed: "ещё") == talk, "typed after a draft, the mark in the middle of it")
    check(above(at("образцы плитки в офис", 421, 760), typed: "хорошо, захвачу с собой все образцы плитки в офис") == talk, "the last line of a long message")
    check(above(nil, typed: "отпуск") == nil, "typed into a search or a dialog: nothing of it on the caret's line")
    check(above(at("Сообщение...", 421, 760), typed: "отпуск") == nil, "typed elsewhere, the message is empty")
    check(above(at("●●●●●●", 421, 760), typed: "ghbdtn") == nil, "a password")
    check(above(at("буду, захвачу", 521, 760), typed: "буду, захвачу") == nil, "the message begins to the right of the mark: the list of the chats is wider now")
    check(above(at("буду, захвачу", 421, 690), typed: "буду, захвачу") == nil, "the same words in a message above")
    check(above(at("да", 421, 760), typed: "да") == nil && !ScreenText.findable("да!") && ScreenText.findable("да, я"), "two letters prove nothing")
    // The third column: the chat's details at the right of a window 1300 wide, the chat between 360 and 960. Its lines are not the talk.
    let row = at("хорошо, возьму", 407, 760), wide = [at("Ты завтра будешь на встрече?", 400, 300), at("да, возьми договор", 640, 640), at("ладно", 900, 660)]
    let details = [at("Мария Придуманная", 1000, 310), at("день рождения 5 марта", 1000, 340), at("Пётр Вымышленный", 1000, 500), at("был вчера вечером", 909, 520)]
    check(ScreenText.above(mark, typed: "хорошо, возьму", read: wide + details + [row], width: 1300) == wide, "Telegram: nothing of the details beside the chat")
    check(ScreenText.above(mark, typed: "хорошо, возьму", read: [at("Анна Выдуманная", 385, 300), row], width: 672)?.isEmpty == true, "in a window of the chat alone they fit from 672 on")
    check(ScreenText.above(mark, typed: "хорошо, возьму", read: [at("скоро буду", 480, 300), row], width: 671)?.count == 1, "a narrower window has no room for them")
    // The lines are placed from the window's edge: a shadow in the picture would shift them.
    let screen = (try? String(contentsOfFile: FileManager.default.currentDirectoryPath + "/Sources/TypeTuneApp/Continuation/ScreenTalk.swift", encoding: .utf8)) ?? ""
    check(screen.contains("settings.ignoreShadowsSingleWindow = true"), "the picture of a window has no shadow")
    if !failed.isEmpty { throw ScreenTextFailure(failed: failed) }
    return count
}
