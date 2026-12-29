// Adapted from KeyType, TextInsertion.swift, revision 21df2cc1f5271d3712d567e3c2491ac09174caf3.
// Copyright (c) 2026 Xi Nai Lai. MIT, see ThirdPartyNotices/KeyType-LICENSE.txt.
import ApplicationServices
import Foundation

enum CGEventKeystrokeSynthesizer {
    // The caller supplies the already verified field. Never resolve a new target here.
    static func selectTextRange(in field: AXUIElement, location: Int, length: Int) -> Bool {
        var range = CFRange(location: location, length: length)
        guard let value = AXValueCreate(.cfRange, &range) else { return false }
        let result = AXUIElementSetAttributeValue(
            field,
            kAXSelectedTextRangeAttribute as CFString,
            value
        )
        return result == .success
    }

    static func events(for string: String) -> [CGEvent]? {
        guard (1...20).contains(string.utf16.count), string.rangeOfCharacter(from: .controlCharacters) == nil,
              let source = CGEventSource(stateID: .combinedSessionState) else { return nil }
        var utf16 = Array(string.utf16)
        var events = [CGEvent]()
        for keyDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: keyDown) else { return nil }
            event.flags = []
            event.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16)
            events.append(event)
        }
        return events
    }

    // Prepare the whole pair before checking the selection one last time.
    static func type(_ string: String, to pid: pid_t, ifSelected: () -> Bool) -> Bool {
        guard pid > 0, let events = events(for: string), ifSelected(),
              CGEventSource.flagsState(.combinedSessionState)
                .intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]).isEmpty
        else { return false }
        for event in events { event.postToPid(pid) }
        return true
    }
}
