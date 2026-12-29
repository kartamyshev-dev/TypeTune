import Foundation

// Exercise launch and refresh decisions on snapshots. No other app is launched or stopped.
func checkSwitcherConflicts() {
    typealias App = SwitcherConflict.Application
    let host = App(pid: 10, bundle: "dev.typetune.workbench", name: "TypeTune")
    let copy = App(pid: 11, bundle: "dev.typetune.workbench", name: "Переименованная копия")
    func evaluate(_ apps: [App]) -> SwitcherConflict {
        SwitcherConflict.evaluate(apps, excluding: host.pid)
    }

    let editor = App(pid: 20, bundle: "com.apple.TextEdit", name: "TextEdit")
    let old = App(pid: 21, bundle: "dev.layoutpilot.mac", name: "Старая версия")
    let lang = App(pid: 22, bundle: "com.devdanpro.LangSwitcher", name: nil)
    var stopped = copy
    stopped.terminated = true
    precondition(evaluate([host, editor, stopped]) == .none)
    precondition(evaluate([]).blockingName == nil)
    precondition(evaluate([host, copy]) == .duplicate)
    precondition(evaluate([host, copy]).blockingName == "TypeTune")
    precondition(evaluate([host, old]) == .other("Старая версия"))
    precondition(evaluate([host, lang]) == .other("другой переключатель"))
    precondition(evaluate([host, lang, copy]) == .duplicate)
    precondition(evaluate([copy, old, host]) == .duplicate)
    for name in ["Lang Switcher", "LangSwitcher", "Caramba Switcher", "Caramba Switcher Pro", "TypeTune", "LayoutPilot"] {
        let app = App(pid: 23, bundle: nil, name: name)
        precondition(evaluate([host, app]) == .other(name))
        precondition(evaluate([host, app]).blockingName == name)
    }
    print("Проверены отказ второй копии и блокировка системного режима на снимках процессов")
}
