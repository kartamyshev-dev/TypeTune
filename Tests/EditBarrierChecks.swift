import Decisions

private struct BarrierFailure: Error { let rule: String }

// Literal physical layouts for the keys used here (US and Russian PC), independent of the code under test.
private let english: [UInt16: Character] = [5: "g", 4: "h", 11: "b", 2: "d", 17: "t", 45: "n", 9: "v", 8: "c", 49: " "]
private let russian: [UInt16: Character] = [5: "п", 4: "р", 11: "и", 2: "в", 17: "е", 45: "т", 9: "м", 8: "с", 49: " "]
private let shiftCode: UInt16 = 56, commandCode: UInt16 = 55, backspace: UInt16 = 51

private struct Action: Equatable {
    let kind: KeyEventKind
    let code: UInt16
    let modifiers: KeyModifiers
    let isRepeat: Bool
}

/// What Herdr 0.1.21 writes for one text event (gpui `parse_keystroke`, vendor/gpui-pre-macos/src/events.rs:426): the first scalar, cut to
/// 16 bits, is looked up among the keys, and the text after a key is not read.
private func herdrReads(_ text: String) -> String {
    guard let first = text.unicodeScalars.first else { return "" }
    switch first.value & 0xFFFF {
    case 0x20: return " "
    case 0x09: return "\t"
    case 0x03, 0x0D: return "\n"
    case 0x19, 0x1B, 0x7F, 0xF700...0xF747: return ""
    default: return text
    }
}

/// The tap layer and the app as separate consumers. Posted events come back later,
/// interleaved with new user events, and the app computes characters on delivery.
private struct World {
    enum Posted { case own(UInt32, backspace: Bool, text: String, down: Bool), replay(UInt32, Int, Character?) }
    typealias Barrier = EditBarrier<Int>

    var barrier: Barrier
    var word = TypedWord()
    var russianLayout = false
    var now = ContinuousClock.now
    var script: [Action]
    var next = 0
    var posted: [Posted] = []
    var decisions: [(UInt32, KeystrokeEdit?)] = []
    var switches: [(UInt32, Bool, String)] = []
    var typedAt: [Int: Character] = [:]
    var app: [Character] = []
    var appEvents: [Action] = []
    var appModifiers: KeyModifiers = []
    var ends: [BarrierEnd] = []
    var edits = 0
    var herdr = false
    var decide: (String) -> KeystrokeEdit?
    var switchSucceeds: () -> Bool

    init(script: [Action], hold: Duration, step: Duration,
         decide: @escaping (String) -> KeystrokeEdit?, switchSucceeds: @escaping () -> Bool = { true }) {
        self.script = script
        barrier = Barrier(holdLimit: hold, stepLimit: step)
        self.decide = decide
        self.switchSucceeds = switchSucceeds
    }

    func character(_ code: UInt16, _ modifiers: KeyModifiers) -> Character? {
        guard let base = (russianLayout ? russian : english)[code] else { return nil }
        return modifiers.contains(.shift) ? Character(base.uppercased()) : base
    }

    func decides(_ key: Barrier.Key) -> Bool {
        TypedWord.kind(code: key.code, character: character(key.code, key.modifiers), modifiers: key.modifiers) == .boundary
            && !word.keys.isEmpty
    }

    mutating func deliver(_ action: Action, character: Character?) {
        appEvents.append(action)
        if action.kind == .flagsChanged { appModifiers = action.modifiers }
        guard action.kind == .keyDown else { return }
        if action.code == backspace {
            if !app.isEmpty { app.removeLast() }
        } else if let character {
            app.append(character)
        }
        word.keyDown(code: action.code, character: character, modifiers: action.modifiers)
    }

    mutating func run(_ input: Barrier.Input) throws {
        let snapshot = self
        let outputs = barrier.handle(input, at: now) { snapshot.decides($0) }
        if case .user(let key) = input, outputs.contains(where: { if case .pass = $0 { true } else { false } }) {
            deliver(script[key.event], character: typedAt[key.event])
        }
        for output in outputs {
            switch output {
            case .pass, .hold, .verify: break
            case .decide(let generation):
                decisions.append((generation, decide(word.take().text)))
            case .edit(let edit, let generation):
                edits += 1
                for _ in 0..<edit.deleteCount {
                    posted += [.own(generation, backspace: true, text: "", down: true),
                               .own(generation, backspace: true, text: "", down: false)]
                }
                for fragment in edit.fragments {
                    posted += [.own(generation, backspace: false, text: fragment, down: true),
                               .own(generation, backspace: false, text: fragment, down: false)]
                }
            case .switchLayout(let id, let generation):
                try ownPassed("switch")
                switches.append((generation, switchSucceeds(), id))
            case .retype(let key, let id):
                try ownPassed("retype")
                posted.append(.replay(id, key.event, typedAt[key.event]))
            case .replay(let key, let id):
                try ownPassed("replay")
                posted.append(.replay(id, key.event, character(key.code, key.modifiers)))
            case .release(let key, let id):
                try ownPassed("release")
                posted.append(.replay(id, key.event, typedAt[key.event]))
            case .dropped, .discard: break
            case .end(let reason):
                ends.append(reason)
            }
        }
        // No hold may outlive its deadline.
        guard barrier.isIdle || barrier.deadline != nil else { throw BarrierFailure(rule: "hold without a deadline") }
    }

    /// The layout changes and held keys are posted only after our edit passed the tap.
    func ownPassed(_ step: String) throws {
        guard !posted.contains(where: { if case .own = $0 { true } else { false } }) else {
            throw BarrierFailure(rule: step + " before the edit passed the tap")
        }
    }

    mutating func user() throws {
        let action = script[next]
        typedAt[next] = character(action.code, action.modifiers)
        let key = Barrier.Key(event: next, kind: action.kind, code: action.code,
                              modifiers: action.modifiers, isRepeat: action.isRepeat)
        next += 1
        try run(.user(key))
    }

    mutating func echo() throws {
        switch posted.removeFirst() {
        case .own(let generation, let isBackspace, let text, let down):
            if down {
                if isBackspace { if !app.isEmpty { app.removeLast() } } else { app += Array(herdr ? herdrReads(text) : text) }
            }
            try run(.own(generation))
        case .replay(let id, let index, let character):
            deliver(script[index], character: character)
            try run(.replayed(id))
        }
    }

    mutating func answer() throws {
        let (generation, edit) = decisions.removeFirst()
        try run(.decision(generation, edit))
    }

    mutating func switchLayout() throws {
        let (generation, success, id) = switches.removeFirst()
        if success { russianLayout = id == "ru" }
        try run(.layout(generation, success))
    }

    /// Random interleaving. `extra` may inject interrupts and stale inputs.
    mutating func drain(_ random: inout Random, answers: Bool = true,
                        extra: ((inout World, inout Random) throws -> Void)? = nil) throws {
        var idleTicks = 0
        while true {
            var choices: [Int] = []
            if next < script.count { choices.append(0) }
            if !posted.isEmpty { choices += [1, 1] }
            if answers && !decisions.isEmpty { choices.append(2) }
            if !switches.isEmpty { choices.append(3) }
            if extra != nil { choices.append(4) }
            let pending = next < script.count || !posted.isEmpty || (answers && !decisions.isEmpty) || !switches.isEmpty
            if !pending {
                if barrier.isIdle { return }
                idleTicks += 1
                guard idleTicks < 100 else { throw BarrierFailure(rule: "barrier never returns to idle") }
                now = now.advanced(by: .seconds(30))
                try run(.tick)
                continue
            }
            // Posted events pass the tap in posting order with the user's stream, within a fraction of
            // a millisecond: the interleaving is random, but time does not run while they are on the way.
            if posted.isEmpty { now = now.advanced(by: .milliseconds(random.below(25))) }
            switch choices[random.below(choices.count)] {
            case 0: try user()
            case 1: try echo()
            case 2: try answer()
            case 3: try switchLayout()
            default: try extra?(&self, &random)
            }
        }
    }
}

private struct Random {
    var state: UInt64
    mutating func below(_ bound: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int((state >> 33) % UInt64(bound))
    }
    mutating func chance(_ percent: Int) -> Bool { below(100) < percent }
}

/// A typing script with rollover, Shift, autorepeat and Backspace, as physical key actions.
private func typing(_ first: String, _ rest: String, _ random: inout Random, rollover: Bool = true,
                    backspaces: Bool = true) -> [Action] {
    let codes: [Character: UInt16] = ["g": 5, "h": 4, "b": 11, "d": 2, "t": 17, "n": 45, "v": 9, "c": 8, " ": 49, "\u{8}": 51]
    var actions: [Action] = []
    var pendingUp: [UInt16] = []
    var shifted = false
    func flushUps(_ all: Bool) {
        while let code = pendingUp.first, all || !rollover || random.chance(60) {
            pendingUp.removeFirst()
            actions.append(Action(kind: .keyUp, code: code, modifiers: shifted ? .shift : [], isRepeat: false))
        }
    }
    for (index, character) in (first + rest).enumerated() {
        let upper = character.isUppercase
        let base = Character(character.lowercased())
        if upper != shifted {
            flushUps(true)
            shifted = upper
            actions.append(Action(kind: .flagsChanged, code: shiftCode, modifiers: upper ? .shift : [], isRepeat: false))
        }
        guard let code = codes[base] else { continue }
        if !backspaces && code == backspace { continue }
        let modifiers: KeyModifiers = shifted ? .shift : []
        actions.append(Action(kind: .keyDown, code: code, modifiers: modifiers, isRepeat: false))
        // Autorepeat only after the first word, so the decided word stays as written.
        if index >= first.count && code != 49 && random.chance(8) {
            for _ in 0..<(1 + random.below(3)) {
                actions.append(Action(kind: .keyDown, code: code, modifiers: modifiers, isRepeat: true))
            }
            actions.append(Action(kind: .keyUp, code: code, modifiers: modifiers, isRepeat: false))
        } else {
            flushUps(false)
            pendingUp.append(code)
        }
    }
    flushUps(true)
    if shifted { actions.append(Action(kind: .flagsChanged, code: shiftCode, modifiers: [], isRepeat: false)) }
    return actions
}

/// The text a person meant, from the key sequence alone: before `switchAfter` keyDowns English,
/// after it Russian. `replace` substitutes the first word when the edit applies.
private func intended(_ actions: [Action], switchAfter: Int?, replace: (String, String)?) -> String {
    var text: [Character] = []
    var downs = 0
    for action in actions where action.kind == .keyDown {
        let table = switchAfter.map { downs > $0 } == true ? russian : english
        downs += 1
        if action.code == backspace {
            if !text.isEmpty { text.removeLast() }
            continue
        }
        guard let base = table[action.code] else { continue }
        text.append(action.modifiers.contains(.shift) ? Character(base.uppercased()) : base)
        if let (from, to) = replace, downs == from.count, String(text) == from { text = Array(to) }
    }
    return String(text)
}

/// Exactly once, with presses and modifier changes in their original order. A release may reach the
/// app before held presses of other keys, but never before its own press.
private func sameDelivery(_ app: [Action], _ script: [Action]) -> Bool {
    app.filter { $0.kind != .keyUp } == script.filter { $0.kind != .keyUp } &&
        Set(script.map(\.code)).allSatisfy { code in app.filter { $0.code == code } == script.filter { $0.code == code } }
}

private func layoutEdit(_ word: String) -> KeystrokeEdit? {
    switch word {
    case "ghbdtn": KeystrokeEdit(deleteCount: 6, text: "привет", layout: "ru")
    case "Ghbdtn": KeystrokeEdit(deleteCount: 6, text: "Привет", layout: "ru")
    default: nil
    }
}

func checkEditBarrier() throws -> Int {
    var count = 0
    func check(_ condition: Bool, _ rule: String) throws {
        guard condition else { throw BarrierFailure(rule: rule) }
        count += 1
    }
    // An edit typed into a field, press by press, as `KeystrokeWriter.post` posts it.
    func typed(_ edit: KeystrokeEdit?, into text: String) -> String? {
        guard let edit else { return nil }
        var left = Array(text), right: [Character] = []
        for press in edit.presses {
            switch press {
            case .left: if let last = left.popLast() { right.insert(last, at: 0) }
            case .right: if !right.isEmpty { left.append(right.removeFirst()) }
            case .backspace: _ = left.popLast()
            case .text(let text): left += Array(text)
            }
        }
        return String(left + right)
    }
    try check(typed(KeystrokeEdit(deleteCount: 6, text: "привет", layout: "ru"), into: "скажи ghbdtn") == "скажи привет", "a word is replaced")
    try check(typed(KeystrokeEdit(deleteCount: 6, text: "привет, как же у тебя дела сегодня", layout: nil, skip: 1), into: "ghbdtn.") == "привет, как же у тебя дела сегодня.", "before a sign, in fragments")
    try check(KeystrokeEdit(deleteCount: 2, text: "да", layout: nil, skip: 1)?.presses == [.left, .backspace, .backspace, .text("да"), .right], "in this order")
    // Review 2027-01-01 №6: the owner's sign goes out as he typed it, not by its key in the layout the edit has switched to: RussianWin has «.» where ABC has «/».
    func afterSwitch(_ boundary: UInt16) -> [String] {
        var barrier = EditBarrier<Int>(), generation: UInt32 = 0, id: UInt32?, told: [String] = []
        let now = ContinuousClock.now
        func key(_ code: UInt16) -> EditBarrier<Int>.Key { .init(event: 0, kind: .keyDown, code: code, modifiers: [], isRepeat: false) }
        func take(_ outputs: [EditBarrier<Int>.Output]) {
            id = nil
            for output in outputs {
                switch output {
                case .decide(let asked): generation = asked
                case .retype(let key, let held): told.append("typed \(key.code)"); id = held
                case .replay(let key, let held): told.append("key \(key.code)"); id = held
                case .release(let key, let held): told.append("as is \(key.code)"); id = held
                default: break
                }
            }
        }
        let edit = KeystrokeEdit(deleteCount: 5, text: "hello", layout: "en")!
        take(barrier.handle(.user(key(boundary)), at: now) { _ in true })
        take(barrier.handle(.user(key(5)), at: now) { _ in false })
        take(barrier.handle(.decision(generation, edit), at: now) { _ in false })
        for _ in 0..<edit.eventCount { take(barrier.handle(.own(generation), at: now) { _ in false }) }
        take(barrier.handle(.layout(generation, true), at: now) { _ in false })
        if let id { take(barrier.handle(.replayed(id), at: now) { _ in false }) }
        return told
    }
    try check(afterSwitch(44) == ["typed 44", "key 5"], "the sign as it was typed, the key after it by the new layout: \(afterSwitch(44))")
    try check(afterSwitch(49) == ["key 49", "key 5"], "a space is a space in both")
    func down(_ code: UInt16, _ modifiers: KeyModifiers = [], repeat isRepeat: Bool = false) -> Action {
        Action(kind: .keyDown, code: code, modifiers: modifiers, isRepeat: isRepeat)
    }
    func up(_ code: UInt16, _ modifiers: KeyModifiers = []) -> Action {
        Action(kind: .keyUp, code: code, modifiers: modifiers, isRepeat: false)
    }
    func press(_ codes: [UInt16]) -> [Action] { codes.flatMap { [down($0), up($0)] } }
    let ghbdtn: [UInt16] = [5, 4, 11, 2, 17, 45], vbh: [UInt16] = [9, 11, 4]
    let unbounded = Duration.seconds(1000)

    // Edit description.
    try check(KeystrokeEdit(deleteCount: 6, text: "привет", layout: "ru")?.eventCount == 14, "6 Backspace + 1 fragment")
    try check(KeystrokeEdit(deleteCount: 0, text: String(repeating: "я", count: 45), layout: nil)?.fragments.map(\.utf16.count)
              == [20, 20, 5], "fragments of at most 20 UTF-16 units")
    try check(KeystrokeEdit(deleteCount: 0, text: String(repeating: "a", count: 18) + "👍🏽", layout: nil)?
              .fragments.map(\.utf16.count) == [18, 4], "whole characters per fragment")
    try check(KeystrokeEdit(deleteCount: 0, text: "", layout: nil) == nil, "empty edit")
    try check(KeystrokeEdit(deleteCount: TypedWord.limit + 1, text: "a", layout: nil) == nil,
              "never erase more than a typed word")
    try check(KeystrokeEdit(deleteCount: 1, text: "a\nb", layout: nil) == nil, "no control characters")

    // Herdr takes a fragment that opens with a space for the space key and drops the rest of it.
    func cut(_ text: String) -> [String]? { KeystrokeEdit(deleteCount: 0, text: text, layout: nil)?.fragments }
    try check(cut(", почему не работает кнопка.") == [", почему не работае", "т кнопка."], "the cut moves off a space")
    try check(cut("привет почему работа  кнопка") == ["привет почему работ", "а  кнопка"] &&
              cut("привет почему работ  кнопка") == ["привет почему рабо", "т  кнопка"], "off two spaces, with the letter before them")
    try check(cut(" общем согласен") == [" ", "общем согласен"] && cut("  аб") == [" ", " ", "аб"], "spaces that open the edit go one by one")
    let gap = String(repeating: " ", count: 21)
    try check(cut("а" + gap + "б") == ["а" + gap.dropLast(2), " ", " ", "б"], "a gap longer than a fragment")
    // The other characters Herdr takes for keys: an accent on a space, a function key, and what its 16 bits make of a rare character.
    let nineteen = String(repeating: "я", count: 19)
    for key in [" \u{301}", "\u{F700}", "\u{1F700}", "\u{20020}", "\u{2000D}"] {
        try check(cut(nineteen + "ю" + key + "б") == [nineteen, "ю" + key + "б"], "the cut moves off \(key.debugDescription)")
        try check(cut(key + "б") == nil && cut(" " + key + "б") == nil, "no edit opens with \(key.debugDescription)")
    }
    // Random text: Herdr reads all of it; a text whose plain cut (20 units, whole characters) opens no fragment with a key is cut as before.
    var letters = Random(state: 20)
    let usual = [" ", " ", " ", "  ", "а", "b", "я", "ё", ",", "—", "е\u{308}", "и\u{301}", "𝒳", "😀", "👍🏽", "🇷🇺", "👨‍👩‍👧"]
    let rare = [" \u{301}", "\u{F700}", "\u{1F700}", "\u{20020}", "\u{2000D}"]
    var asBefore = 0, moved = 0, refused = 0
    for round in 0..<20_000 {
        let pool = round % 4 == 0 ? usual + rare : usual
        let text = (0..<(1 + letters.below(70))).map { _ in pool[letters.below(pool.count)] }.joined()
        var plain = [""]
        for character in text {
            if (plain.last! + String(character)).utf16.count > 20 { plain.append("") }
            plain[plain.count - 1].append(character)
        }
        guard let edit = KeystrokeEdit(deleteCount: 3, text: text, layout: nil, limit: KeystrokeEdit.phraseLimit) else {
            guard rare.contains(where: text.contains) else { throw BarrierFailure(rule: "refused \(text.debugDescription)") }
            refused += 1
            continue
        }
        let parts = edit.fragments
        let whole = plain.allSatisfy { herdrReads($0 + "x") == $0 + "x" }
        guard parts.joined().utf16.elementsEqual(text.utf16), parts.map(herdrReads).joined().utf16.elementsEqual(text.utf16),
              parts.allSatisfy({ (1...20).contains($0.utf16.count) }), edit.eventCount == 6 + 2 * parts.count,
              !whole || parts == plain, text.hasPrefix(" ") || text.contains("  ") || !parts.contains(" ")
        else { throw BarrierFailure(rule: "cut of \(text.debugDescription): \(parts)") }
        if whole { asBefore += 1 } else { moved += 1 }
    }
    try check(asBefore > 1000 && moved > 1000 && refused > 100, "random texts: \(asBefore) as before, \(moved) moved, \(refused) refused")

    // `ghbdtn vbh ` typed before the decision: the held space, `vbh` and the second space
    // come after the edit, in the new layout; the second space waits for its own decision.
    var random = Random(state: 42)
    do {
        var world = World(script: press(ghbdtn + [49] + vbh + [49]), hold: unbounded, step: unbounded, decide: layoutEdit)
        while world.next < world.script.count { try world.user() }
        try check(world.app == Array("ghbdtn") && world.decisions.count == 1, "everything after the boundary is held")
        try world.drain(&random)
        try check(String(world.app) == "привет мир ", "edit, switch and replay in the new layout")
        try check(world.appEvents == world.script, "every key event exactly once, in order")
        try check(world.ends == [.edited, .keep], "second word decided after replay")
        try check(world.barrier.isIdle, "idle after the queue drained")
    }

    // The same into Herdr, with an edit of several fragments: its text is whole, the held keys come after it, the barrier counts every event.
    var whole = 0
    for seed in 0..<200 {
        random.state = UInt64(seed)
        var world = World(script: press(ghbdtn + [49] + vbh), hold: unbounded, step: unbounded, decide: { word in
            word == "ghbdtn" ? KeystrokeEdit(deleteCount: 6, text: " привет почему работа  кнопка", layout: "ru") : nil
        })
        world.herdr = true
        try world.drain(&random)
        guard String(world.app) == " привет почему работа  кнопка мир", world.barrier.isIdle, world.ends.first == .edited
        else { throw BarrierFailure(rule: "Herdr, seed \(seed): \(String(world.app)) \(world.ends)") }
        whole += 1
    }
    try check(whole == 200, "an edit opened with a space reaches Herdr whole")

    // The boundary keyUp of a key pressed before the barrier is passed at once.
    do {
        let script = press(Array(ghbdtn.dropLast())) + [down(45), down(49), up(45), up(49)]
        var world = World(script: script, hold: unbounded, step: unbounded, decide: layoutEdit)
        for _ in 0..<script.count - 1 { try world.user() }
        try check(world.appEvents.last == up(45), "keyUp of a delivered keyDown is not held")
        try world.drain(&random)
        try check(world.appEvents.count == script.count && String(world.app) == "привет ", "rollover across the boundary")
    }

    // A command key held across the boundary forbids the edit; everything is released as typed.
    do {
        let command = Action(kind: .flagsChanged, code: commandCode, modifiers: .command, isRepeat: false)
        let script = press(ghbdtn) + [command, down(49, .command), up(49, .command)]
        var world = World(script: script, hold: unbounded, step: unbounded, decide: layoutEdit)
        try world.drain(&random)
        // ⌘Space has no character, and with a command key down there is no boundary at all.
        try check(world.edits == 0 && sameDelivery(world.appEvents, script), "no boundary with a command key")
        let late = press(ghbdtn) + [down(49), command, up(49, .command),
                                    Action(kind: .flagsChanged, code: commandCode, modifiers: [], isRepeat: false)]
        var held = World(script: late, hold: unbounded, step: unbounded, decide: layoutEdit)
        for _ in 0..<(ghbdtn.count * 2 + 2) { try held.user() }
        try held.answer()
        try check(held.edits == 0 && held.ends == [.modifiers], "command pressed during the wait blocks the edit")
        try held.drain(&random)
        try check(String(held.app) == "ghbdtn " && sameDelivery(held.appEvents, late), "released as typed")
    }

    // Shift pressed and released inside the barrier is replayed, leaving modifiers neutral.
    do {
        let shiftDown = Action(kind: .flagsChanged, code: shiftCode, modifiers: .shift, isRepeat: false)
        let shiftUp = Action(kind: .flagsChanged, code: shiftCode, modifiers: [], isRepeat: false)
        let script = press(ghbdtn) + press([49]) + [shiftDown, down(9, .shift), shiftUp, up(9)] + press([11, 4])
        var world = World(script: script, hold: unbounded, step: unbounded, decide: layoutEdit)
        for _ in 0..<(ghbdtn.count * 2 + 6) { try world.user() }
        try check(world.appModifiers.isEmpty, "Shift not yet delivered")
        try world.drain(&random)
        try check(String(world.app) == "привет Мир" && world.appModifiers.isEmpty && sameDelivery(world.appEvents, script),
                  "capital after the switch, Shift released")
    }

    // Autorepeat held during the barrier is replayed once each, with the flag.
    do {
        let script = press(ghbdtn) + [down(49), down(9), down(9, repeat: true), down(9, repeat: true), up(9), up(49)]
        var world = World(script: script, hold: unbounded, step: unbounded, decide: layoutEdit)
        for _ in 0..<script.count { try world.user() }
        try world.drain(&random)
        try check(String(world.app) == "привет ммм" && sameDelivery(world.appEvents, script), "no extra repeats")
    }

    // Deadline before the decision: no edit, held keys as typed, late decision ignored.
    do {
        let script = press(ghbdtn + [49] + vbh)
        var world = World(script: script, hold: .milliseconds(100), step: .milliseconds(100), decide: layoutEdit)
        for _ in 0..<script.count { try world.user() }
        world.now = world.now.advanced(by: .milliseconds(150))
        try world.run(.tick)
        try world.drain(&random, answers: false)
        try check(String(world.app) == "ghbdtn vbh" && world.edits == 0 && world.ends == [.deadline], "deadline")
        try world.answer()
        try check(world.edits == 0 && world.barrier.isIdle && !world.russianLayout, "late decision is stale")
    }

    // A click before the decision cancels the edit; held keys are released as typed.
    do {
        let script = press(ghbdtn + [49] + vbh)
        var world = World(script: script, hold: unbounded, step: unbounded, decide: layoutEdit)
        for _ in 0..<script.count { try world.user() }
        world.word.reset(.click)
        try world.run(.interrupt(.click))
        try world.drain(&random)
        try check(String(world.app) == "ghbdtn vbh" && world.edits == 0 && world.ends == [.interrupted], "click")
    }

    // The edit was written but the layout did not switch: the rest is released as typed.
    do {
        let script = press(ghbdtn + [49] + vbh)
        var world = World(script: script, hold: unbounded, step: unbounded, decide: layoutEdit, switchSucceeds: { false })
        for _ in 0..<script.count { try world.user() }
        try world.drain(&random)
        try check(String(world.app) == "привет vbh" && world.ends == [.layoutFailed], "layout failed")
    }

    // Own events that never come back: the step limit releases the held keys.
    do {
        let script = press(ghbdtn + [49] + vbh)
        var world = World(script: script, hold: .milliseconds(100), step: .milliseconds(100), decide: layoutEdit)
        for _ in 0..<script.count { try world.user() }
        try world.answer()
        world.posted.removeAll()
        world.now = world.now.advanced(by: .milliseconds(150))
        try world.run(.tick)
        try world.drain(&random)
        try check(world.ends == [.stalled] && sameDelivery(world.appEvents, script), "stalled edit releases keys")
    }

    // A replayed key lost while the tap was disabled: after the step limit the next one is posted.
    do {
        let script = press(ghbdtn + [49] + vbh)
        var world = World(script: script, hold: .milliseconds(100), step: .milliseconds(100), decide: { _ in nil })
        for _ in 0..<script.count { try world.user() }
        try world.answer()
        guard case .replay(_, let index, let character) = world.posted.removeFirst() else {
            throw BarrierFailure(rule: "first held key posted")
        }
        world.deliver(world.script[index], character: character)
        world.now = world.now.advanced(by: .milliseconds(150))
        try world.run(.tick)
        try world.drain(&random)
        try check(String(world.app) == "ghbdtn vbh" && sameDelivery(world.appEvents, script) && world.barrier.isIdle,
                  "a lost echo neither blocks nor duplicates")
    }

    // Stale echoes and decisions are ignored and never counted twice.
    do {
        let script = press(ghbdtn + [49] + vbh)
        var world = World(script: script, hold: unbounded, step: unbounded, decide: layoutEdit)
        for _ in 0..<script.count { try world.user() }
        try world.run(.replayed(9999))
        try world.run(.own(9999))
        try world.run(.decision(9999, KeystrokeEdit(deleteCount: 1, text: "x", layout: nil)))
        try world.run(.layout(9999, true))
        try check(world.edits == 0 && world.posted.isEmpty, "stale inputs change nothing")
        try world.drain(&random)
        try check(String(world.app) == "привет мир" && sameDelivery(world.appEvents, script), "then the real decision applies")
    }

    // Only releases held: keyUps replay without resetting the word.
    do {
        let script = [down(5), down(4), down(49), up(5), up(4), up(49)] + press([11])
        var world = World(script: script, hold: unbounded, step: unbounded, decide: { _ in nil })
        try world.drain(&random)
        try check(String(world.app) == "gh b" && sameDelivery(world.appEvents, script) && world.word.text == "b",
                  "releases do not reset the next word")
    }

    // Undo: our own edit without a boundary. It starts only while idle and with no command key down;
    // keys typed meanwhile are held and replayed in the restored layout.
    do {
        var world = World(script: press(ghbdtn + [49]), hold: unbounded, step: unbounded, decide: layoutEdit)
        try world.drain(&random)
        try check(String(world.app) == "привет " && world.russianLayout, "corrected before the undo")
        world.script += press(vbh)
        for _ in 0..<4 { try world.user() }
        try check(String(world.app) == "привет ми", "next keys reach the app in the new layout")
        let undo = KeystrokeEdit(deleteCount: 9, text: "ghbdtn vb", layout: "en")!
        try world.run(.command(undo))
        try check(world.edits == 2, "undo posted while idle")
        try world.drain(&random)
        try check(String(world.app) == "ghbdtn vbh" && !world.russianLayout && sameDelivery(world.appEvents, world.script),
                  "original word, original layout, the held key replayed in it")
        try check(world.ends == [.edited, .edited], "both edits written")

        var busy = World(script: press(ghbdtn + [49]), hold: unbounded, step: unbounded, decide: layoutEdit)
        for _ in 0..<(ghbdtn.count * 2 + 1) { try busy.user() }
        try busy.run(.command(undo))
        try check(busy.edits == 0, "no undo while a decision is pending")
        let command = Action(kind: .flagsChanged, code: commandCode, modifiers: [.command, .option], isRepeat: false)
        var held = World(script: press(ghbdtn + [49]), hold: unbounded, step: unbounded, decide: layoutEdit)
        try held.drain(&random)
        held.script.append(command)
        try held.user()
        try held.run(.command(undo))
        try check(held.edits == 1, "no undo while ⌥⌘ are down")
        held.script.append(Action(kind: .flagsChanged, code: commandCode, modifiers: [], isRepeat: false))
        try held.user()
        try held.run(.command(KeystrokeEdit(deleteCount: 7, text: "ghbdtn ", layout: "en")!))
        try held.drain(&random)
        try check(String(held.app) == "ghbdtn " && !held.russianLayout, "undo once the modifiers are released")

        // Decision 74: the layout alone. Nothing is erased or typed; a key typed meanwhile waits and is read in the new layout.
        var alone = World(script: press(ghbdtn), hold: unbounded, step: unbounded, decide: layoutEdit)
        try alone.drain(&random)
        try check(String(alone.app) == "ghbdtn" && !alone.russianLayout, "typed before the layout command")
        alone.script += press([5])
        try alone.run(.command(KeystrokeEdit(deleteCount: 0, text: "", layout: "ru")!))
        try alone.drain(&random)
        try check(String(alone.app) == "ghbdtnп" && alone.russianLayout && alone.edits == 0 && alone.ends == [.edited],
                  "the layout alone, the next key in it")
        let layoutAlone = KeystrokeEdit(deleteCount: 0, text: "", layout: "ru")!
        var stuck = World(script: press(ghbdtn + [5]), hold: unbounded, step: unbounded, decide: layoutEdit, switchSucceeds: { false })
        for _ in 0..<(ghbdtn.count * 2) { try stuck.user() }
        try stuck.run(.command(layoutAlone))
        try stuck.drain(&random)
        try check(String(stuck.app) == "ghbdtng" && stuck.ends == [.layoutFailed], "the layout did not switch: the next key as typed")
        var pending = World(script: press(ghbdtn + [49]), hold: unbounded, step: unbounded, decide: layoutEdit)
        for _ in 0..<(ghbdtn.count * 2 + 1) { try pending.user() }
        try pending.run(.command(layoutAlone))
        try check(pending.switches.isEmpty && !pending.barrier.isIdle, "not while a decision is pending")
    }

    // Randomized: strict oracle without deadlines.
    var runs = 0
    for seed in 1...3000 {
        var random = Random(state: UInt64(seed) &* 0x9E37_79B9_7F4A_7C15)
        let rests = ["vbh ", "Vbh vbh ", "vbh\u{8}h ", "ntcn vbh", " vbh", "cdtn ", "Ntcn  vbh "]
        let first = random.chance(30) ? "Ghbdtn" : "ghbdtn"
        let rest = rests[random.below(rests.count)]
        let script = typing(first, " " + rest, &random)
        let editing = random.chance(80)
        let switching = random.chance(85)
        let decide: (String) -> KeystrokeEdit? = { editing ? layoutEdit($0) : nil }
        var world = World(script: script, hold: unbounded, step: unbounded, decide: decide,
                          switchSucceeds: { switching })
        try world.drain(&random)
        let boundary = first.count
        let replacement: (String, String)? = editing ? (first, first == "ghbdtn" ? "привет" : "Привет") : nil
        let expected = intended(script, switchAfter: editing && switching ? boundary : nil, replace: replacement)
        guard sameDelivery(world.appEvents, script) else { throw BarrierFailure(rule: "strict seed \(seed): key events") }
        guard String(world.app) == expected else {
            throw BarrierFailure(rule: "strict seed \(seed): \(String(world.app)) != \(expected)")
        }
        guard world.barrier.isIdle, world.edits == (editing ? 1 : 0) else {
            throw BarrierFailure(rule: "strict seed \(seed): state")
        }
        runs += 1
    }
    try check(runs == 3000, "strict random interleavings")

    // Randomized: deadlines, late and stale answers, failed switches, clicks.
    runs = 0
    for seed in 1...3000 {
        var random = Random(state: UInt64(seed) &* 0xD1B5_4A32_D192_ED03)
        let script = typing("ghbdtn", " vbh vbh", &random, backspaces: false)
        let switching = random.chance(70)
        var world = World(script: script, hold: .milliseconds(20 + random.below(150)),
                          step: .milliseconds(20 + random.below(100)), decide: layoutEdit,
                          switchSucceeds: { switching })
        try world.drain(&random) { world, random in
            switch random.below(6) {
            case 0:
                world.word.reset(.click)
                try world.run(.interrupt(.click))
            // Stale inputs: identifiers the barrier never issued in this run.
            case 1: try world.run(.replayed(UInt32(100_000 + random.below(5))))
            case 2: try world.run(.own(UInt32(1000 + random.below(3))))
            case 3: try world.run(.decision(UInt32(1000 + random.below(3)), KeystrokeEdit(deleteCount: 2, text: "xx", layout: nil)))
            default:
                if world.posted.isEmpty { world.now = world.now.advanced(by: .milliseconds(random.below(120))) }
                try world.run(.tick)
            }
        }
        guard sameDelivery(world.appEvents, script) else {
            func show(_ list: [Action]) -> String {
                list.map { "\($0.kind == .keyDown ? "d" : $0.kind == .keyUp ? "u" : "f")\($0.code)\($0.isRepeat ? "r" : "")" }
                    .joined(separator: " ")
            }
            throw BarrierFailure(rule: "chaos seed \(seed): key events\n\(show(script))\n\(show(world.appEvents)) \(world.ends)")
        }
        guard world.barrier.isIdle, world.edits <= 1 else { throw BarrierFailure(rule: "chaos seed \(seed): state") }
        // Without an edit the text is exactly as typed. With it, the first word is replaced and every
        // later key gives its character in one of the two layouts.
        let typed = intended(script, switchAfter: nil, replace: nil)
        let text = String(world.app)
        if world.edits == 0 {
            guard text == typed else { throw BarrierFailure(rule: "chaos seed \(seed): \(text) != \(typed)") }
        } else {
            let rest = script.filter { $0.kind == .keyDown }.dropFirst(6)
            guard text.hasPrefix("привет"), text.count == 6 + rest.count,
                  zip(text.dropFirst(6), rest).allSatisfy({ character, action in
                      [english[action.code], russian[action.code]].contains(character)
                  }) else { throw BarrierFailure(rule: "chaos seed \(seed): \(text)") }
        }
        runs += 1
    }
    try check(runs == 3000, "random deadlines, stale answers and interrupts")
    return count
}
