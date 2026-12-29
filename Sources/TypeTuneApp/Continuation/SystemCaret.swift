import AppKit

/// Decision 64: where one types in an app that tells nothing of its caret (Herdr, Telegram). At every return to a text field and at every change of the layout macOS puts its
/// language mark at the caret; the window of that mark is in the window list, shown or not, and its frame needs no permission. The app answers macOS for it as for
/// an input method. The mark does not follow the typing: it tells the line, not the column, and after a click into another pane the line of the one before until the next mark.
@MainActor
final class SystemCaret {
    private static let owner = "CursorUIViewService"
    /// Until the mark of the app that came to the front is there (seen within 0.1 s, 2026-12-28).
    private static let settle: TimeInterval = 0.4

    private var seen: [Int: CGRect] = [:]
    /// By app: a return to it may leave its mark where it was.
    private var marks: [pid_t: (line: CGRect, window: CGRect?)] = [:]
    private var observer: (any NSObjectProtocol)?

    init() {
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.settle) {
                MainActor.assumeIsolated { self?.look() }
            }
        }
    }

    deinit { if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) } }

    /// The caret's line at the last mark in this app (AX coordinates); nil: none was seen.
    func line(pid: pid_t, in window: CGRect) -> CGRect? {
        look()
        guard let mark = marks[pid]?.line, window.contains(CGPoint(x: mark.midX, y: mark.midY)) else { return nil }
        return mark
    }

    /// The same line, only while the app's front window stands where it stood when the mark came: a window moved since then has its caret elsewhere.
    func place(pid: pid_t) -> (line: CGRect, window: CGRect)? {
        look()
        guard let mark = marks[pid], let window = mark.window, window.contains(CGPoint(x: mark.line.midX, y: mark.line.midY)),
              Self.window(of: pid, in: CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []) == window else { return nil }
        return (mark.line, window)
    }

    private static func window(of pid: pid_t, in list: [[String: Any]]) -> CGRect? {
        for window in list where window[kCGWindowOwnerPID as String] as? Int32 == pid && window[kCGWindowLayer as String] as? Int == 0 && window[kCGWindowIsOnscreen as String] as? Bool == true {
            guard let bounds = window[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds), frame.width > 200, frame.height > 150 else { continue }
            return frame
        }
        return nil
    }

    private func look() {
        guard let front = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
        let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        var now: [Int: CGRect] = [:]
        for window in list where window[kCGWindowOwnerName as String] as? String == Self.owner {
            guard let id = window[kCGWindowNumber as String] as? Int, let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { continue }
            now[id] = ContinuationLayout.caretLine(ofMark: frame)
        }
        // A mark that is new or has moved since the last look belongs to the app in front.
        let newest = now.filter { seen[$0.key] != $0.value }.max { $0.key < $1.key }?.value
        if let newest { marks[front] = (newest, Self.window(of: front, in: list)) }
        seen = now
    }
}
