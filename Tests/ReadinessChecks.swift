import Decisions

private struct ReadinessFailure: Error { let failed: [String] }

/// T2.2 «Готовность»: the deaf-tap detector on stand-in counters, stale TCC records, the card and the menu line.
/// All assertions run; failures are listed.
func checkReadiness() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }

    // The detector: the system keyDown counter, the tap's, its restarts, Secure Input at each sample.
    typealias Sample = TapHearing.Sample
    func sample(_ system: UInt32, _ tap: Int?, secure: Bool = false, restarts: Int = 0) -> Sample {
        Sample(system: system, tapKeys: tap, tapRestarts: restarts, secureInput: secure)
    }
    func states(_ samples: [Sample]) -> [TapHearing.State] {
        var hearing = TapHearing()
        return samples.map { hearing.observe($0) }
    }
    /// The tap counts nothing while the system counts these totals.
    func unheard(_ system: [UInt32], tap: Int = 0) -> [TapHearing.State] { states(system.map { sample($0, tap) }) }

    check(states([sample(100, 0), sample(110, 10), sample(125, 25)]) == [.unknown, .hears, .hears],
          "a tap that counts keys hears")
    check(unheard([100, 112, 124, 136]) == [.unknown, .unknown, .unknown, .deaf],
          "36 keys over 3 windows, none counted: deaf")
    check(unheard([100, 110, 120, 129]).last == .unknown, "29 unheard keys are not enough")
    check(unheard([100, 200]).last == .unknown, "one window of 100 keys is not enough")
    check(unheard([100, 200, 201, 202]).last == .deaf, "the same keys over 3 windows are")
    check(states([sample(100, 0), sample(105, 0), sample(112, 7), sample(118, 13)]) ==
          [.unknown, .unknown, .hears, .hears], "counters read a key or two apart")
    check(unheard([100, 112, 112, 112, 124, 136]) == [.unknown, .unknown, .unknown, .unknown, .unknown, .deaf],
          "windows without keys neither count nor reset")

    // Secure Input (ours or another app's): taps get no keys while the system counts them.
    check(!states((0..<10).map { sample(100 + 12 * UInt32($0), 0, secure: true) }).contains(.deaf),
          "another app's Secure Input all along")
    let secureEnd = [sample(100, 0), sample(112, 0), sample(124, 0, secure: true), sample(136, 0), sample(148, 0),
                     sample(160, 0)]
    check(!states(secureEnd).contains(.deaf), "Secure Input at either end of a window drops the evidence")
    check(states(secureEnd + [sample(172, 0)]).last == .deaf, "three clean windows after it count again")
    let restarted = [sample(100, 0), sample(112, 0), sample(124, 0, restarts: 1), sample(136, 0, restarts: 1),
                     sample(148, 0, restarts: 1)]
    check(!states(restarted).contains(.deaf), "a tap re-enabled in a window drops the evidence")
    check(states(restarted + [sample(160, 0, restarts: 1)]).last == .deaf, "and counts again after")

    // Counter jumps.
    check(unheard([UInt32.max - 5, 6, 18, 30]) == [.unknown, .unknown, .unknown, .deaf],
          "the system counter wraps past UInt32.max")
    check(!unheard([1000, 10, 22, 34]).contains(.deaf), "a system counter that went back is no evidence")
    check(unheard([1000, 10, 22, 34, 46]).last == .deaf, "the windows after it are")
    let deafened = [100, 112, 124, 136].map { sample($0, 50) }
    check(states(deafened).last == .deaf, "deaf with a tap that counted before")
    check(states(deafened + [sample(148, 0)]).last == .unknown, "a new tap (its counter went back) starts over")
    check(states(deafened + [sample(148, nil)]).last == .unknown, "no tap, no verdict")
    check(states(deafened + [sample(148, 51)]).last == .hears, "a key counted: it hears again")
    check(states(deafened + [sample(148, 50, secure: true)]).last == .deaf, "Secure Input does not undo a verdict")

    // The card.
    typealias Permissions = Readiness.Permissions
    let all = Permissions(accessibility: true, inputMonitoring: true, postEvents: true)
    func readiness(_ permissions: Permissions = all, tap: Readiness.Tap = .running(.hears),
                   model: Readiness.Model = .ready) -> Readiness {
        Readiness(permissions: permissions, tap: tap, model: model)
    }
    let good = readiness()
    check(good.ready && good.menuLine == "Готово" && good.items.allSatisfy { $0.state == .ok } &&
          good.staleRecords.isEmpty, "everything works")
    check(good.items.map(\.check) == [.accessibility, .inputMonitoring, .postEvents, .keyTap, .model] &&
          good.items.map(\.title) == ["Универсальный доступ", "Мониторинг ввода", "Отправка нажатий",
                                      "Перехватчик клавиш", "Модель"], "the card's lines")
    check(good.item(.keyTap).status == "получает нажатия", "a tap that hears says so")
    check(readiness(tap: .running(.unknown)).item(.keyTap).state == .ok, "a new tap is not doubted before keys")
    let paused = readiness(tap: .off)
    check(paused.ready && paused.item(.keyTap).state == .off && paused.menuLine == "Готово",
          "a tap off on purpose (pause, settings) is not a problem")

    let noAccess = readiness(Permissions(accessibility: false, inputMonitoring: true, postEvents: true), tap: .off)
    let access = noAccess.item(.accessibility)
    check(access.state == .problem && access.status == "нет доступа" && access.action == .open(.accessibility),
          "no Accessibility")
    check(access.hint == "Включите TypeTune в «Универсальном доступе». Если уже включён — удалите его кнопкой «−» " +
          "и добавьте заново.", "what to turn on, and what to do if it looks on")
    check(!noAccess.ready && noAccess.menuLine == "Универсальный доступ: нет доступа", "the menu names it")

    let noInput = readiness(Permissions(accessibility: true, inputMonitoring: false, postEvents: true), tap: .failed)
    let input = noInput.item(.inputMonitoring)
    check(input.state == .problem && input.status == "нет доступа" && input.action == .open(.inputMonitoring),
          "no Input Monitoring")
    check(input.hint == "Включите TypeTune в «Мониторинге ввода» и перезапустите. Если уже включён — удалите " +
          "его кнопкой «−» и добавьте заново.", "Input Monitoring needs a restart")
    check(noInput.item(.keyTap).state == .problem && noInput.item(.keyTap).status == "не создаётся" &&
          noInput.item(.keyTap).hint == "Выдайте права выше и перезапустите TypeTune.", "no tap without the rights")
    check(noInput.staleRecords.isEmpty, "a missing permission alone is not a stale record")
    check(noInput.menuLine == "Мониторинг ввода: нет доступа", "the first problem in the menu")

    let noPost = readiness(Permissions(accessibility: true, inputMonitoring: true, postEvents: false), tap: .off)
    check(noPost.item(.postEvents).state == .problem && noPost.item(.postEvents).action == .open(.accessibility) &&
          noPost.item(.postEvents).hint == "Включите TypeTune в «Универсальном доступе» и перезапустите.",
          "no right to post keys")
    let noPostTap = readiness(Permissions(accessibility: true, inputMonitoring: true, postEvents: false), tap: .failed)
    check(noPostTap.staleRecords.isEmpty &&
          noPostTap.item(.keyTap).hint == "Выдайте права выше и перезапустите TypeTune." &&
          noPostTap.menuLine == "Отправка нажатий: нет доступа",
          "no tap without the right to post keys: not a stale Input Monitoring record")

    // Stale TCC records: the switch looks on, yet it does not work for this build.
    let failedTap = readiness(tap: .failed)
    check(failedTap.staleRecords == [.inputMonitoring], "both granted, yet no tap: Input Monitoring is stale")
    check(failedTap.item(.keyTap).hint == "Перезапустите TypeTune. Не поможет — удалите его из «Мониторинга " +
          "ввода» кнопкой «−» и добавьте заново." && failedTap.item(.keyTap).action == .restart,
          "restart first, then re-add")
    let deaf = readiness(tap: .running(.deaf))
    check(deaf.staleRecords == [.inputMonitoring] && deaf.item(.keyTap).state == .problem &&
          deaf.item(.keyTap).status == "не получает нажатий" && deaf.item(.keyTap).action == .open(.inputMonitoring),
          "a deaf tap: Input Monitoring is stale")
    check(deaf.item(.keyTap).hint == "Удалите TypeTune из «Мониторинга ввода» кнопкой «−», добавьте заново и " +
          "перезапустите.", "re-add and restart")
    check(deaf.menuLine == "Перехватчик клавиш: не получает нажатий", "the menu names a deaf tap")
    let staleAccess = readiness(Permissions(accessibility: false, inputMonitoring: true, postEvents: true))
    check(staleAccess.staleRecords == [.accessibility] &&
          staleAccess.item(.accessibility).status == "запись устарела" &&
          staleAccess.item(.accessibility).hint == "Удалите TypeTune из «Универсального доступа» кнопкой «−» и " +
          "добавьте заново.", "a tap runs, yet no Accessibility: its record is stale")

    let loading = readiness(model: .loading)
    check(!loading.ready && loading.item(.model).state == .waiting && loading.menuLine == "Модель: загружается",
          "a model loading")
    let noModel = readiness(model: .missing)
    check(noModel.item(.model).state == .problem && noModel.item(.model).hint == "Выберите модель в панели TypeTune.",
          "no model")

    // Wiring (SystemMode): the app's state as the card's inputs.
    typealias Tap = Readiness.Tap
    check(Tap(wanted: false, running: false, hearing: .unknown) == .off, "not wanted (pause, switches): off")
    check(Tap(wanted: true, running: false, hearing: .unknown) == .failed, "wanted but not running: failed")
    check(Tap(wanted: true, running: true, hearing: .hears) == .running(.hears) &&
          Tap(wanted: true, running: true, hearing: .deaf) == .running(.deaf), "running: with the detector's verdict")
    check(Tap(wanted: false, running: true, hearing: .unknown) == .running(.unknown),
          "a tap still running while it is being stopped is running")
    typealias Model = Readiness.Model
    check(Model(selected: false, warming: false, warmed: false, failed: false) == .missing, "no model file chosen")
    check(Model(selected: true, warming: true, warmed: false, failed: false) == .loading, "a warm-up in flight")
    check(Model(selected: true, warming: false, warmed: true, failed: false) == .ready, "warmed up")
    check(Model(selected: true, warming: false, warmed: false, failed: true) == .failed, "the warm-up threw")
    check(Model(selected: true, warming: false, warmed: false, failed: false) == .selected,
          "chosen, not loaded yet (the tap is off, nothing warms it)")
    check(Model(selected: true, warming: true, warmed: false, failed: true) == .loading, "a new warm-up after a failure")
    let selected = readiness(tap: .off, model: .selected)
    check(selected.ready && selected.item(.model).state == .ok && selected.item(.model).status == "выбрана",
          "a chosen model is no problem")
    let broken = readiness(model: .failed)
    check(!broken.ready && broken.item(.model).state == .problem && broken.item(.model).status == "не загружается" &&
          broken.item(.model).hint == "Выберите другую модель в панели TypeTune." &&
          broken.menuLine == "Модель: не загружается", "a model that does not load")

    // The detector at the cadence SystemMode feeds it: one sample a second.
    let typing = (0...5).map { sample(UInt32(1000 + 6 * $0), 0) }
    check(states(typing) == [.unknown, .unknown, .unknown, .unknown, .unknown, .deaf],
          "6 keys a second, none heard: deaf after 5 s (30 keys)")
    let heard = (0...2).map { sample(UInt32(1000 + 6 * $0), 40 + 6 * $0) }
    check(states(heard) == [.unknown, .hears, .hears], "6 keys a second, all heard: hears after 1 s")

    // Every problem says what to do, briefly, and never with a TCC reset.
    let problems = [noAccess, noInput, noPost, noPostTap, failedTap, deaf, staleAccess, noModel, broken].flatMap(\.items)
        .filter { $0.state == .problem }
    check(problems.count >= 9 && problems.allSatisfy { $0.hint != nil }, "every problem has a hint")
    check(problems.allSatisfy { ($0.hint?.count ?? 0) <= 120 }, "hints are short: two sentences at most")
    check(!problems.contains { $0.hint?.contains("tccutil") == true }, "never a TCC reset")

    if !failed.isEmpty { throw ReadinessFailure(failed: failed) }
    return count
}
