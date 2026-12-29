// Adapted from Pretype (https://github.com/nikiomori/Pretype, MIT, commit 5191dc2): `ScreenContext.sift`, `withoutTime`, `looksLikeProse`, `focusedWindow` and the
// lists of chats of `AppPolicy.isChat`. The licence: ThirdPartyNotices/Pretype-LICENSE.txt.
import CoreGraphics
import Foundation

/// Decision 68: the conversation above a message box in Telegram and Chrome out of the text macOS read in a picture of the window. Other people's text: in memory only, never logged.
public enum ScreenText {
    /// A line as Vision read it; `box` in window points from the top left.
    public struct Reading: Sendable, Equatable {
        public let text: String
        public let confidence: Float
        public let box: CGRect

        public init(text: String, confidence: Float, box: CGRect) { (self.text, self.confidence, self.box) = (text, confidence, box) }
    }

    public struct Window: Sendable, Equatable {
        public let frame: CGRect
        public var title: String?

        public init(frame: CGRect, title: String? = nil) { (self.frame, self.title) = (frame, title) }
    }

    public static let limit = 600

    /// The apps whose windows are read, by the bundle of the app in front. `site`: one installed from Chrome (`com.google.Chrome.app.<id>`).
    public enum App: Sendable { case telegram, chrome, site }

    public static func app(_ bundle: String?) -> App? {
        switch bundle?.lowercased() {
        // The site's build and the App Store's (tdesktop, CMakeLists.txt).
        case "com.tdesktop.telegram", "org.telegram.desktop": .telegram
        case "com.google.chrome": .chrome
        case let id? where id.hasPrefix("com.google.chrome.app."): .site
        default: nil
        }
    }

    /// Sites with a conversation above the field: messengers (Pretype's list), and the AI chats, where the answer above is what one goes on from.
    private static let chats = ["web.telegram.org", "web.whatsapp.com", "app.slack.com", "discord.com", "teams.microsoft.com", "teams.live.com", "teams.cloud.microsoft",
                                "messenger.com", "chat.google.com", "chatgpt.com", "claude.ai", "gemini.google.com", "copilot.microsoft.com", "perplexity.ai", "grok.com",
                                "chat.deepseek.com", "chat.mistral.ai"]

    public static func isChat(host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return chats.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// An installed site is read only where it is a chat: the frame of its message box tells the column. Of any other nothing does, and round the caret stand its own lists and panes.
    public static func reads(_ app: App, host: String?) -> Bool { app != .site || isChat(host: host) }

    /// The part of a window that is read at all: a chat's column above its message box (a bubble starts a little past the box's edge, 40 pt; the list of the other chats
    /// lies farther out), or 250 pt above and below the caret. `mark`: down to that line too, for `above`. In window points; nil: nothing worth reading there.
    public static func area(window: CGSize, field: CGRect?, caret: CGRect?, top: CGFloat, mark: CGRect? = nil) -> CGRect? {
        let all = CGRect(x: 0, y: max(0, top), width: window.width, height: window.height - max(0, top))
        let wanted: CGRect
        if let field {
            guard field.width > 100 else { return nil }
            wanted = CGRect(x: field.minX - 40, y: 0, width: field.width + 80, height: mark.map { $0.maxY + 4 } ?? field.minY)
        } else if let caret {
            wanted = CGRect(x: 0, y: caret.minY - 250, width: window.width, height: 500)
        } else { return nil }
        let area = wanted.intersection(all)
        return area.isNull || area.width < 100 || area.height < 24 ? nil : area
    }

    /// Telegram Desktop tells no frame of its message box: only the caret's line is known (`SystemCaret`). The box begins at the caret of an empty message, or to the left of it,
    /// and stands at the bottom; anywhere else the caret is in a search field. `mark`, `window`: the same coordinates.
    public static func telegramField(mark: CGRect, window: CGRect) -> CGRect? {
        guard window.contains(CGPoint(x: mark.midX, y: mark.midY)), window.maxY - mark.maxY < min(260, window.height * 0.4) else { return nil }
        return CGRect(x: mark.minX, y: mark.minY - 8, width: window.maxX - mark.minX, height: window.maxY - mark.minY + 8)
    }

    /// The mark alone proves no place: since it came the caret may have gone to a search, a dialog or the passcode, and the list of the chats may have grown over it; or another app
    /// left it there. So what was typed must stand on its line and begin at it or to the left of it; a password shows dots there. The lines above; nil: not proven, nothing is read.
    /// - width: of the window. The chat's details may stand at its right as a third column, up to 392 pt wide and never where the chat would get less than 380 (`window.style` of tdesktop):
    ///   what begins there is not the talk. Whether they are open is not known, so that short answers of one's own at the right edge may be lost.
    public static func above(_ mark: CGRect, typed: String, read: [Reading], width: CGFloat) -> [Reading]? {
        guard read.contains(where: { $0.box.minY < mark.maxY && $0.box.maxY > mark.minY && $0.box.minX <= mark.minX + 12 && shows($0.text, typed) }) else { return nil }
        let details = width >= 380 + 292 ? width - 392 : .infinity
        return read.filter { $0.box.maxY <= mark.minY && $0.box.minX < details }
    }

    /// Fewer letters than three may stand anywhere.
    public static func findable(_ typed: String) -> Bool { letters(typed).count >= 3 }

    /// The line is a part of what was typed, or has the end of it; the picture may be up to three letters behind.
    private static func shows(_ line: String, _ typed: String) -> Bool {
        let line = letters(line), typed = letters(typed)
        guard line.count >= 3 else { return false }
        return typed.contains(line) || (0...3).contains { typed.count >= $0 + 3 && line.contains(typed.dropLast($0).suffix(6)) }
    }

    private static func letters(_ text: String) -> String { text.lowercased().replacingOccurrences(of: "ё", with: "е").filter(\.isLetter) }

    /// The block for the prompt, the end of it when it is long. `chat`: only the column was read; there a line loses its time, and a reply of one or two words counts.
    public static func sift(_ read: [Reading], typed: String, chat: Bool, limit: Int = limit) -> String? {
        let kept = read.compactMap { reading -> String? in
            let line = reading.text.trimmingCharacters(in: .whitespaces)
            let text = chat ? withoutTime(line) : line
            guard reading.confidence > 0.4, text.count >= (chat ? 2 : 3), !typed.contains(text), looksLikeProse(text, short: chat) else { return nil }
            return text
        }
        guard !kept.isEmpty, var block = SecretScrubber.scrub(kept.joined(separator: "\n")) else { return nil }
        if block.count > limit {
            block = String(block.suffix(limit))
            if let line = block.firstIndex(of: "\n") { block = String(block[block.index(after: line)...]) }
        }
        block = block.trimmingCharacters(in: .whitespacesAndNewlines)
        return block.isEmpty ? nil : block
    }

    /// No labels: a base model reads a label as text to imitate, and a block before the typed text as the document it goes on with.
    public static func prompt(block: String, typed: String) -> String { block + "\n\n" + CompletionPrompt.tail(of: typed) }

    /// A chat prints the time at a bubble's end, and the read marks after it: «до встречи 19:47 //».
    static func withoutTime(_ line: String) -> String {
        line.replacingOccurrences(of: #"\s*\b\d{1,2}:\d{2}(\s*[AaPpРрАа]?[MmМм])?(\s*[/\\vVwW✓✔]{1,3})?\s*$"#, with: "", options: .regularExpression)
    }

    /// Words of a conversation or a document, not paths, commands and marks of an interface.
    static func looksLikeProse(_ line: String, short: Bool) -> Bool {
        if line.contains("%") || line.contains("$ ") || line.contains("./") || line.contains("~/") || line.contains("://") { return false }
        let letters = line.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        guard letters * 2 >= line.count, short || line.split(separator: " ").count >= 3 else { return false }
        return line.rangeOfCharacter(from: .lowercaseLetters) != nil
    }

    /// Which of the app's windows is the one in focus: by its frame, by its title as well when two stand on one frame. Without an answer from the app the only one with the caret in it.
    /// nil when that is not exactly one: another window's text must never reach the prompt.
    public static func focusedWindow(among windows: [Window], focused: Window?, caret: CGRect?) -> Int? {
        var hits: [Int] = []
        if let focused {
            let framed = windows.indices.filter {
                let frame = windows[$0].frame
                return frame.insetBy(dx: -2, dy: -2).contains(focused.frame) && focused.frame.insetBy(dx: -2, dy: -2).contains(frame)
            }
            let titled = focused.title == nil ? [] : framed.filter { windows[$0].title == focused.title }
            hits = titled.isEmpty ? framed : titled
        }
        if hits.isEmpty, focused == nil, let caret {
            hits = windows.indices.filter { windows[$0].frame.contains(CGPoint(x: caret.midX, y: caret.midY)) }
        }
        return hits.count == 1 ? hits[0] : nil
    }
}
