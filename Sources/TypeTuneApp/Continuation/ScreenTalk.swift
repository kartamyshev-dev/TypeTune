// Adapted from Pretype (https://github.com/nikiomori/Pretype, MIT, commit 5191dc2): the capture of `ScreenContext` and the times of `PromptContext.refreshScreenIfNeeded`.
// The licence: ThirdPartyNotices/Pretype-LICENSE.txt.
import AppKit
import Carbon
import Decisions
import OSLog
import ScreenCaptureKit
import Vision

/// Decision 68: what stands above the message box in Telegram and Chrome, from a picture of that one window read on this Mac. The picture is never on the disk and is gone once
/// read; the text is in memory only until the field changes. Needs the owner's «Запись экрана». Nowhere else: the owner allowed these two apps.
@MainActor
final class ScreenTalk {
    static let enabledKey = "screenTalk.v1"
    private static let askedKey = "screenTalkAsked.v1"

    /// What to read; screen coordinates with the origin at the top left, as AX and the window server have them.
    struct Look: Sendable {
        var pid: pid_t
        /// By AX; nil: the only window with the caret in it.
        var window: ScreenText.Window?
        var field: CGRect?
        var caret: CGRect?
        /// Telegram: the caret's line, in the window. What was typed must be seen there (`ScreenText.above`).
        var mark: CGRect?
        /// Where the page begins: above are the tabs and the address.
        var top: CGFloat
        var typed: String
    }

    enum Reason { case entered, firstLetter, typing }

    private(set) var text: String?
    /// The text is another one now: the model may read it ahead.
    var landed: (() -> Void)?
    private let log = Logger(subsystem: "dev.typetune.workbench", category: "Continuation")
    private var taken: ContinuousClock.Instant?
    private var task: Task<Void, Never>?

    static var isOn: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    static var allowed: Bool { CGPreflightScreenCaptureAccess() }

    /// macOS lists an app under «Запись экрана» only after it has tried to look at the screen (Pretype).
    static func ask() {
        CGRequestScreenCaptureAccess()
        Task { _ = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) }
    }

    /// At the start. The right is asked for once: the owner said yes on 2026-12-28.
    static func start(_ defaults: UserDefaults = .standard) {
        guard isOn else { return }
        if allowed {
            // The very first reading on a Mac took 27 s (macOS prepares its model), the next ones 0.1 s: better on an empty picture now than at a message.
            reader.async {
                let empty = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
                if let picture = empty?.makeImage() { _ = recognize(picture, in: .zero) }
            }
            return
        }
        guard !defaults.bool(forKey: askedKey) else { return }
        defaults.set(true, forKey: askedKey)
        ask()
    }

    func forget() {
        let known = text != nil
        drop()
        // The model lets it go too.
        if known { landed?() }
    }

    private func drop() {
        task?.cancel()
        (task, text, taken) = (nil, nil, nil)
    }

    /// After a field is entered, at the first letter of a message (nothing else tells that one was sent or came, or that the chat is another one: what was read before is
    /// gone at once, however fresh, review 49), and while typing every 25 s.
    func refresh(_ reason: Reason, look: @escaping @MainActor () -> Look?) {
        if reason == .typing, task != nil || taken.map({ ContinuousClock.now - $0 < .seconds(25) }) ?? false, Self.isOn { return }
        guard Self.isOn, Self.allowed else { return forget() }
        if reason == .entered { forget() } else if reason == .firstLetter { drop() }
        task = Task { [weak self] in
            // A field one only passes through is not read.
            if reason == .entered { try? await Task.sleep(for: .milliseconds(800)) }
            var found = await self?.read(look)
            // A first look may come before the page is drawn.
            if found == nil, reason != .typing, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1500))
                found = await self?.read(look)
            }
            guard !Task.isCancelled, let self else { return }
            let changed = found != self.text
            (self.text, self.taken, self.task) = (found, .now, nil)
            if changed { self.landed?() }
        }
    }

    private func read(_ look: @MainActor () -> Look?) async -> String? {
        guard !Task.isCancelled, !IsSecureEventInputEnabled() else { return nil }
        guard let look = look() else { log.debug("screen look=none"); return nil }
        let start = ContinuousClock.now
        let (lines, area) = await Self.capture(look)
        let kept = look.mark.map { ScreenText.above($0, typed: look.typed, read: lines, width: look.window?.frame.width ?? area.maxX) } ?? lines
        let block = kept.flatMap { ScreenText.sift($0, typed: look.typed, chat: look.field != nil) }
        // Sizes only, never a word: this is other people's text.
        let left = lines.map(\.box.minX).min() ?? 0, right = lines.map(\.box.maxX).max() ?? 0
        log.debug("screen lines=\(lines.count, privacy: .public) kept=\(block?.count ?? 0, privacy: .public) found=\(kept != nil, privacy: .public) ms=\(Int((ContinuousClock.now - start) / .milliseconds(1)), privacy: .public) area=\(area.debugDescription, privacy: .public) text=\(Int(left), privacy: .public)…\(Int(right), privacy: .public)")
        return block
    }

    nonisolated private static func capture(_ look: Look) async -> ([ScreenText.Reading], CGRect) {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else { return ([], .null) }
        let windows = content.windows.filter {
            $0.owningApplication?.processID == look.pid && $0.isOnScreen && $0.windowLayer == 0 && $0.frame.width > 200 && $0.frame.height > 150
        }
        guard let index = ScreenText.focusedWindow(among: windows.map { .init(frame: $0.frame, title: $0.title) }, focused: look.window, caret: look.caret ?? look.field) else { return ([], .null) }
        let frame = windows[index].frame
        func local(_ rect: CGRect?) -> CGRect? { rect?.offsetBy(dx: -frame.minX, dy: -frame.minY) }
        guard let area = ScreenText.area(window: frame.size, field: local(look.field), caret: local(look.caret), top: look.top - frame.minY, mark: look.mark) else { return ([], .null) }
        let settings = SCStreamConfiguration()
        settings.width = Int(frame.width * scale)
        settings.height = Int(frame.height * scale)
        settings.showsCursor = false
        // As KeyType does: the lines are placed from the window's edge, not from its shadow's.
        settings.ignoreShadowsSingleWindow = true
        // One picture at a time: during a long reading they would pile up in memory.
        await withCheckedContinuation { done in reader.async { done.resume() } }
        // Asked again at the very picture: a password may have begun meanwhile.
        guard !Task.isCancelled, !IsSecureEventInputEnabled(), let image = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: windows[index]), configuration: settings),
              // Outside the area nothing is read: there are the other chats, the tabs, the address.
              let part = image.cropping(to: area.applying(CGAffineTransform(scaleX: scale, y: scale)))
        else { return ([], area) }
        // Not on Swift's shared threads: the first reading may take long, and the corrections go on there.
        return (await withCheckedContinuation { done in reader.async { done.resume(returning: recognize(part, in: area)) } }, area)
    }

    nonisolated private static let reader = DispatchQueue(label: "dev.typetune.workbench.screen", qos: .userInitiated)

    /// At 1 the dots of «ё» are lost; at 2 the whole invented chat was read right, 70 ms against 50 (2026-12-28).
    nonisolated static let scale: CGFloat = 2

    /// The lines of a picture, the top one first; `area`: where the picture stands in the window.
    nonisolated static func recognize(_ image: CGImage, in area: CGRect) -> [ScreenText.Reading] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["ru-RU", "en-US"]
        guard (try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])) != nil else { return [] }
        return (request.results ?? []).sorted { $0.boundingBox.midY > $1.boundingBox.midY }.compactMap { line in
            guard let best = line.topCandidates(1).first else { return nil }
            let box = line.boundingBox
            return .init(text: best.string, confidence: best.confidence,
                         box: CGRect(x: area.minX + box.minX * area.width, y: area.minY + (1 - box.maxY) * area.height, width: box.width * area.width, height: box.height * area.height))
        }
    }
}
