import Decisions
import Foundation

/// Decision 58: TypeTune works in every app, also in one that says nothing about its field.
func checkBlindField() throws -> Int {
    var checks = 0
    var failed: [String] = []
    func check(_ passed: Bool, _ name: String) {
        checks += 1
        if !passed { failed.append(name) }
    }
    func element(_ role: String?, _ subrole: String? = nil, editable: Bool? = nil, enabled: Bool? = nil) -> BlindField.Focus {
        .element(role: role, subrole: subrole, editable: editable, enabled: enabled)
    }
    // Answers seen on a Mac: Telegram and Electron apps give no focused element, some terminals their window, some browsers a group.
    for bundle in ["com.tdesktop.Telegram", "org.example.chat", "com.google.Chrome", "org.example.unknown"] {
        check(BlindField.permits(.silent, bundle: bundle), "\(bundle) says nothing: the keys are enough")
    }
    check(BlindField.permits(element("AXWindow", "AXStandardWindow"), bundle: "dev.herdr.app"), "only its window")
    check(BlindField.permits(element("AXGroup", "AXUnknown"), bundle: "net.waterfox.waterfox"), "a group")
    check(BlindField.permits(element("AXTextArea"), bundle: "a.b"), "a text field that did not give its text")
    check(BlindField.permits(element(nil), bundle: "a.b"), "an element without a role")

    check(!BlindField.permits(element("AXTextField", "AXSecureTextField"), bundle: "a.b"), "a password")
    check(!BlindField.permits(element("AXSecureTextField"), bundle: "a.b"), "a password by its role")
    for role in ["AXOutline", "AXTable", "AXButton", "AXList", "AXPopUpButton"] {
        check(!BlindField.permits(element(role), bundle: "a.b"), "\(role) holds no text")
    }
    check(!BlindField.permits(element("AXTextArea", editable: false), bundle: "a.b"), "a text that is only read")
    check(!BlindField.permits(element("AXTextField", enabled: false), bundle: "a.b"), "a field that is off")
    check(!BlindField.permits(element("AXWebArea"), bundle: "a.b") && BlindField.permits(element("AXWebArea", editable: true), bundle: "a.b"),
          "a page without a focused field; a page that is an editor")
    check(!BlindField.permits(element("AXTextField"), bundle: "com.google.Chrome", browserInterface: true), "a browser's own bubbles")
    check(!BlindField.permits(.silent, bundle: "com.apple.finder"), "Finder answers for its fields: letters there choose files")
    // Windows into another computer: nothing is corrected there, and nothing typed there is recorded.
    for bundle in ["com.microsoft.rdc.macos", "com.apple.ScreenSharing", "com.apple.RemoteDesktop", "com.apple.ScreenContinuity", "tv.parsec.www", "com.splashtop.stb.macosx"] {
        check(!BlindField.permits(.silent, bundle: bundle) && BlindField.isRemote(bundle), "\(bundle) shows another computer")
    }
    check(!BlindField.isRemote("com.apple.finder") && !BlindField.isRemote("dev.herdr.app"), "Finder and a terminal are this Mac")
    guard failed.isEmpty else { throw NSError(domain: "BlindFieldChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: failed.joined(separator: "; ")]) }
    return checks
}
