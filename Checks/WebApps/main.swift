import Foundation
import CoreGraphics

// Test dispatch only. Never install a tap or post a keyboard event here.
checkFieldContext()
checkSwitcherConflicts()
checkHostFields()

let classifier = AppBundleWebAppClassifier()
let browsers = ["com.google.Chrome", "com.google.Chrome.canary", "com.brave.Browser",
                "com.microsoft.edgemac", "company.thebrowser.Browser", "org.chromium.Chromium"]
for bundle in browsers {
    precondition(classifier.isWebBacked(bundleIdentifier: bundle), "Missing Chromium host")
}
precondition(!classifier.isWebBacked(bundleIdentifier: "com.apple.TextEdit"))
let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let resources = root.appendingPathComponent("Contents/Resources")
try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }
precondition(!AppBundleWebAppClassifier.bundleContainsElectronMarkers(at: root))
try Data().write(to: resources.appendingPathComponent("app.asar"))
precondition(AppBundleWebAppClassifier.bundleContainsElectronMarkers(at: root))
print("Распознавание браузеров и Electron: 9")

// Inspect the pair in memory. These checks never post to an application.
for sample in ["hello ", "привет ", String(repeating: "я", count: 20)] {
    let pair = CGEventKeystrokeSynthesizer.events(for: sample)!
    precondition(pair.map(\.type) == [.keyDown, .keyUp])
    for event in pair {
        var buffer = [UniChar](repeating: 0, count: 32)
        var size = 0
        event.keyboardGetUnicodeString(maxStringLength: buffer.count, actualStringLength: &size, unicodeString: &buffer)
        precondition(buffer.prefix(size).elementsEqual(sample.utf16) && event.flags.isEmpty)
    }
}
for invalid in ["", "a\t", "\n", "a\u{1b}", String(repeating: "a", count: 21)] {
    precondition(CGEventKeystrokeSynthesizer.events(for: invalid) == nil)
}
print("Подготовка ввода Unicode без отправки: 8 сценариев")

var registration = ShortcutRegistration()
let start = ContinuousClock.now
precondition(registration.shouldAttempt(registered: false, now: start))
precondition(!registration.shouldAttempt(registered: false, now: start.advanced(by: .milliseconds(180))))
precondition(registration.shouldAttempt(registered: false, now: start.advanced(by: .seconds(5))))
precondition(!registration.shouldAttempt(registered: true, now: start.advanced(by: .seconds(15))))
print("Повтор регистрации после временного конфликта без установки горячей клавиши")
