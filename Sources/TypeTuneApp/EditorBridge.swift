import AppKit
import ApplicationServices
import Carbon
import Decisions

private extension AXUIElement {
    func attribute(_ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, name as CFString, &result) == .success else { return nil }
        return result
    }

    func element(_ name: String) -> AXUIElement? {
        guard let item = attribute(name), CFGetTypeID(item) == AXUIElementGetTypeID() else { return nil }
        let element = item as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.06)
        return element
    }

    func parameter(_ name: String, _ range: NSRange) -> CFTypeRef? {
        var result: CFTypeRef?
        guard let parameter = range.axValue,
              AXUIElementCopyParameterizedAttributeValue(self, name as CFString, parameter, &result) == .success
        else { return nil }
        return result
    }

    func string(_ range: NSRange) -> String? {
        if range.length == 0 { return "" }
        guard let text = parameter(kAXStringForRangeParameterizedAttribute, range) as? String,
              text.utf16.count == range.length else { return nil }
        return text
    }

    var selection: NSRange? {
        guard let item = attribute(kAXSelectedTextRangeAttribute), CFGetTypeID(item) == AXValueGetTypeID()
        else { return nil }
        var range = CFRange()
        guard AXValueGetValue(item as! AXValue, .cfRange, &range),
              range.location >= 0, range.length >= 0 else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    func bounds(_ range: NSRange) -> CGRect? {
        guard let item = parameter(kAXBoundsForRangeParameterizedAttribute, range),
              CFGetTypeID(item) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(item as! AXValue, .cgRect, &rect),
              rect.height > 0, rect.height < 300, rect.width >= 0 else { return nil }
        return rect
    }

    var permitsInspection: Bool {
        HostFieldPolicy.permits { key in
            var raw: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(self, key as CFString, &raw)
            return (status, raw)
        } && labelPermits
    }

    /// Decision 54 (review Е1): the label of a web field is not always in its own title: `<label for>` comes as `AXTitleUIElement`,
    /// another element whose title or text names the field («Пароль»).
    fileprivate var labelPermits: Bool {
        guard let raw = attribute("AXTitleUIElement"), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return true }
        let label = raw as! AXUIElement
        AXUIElementSetMessagingTimeout(label, 0.06)
        for key in [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute] {
            if let text = label.attribute(key) as? String, HostFieldPolicy.sensitiveLabel(text) { return false }
        }
        return true
    }

    /// The hidden input of xterm.js, by its DOM class.
    var isXtermInput: Bool {
        guard let raw = attribute("AXDOMClassList") else { return false }
        let names: [String] = (raw as? [String]) ?? (raw as? String).map { [$0] } ?? []
        return names.contains("xterm-helper-textarea")
    }

    /// The field's own names (label, DOM id and classes, placeholder, description) say it is a secret one.
    var looksNamedSecret: Bool {
        for key in ["AXDOMIdentifier", "AXDOMClassList"] {
            guard let raw = attribute(key) else { continue }
            let names: [String] = (raw as? [String]) ?? (raw as? String).map { [$0] } ?? []
            if names.contains(where: HostFieldPolicy.secretIdentifier) { return true }
        }
        for key in [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXRoleDescriptionAttribute] {
            if let text = attribute(key) as? String, HostFieldPolicy.sensitiveLabel(text) { return true }
        }
        return !labelPermits
    }

}

private extension NSRange {
    var axValue: AXValue? {
        var range = CFRange(location: location, length: length)
        return AXValueCreate(.cfRange, &range)
    }
}

/// Idle observation is limited to field identity and offsets. No AXValue document reads.
@MainActor
struct FieldPosition {
    let pid: pid_t
    let window, field: AXUIElement
    let document: String?
    let count: Int
    let selection: NSRange
    let source: InputSources.Source
    let chromium: Bool
    let toolbar: Bool

    static func focused(_ policy: FieldPolicy) -> Self? {
        guard policy.allowed, !IsSecureEventInputEnabled(), AXIsProcessTrusted(),
              let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != getpid(), let bundle = front.bundleIdentifier,
              HostFieldPolicy.canInspect(bundle),
              let source = InputSources.current() else { return nil }
        let pid = front.processIdentifier
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.06)
        var fieldPID: pid_t = -1
        guard let field = app.element(kAXFocusedUIElementAttribute),
              AXUIElementGetPid(field, &fieldPID) == .success, fieldPID == pid else { return nil }
        var subrole: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(field, kAXSubroleAttribute as CFString, &subrole)
        // Decision 54 (review Е1): a field that was once a secret one stays so while it lives, also after a page's «eye» made it a
        // plain text field. Nothing is read, edited or recorded in it.
        if Self.isRememberedSecret(field) { return nil }
        // Review Е2: the hidden input of xterm.js is a field whose text cannot be read: the typed history stands for it, with every
        // guard of the blind path (`unreadableAllowed` lets it through).
        if field.isXtermInput { return nil }
        if subrole as? String == "AXSecureTextField" || field.attribute("AXProtectedContent") as? Bool == true {
            Self.rememberSecret(field)
            return nil
        }
        guard status == .attributeUnsupported || status == .noValue || (status == .success && subrole is String),
              let role = field.attribute(kAXRoleAttribute) as? String,
              policy.permits(role: role, subrole: subrole as? String),
              field.permitsInspection,
              field.attribute("AXEditable") as? Bool != false,
              field.attribute(kAXEnabledAttribute) as? Bool != false,
              field.attribute(kAXFocusedAttribute) as? Bool != false,
              let window = field.element(kAXWindowAttribute), let activeWindow = app.element(kAXFocusedWindowAttribute),
              CFEqual(window, activeWindow) else { return nil }
        // Decision 54: in a browser or an Electron app only the address bar (a field of the window's toolbar) is open outside
        // a web area; bubbles, dialogs and every other field of the interface stay closed (review №7). Other apps: any field.
        let classifier = AppBundleWebAppClassifier.shared
        classifier.noteLaunchedApplication(front)
        let chromium = classifier.isWebBacked(bundleIdentifier: bundle)
        let (web, toolbar) = Self.surface(of: field, in: window)
        guard HostFieldPolicy.permitsSurface(chromium: chromium, bundle: bundle, inWebArea: web, inToolbar: toolbar),
              let selection = field.selection,
              let count = (field.attribute(kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue,
              count >= 0, selection.location <= count, selection.length <= count - selection.location,
              (field.attribute(kAXSelectedTextRangesAttribute) as? [Any])?.count ?? 1 <= 1,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              !IsSecureEventInputEnabled() else { return nil }
        let before = lastRead.flatMap { $0.pid == pid && CFEqual($0.window, window) && CFEqual($0.field, field) ? $0.document : nil }
        let document = PageAddress.known(read: window.attribute(kAXDocumentAttribute) as? String, before: before)
        lastRead = (pid, window, field, document, .now)
        return Self(pid: pid, window: window, field: field, document: document,
                    count: count, selection: selection, source: source, chromium: chromium, toolbar: toolbar)
    }

    /// Elements that were secret fields (`AXSecureTextField`, `AXProtectedContent`): kept, newest last, while they live.
    private static var secrets: [AXUIElement] = []
    private static let secretsLimit = 128

    static func rememberSecret(_ field: AXUIElement) {
        guard !isRememberedSecret(field) else { return }
        secrets.append(field)
        if secrets.count > secretsLimit { secrets.removeFirst(secrets.count - secretsLimit) }
    }

    static func isRememberedSecret(_ field: AXUIElement) -> Bool { secrets.contains { CFEqual($0, field) } }

    /// The focused element of the frontmost app looks like a secret field (a secure or protected one, remembered, or named so):
    /// the tap records nothing and holds nothing there (`KeyTap.setSecretField`). Read by the poll when `focused` found no field.
    /// - An app where nothing may be inspected (password managers, the login window) is a secret field as a whole: nothing of its
    ///   Accessibility is read (review Ж2).
    /// - Only a secure or protected role is remembered. A name that matches (a label, a DOM id) counts while it matches, and is
    ///   not remembered: one chance word in a title must not silence TypeTune in that field for good. Where the text cannot be
    ///   read anyway (terminals) names do not judge.
    /// - The answer for an element is kept for a second (the poll asks at every tick).
    static func focusedLooksSecret() -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() else { return false }
        if let bundle = front.bundleIdentifier, !HostFieldPolicy.canInspect(bundle), !HostFieldPolicy.isTerminal(bundle) { return true }
        let app = AXUIElementCreateApplication(front.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.06)
        guard let field = app.element(kAXFocusedUIElementAttribute) else { return false }
        if isRememberedSecret(field) { return true }
        if let kept = secretLook, CFEqual(kept.field, field), ContinuousClock.now - kept.at < .seconds(1) { return kept.secret }
        var secret = false
        if field.attribute(kAXSubroleAttribute) as? String == "AXSecureTextField" ||
            field.attribute("AXProtectedContent") as? Bool == true {
            rememberSecret(field)
            secret = true
        } else if !(front.bundleIdentifier.map { HostFieldPolicy.isTerminal($0) } ?? false) {
            secret = field.looksNamedSecret
        }
        secretLook = (field, secret, .now)
        return secret
    }

    private static var secretLook: (field: AXUIElement, secret: Bool, at: ContinuousClock.Instant)?

    /// The walk up for the last field read (review Е3): the same field in the same window is not walked again until the focus moves.
    private static var walked: (field: AXUIElement, window: AXUIElement, web: Bool, toolbar: Bool, at: ContinuousClock.Instant)?

    /// The most steps up from a field to its window or web area that are looked at.
    static let ancestorLimit = 128

    /// The field is in the window's toolbar (a browser's address bar), as `focused` found when it read the position.
    var inToolbar: Bool { toolbar }

    /// The field says that its list is open. A list it only owns or is linked to may stand on the screen all the time.
    var isExpanded: Bool { (field.attribute(kAXExpandedAttribute) as? NSNumber)?.boolValue == true }

    func sameEditor(as other: Self) -> Bool {
        sameField(as: other) && source == other.source
    }

    /// The same focused field, whatever the input source.
    func sameField(as other: Self) -> Bool {
        pid == other.pid && CFEqual(window, other.window) && CFEqual(field, other.field) && !PageAddress.isAnother(document, other.document)
    }

    /// Review 30 №5: a search field or a combo box (`TailRules.isSearch`), by the element's own attributes.
    var isSearch: Bool {
        TailRules.isSearch(role: field.attribute(kAXRoleAttribute) as? String,
                           subrole: field.attribute(kAXSubroleAttribute) as? String,
                           roleDescription: field.attribute(kAXRoleDescriptionAttribute) as? String)
    }

    /// A field of one line: Enter in it submits a form.
    var isOneLine: Bool { field.attribute(kAXRoleAttribute) as? String != "AXTextArea" }

    /// The window's title: with the document it tells two windows of one app apart (G9 comma places).
    var windowTitle: String? { window.attribute(kAXTitleAttribute) as? String }

    /// К2: the selected text, read in full, or nil.
    var selectedText: String? {
        guard selection.length > 0, let text = field.string(selection), text.utf16.count == selection.length else {
            return nil
        }
        return text
    }

    /// Text left of the caret, up to 512 units, read only after all field checks passed.
    var leftOfCaret: String? {
        guard selection.location > 0 else { return selection.length == 0 ? "" : nil }
        return completionContext(leftLength: min(selection.location, 512))?.left
    }

    /// After the model, with keys held: the same field focused, nothing typed or moved, the word still left
    /// of the caret. Fewer reads than `focused`, which this position already passed before the model.
    func stillEnds(with word: String) -> Bool {
        let units = word.utf16.count
        guard !IsSecureEventInputEnabled(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              InputSources.current() == source, selection.length == 0, selection.location >= units else { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.06)
        guard let focused = app.element(kAXFocusedUIElementAttribute), CFEqual(focused, field),
              field.selection == selection,
              (field.attribute(kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue == count,
              let tail = field.string(NSRange(location: selection.location - units, length: units)) else { return false }
        return tail.utf16.elementsEqual(word.utf16)
    }

    /// Decision 58: a field whose text is not read is edited from the keys typed into it, in any app (`BlindField`), if nothing marks it
    /// secret and nothing is selected. Not where the text was read a moment ago: that read failed once and is made again.
    static func unreadableAllowed(_ policy: FieldPolicy) -> Bool {
        guard policy.allowed, !IsSecureEventInputEnabled(), let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != getpid(), let bundle = front.bundleIdentifier else { return false }
        let terminal = HostFieldPolicy.isTerminal(bundle)
        guard HostFieldPolicy.canInspect(bundle) || terminal else { return false }
        let pid = front.processIdentifier
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.06)
        let read = lastRead.flatMap { $0.pid == pid && ContinuousClock.now - $0.at < .seconds(1) ? $0.field : nil }
        guard let field = app.element(kAXFocusedUIElementAttribute) else {
            // Silent is an answer («none», «not supported»); an app that is only slow is asked again. Terminals: as before.
            var none: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &none)
            return read == nil && (terminal || status == .noValue || status == .attributeUnsupported) && BlindField.permits(.silent, bundle: bundle)
        }
        guard !isRememberedSecret(field), field.permitsInspection, (field.selection?.length ?? 0) == 0 else { return false }
        // Review Е2: the hidden input of xterm.js (VS Code, Cursor, Hyper, Tabby), and the terminals: any element of theirs.
        if terminal || field.isXtermInput {
            return BlindField.permits(.element(role: nil, subrole: field.attribute(kAXSubroleAttribute) as? String, editable: nil, enabled: nil),
                                      bundle: bundle)
        }
        guard read.map({ !CFEqual($0, field) }) ?? true,
              (field.attribute(kAXSelectedTextRangesAttribute) as? [Any])?.count ?? 1 <= 1 else { return false }
        return BlindField.permits(.element(role: field.attribute(kAXRoleAttribute) as? String,
                                           subrole: field.attribute(kAXSubroleAttribute) as? String,
                                           editable: field.attribute("AXEditable") as? Bool,
                                           enabled: field.attribute(kAXEnabledAttribute) as? Bool,
                                           gives: field.selection != nil && field.attribute(kAXNumberOfCharactersAttribute) is NSNumber),
                                  bundle: bundle, browserInterface: inBrowserInterface(field, of: front, bundle: bundle))
    }

    /// The field read last (`focused`), for `unreadableAllowed` and `PageAddress.known`.
    private static var lastRead: (pid: pid_t, window: AXUIElement, field: AXUIElement, document: String?, at: ContinuousClock.Instant)?

    /// Outside the page and the address bar of a browser or an Electron app: its bubbles, dialogs and lists (review №7).
    private static func inBrowserInterface(_ field: AXUIElement, of app: NSRunningApplication, bundle: String) -> Bool {
        guard let window = field.element(kAXWindowAttribute), field.attribute(kAXRoleAttribute) as? String != "AXWebArea",
              !CFEqual(field, window) else { return false }
        AppBundleWebAppClassifier.shared.noteLaunchedApplication(app)
        let (web, toolbar) = surface(of: field, in: window)
        return !HostFieldPolicy.permitsSurface(chromium: AppBundleWebAppClassifier.shared.isWebBacked(bundleIdentifier: bundle),
                                               bundle: bundle, inWebArea: web, inToolbar: toolbar)
    }

    /// Whether the field is in a page or in the window's toolbar. The walk ends at the web area (a page field, however deep: ChatGPT's
    /// input is 32 levels under its window), at the window, or after `ancestorLimit` steps, and is kept for the field.
    private static func surface(of field: AXUIElement, in window: AXUIElement) -> (web: Bool, toolbar: Bool) {
        // A negative answer is kept for a second only: the tree of a Chromium app may have been half built when it was walked.
        if let kept = walked, CFEqual(kept.field, field), CFEqual(kept.window, window),
           kept.web || kept.toolbar || ContinuousClock.now - kept.at < .seconds(1) { return (kept.web, kept.toolbar) }
        var web = false, toolbar = false
        var parent = field.element(kAXParentAttribute)
        for _ in 0..<ancestorLimit {
            guard let node = parent, !CFEqual(node, window) else { break }
            let role = node.attribute(kAXRoleAttribute) as? String
            if role == kAXToolbarRole { toolbar = true }
            if role == "AXWebArea" { web = true; break }
            parent = node.element(kAXParentAttribute)
        }
        // A page field inside an ARIA toolbar is no address bar (review Е4).
        toolbar = toolbar && !web
        walked = (field, window, web, toolbar, .now)
        return (web, toolbar)
    }

    /// Where the keys go, for `FocusTarget`.
    var target: FocusTarget<AXUIElement> { FocusTarget(pid: pid, window: window, element: field) }

    /// The front application's focused window and element, readable or not (decision 47: the typed history stands for
    /// the text only where it was typed). Nil for our own app or none.
    static func focusTarget() -> FocusTarget<AXUIElement>? {
        guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() else { return nil }
        let app = AXUIElementCreateApplication(front.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.06)
        return FocusTarget(pid: front.processIdentifier, window: app.element(kAXFocusedWindowAttribute),
                           element: app.element(kAXFocusedUIElementAttribute))
    }

    /// T2.1: whose element has the keyboard focus, against the frontmost app (`ForeignFocus`). Spotlight, Raycast,
    /// 1Password Quick Access or a system dialog own it while the app under them stays frontmost, and the keys we post
    /// go to them. Read on `ownerQueue` and waited for `limit` at most; later counts as not read (`.unknown`). One read
    /// at a time (review r3 №1): while an earlier one still runs, the owner is not read, at once, without a wait.
    /// - Returns: the verdict, the time this took, for `.unknown` a reason code for the log (`busy`, `budget`,
    ///   `timeout`, `app:<AXError>`, `element:<AXError>`, `front`), and the frontmost app's bundle id as this look saw it
    ///   (T4.1: the excluded apps are checked against it, in the same look, without another round trip to the system).
    ///   `asksPassword`: `ForeignFocus.isPasswordWindow`.
    static func focusOwner(limit: Duration = ownerLimit)
        -> (verdict: ForeignFocus.Verdict, ms: Double, why: String?, front: String?, asksPassword: Bool?) {
        let front = NSWorkspace.shared.frontmostApplication
        let frontPID = front?.processIdentifier
        let frontBundle = front?.bundleIdentifier
        let started = ContinuousClock.now
        func notRead(_ why: String) -> (verdict: ForeignFocus.Verdict, ms: Double, why: String?, front: String?, asksPassword: Bool?) {
            (ForeignFocus.verdict(focusedPID: nil, focusedBundle: nil, frontmostPID: frontPID),
             (ContinuousClock.now - started) / .milliseconds(1), why, frontBundle, nil)
        }
        if let pending = ownerPending {
            guard pending.done.wait(timeout: .now()) == .success else { return notRead(ownerBusy) }
            ownerPending = nil
        }
        let wait = Int(limit / .milliseconds(1))
        guard wait > 0 else { return notRead(ownerBudget) }
        let read = OwnerRead()
        let own = getpid()
        ownerQueue.async {
            read.value = FieldPosition.readOwner(own: own)
            read.done.signal()
        }
        // After a successful wait only: the semaphore orders the write before this read.
        guard read.done.wait(timeout: .now() + .milliseconds(wait)) == .success, let value = read.value else {
            ownerPending = read
            return notRead("timeout")
        }
        // Review r3 №2: a terminal owns its focus even if its element did not answer.
        let listed = frontBundle.map { HostFieldPolicy.isTerminal($0) } ?? false
        let owner = ForeignFocus.owner(application: value.application, element: value.element, frontmost: frontPID,
                                       unreadableHost: listed)
        // The bundle id only names another owner (ForeignFocus); the log never carries it.
        let bundle = owner.flatMap { $0 == frontPID ? nil : NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
        let verdict = ForeignFocus.verdict(focusedPID: owner, focusedBundle: bundle, frontmostPID: frontPID)
        let why: String? = verdict != .unknown ? nil : value.application == nil ? "app:\(value.appError)" :
            owner == nil ? "element:\(value.elementError)" : "front"
        let asksPassword = ForeignFocus.isPasswordWindow(application: value.application, element: value.element, frontmost: frontPID) { pid in
            let bundle = pid == frontPID ? frontBundle : NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
            return bundle.map { !HostFieldPolicy.permitsKeys($0) } ?? false
        }
        return (verdict, (ContinuousClock.now - started) / .milliseconds(1), why, frontBundle, asksPassword)
    }

    /// No timeout can be set for the system-wide read alone (one on the system-wide element is global for this
    /// process), and while an app launched or opened a window it took up to 0.5 s (`TypeTunePipeline focus-owner`
    /// during app-check, 2026-12-16 20:35 PT). So it runs here, and the main thread waits as long as for other AX reads.
    private static let ownerQueue = DispatchQueue(label: "dev.typetune.focus-owner", qos: .userInteractive)
    nonisolated static let ownerLimit: Duration = .milliseconds(60)
    /// Reasons of a look that made no read: the earlier read still runs, or no time is left (Enter).
    nonisolated static let ownerBusy = "busy", ownerBudget = "budget"
    /// The element's own timeout, below `ownerLimit` so that a slow element still answers within the wait, as
    /// `.failed` (review r3 №1). The system-wide read takes under 5 ms (95 % of 654 reads, `focus-owner` 20:35 PT),
    /// which leaves 15 ms. A process's first element read took 52-58 ms (Telegram Desktop, coordinator's measurement,
    /// 2026-12-16): one look then fails, which `ForeignWatch` tolerates, and the next ones take 0 ms.
    nonisolated static let elementTimeout: Float = 0.04
    /// A read that did not answer in time and may still be running.
    private static var ownerPending: OwnerRead?

    private final class OwnerRead: @unchecked Sendable {
        let done = DispatchSemaphore(value: 0)
        var value: OwnerValue?
    }

    private struct OwnerValue {
        let application: Int32?
        let element: ForeignFocus.ElementRead
        let appError: Int32
        let elementError: Int32
    }

    /// The system-wide focused application (it needs this process's window server connection, not the app), then its
    /// focused element with `elementTimeout`; never an element of our own process (a request to ourselves would wait
    /// on our main thread, which waits for this).
    nonisolated private static func readOwner(own: pid_t) -> OwnerValue {
        var raw: CFTypeRef?
        var application: pid_t = 0
        let appError = AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(),
                                                     kAXFocusedApplicationAttribute as CFString, &raw)
        guard appError == .success, let raw, CFGetTypeID(raw) == AXUIElementGetTypeID(),
              AXUIElementGetPid(raw as! AXUIElement, &application) == .success else {
            return OwnerValue(application: nil, element: .failed, appError: appError.rawValue, elementError: 0)
        }
        guard application != own else {
            return OwnerValue(application: application, element: .element(application), appError: 0, elementError: 0)
        }
        let app = raw as! AXUIElement
        AXUIElementSetMessagingTimeout(app, elementTimeout)
        var focused: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused)
        let element: ForeignFocus.ElementRead
        switch error {
        case .success:
            var pid: pid_t = 0
            if let focused, CFGetTypeID(focused) == AXUIElementGetTypeID(),
               AXUIElementGetPid(focused as! AXUIElement, &pid) == .success {
                element = .element(pid)
            } else {
                element = .failed
            }
        case .noValue, .attributeUnsupported:
            element = .none
        default:
            element = .failed
        }
        return OwnerValue(application: application, element: element, appError: 0, elementError: error.rawValue)
    }

    func samePosition(as other: Self) -> Bool {
        sameEditor(as: other) && count == other.count && selection == other.selection
    }

    func completionContext(leftLength: Int) -> FocusedFieldContext? {
        guard selection.length == 0, !IsSecureEventInputEnabled(),
              let context = FocusedFieldContext(count: count, selection: selection, leftLength: leftLength,
                                                read: field.string),
              field.selection == selection else { return nil }
        return context
    }
}
