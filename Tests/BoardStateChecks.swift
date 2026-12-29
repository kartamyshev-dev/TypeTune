import Decisions
import Foundation

private struct BoardStateFailure: Error { let failed: [String] }

/// The big key of the window: what it says and what stands in the way, from the switches, the pause and the readiness card.
func checkBoardState() throws -> Int {
    var checks = 0
    var failed: [String] = []
    func check(_ passed: Bool, _ name: String) {
        checks += 1
        if !passed { failed.append(name) }
    }
    let rights = Readiness.Permissions(accessibility: true, inputMonitoring: true, postEvents: true)
    let ready = Readiness(permissions: rights, tap: .running(.hears), model: .ready)
    func state(on: Bool = true, pause: String? = nil, model: Bool = true, switcher: String? = nil, readiness: Readiness? = nil,
               app: String? = "Herdr", excluded: Bool = false, secure: Bool = false) -> BoardState {
        BoardState(switchedOn: on, pause: pause, hasModel: model, switcher: switcher, readiness: readiness ?? ready, app: app, excluded: excluded,
                   secureInput: secure)
    }

    check(state().power == .on && state().label == "Включён" && state().status == "Работает в Herdr", "on: names the app")
    check(state(app: nil).status == "Работает во всех приложениях", "on without an app yet")
    check(state(excluded: true).power == .on && state(excluded: true).status == "В Herdr не исправляет", "an excluded app is no failure")
    // Secure Input: macOS gives no app the keys, so nothing is corrected anywhere, whatever app is in front.
    let hidden = "Не исправляет: поле пароля или защищённый ввод"
    check(state(secure: true).status == hidden && state(app: nil, secure: true).status == hidden && state(excluded: true, secure: true).status == hidden,
          "Secure Input: not «Работает в …»")
    check(state(secure: true).power == .on && state(secure: true).problem == nil, "nothing for the owner to fix: it goes with the password field")
    check(state(on: false, secure: true) == state(on: false) && state(pause: "Пауза до 17:45", secure: true) == state(pause: "Пауза до 17:45"),
          "off and paused say so first")
    check(state(on: false).power == .off && state(on: false).label == "Выключен" && state(on: false).problem == nil, "off")

    let paused = state(pause: "Пауза до 17:45")
    check(paused.power == .paused && paused.label == "Пауза до 17:45" && paused.problem == nil, "the pause says when it ends")
    check(state(on: false, pause: "Пауза до 17:45").power == .off, "switched off wins over a pause")

    let blind = Readiness(permissions: .init(accessibility: false, inputMonitoring: true, postEvents: true), tap: .off, model: .selected)
    let noAccess = state(readiness: blind)
    check(noAccess.power == .blocked && noAccess.label == "Нужен доступ" && noAccess.problem?.check == .accessibility, "a missing right stops it")
    check(state(on: false, readiness: blind).problem == nil, "a missing right is not asked for while it is off")
    check(state(pause: "Пауза до завтра", readiness: blind).power == .paused, "nor during a pause")

    let deaf = Readiness(permissions: rights, tap: .running(.deaf), model: .ready)
    check(state(readiness: deaf).label == "Не слышит клавиш" && state(readiness: deaf).power == .blocked, "a deaf tap")
    let broken = Readiness(permissions: rights, tap: .running(.hears), model: .failed)
    check(state(readiness: broken).label == "Модель не загрузилась", "a model that failed")
    let loading = Readiness(permissions: rights, tap: .running(.hears), model: .loading)
    check(state(readiness: loading).power == .on && state(readiness: loading).status == "Модель загружается", "loading is no problem")

    // Without a model it cannot be switched on: said even when it is off.
    let missing = Readiness(permissions: rights, tap: .off, model: .missing)
    check(state(on: false, model: false, readiness: missing).label == "Нужна модель", "no model, off")
    check(state(on: false, model: false, readiness: missing).problem?.check == .model, "no model is shown as the problem")
    let foreign = state(on: false, switcher: "Punto Switcher")
    check(foreign.power == .blocked && foreign.status == "Работает Punto Switcher, TypeTune ждёт", "another switcher is named")

    guard failed.isEmpty else { throw BoardStateFailure(failed: failed) }
    return checks
}
