// Yielding to the app's own suggestion (T8.4): recognise it on an AX snapshot, then show nothing and keep Tab.
// Logic and texts only: nothing here reads AX, reads or writes system settings, or shows a dialog.
// The signals follow the ideas in docs/upstream-ideas-session16.md item 9 (the code is TypeTune's own). They are
// proven on invented snapshots only; each one still has to be seen on a live app before it counts as native.
import CoreGraphics
import Foundation

/// One AX element near the caret, reduced to what recognition needs.
struct SuggestionNode: Equatable {
    var role: String?
    var subrole: String?
    var roleDescription: String?
    var title: String?
    var description: String?
    var help: String?
    var expanded: Bool?
    var frame: CGRect?
    var children: [SuggestionNode]
}

struct HostObservation {
    var bundle: String
    /// Host name of the page URL of a web area (nothing else of the URL is kept).
    var urlHost: String?
    var selection: NSRange
    var markedRange: NSRange?
    var textCount: Int
    /// Up to 200 UTF-16 units after the caret.
    var textAfterCaret: String?
    var caret: CGRect?
    var field: CGRect?
    var nodes: [SuggestionNode]
}

enum AppSuggestionKind: Equatable {
    /// macOS inline predictive text (Sonoma and later): a marked range at or after an empty selection.
    case macOSInline
    /// Gmail Smart Compose: a suggestion line followed by a line "tab".
    case smartCompose
    /// A visible suggestion or completion popup near the caret (editors, web comboboxes).
    case listedPopup
}

enum AppSuggestionDetector {
    static let smartComposeHost = "mail.google.com"
    static let smartComposeLimit = 160
    /// How far from the caret a popup still counts as its own.
    static let nearCaret = CGSize(width: 400, height: 300)
    private static let popupRoles: Set<String> = ["AXPopover", "AXList", "AXGroup", "AXScrollArea", "AXStaticText",
                                                 "AXMenu", "AXTable", "AXOutline"]
    private static let words = ["suggest", "autocomplet", "auto-complet", "predict", "completion",
                                "подсказ", "автодополн", "предсказ"]
    private static let notTextSuggestions = ["password", "парол", "autofill", "автозаполн"]

    static func detect(_ observation: HostObservation) -> AppSuggestionKind? {
        if isMacOSInline(observation) { return .macOSInline }
        if isSmartCompose(observation) { return .smartCompose }
        if hasPopup(observation) { return .listedPopup }
        return nil
    }

    // Left of the caret, or across it, is an IME composition; only a range from the caret on is a prediction.
    private static func isMacOSInline(_ o: HostObservation) -> Bool {
        guard o.selection.location != NSNotFound, o.selection.length == 0, let marked = o.markedRange,
              marked.location != NSNotFound, marked.length > 0, marked.location >= o.selection.location,
              marked.location + marked.length <= o.textCount else { return false }
        return true
    }

    private static func isSmartCompose(_ o: HostObservation) -> Bool {
        guard o.urlHost?.lowercased() == smartComposeHost, let after = o.textAfterCaret, after.count <= smartComposeLimit else { return false }
        var lines = after.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines.count == 2 && !lines[0].isEmpty && lines[1].lowercased() == "tab"
    }

    private static func hasPopup(_ o: HostObservation) -> Bool {
        guard let anchor = o.caret ?? o.field else { return false }
        let area = anchor.insetBy(dx: -nearCaret.width, dy: -nearCaret.height)
        func visit(_ node: SuggestionNode) -> Bool {
            if let frame = node.frame, !frame.isEmpty, frame.intersects(area), looksLikeSuggestions(node) { return true }
            return node.children.contains(where: visit)
        }
        return o.nodes.contains(where: visit)
    }

    private static func looksLikeSuggestions(_ node: SuggestionNode) -> Bool {
        if node.role == "AXComboBox" { return node.expanded == true }
        guard let role = node.role, popupRoles.contains(role) else { return false }
        let text = [node.roleDescription, node.title, node.description, node.help].compactMap { $0?.lowercased() }.joined(separator: " ")
        return !notTextSuggestions.contains(where: text.contains) && words.contains(where: text.contains)
    }
}

enum AppSuggestionPolicy {
    /// While the app shows its own suggestion we show nothing and take no key.
    static func mayShowOwn(yielding kind: AppSuggestionKind?) -> Bool { kind == nil }
}

/// Holds a yield briefly, so an app suggestion that blinks does not make ours blink in turn.
struct AppHintTracker {
    var hold = 0.4
    private var kind: AppSuggestionKind?
    private var seenAt = -Double.infinity
    private(set) var sawMacOSInline = false

    mutating func update(_ detected: AppSuggestionKind?, now: Double) -> AppSuggestionKind? {
        if let detected {
            kind = detected
            seenAt = now
            if detected == .macOSInline { sawMacOSInline = true }
            return detected
        }
        guard let held = kind, now - seenAt <= hold else {
            kind = nil
            return nil
        }
        return held
    }

    /// Forgets the held yield (the field changed); what was seen before stays.
    mutating func reset() { kind = nil }
}

enum SystemPredictionSetting: Equatable {
    case on, off
    /// Not stored: the default depends on the macOS version and the input language.
    case unknown

    /// `globalDomainValue` is `NSAutomaticInlinePredictionEnabled` read from the global domain by the caller.
    init(globalDomainValue: Any?) {
        switch globalDomainValue {
        case let value as Bool: self = value ? .on : .off
        case let value as NSNumber: self = value.boolValue ? .on : .off
        default: self = .unknown
        }
    }
}

/// A single offer to switch off macOS inline prediction. TypeTune never switches it off itself.
enum SystemPredictionOffer {
    static let alreadyOfferedKey = "TypeTune.systemPredictionOffered"
    static let keyboardSettingsURL = "x-apple.systempreferences:com.apple.Keyboard-Settings.extension"
    static let title = "Предсказание macOS мешает продолжениям TypeTune"
    static let message = "Когда macOS сама показывает серое предсказание, TypeTune своё продолжение не показывает: "
        + "две серые подсказки стояли бы в одном месте. Чтобы работали продолжения TypeTune, предсказание macOS можно выключить: "
        + "Системные настройки → Клавиатура → Источники ввода → Изменить → «Показывать предсказываемый текст». "
        + "TypeTune сам ничего в системных настройках не меняет."
    static let openButton = "Открыть настройки клавиатуры"
    static let laterButton = "Не сейчас"

    /// Offer once, and only after our own continuation really yielded to the macOS one.
    static func shouldOffer(setting: SystemPredictionSetting, continuationsEnabled: Bool, alreadyOffered: Bool,
                            conflictSeen: Bool) -> Bool {
        continuationsEnabled && !alreadyOffered && conflictSeen && setting != .off
    }
}
