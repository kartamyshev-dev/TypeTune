import Decisions
import Foundation

/// Decision 62: what the two days' recording may keep.
func checkTypingRecord() throws -> Int {
    var count = 0
    var failed: [String] = []
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    func keeps(_ text: String, secure: Bool = false, code: Bool = false, app: String = "com.apple.TextEdit") -> Bool { TypingRecord.keepsText(text, secure: secure, code: code, app: app) }
    check(keeps("я думаю что он прав") && keeps("привет") && keeps("посмотри логи за сегодня", code: true), "ordinary talk")
    check(!keeps("я думаю что он прав", secure: true), "nothing typed where it is secret")
    check(!keeps("hunter2", code: true) && !keeps("correct horse battery staple", code: true) && !keeps("sudo systemctl restart nginx", code: true), "a password or a command at a prompt")
    check(!keeps("qwerty") && !keeps("пароль123") && !keeps(""), "one word that may be a password anywhere")
    // Telegram Desktop's own passcode: nothing says that its field is secret, so the rule of the terminals.
    for app in ["com.tdesktop.Telegram", "org.telegram.desktop"] {
        for text in ["йцукен", "два слова", "two words", "correct horse battery staple"] { check(!keeps(text, app: app), "\(text) in \(app): may be the passcode") }
        check(keeps("я приеду завтра после обеда", app: app), "a message in \(app)")
    }
    check(keeps("два слова") && keeps("йцукен"), "elsewhere as before")
    check(!keeps("вот ключ sk-ant-api03-AbCdEfGhIjKlMnOp0123456789 держи") && !keeps("пароль от стенда P4ssw0rd запиши", code: true), "a text with a secret in it")
    var record = TypingRecord(start: Date(timeIntervalSince1970: 1_798_480_000))
    let start = record.start
    for (index, character) in "ну 1!".enumerated() { record.add(.key(character), at: start.addingTimeInterval(Double(index) / 10)) }
    record.add(.erase, at: start.addingTimeInterval(1))
    record.add(.edit(erased: 3, text: "Ну 1"), at: start.addingTimeInterval(1.2))
    record.add(.hold(kind: "sign", end: "edited", ms: 134, waiting: 2), at: start.addingTimeInterval(1.3))
    record.add(.note("phrase deadline"), at: start.addingTimeInterval(1.4))
    func line(_ keeps: Bool) -> String { record.line(app: "app", end: "line", text: "Ну 1!", keepsText: keeps).map { String(decoding: $0, as: UTF8.self) } ?? "" }
    check(line(true).contains(#""text":"Ну 1!""#) && line(true).contains(#"[1200,"edit",3,"Ну 1"]"#) && line(true).hasSuffix("\n"), "kept as typed, one line")
    let bare = line(false)
    check(!bare.contains("text") && !bare.contains("н") && !bare.contains("у") && !bare.contains("1!") && bare.contains(#"[0,"key","a"]"#) && bare.contains(#"[1200,"edit",3,"aa 0"]"#)
          && bare.contains(#"[1300,"hold","sign","edited",134,2]"#) && bare.contains("phrase deadline"), "or without a letter, with its times")
    // Typed and erased in the same line: the final text does not show it, and neither does the file.
    func typed(_ keys: String, _ text: String) -> String {
        var record = TypingRecord(start: start)
        for key in keys { record.add(key == "⌫" ? .erase : .key(key), at: start) }
        return record.line(app: "herdr", end: "line", text: text, keepsText: true).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
    let password = typed("Hunter2" + String(repeating: "⌫", count: 7) + "да", "да")
    check(!password.contains("\"H\"") && !password.contains("\"u\"") && !password.contains("\"2\"") && password.contains("\"д\""), "a password erased on the spot")
    check(!typed("зфыыцщкв⌫⌫⌫⌫⌫⌫⌫⌫да", "да").contains("\"ф\""), "nor one typed in the other layout")
    check(typed("првте⌫⌫⌫ивет", "привет").contains("\"в\""), "a slip corrected by hand stays: it is what the study is about")
    // What comes from the main thread between two ⌫ (a suggestion that went out, an answer about the space before) does not end the run.
    func noted(_ keys: String, _ event: TypingRecord.Event) -> String {
        var record = TypingRecord(start: start)
        for key in keys { record.add(key == "⌫" ? .erase : key == "|" ? event : .key(key), at: start) }
        return record.line(app: "herdr", end: "line", text: "да вот ок", keepsText: true).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
    for event in [TypingRecord.Event.note("continuation end-other", ms: 300), .hold(kind: "space", end: "keep", ms: 40, waiting: 1)] {
        for keys in ["да вот фывапр⌫⌫⌫|⌫⌫⌫|⌫ок", "да вот фыва⌫|⌫⌫⌫ок", "да вот фыва|⌫⌫||⌫⌫ок"] {
            let line = noted(keys, event)
            check(!line.contains("\"ф\"") && !line.contains("\"ы\"") && line.contains("\"д\"") && line.contains("\"к\""), "\(keys): the erased word is not written")
        }
    }
    check(noted("првте⌫|⌫⌫ивет", .note("phrase late")).contains("\"в\""), "a slip of three letters stays, a note in it or not")
    // Review 51 №13: letters an edit of TypeTune typed again are still the owner's keys: erased by him afterwards, they are not written.
    /// - edits: at each «|», what TypeTune erased and wrote.
    func edited(_ keys: String, _ edits: [(erased: Int, text: String)], _ text: String) -> String {
        var record = TypingRecord(start: start), left = edits[...]
        for key in keys {
            if key == "|" { let edit = left.removeFirst(); record.add(.edit(erased: edit.erased, text: edit.text), at: start) } else { record.add(key == "⌫" ? .erase : .key(key), at: start) }
        }
        let line = record.line(app: "herdr", end: "line", text: text, keepsText: true).map { String(decoding: $0, as: UTF8.self) } ?? ""
        // The keys alone: «зф aaa».
        return line.components(separatedBy: "\"key\",\"").dropFirst().map { String($0.prefix(1)) }.joined()
    }
    let gone = String(repeating: "⌫", count: 5)
    check(edited("ну вот зфыыц|" + gone + "да", [(11, ", вот зфыыц")], "ну, вот да") == "ну вот aaaaaда", "a comma written before it, the word erased")
    check(edited("ну вот зфыыц|" + gone + "да", [(12, "Ну вот зфыыц")], "Ну вот да") == "ну вот aaaaaда", "a capital at the start of the line")
    check(edited("ну вот зфыыц||" + gone + "да", [(11, ", вот зфыыц"), (12, " вот зфыыц")], "ну вот да") == "ну вот aaaaaда", "written and taken back")
    check(edited("ну вот парлоь|⌫⌫⌫⌫⌫⌫да", [(3, "оль")], "ну вот да") == "ну вот aaaaaaда", "a slip corrected in it")
    check(edited("ну вот парроль|⌫⌫⌫⌫⌫⌫да", [(4, "оль")], "ну вот да") == "ну вот aaaaaaaда", "a letter too many taken out of it")
    check(edited("ну вот gfhjkm|⌫⌫⌫⌫⌫⌫да", [(6, "пароль")], "ну вот да") == "ну вот aaaaaaда", "typed in the other layout")
    check(edited("ну вот вобщемя|⌫⌫⌫⌫⌫⌫⌫⌫да", [(7, "в общем я")], "ну вот вда") == "ну вот вaaaaaaда", "split in two: as many of its keys from the end")
    check(edited("ну вот зфыыц|⌫⌫ок", [(11, ", вот зфыыц")], "ну, вот зфыок") == "ну вот зфыыцок", "a slip of two letters after an edit stays")
    check(edited("ghbdtn|⌫⌫ет", [(6, "привет")], "привет") == "ghbdtnет", "also in a word of the other layout")
    check(edited("да|⌫⌫⌫⌫⌫ок", [(0, " конечно")], "да кок") == "даок", "what TypeTune wrote itself is no key of his")
    var written = TypingRecord(start: start)
    written.add(.edit(erased: 5, text: "Secret1"), at: start)
    written.add(.shortcut(31), at: start)
    written.add(.shortcut(48), at: start)
    let other = written.line(app: "herdr", end: "line", text: "да", keepsText: true).map { String(decoding: $0, as: UTF8.self) } ?? ""
    check(other.contains(#""aaaaaa0""#) && other.contains(#"[0,"shortcut"]"#) && other.contains(#"[0,"shortcut",48]"#), "nor a text we wrote that is not in the line, nor ⌥ characters")
    // A password window of macOS: Secure Input comes on a key or two late, so the piece is known for a secret only after its first keys.
    var prompt = TypingRecord(start: start)
    for key in "hu" { prompt.add(.key(key), at: start) }
    prompt.hide()
    for key in "nter2" { prompt.add(.key(key), at: start) }
    check(prompt.line(app: "herdr", end: "line", text: "hunter2", keepsText: true) == nil && prompt.line(app: "herdr", end: "line", text: "", keepsText: false) == nil && prompt.events.isEmpty,
          "a piece typed into a password window leaves no line, not even its times, and no key in memory")
    // A decision that came after the end of a piece opens the next one (they come from the main thread): that one still counts from its first key.
    var late = TypingRecord(start: start)
    late.add(.note("phrase cancelled"), at: start)
    late.add(.key("д"), at: start.addingTimeInterval(40))
    late.add(.note("layout model-kept"), at: start.addingTimeInterval(40.1))
    late.add(.key("а"), at: start.addingTimeInterval(40.2))
    check(late.start == start.addingTimeInterval(40) && late.events.map(\.ms) == [0, 0, 100, 200], "the pause before the first key is not lost: \(late.events.map(\.ms))")
    // The diary of the suggestions: a code and a number, as one more element at the end.
    var diary = TypingRecord(start: start)
    diary.add(.note("continuation end-other", ms: 980), at: start)
    diary.add(.note("continuation low-confidence"), at: start)
    let told = diary.line(app: "herdr", end: "line", text: "", keepsText: false).map { String(decoding: $0, as: UTF8.self) } ?? ""
    check(told.contains(#"[0,"note","continuation end-other",980]"#) && told.contains(#"[0,"note","continuation low-confidence"]"#), "how long it stood, and no word of it")
    // A question for every letter (build 52): the same refusal over and over is told once, a suggestion that was shown always.
    var asked = TypingRecord(start: start)
    let answers: [TypingRecord.Event] = [.note("continuation low-confidence"), .note("continuation low-confidence"), .note("continuation cancelled"), .note("continuation low-confidence"),
                                         .note("continuation done"), .note("continuation end-other", ms: 90), .note("continuation done"), .note("continuation end-other", ms: 90), .note("continuation low-confidence")]
    for answer in answers { asked.add(.key("а"), at: start); asked.add(answer, at: start) }
    let notes = asked.events.map(\.event).filter { if case .note = $0 { true } else { false } }
    check(notes == [answers[0]] + answers[2...], "one of two refusals alike, and every one that was shown: \(notes.count)")
    asked.add(.note("phrase lag"), at: start)
    asked.add(.note("phrase lag"), at: start)
    check(asked.events.count == answers.count + notes.count + 2, "decisions about corrections are all kept")
    // And they take no place of the keys: a long line is recorded as far as before.
    var long = TypingRecord(start: start)
    for n in 0..<9000 { long.add(.key("а"), at: start); long.add(.note(n % 2 == 0 ? "continuation cancelled" : "continuation low-confidence"), at: start) }
    let keys = long.events.filter { $0.event == .key("а") }.count
    check(keys == 8000 && long.events.count <= 16001, "8000 keys of a line, whatever was asked meanwhile: \(keys)")
    // Which shortcut ended a line. A key with ⌘ or ⌃ types nothing, so that its code says no letter of the text; with ⌥ alone it types a character.
    func shortcut(_ code: UInt16, _ modifiers: KeyModifiers, secure: Bool = false) -> String {
        var record = TypingRecord(start: start)
        record.add(.shortcut(code, modifiers), at: start)
        let line = record.line(app: "herdr", end: "shortcut", text: "", keepsText: false, secure: secure).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return line.components(separatedBy: #""ev":["#).last?.components(separatedBy: "]").first.map { $0 + "]" } ?? ""
    }
    check(shortcut(14, .command) == #"[0,"shortcut",14,"⌘"]"# && shortcut(0, .control) == #"[0,"shortcut",0,"⌃"]"#, "⌘E and ⌃A by their codes")
    check(shortcut(51, [.command, .option, .control, .shift, .capsLock]) == #"[0,"shortcut",51,"⌃⌥⇧⌘"]"#, "all that was held, in the order of the menus")
    check(shortcut(31, .option) == #"[0,"shortcut"]"# && shortcut(1, [.option, .shift]) == #"[0,"shortcut"]"#, "⌥ alone types a character: no code")
    for code: UInt16 in [8, 9] {
        for modifiers: KeyModifiers in [.option, [.option, .shift]] {
            check(shortcut(code, modifiers) == #"[0,"shortcut"]"# && shortcut(code, modifiers, secure: true) == #"[0,"shortcut"]"#, "⌥C, ⌥V and with ⇧ type a character as well: no code (\(code))")
        }
    }
    check(shortcut(8, .command) == #"[0,"shortcut",8,"⌘"]"# && shortcut(8, .control, secure: true) == #"[0,"shortcut",8]"#, "⌘C, ⌃C as before")
    check(shortcut(123, .option) == #"[0,"shortcut",123]"# && shortcut(123, .function) == #"[0,"shortcut",123]"# && shortcut(48, []) == #"[0,"shortcut",48]"#, "an arrow as before")
    check(shortcut(14, .command, secure: true) == #"[0,"shortcut"]"# && shortcut(9, .command, secure: true) == #"[0,"shortcut",9]"#, "where it is secret as before")
    guard failed.isEmpty else { throw NSError(domain: "TypingRecordChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: failed.joined(separator: "; ")]) }
    return count
}
