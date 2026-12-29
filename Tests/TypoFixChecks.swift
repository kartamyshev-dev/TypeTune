import Decisions
import Foundation

/// T6.2: the typo edit as a place in the typed text, its ⌥Z undo, the memory of refusals and the gate.
func checkTypoFix() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    let now = ContinuousClock.now
    let calm0 = PowerPolicy(lowPower: false, thermal: .nominal)

    // The job: the word before the last typed one, its line before it, the next word as the right context.
    let job = TypoFix.job(left: "Привет привте как ")
    check(job?.head == "Привет привте" && job?.right == " как", "the word before the last one, with the line before it")
    check(TypoFix.job(left: "Первая строка\nпривте как ")?.head == "привте", "only the current line")
    check(TypoFix.job(left: "привте как")?.head == nil, "no job before the space is delivered")
    check(TypoFix.job(left: "как ") == nil, "one word is no job")
    check(TypoFix.job(left: "привте  как ") == nil, "a double space is no job")
    check(TypoFix.job(left: "привте https://x.ru ") == nil, "a link to the right is no job")
    check(TypoFix.job(left: "привте 2024 ") == nil, "a number to the right is no job")
    check(TypoFix.job(left: "привте, как? ")?.head == "привте," && TypoFix.job(left: "привте, как? ")?.right == " как?",
          "signs stay with their words")

    // A change keeps what the candidate leaves alone; the pair is by whole words.
    let one = TypoFix.change(head: "Привет привте", candidate: "Привет привет")
    check(one?.old == "те" && one?.new == "ет" && one?.pair == "привте→привет", "привте → привет is a change of two letters")
    let hyphen = TypoFix.change(head: "Мне ктото", candidate: "Мне кто-то")
    check(hyphen?.old == "то" && hyphen?.new == "-то" && hyphen?.pair == "ктото→кто-то", "ктото → кто-то inserts a hyphen")
    let window = TypoFix.change(head: "Мне кто то", candidate: "Мне кто-то")
    check(window?.old == " то" && window?.new == "-то" && window?.pair == "кто то→кто-то", "кто то → кто-то replaces a space")
    check(TypoFix.change(head: "Привет", candidate: "Привет") == nil, "no change is no change")
    check(TypoFix.change(head: "Мне ктото", candidate: "Мне Кто-то")?.pair == "ктото→кто-то", "the pair ignores case")

    // The place: where the change is in the typed text, counting what the history dropped.
    let typed = "Привет привте как "
    let change = TypoFix.change(head: "Привет привте", candidate: "Привет привет")!
    let place = CommaPlace(typo: change, right: " как", typed: typed, dropped: 10, place: "field|Привет привте")
    check(place?.anchor == 10 + "Привет прив".count && place?.tail == "те как ", "the anchor is the first changed letter")
    check(CommaPlace(typo: change, right: " как", typed: "привте  как ", dropped: 0, place: "p") == nil,
          "the typed text must end with the changed text")
    let written = CommaPlace.edit([place!], typed: typed, dropped: 10)
    check(written?.edit.deleteCount == 7 && written?.edit.text == "ет как ", "erase from the change, type it back corrected")
    check(written?.replace?.index == "Привет прив".count && written?.replace?.count == 2 && written?.replace?.text == "ет",
          "the history replaces the changed letters")
    // Letters typed after the request are erased and typed back.
    let later = CommaPlace.edit([place!], typed: typed + "и", dropped: 10)
    check(later?.edit.deleteCount == 8 && later?.edit.text == "ет как и", "keys typed since stay at the end")
    check(CommaPlace.edit([place!], typed: "Привет привтэ как ", dropped: 10) == nil, "a changed text is stale")
    check(CommaPlace.edit([place!], typed: typed, dropped: 40) == nil, "a place dropped from the history is stale")
    let long = TypoFix.change(head: "ктото", candidate: "кто-то")!
    let farTyped = "ктото " + String(repeating: "а", count: 70)
    check(CommaPlace(typo: long, right: "", typed: "ктото ", dropped: 0, place: "p").flatMap {
        CommaPlace.edit([$0], typed: farTyped, dropped: 0)
    } == nil, "an edit longer than 64 characters is not written")

    // ⌥Z restores the old letters, whatever was typed after.
    var undo = CommaUndo(typo: place!, edit: written!.edit, at: now)
    check(undo != nil && undo?.places == ["typo\u{1}привте→привет"], "the undo names the pair")
    let corrected = "Привет привет как "
    check(undo?.edit(typed: corrected)?.deleteCount == 7 && undo?.edit(typed: corrected)?.text == "те как ",
          "⌥Z erases from the change and types the old letters")
    check(undo!.delivered(.typed) && undo?.edit(typed: corrected + "и")?.text == "те как и", "keys after the edit move it")
    check(undo?.edit(typed: "Привет привэт как и") == nil, "the corrected letters must still be there")
    check(undo!.edited(deleteCount: 1, inserted: 1), "our later edit at the end keeps it")
    var reached = CommaUndo(typo: place!, edit: written!.edit, at: now)!
    check(!reached.edited(deleteCount: 6, inserted: 6), "an edit that reaches the corrected word ends it")
    var erased = CommaUndo(typo: place!, edit: written!.edit, at: now)!
    var alive = true
    for _ in 0..<6 { alive = erased.delivered(.erased) }
    check(!alive, "erasing the corrected word ends it")
    check(CommaUndo(edit: KeystrokeEdit(deleteCount: 1, text: "а", layout: nil)!, indices: [], places: [], at: now) == nil,
          "an edit without commas has no comma undo")

    // The typed history takes the fix and keeps the keys of the word being typed.
    var word = TypedWord()
    for character in "Привет привте как ки" {
        word.keyDown(code: character == " " ? 49 : 0, character: character, modifiers: [])
    }
    check(word.history == "Привет привте как " && word.text == "ки", "the history before the fix")
    check(word.replace(at: 11, count: 2, with: "ет") && word.history == "Привет привет как " && word.text == "ки",
          "the fix replaces letters of the history, the keys stay")
    check(!word.replace(at: 17, count: 3, with: "x") && word.history == "Привет привет как ",
          "a span past the history is refused and nothing changes")

    // The memory of refusals.
    var refusals = TypoRefusals()
    check(refusals.admits("привте→привет"), "nothing refused at first")
    refusals.refuse(places: ["typo\u{1}привте→привет", "10|keys|1|2|Привет"])
    check(!refusals.admits("привте→привет") && refusals.admits("привте→приве"), "an undone fix of the word is never offered again")
    check(TypoRefusals.place(pair: "а→б") == "typo\u{1}а→б" && TypoRefusals.pair(in: "typo\u{1}а→б") == "а→б" &&
          TypoRefusals.pair(in: "10|keys") == nil, "places of the undo carry the pair")

    // A word of one or two letters is not turned into another word (the paragraph run: «а Олег» → «в Олег»).
    check(!TypoFix.permits(original: "а", kind: .keyboard) && !TypoFix.permits(original: "во", kind: .substitute) &&
          !TypoFix.permits(original: "на", kind: .confusion), "a short word is not replaced by another word")
    check(TypoFix.permits(original: "то", kind: .hyphen) && TypoFix.permits(original: "то", kind: .join) &&
          TypoFix.permits(original: "за", kind: .split), "a short word may be joined, hyphenated or split")
    check(TypoFix.permits(original: "привте", kind: .transpose) && TypoFix.permits(original: "кот", kind: .keyboard),
          "words of three letters or more are left to the model")

    // One ⌥Z undoes one edit: a typo fix is not written while a comma undo is open, and a typo undo does not block.
    let commaUndo = CommaUndo(edit: KeystrokeEdit(deleteCount: 6, text: ", что ", layout: nil)!, indices: [2], places: ["p"], at: now)!
    let typoUndo = CommaUndo(typo: place!, edit: written!.edit, at: now)!
    check(TypoFix.blocksWrite(undo: commaUndo, at: now) && !commaUndo.isTypo && typoUndo.isTypo,
          "an open comma undo blocks a typo fix")
    check(!TypoFix.blocksWrite(undo: nil, at: now) && !TypoFix.blocksWrite(undo: typoUndo, at: now),
          "no undo, or a typo undo, does not block")
    check(!TypoFix.blocksWrite(undo: commaUndo, at: now + .seconds(11)), "a comma undo past its window does not block")
    // T32 (variant Б): the open ⌥Z of a comma holds a typo fix of another word back only for `TypoFix.commaHold` (2 s), not for its whole
    // 10 s; the comma's own ⌥Z is untouched. After the typo is written the ⌥Z is the typo's (the last edit).
    check(TypoFix.commaHold == .seconds(2), "the hold is one constant")
    check(TypoFix.blocksWrite(undo: commaUndo, at: now + .seconds(1)), "a comma written a second ago still holds a typo fix back")
    check(!TypoFix.blocksWrite(undo: commaUndo, at: now + .seconds(3)), "a comma written 3 s ago no longer holds a typo fix back")
    check(commaUndo.swallows(code: CommaUndo.key, modifiers: [.option], at: now + .seconds(3)), "the comma's own ⌥Z stays open for its window")

    // A language without a system dictionary is no source of variants (as `BoundaryDecision.isWord`).
    check(TypoFix.hasDictionary(language: .ru, available: ["en_US", "ru_RU"]) &&
          !TypoFix.hasDictionary(language: .ru, available: ["en_US"]) && TypoFix.hasDictionary(language: .en, available: ["en"]),
          "a missing dictionary of the language: no fix")

    // The gate is asked again at the write, with the state of that moment.
    var started = PausePolicy()
    let before = TypoFix.skip(enabled: true, power: calm0, pause: started, exclusions: AppExclusions(stored: nil),
                              bundle: "com.apple.TextEdit", at: Date())
    started.pause(.quarterHour, at: Date(), calendar: Calendar(identifier: .gregorian), timeZone: TimeZone(identifier: "America/Los_Angeles")!)
    let after = TypoFix.skip(enabled: true, power: calm0, pause: started, exclusions: AppExclusions(stored: nil),
                             bundle: "com.apple.TextEdit", at: Date())
    check(before == nil && after == "pause", "a pause that began after the request stops the write")

    // The gate.
    let calm = PowerPolicy(lowPower: false, thermal: .nominal)
    let noPause = PausePolicy(), noExclusions = AppExclusions(stored: nil)
    func skip(enabled: Bool = true, power: PowerPolicy? = nil, pause: PausePolicy? = nil,
              exclusions: AppExclusions? = nil, bundle: String? = "com.apple.TextEdit") -> String? {
        TypoFix.skip(enabled: enabled, power: power ?? calm, pause: pause ?? noPause,
                     exclusions: exclusions ?? noExclusions, bundle: bundle, at: Date())
    }
    check(skip() == nil, "typos on, nothing in the way")
    check(skip(enabled: false) == "off", "the switch")
    check(skip(power: PowerPolicy(lowPower: true, thermal: .nominal)) == "power", "Low Power Mode pauses typos")
    check(skip(power: PowerPolicy(lowPower: false, thermal: .serious)) == "power", "a hot Mac pauses typos")
    var paused = PausePolicy()
    paused.pause(.hour, at: Date(), calendar: Calendar(identifier: .gregorian), timeZone: TimeZone(identifier: "America/Los_Angeles")!)
    check(skip(pause: paused) == "pause", "the pause")
    check(skip(exclusions: AppExclusions(stored: ["com.apple.TextEdit"])) == "excluded", "an excluded app")
    check(skip(bundle: nil) == nil, "no bundle id is no exclusion")
    check(skip(bundle: "com.microsoft.VSCode") == nil, "typos in code editors (decision 54)")

    // T5.2 and T6.2: a word of the personal dictionary is never fixed as a typo (its switch on); with the switch off
    // the dictionary is not asked. A capital letter at the start of the word does not hide it.
    let owner = FilePersonalDictionary(url: FileManager.default.temporaryDirectory
        .appendingPathComponent("typo-keeps-\(UUID().uuidString).txt"))
    check(!TypoFix.keepsAsTyped("ghbdtn", in: owner, enabled: true), "an unknown word is not kept")
    owner.learn("привте")
    check(TypoFix.keepsAsTyped("привте", in: owner, enabled: true), "a word of the dictionary stays as typed")
    check(TypoFix.keepsAsTyped("Привте", in: owner, enabled: true), "the same with a capital letter")
    check(!TypoFix.keepsAsTyped("привте", in: owner, enabled: false), "the dictionary's switch off: nothing is kept")
    check(!TypoFix.keepsAsTyped("", in: owner, enabled: true), "no word, nothing kept")

    // Review r3 №1: a ⌥Z waiting at the barrier decides on the fix the owner sees; a second fix is not written under it.
    check(TypoFix.blocksWrite(undo: nil, zPending: true, at: now), "a ⌥Z waiting blocks a typo fix")
    check(!TypoFix.blocksWrite(undo: nil, zPending: false, at: now), "no ⌥Z, no undo: a fix may be written")
    check(TypoFix.blocksWrite(undo: typoUndo, zPending: true, at: now), "a ⌥Z waiting blocks the fix after a fix")
    // Review r3 №2: the word of an undone fix goes to the personal dictionary (the original, as typed, lower case).
    check(TypoRefusals.originals(in: [TypoRefusals.place(pair: "привте→привет")]) == ["привте"], "the undone fix's original word")
    check(TypoRefusals.originals(in: ["comma|place", TypoRefusals.place(pair: "а→б"), TypoRefusals.place(pair: "привте→привет")])
          == ["а", "привте"], "only typo places, in order")
    check(TypoRefusals.originals(in: ["x"]).isEmpty && TypoRefusals.originals(in: [TypoRefusals.place(pair: "→x")]).isEmpty,
          "no word, nothing to learn")
    // Decision 54 (the limit of decision 52 lifted): typo fixes in terminals and code editors too, as everywhere; the gate
    // knows only the switch, power, the pause and the excluded apps.
    for bundle in ["dev.herdr.app", "com.apple.Terminal", "com.microsoft.VSCode", "com.apple.TextEdit"] {
        check(TypoFix.skip(enabled: true, power: calm, pause: noPause, exclusions: noExclusions, bundle: bundle,
                           at: Date()) == nil, "typo fixes in \(bundle)")
    }
    check(TypoFix.skip(enabled: true, power: calm, pause: noPause, exclusions: AppExclusions(stored: ["dev.herdr.app"]),
                       bundle: "dev.herdr.app", at: Date()) == "excluded", "an excluded terminal gets none")

    // Decision of 2026-12-18: the early decision never cancels the typo task (the cancel won nothing: hold max 153.7 ms
    // before it, 153-155 ms with it, and a typo lost under load). Source invariant on `SystemMode.early`.
    let source = (try? String(contentsOfFile: FileManager.default.currentDirectoryPath + "/Sources/TypeTuneApp/SystemMode.swift",
                              encoding: .utf8)) ?? ""
    if let start = source.range(of: "private func early(_ request: KeyTap.EarlyRequest)"),
       let end = source.range(of: "private func ", range: start.upperBound..<source.endIndex) {
        let body = source[start.lowerBound..<end.lowerBound]
        check(!body.contains("typoTask"), "early() does not cancel the typo task")
    } else {
        check(false, "SystemMode.early(_:) found for the source invariant (run from the repository root)")
    }

    // Decision 54, source invariants (run from the repository root): the gates of decision 52 and the toolbar and web-area
    // gates are gone; unreadable fields (terminals) are edited from the typed history, as the commas are.
    let bridge = (try? String(contentsOfFile: FileManager.default.currentDirectoryPath + "/Sources/TypeTuneApp/EditorBridge.swift",
                              encoding: .utf8)) ?? ""
    check(!source.isEmpty && !bridge.isEmpty, "sources found for the decision 54 invariants")
    check(!source.contains("skip=search") && !source.contains("isSearchField"), "tail and «?» fixes in search fields")
    check(!source.contains("return \"terminal\"") && !source.contains("return \"code-host\" }\n        if HostFieldPolicy.isTerminal"),
          "tail gate: no terminal reason")
    check(!source.contains("terminal: HostFieldPolicy.isTerminal(bundle ?? \"\"), at: Date())"), "typo gates ask no terminal")
    check(!source.contains("self.typoSkip(\"unreadable\")"), "typo fix in an unreadable field")
    // Review №7: outside a web area a browser or Electron app opens only a toolbar field. (The whole-value write that never wrote
    // there is gone with the old path, T9.2.)
    check(bridge.contains("permitsSurface(chromium: chromium, bundle: bundle, inWebArea: web, inToolbar: toolbar)") &&
          !bridge.contains("wholeValue"), "address bar only in browsers; no whole-value write at all")
    // Review №4: double Shift leaves a selection in the address bar alone. Review №1, №3: blind edits are guarded.
    // Review 51: only a field that says it is expanded; a list it merely owns or is linked to is no completion, and the owner's selection is converted.
    check(source.contains("if position.inToolbar || position.isExpanded { return }") && !source.contains("fieldHasList") &&
          bridge.contains("var isExpanded: Bool { (field.attribute(kAXExpandedAttribute) as? NSNumber)?.boolValue == true }"),
          "double Shift: no conversion of the address bar's completion, nor of one in a field whose list is open; a list of the field's that is only seen is no reason")
    check(source.contains("blindWriteBlock(position: position, boundary: boundary, tail: typo.tail)") &&
          source.contains("blindWriteBlock(position: position, boundary: boundary, tail: place.tail)") &&
          !source.contains("exact: position"), "typo, tail and «?» go through blindWriteBlock and are written over later keys, as commas are (decision 58)")
    check(source.contains("typographyInCode.v1"), "the switch for typography in terminals and code")

    // Review №1: a blind edit does not start inside the first token of a history of unknown origin.
    check(!TypoFix.mayEditBlind(typed: "вет как ", tail: "вет как ", originKnown: false), "приает␣⌫⌫⌫⌫вет как: no edit of вет")
    check(!TypoFix.mayEditBlind(typed: "ause it ", tail: "ause it ", originKnown: false), "becuase␣⌫⌫⌫⌫⌫ause it: no edit of ause")
    check(!TypoFix.mayEditBlind(typed: "ause it ", tail: "e it ", originKnown: false), "an edit inside the first token")
    check(TypoFix.mayEditBlind(typed: "привте как ", tail: "привте как ", originKnown: true), "after Enter the first token is a word")
    check(TypoFix.mayEditBlind(typed: "мы привте как ", tail: "привте как ", originKnown: false), "the second token is a word")
    check(!TypoFix.mayEditBlind(typed: "вет как ", tail: "other ", originKnown: false), "a tail that does not end the history")
    // Review Д5: a capital after a sentence sign also needs the word before it to be a whole word.
    check(!TypoFix.mayEditBlind(typed: "апр. так ", tail: "так ", originKnown: false, leftWord: true), "no capital after the first token")
    check(TypoFix.mayEditBlind(typed: "апр. так ", tail: "так ", originKnown: false), "a non-capital tail after the first token")
    check(TypoFix.mayEditBlind(typed: "мы шли. так ", tail: "так ", originKnown: false, leftWord: true), "a capital after the second token")
    check(TypoFix.mayEditBlind(typed: "апр. так ", tail: "так ", originKnown: true, leftWord: true), "a known origin")
    let capital = TailRules.change(left: "привет. как ", capitals: true, typography: false)
    let dash = TailRules.change(left: "Москва - столица ", capitals: false, typography: true)
    check(capital.map { TailRules.isCapital(pair: $0.pair) } == true && dash.map { TailRules.isCapital(pair: $0.pair) } == false,
          "the capital rule is told by the pair")
    // Decision 54 (owner, Herdr): a fix dropped because a key came after its request is looked at again after a pause, and written.
    var ledger = CommaLedger(), retry = BlindRetry()
    let ownerPlace = "field|до мини пк пррброшен "
    check(ledger.admits(ownerPlace) && retry.admits(ownerPlace) == true, "the first look")
    ledger.decide([ownerPlace])
    check(!ledger.admits(ownerPlace), "decided: not looked at again by the plain path")
    ledger.undecide([ownerPlace])
    check(ledger.admits(ownerPlace), "the write failed (a key came first): undecided, so the pause looks again")
    check(retry.admits(ownerPlace), "second attempt")
    check(!retry.admits(ownerPlace), "a word is tried at most twice")
    ledger.refuse([ownerPlace])
    ledger.undecide([ownerPlace])
    check(!ledger.admits(ownerPlace), "a refused place is never undecided")
    var wroteLedger = CommaLedger()
    wroteLedger.wrote([ownerPlace])
    wroteLedger.undecide([ownerPlace])
    check(wroteLedger.skips(ownerPlace), "a place we wrote stays decided")
    check(BlindRetry.boundaries == 6, "a pause looks at up to six last boundaries (T32)")
    check(BlindRetry.texts(now: "до мини пк пррброшен тунель ") == ["до мини пк пррброшен тунель ", "до мини пк пррброшен ", "до мини пк ", "до мини ", "до "],
          "the text now and the same without its last word, and without the two, three, … before it (taken from the text itself, review Ж5)")
    check(BlindRetry.texts(now: "а б в г д е ж з ").count == 6 && BlindRetry.texts(now: "а б в г д е ж з ").last == "а б в ",
          "no more than six texts")
    check(BlindRetry.texts(now: "слово ") == ["слово "] && BlindRetry.texts(now: " ") == [" "], "one word: one text")
    check(source.contains("armBlindPause(boundary)") && source.contains("func retryBlind()") &&
          source.contains("FieldPosition.focused(policy) == nil, FieldPosition.unreadableAllowed(policy)"), "the pause look is for a field that cannot be read only")
    // Merge review 32 №1, №2, №5.
    let spaceA = ContinuousClock.now
    var many = TypoOutcome()
    for step in 0..<12 { many.begin(spaceA + .milliseconds(step)) }
    check(many.resolution(at: spaceA) == .wait, "the outcomes of the last twelve spaces are kept (looks after a pause add their own)")
    check(CommaUndo(typo: place!, edit: written!.edit, at: now, displacing: true)?.places == [] &&
          CommaUndo(typo: place!, edit: written!.edit, at: now)?.places.count == 1,
          "a fix written while a comma's ⌥Z is open names no place: nothing refused, no word learned")
    check(source.contains("while ContinuousClock.now < windowEnd, live.contains(where: { typoTasks[$0] != nil })") &&
          !source.contains("blindJobs"), "a look after a pause waits for live jobs; a key takes none of them off")
    let tapText = (try? String(contentsOfFile: FileManager.default.currentDirectoryPath + "/Sources/TypeTuneApp/KeyTap.swift", encoding: .utf8)) ?? ""
    check(tapText.contains("CommaUndo(typo: $0, edit: edit, at: .now, displacing: displacing)"),
          "a fix that takes an open comma's ⌥Z teaches nothing")
    // Build 32, regression `g9-undo-fast` (c32 run 2026-12-19-0950: 8 of 12 failed): a ⌥Z that comes while the comma of the last space is
    // still being decided (it waits for the typo job) is held, not given back as typed.
    let optionZ: KeyModifiers = .option
    check(CommaUndoGate.verdict(kind: .keyDown, code: CommaUndo.key, modifiers: optionZ, isRepeat: false, hasUndo: false, windowOpen: false,
                                barrierIdle: true, editsAllowed: true, secure: false, canCheck: true, deciding: true) == .later,
          "no undo yet, a comma being decided: the ⌥Z waits")
    check(CommaUndoGate.verdict(kind: .keyDown, code: CommaUndo.key, modifiers: optionZ, isRepeat: false, hasUndo: false, windowOpen: false,
                                barrierIdle: true, editsAllowed: true, secure: false, canCheck: true) == .skip(.notArmed),
          "no decision pending: as before, the ⌥Z goes on")
    check(CommaUndoGate.verdict(kind: .keyDown, code: CommaUndo.key, modifiers: optionZ, isRepeat: false, hasUndo: true, windowOpen: true,
                                barrierIdle: true, editsAllowed: true, secure: false, canCheck: true, deciding: true) == .take,
          "an undo armed: taken whatever is pending")
    check(CommaUndoGate.verdict(kind: .keyDown, code: CommaUndo.key, modifiers: optionZ, isRepeat: false, hasUndo: false, windowOpen: false,
                                barrierIdle: true, editsAllowed: false, secure: false, canCheck: true, deciding: true) == .skip(.notArmed),
          "edits off: not held")
    check(tapText.contains("commaDeciding.withLock") && tapText.contains("func commaDecisionEnded()") && tapText.contains("!decisionPending else { return }") &&
          source.contains("if counted { keys.commaDecisionEnded() }") && source.contains("defer { if counted, !handedOver { keys.commaDecisionEnded() } }"),
          "every comma decision is counted by the tap and ended by the main thread; a held ⌥Z is judged then")
    check(tapText.contains("private func zBlocksWrite(forComma: Bool) -> Bool") && tapText.contains("zBlocksWrite(forComma: pending.places.first?.fix == nil)") &&
          tapText.contains("zBlocksWrite(forComma: verify.replace == nil)") && tapText.contains("let zPending = swallowedZ?.isPending ?? false"),
          "a ⌥Z that waits for the comma decision lets only that comma's write pass: a typo fix and a tail fix wait as before (review 32 №11)")
    check(tapText.contains("forDecision && !freshComma") && tapText.contains("!$0.isTypo && $0.until - CommaUndo.window >= queued.started"),
          "a held ⌥Z takes only the undo of a comma armed after the press (review 32 №11)")
    check(tapText.contains("ContinuousClock.now - armed < .milliseconds(100)") && tapText.contains("queuedForDecision = true"),
          "a ⌥Z held for the decision waits until the comma's write is 100 ms old (rich fields lag)")
    check((try? String(contentsOfFile: FileManager.default.currentDirectoryPath + "/Sources/Decisions/TypoFix.swift", encoding: .utf8))?.contains("$0 == \"ё\" && $1 == \"е\"") == true,
          "the ё → е candidate is dropped in `TypoFix.change`")
    check(tapText.contains("state.since = .now") && tapText.contains("state.count = 0") && tapText.contains("var focusUnchanged") &&
          source.contains("tap.focusUnchanged"), "the 1.5 s count from the newest decision, a lost end is reset, the timer's give-back asks the field (review 32 №13, №14)")
    // Full run 2026-12-19-1103, typo-accept-4: «нашёл» was «fixed» to «нашел». A word that differs from the candidate only by «ё» → «е» is one word.
    check(TypoFix.change(head: "Брат нашёл ", candidate: "Брат нашел ") == nil, "ё → е only: no fix")
    check(TypoFix.change(head: "Всё ", candidate: "Все ") == nil && TypoFix.change(head: "Ёлка ", candidate: "Елка ") == nil, "also «Всё», a capital «Ё»")
    check(TypoFix.change(head: "Брат нашел ", candidate: "Брат нашёл ") != nil, "е → ё stays a fix (the spelling norm `.yo`)")
    check(TypoFix.change(head: "Брат нашёл ", candidate: "Брат нашол ") != nil, "another change of a word with «ё» is not blocked")
    // Review №17: the journal reason `typo skip=yo` is for exactly that case, not for «nothing changed».
    check(TypoFix.onlyYo(head: "Брат нашёл ", candidate: "Брат нашел ") && !TypoFix.onlyYo(head: "Брат нашёл ", candidate: "Брат нашёл "),
          "onlyYo: ё → е yes, no change no")
    check(!TypoFix.onlyYo(head: "Брат нащёл ", candidate: "Брат нашел "), "onlyYo: a real change with ё → е is a fix, not a skip")
    check((try? String(contentsOfFile: FileManager.default.currentDirectoryPath + "/Sources/TypeTuneApp/SystemMode.swift", encoding: .utf8))?
        .contains("self.typoSkip(\"yo\")") == true, "the journal gets `typo skip=yo`")
    // Merge review 32 №8.
    check(tapText.contains("!TailRules.isTail(pair: places.first?.fix?.pair ?? \"\")"), "only a typo fix is a displacing one (not a tail fix)")
    // Build 32: the comma of a space waits for the typo job of that space.
    check(CommaWait.verdict(.free, expired: false) == .proceed && CommaWait.verdict(.free, expired: true) == .proceed, "no job or no fix: the comma goes on")
    check(CommaWait.verdict(.wait, expired: false) == .wait, "the typo job is running: the comma waits")
    check(CommaWait.verdict(.wait, expired: true) == .skip("typo-pending"), "the job did not end in time: the gaps stay for the next space")
    check(CommaWait.verdict(.written, expired: false) == .skip("typo-written"), "the typo is written: the comma is decided on the new text, later")
    check(source.contains("if let why = await self.settleCommaAfterTypo(boundary) { return self.commaSkip(why) }"), "comma() asks the typo job first")
    // Delta 4 (reviews Ж1, Ж2, Ж3–Ж5, №9–№11): the look after a pause.
    var stampA = TapStamp()
    stampA.delivered()
    var stampB = stampA
    stampB.delivered()
    var stampEdited = stampB
    stampEdited.edited()
    var stampReset = stampB
    stampReset.reset()
    check(BlindRetry.unchangedSince(stampA, now: stampB, ownWrites: 0), "only keys of the owner since the boundary: it may be taken up")
    check(!BlindRetry.unchangedSince(stampA, now: stampEdited, ownWrites: 0), "an edit of ours since (a capital with its ⌥Z): not taken up (№9)")
    check(BlindRetry.unchangedSince(stampA, now: stampEdited, ownWrites: 1), "the look's own write does not count against the next boundary (Ж5)")
    check(!BlindRetry.unchangedSince(stampA, now: stampReset, ownWrites: 0), "a reset of the typed text since: not taken up")
    check(BlindRetry.mayWrite(sinceLastKey: .milliseconds(1400)) && !BlindRetry.mayWrite(sinceLastKey: .milliseconds(1600)), "1.5 s from the owner's last key (Ж1)")
    var tries = BlindRetry()
    check(tries.allows("p") && tries.allows("p"), "looking is not counting (№11)")
    tries.record("p"); tries.record("p")
    check(!tries.allows("p"), "two recorded writes end the tries for a word")
    check(source.contains("live.contains(where: { typoTasks[$0] != nil })") && source.contains("BlindRetry.unchangedSince(record.stamp, now: fresh.stamp, ownWrites: own)") &&
          source.contains("keys.heard.user == userKeys") && source.components(separatedBy: "blindPause?.cancel()").count >= 5 &&
          source.contains("guard ContinuousClock.now <= deadline else { return self.typoSkip(\"late\") }"),
          "the look waits for ordinary jobs, takes up only boundaries with nothing of ours since, stops at keys and boundaries, ends 1.5 s after the last key")
    let tapSource = (try? String(contentsOfFile: FileManager.default.currentDirectoryPath + "/Sources/TypeTuneApp/KeyTap.swift", encoding: .utf8)) ?? ""
    check(tapSource.contains("DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(300)) { answer(nil) }") &&
          tapSource.contains("var lastUserKeyAt"), "a tap that does not answer ends the wait after 300 ms (Ж4)")
    check(bridge.contains("static var secretLook") || bridge.contains("private static var secretLook"), "the answer for the focused element is kept for a second")
    check(bridge.contains("if let bundle = front.bundleIdentifier, !HostFieldPolicy.canInspect(bundle), !HostFieldPolicy.isTerminal(bundle) { return true }") &&
          !bridge.contains("field.looksNamedSecret {\n            rememberSecret"), "an app where nothing may be inspected is read not at all; a name does not remember")
    // Review Е5: the dash rule also judges by the word left of it.
    check(!TypoFix.mayEditBlind(typed: "е - что ", tail: "- что ", originKnown: false, leftWord: true), "no dash after a first-token fragment")
    check(TypoFix.mayEditBlind(typed: "мы кое - что ", tail: "- что ", originKnown: false, leftWord: true), "a dash after the second token")
    let dashPair = TailRules.change(left: "Москва - столица ", capitals: false, typography: true)?.pair ?? ""
    let quotePair = TailRules.change(left: "Он сказал \"привет\" ", capitals: false, typography: true)?.pair ?? ""
    check(TailRules.looksAtLeftWord(pair: dashPair) && !TailRules.looksAtLeftWord(pair: quotePair), "the rules that look at the left word")
    // Review Е1, Е2, Е3, Е4 (source invariants): remembered secrets, the poll's flag, xterm, the cached walk.
    check(bridge.contains("isRememberedSecret(field)") && bridge.contains("AXTitleUIElement") && bridge.contains("xterm-helper-textarea") &&
          bridge.contains("toolbar = toolbar && !web") && bridge.contains("walked = (field, window, web, toolbar, .now)") && bridge.contains("kept.web || kept.toolbar || ContinuousClock.now - kept.at < .seconds(1)"),
          "secret fields remembered, label element read, xterm named, toolbar only outside the page, walk kept")
    check(source.contains("keys.setSecretField(secretTold)") && !source.contains("typoSkip(\"xterm\")") && bridge.contains("if field.isXtermInput { return nil }") &&
          bridge.contains("if terminal || field.isXtermInput {"), "the poll tells the tap; xterm.js is a field whose text cannot be read (review Е2)")
    // Review Д1, Д2: the ancestor walk is long enough for ChatGPT's field (32 levels) and is kept in the position.
    check(bridge.contains("static let ancestorLimit = 128") && bridge.contains("var inToolbar: Bool { toolbar }") &&
          !bridge.contains("for _ in 0..<20 {"), "address bar and web area: the walk up is long and done once")
    check(source.contains("originKnown: word.originIntact") || (try? String(contentsOfFile: FileManager.default.currentDirectoryPath +
          "/Sources/TypeTuneApp/KeyTap.swift", encoding: .utf8))?.contains("originKnown: word.originIntact") == true, "KeyTap passes `originIntact`")

    // The log names the owner of the focus: an identifier only; this process is `self`.
    check(ForeignFocus.logName(.foreign(owner: "com.example.Panel"), front: "com.apple.TextEdit", own: "dev.typetune.app")
          == "com.example.Panel", "another owner by bundle id")
    check(ForeignFocus.logName(.foreign(owner: "dev.typetune.app"), front: "com.apple.TextEdit", own: "dev.typetune.app") == "self",
          "our own panel is self")
    check(ForeignFocus.logName(.foreign(owner: nil), front: nil, own: nil) == "foreign?", "a foreign owner without a bundle id")
    check(ForeignFocus.logName(.frontmost, front: "com.apple.TextEdit", own: nil) == "com.apple.TextEdit", "the frontmost app")
    check(ForeignFocus.logName(.unknown, front: "com.apple.TextEdit", own: nil) == "unknown", "unknown owner")

    if !failed.isEmpty { throw NSError(domain: "TypoFixChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: failed.joined(separator: "; ")]) }
    return count
}
