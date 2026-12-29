import Decisions

private struct AppExclusionsFailure: Error { let failed: [String] }

/// T4.1 «Не исправлять в ‹приложении›»: the list of excluded bundle ids. All assertions run; failures are listed.
func checkAppExclusions() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }

    var list = AppExclusions(stored: nil)
    check(list.stored.isEmpty && !list.contains("com.apple.TextEdit"), "nothing excluded at first")
    check(list.exclude("com.apple.TextEdit"), "exclude TextEdit")
    check(list.contains("com.apple.TextEdit") && list.contains("COM.APPLE.TEXTEDIT") &&
          list.contains("com.apple.textedit"), "case does not matter")
    check(!list.exclude("com.apple.textedit") && list.stored == ["com.apple.TextEdit"],
          "excluded once, kept as first written")
    check(!list.contains("com.apple.Terminal") && !list.contains(nil), "other apps are still corrected")
    check(!list.exclude(nil) && !list.exclude("") && !list.exclude("  ") && list.stored.count == 1, "no empty ids")
    list.exclude("ru.keepcoder.Telegram")
    list.exclude("com.googlecode.iterm2")
    check(list.stored == ["com.apple.TextEdit", "com.googlecode.iterm2", "ru.keepcoder.Telegram"],
          "stored sorted, without regard to case")
    check(list.restore("COM.APPLE.TEXTEDIT") && !list.contains("com.apple.TextEdit"), "restore in any case")
    check(!list.restore("com.apple.TextEdit") && !list.restore(nil), "nothing to restore")
    check(list.contains("ru.keepcoder.telegram"), "the others stay excluded")

    // `defaults`: an array of strings under a versioned key.
    check(AppExclusions(stored: list.stored) == list, "round trip through defaults")
    let messy = AppExclusions(stored: ["com.apple.Terminal", "COM.APPLE.TERMINAL", "", " ", "ru.keepcoder.Telegram"])
    check(messy.stored == ["com.apple.Terminal", "ru.keepcoder.Telegram"],
          "stored duplicates in another case and empty ids are dropped")
    check(AppExclusions.key == "excludedApps.v1", "the defaults key ends in .v1")

    check(AppExclusions.menuTitle(app: "Telegram") == "Не исправлять в «Telegram»", "the menu item")

    // Where edits are allowed: not in an excluded app; a manual command (double Shift) anywhere.
    var gate = AppExclusions(stored: nil)
    check(gate.permitsEdits(in: "com.apple.TextEdit") && gate.permitsEdits(in: nil), "nothing excluded: edits allowed")
    gate.exclude("com.apple.TextEdit")
    check(!gate.permitsEdits(in: "com.apple.TextEdit") && !gate.permitsEdits(in: "com.apple.textedit"),
          "no holds, edits, commas or Enter decisions in an excluded app")
    check(gate.permitsEdits(in: "com.apple.TextEdit", manual: true), "double Shift still works in an excluded app")
    check(gate.permitsEdits(in: "com.apple.Terminal") && gate.permitsEdits(in: nil), "other apps are untouched")
    gate.restore("com.apple.TextEdit")
    check(gate.permitsEdits(in: "com.apple.TextEdit"), "after «Вернуть» edits are allowed again")

    // The app the menu item names: the last one other than TypeTune.
    var last = LastExternalApp()
    check(last.app == nil, "no app before any activation")
    last.activated(bundle: "com.apple.TextEdit", name: "TextEdit", pid: 100, own: 7)
    check(last.app == LastExternalApp.App(bundle: "com.apple.TextEdit", name: "TextEdit"), "the app in front")
    last.activated(bundle: "dev.typetune.workbench", name: "TypeTune", pid: 7, own: 7)
    check(last.app?.bundle == "com.apple.TextEdit", "TypeTune itself (its menu, its window) does not replace it")
    last.activated(bundle: nil, name: "Helper", pid: 101, own: 7)
    last.activated(bundle: "  ", name: "Blank", pid: 102, own: 7)
    check(last.app?.bundle == "com.apple.TextEdit", "an app without a bundle id cannot be excluded")
    last.activated(bundle: "com.apple.Terminal", name: nil, pid: 103, own: 7)
    check(last.app == LastExternalApp.App(bundle: "com.apple.Terminal", name: "com.apple.Terminal"),
          "without a name the bundle id names it")

    if !failed.isEmpty { throw AppExclusionsFailure(failed: failed) }
    return count
}
