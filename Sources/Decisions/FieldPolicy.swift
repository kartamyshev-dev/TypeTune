import Foundation

public struct FieldPolicy {
    public let allowed: Bool

    public init(enabled: Bool, trusted: Bool, paused: Bool, conflict: Bool, secureInput: Bool) {
        allowed = enabled && trusted && !paused && !conflict && !secureInput
    }

    public func permits(role: String, subrole: String?) -> Bool {
        guard allowed, ["AXTextField", "AXTextArea", "AXComboBox"].contains(role) else { return false }
        return subrole == nil || ["AXSearchField", "AXStandardTextField", "AXTextField"].contains(subrole)
    }

    public func keepFocusNotifications(observed: Int32?, frontmost: Int32?) -> Bool {
        guard allowed, let observed, observed > 0 else { return false }
        return frontmost == observed
    }
}

public enum FieldCadence {
    public static let pollMilliseconds = 180
    public static let notificationMilliseconds = 8
}

/// What is left of the old edit type (removed in T9.2): the line the caret is on, the text after the last line break. The name
/// stays so that the files of the input path that call it are not touched.
public enum FieldEdit {
    public static func currentLine(in text: String) -> String {
        String(text.reversed().prefix(while: { !$0.isNewline }).reversed())
    }
}
