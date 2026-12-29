import CoreGraphics
import Foundation

// T8.4: recognising a suggestion the app itself shows, on invented AX snapshots. No live app is read.
func checkAppSuggestionHints() {
    var count = 0
    func expect(_ condition: Bool, _ why: @autoclosure () -> String) {
        guard condition else { print("T8.4: \(why())"); exit(1) }
        count += 1
    }
    let caret = CGRect(x: 300, y: 500, width: 2, height: 18)
    func observation(bundle: String = "com.apple.TextEdit", url: String? = nil, selection: NSRange = NSRange(location: 10, length: 0),
                     marked: NSRange? = nil, count: Int = 30, after: String? = nil, nodes: [SuggestionNode] = []) -> HostObservation {
        HostObservation(bundle: bundle, urlHost: url, selection: selection, markedRange: marked, textCount: count,
                        textAfterCaret: after, caret: caret, field: CGRect(x: 100, y: 400, width: 500, height: 200), nodes: nodes)
    }
    func popup(role: String = "AXPopover", description: String? = nil, title: String? = nil, roleDescription: String? = nil,
               expanded: Bool? = nil, frame: CGRect? = CGRect(x: 280, y: 440, width: 200, height: 60),
               children: [SuggestionNode] = []) -> SuggestionNode {
        SuggestionNode(role: role, subrole: nil, roleDescription: roleDescription, title: title, description: description,
                       help: nil, expanded: expanded, frame: frame, children: children)
    }

    // Nothing to see.
    expect(AppSuggestionDetector.detect(observation()) == nil, "plain field")
    expect(AppSuggestionDetector.detect(observation(after: "и так далее")) == nil, "ordinary text to the right")

    // macOS inline prediction: a marked range that starts at the caret or later and is not empty.
    expect(AppSuggestionDetector.detect(observation(marked: NSRange(location: 10, length: 5))) == .macOSInline, "marked range at the caret")
    expect(AppSuggestionDetector.detect(observation(marked: NSRange(location: 12, length: 3))) == .macOSInline, "marked range after the caret")
    expect(AppSuggestionDetector.detect(observation(marked: NSRange(location: 10, length: 0))) == nil, "empty marked range")
    expect(AppSuggestionDetector.detect(observation(marked: NSRange(location: 5, length: 5))) == nil, "IME composition left of the caret is not a prediction")
    expect(AppSuggestionDetector.detect(observation(marked: NSRange(location: 8, length: 5))) == nil, "a range that crosses the caret is not a prediction")
    expect(AppSuggestionDetector.detect(observation(selection: NSRange(location: 10, length: 4), marked: NSRange(location: 14, length: 3))) == nil,
           "a selection is not a caret")
    expect(AppSuggestionDetector.detect(observation(marked: NSRange(location: 25, length: 9))) == nil, "range beyond the text is invalid")
    expect(AppSuggestionDetector.detect(observation(marked: NSRange(location: NSNotFound, length: 0))) == nil, "NSNotFound")

    // Gmail Smart Compose: suggestion line, then a line "tab", short, on the Gmail host only.
    let gmail = "mail.google.com"
    expect(AppSuggestionDetector.detect(observation(bundle: "com.google.Chrome", url: gmail, after: "всего доброго!\ntab")) == .smartCompose, "Smart Compose shape")
    expect(AppSuggestionDetector.detect(observation(bundle: "com.apple.Safari", url: gmail, after: "best regards\n Tab \n")) == .smartCompose, "case and blanks around tab")
    expect(AppSuggestionDetector.detect(observation(bundle: "com.google.Chrome", url: gmail, after: String(repeating: "я", count: 150) + "\ntab")) == .smartCompose, "just inside the length limit")
    expect(AppSuggestionDetector.detect(observation(bundle: "com.google.Chrome", url: gmail, after: String(repeating: "я", count: 161) + "\ntab")) == nil, "too long")
    expect(AppSuggestionDetector.detect(observation(bundle: "com.google.Chrome", url: gmail, after: "всего доброго!")) == nil, "no tab line")
    expect(AppSuggestionDetector.detect(observation(bundle: "com.google.Chrome", url: gmail, after: "\ntab")) == nil, "empty suggestion line")
    expect(AppSuggestionDetector.detect(observation(bundle: "com.google.Chrome", url: gmail, after: "a\nb\ntab")) == nil, "more than one suggestion line")
    expect(AppSuggestionDetector.detect(observation(bundle: "com.google.Chrome", url: "example.com", after: "всего доброго!\ntab")) == nil, "same shape on another site")
    expect(AppSuggestionDetector.detect(observation(bundle: "com.google.Chrome", url: nil, after: "всего доброго!\ntab")) == nil, "no URL: not recognised")
    expect(AppSuggestionDetector.detect(observation(bundle: "com.google.Chrome", url: "evil-mail.google.com.example.org", after: "ok\ntab")) == nil, "host must match exactly")

    // Popups and suggestion lists near the caret.
    expect(AppSuggestionDetector.detect(observation(nodes: [popup(description: "Autocomplete suggestions")])) == .listedPopup, "popover with a suggestion description")
    expect(AppSuggestionDetector.detect(observation(nodes: [popup(role: "AXList", roleDescription: "список подсказок")])) == .listedPopup, "Russian role description")
    expect(AppSuggestionDetector.detect(observation(nodes: [popup(role: "AXGroup", title: "Completion list")])) == .listedPopup, "title")
    expect(AppSuggestionDetector.detect(observation(nodes: [popup(role: "AXGroup", children: [popup(role: "AXList", description: "Predictions")])])) == .listedPopup, "nested node")
    expect(AppSuggestionDetector.detect(observation(nodes: [popup(role: "AXComboBox", expanded: true)])) == .listedPopup, "expanded combo box")
    expect(AppSuggestionDetector.detect(observation(nodes: [popup(role: "AXComboBox", expanded: false)])) == nil, "collapsed combo box")
    expect(AppSuggestionDetector.detect(observation(nodes: [popup(description: "Autocomplete suggestions", frame: nil)])) == nil, "no frame: not visible")
    expect(AppSuggestionDetector.detect(observation(nodes: [popup(description: "Autocomplete suggestions", frame: .zero)])) == nil, "empty frame: not visible")
    expect(AppSuggestionDetector.detect(observation(nodes: [popup(description: "Autocomplete suggestions", frame: CGRect(x: 1200, y: 40, width: 200, height: 60))])) == nil, "far from the caret")
    expect(AppSuggestionDetector.detect(observation(nodes: [popup(role: "AXButton", description: "Send suggestion")])) == nil, "a button is not a popup")
    expect(AppSuggestionDetector.detect(observation(nodes: [popup(description: "Закрыть")])) == nil, "unrelated popover")
    expect(AppSuggestionDetector.detect(observation(nodes: [popup(description: "Автозаполнение паролей")])) == nil, "password autofill is not a text suggestion")
    // Order of preference: the stronger evidence wins.
    expect(AppSuggestionDetector.detect(observation(marked: NSRange(location: 10, length: 5), nodes: [popup(description: "suggestions")])) == .macOSInline, "marked range first")
    for kind in [AppSuggestionKind.macOSInline, .smartCompose, .listedPopup] {
        expect(!AppSuggestionPolicy.mayShowOwn(yielding: kind), "\(kind) blocks the display")
    }
    expect(AppSuggestionPolicy.mayShowOwn(yielding: nil), "free field")

    // The tracker holds a yield briefly so a flickering app suggestion does not make both flicker.
    var tracker = AppHintTracker()
    expect(tracker.update(nil, now: 0) == nil, "nothing")
    expect(tracker.update(.macOSInline, now: 1) == .macOSInline, "seen")
    expect(tracker.update(nil, now: 1.3) == .macOSInline, "held for 0.4 s")
    expect(tracker.update(nil, now: 1.41) == nil, "released")
    expect(tracker.update(.smartCompose, now: 2) == .smartCompose, "another one")
    expect(tracker.update(.listedPopup, now: 2.1) == .listedPopup, "latest wins")
    tracker.reset()
    expect(tracker.update(nil, now: 2.2) == nil, "reset forgets")
    tracker = AppHintTracker()
    _ = tracker.update(.macOSInline, now: 5)
    _ = tracker.update(.smartCompose, now: 6)
    expect(tracker.sawMacOSInline && !AppHintTracker().sawMacOSInline, "remembers that macOS prediction was met")

    // The macOS setting and the one-time offer. Nothing here reads or writes system settings.
    expect(SystemPredictionSetting(globalDomainValue: true) == .on && SystemPredictionSetting(globalDomainValue: NSNumber(value: 1)) == .on, "on")
    expect(SystemPredictionSetting(globalDomainValue: false) == .off && SystemPredictionSetting(globalDomainValue: NSNumber(value: 0)) == .off, "off")
    expect(SystemPredictionSetting(globalDomainValue: nil) == .unknown && SystemPredictionSetting(globalDomainValue: "yes") == .unknown, "unknown")
    func offer(_ setting: SystemPredictionSetting = .on, enabled: Bool = true, offered: Bool = false, conflict: Bool = true) -> Bool {
        SystemPredictionOffer.shouldOffer(setting: setting, continuationsEnabled: enabled, alreadyOffered: offered, conflictSeen: conflict)
    }
    expect(offer(), "offer once, after a conflict")
    expect(offer(.unknown), "unknown setting with a seen conflict: offer")
    expect(!offer(offered: true), "only once")
    expect(!offer(.off), "already off")
    expect(!offer(enabled: false), "our continuations are off")
    expect(!offer(conflict: false), "no conflict seen: no nagging")
    expect(!SystemPredictionOffer.title.isEmpty && !SystemPredictionOffer.message.isEmpty, "texts exist")
    expect(SystemPredictionOffer.message.contains("не меняет") && SystemPredictionOffer.message.contains("Показывать"), "text promises not to change anything and names the switch")
    expect(SystemPredictionOffer.openButton == "Открыть настройки клавиатуры" && SystemPredictionOffer.laterButton == "Не сейчас", "buttons")
    expect(SystemPredictionOffer.keyboardSettingsURL.hasPrefix("x-apple.systempreferences:"), "settings link")
    expect(SystemPredictionOffer.alreadyOfferedKey == "TypeTune.systemPredictionOffered", "storage key")
    print("T8.4 Уступка подсказкам приложений и предложение выключить предсказание: \(count) проверок")
}
