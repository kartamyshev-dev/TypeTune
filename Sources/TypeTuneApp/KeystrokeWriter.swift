import Carbon
import CoreGraphics
import Decisions

/// Marks in `eventSourceUserData`: the high half names the kind, the low half carries the
/// barrier generation (own edit) or the id of a held event (replay).
enum KeystrokeTag: Equatable {
    case own(UInt32), replay(UInt32)

    private static let ownMark: Int64 = 0x5454_4F57 // "TTOW"
    private static let replayMark: Int64 = 0x5454_5250 // "TTRP"

    init?(_ value: Int64) {
        let id = UInt32(truncatingIfNeeded: value)
        switch value >> 32 {
        case Self.ownMark: self = .own(id)
        case Self.replayMark: self = .replay(id)
        default: return nil
        }
    }

    var value: Int64 {
        switch self {
        case .own(let id): Self.ownMark << 32 | Int64(id)
        case .replay(let id): Self.replayMark << 32 | Int64(id)
        }
    }
}

/// Characters of one keyboard layout by key code, Shift and Caps Lock. Built on the main thread.
struct LayoutTable: Sendable {
    let id: String
    private let characters: [UInt16: Character]

    private static func slot(_ code: UInt16, _ modifiers: KeyModifiers) -> UInt16 {
        code & 0x7F | (modifiers.contains(.shift) ? 0x80 : 0) | (modifiers.contains(.capsLock) ? 0x100 : 0)
    }

    func character(code: UInt16, modifiers: KeyModifiers) -> Character? {
        guard modifiers.isDisjoint(with: .shortcut), code < 0x80 else { return nil }
        return characters[Self.slot(code, modifiers)]
    }

    @MainActor
    private init?(_ source: TISInputSource) {
        guard let idValue = TISGetInputSourceProperty(source, kTISPropertyInputSourceID),
              let dataValue = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        id = Unmanaged<CFString>.fromOpaque(idValue).takeUnretainedValue() as String
        let data = Unmanaged<CFData>.fromOpaque(dataValue).takeUnretainedValue()
        guard CFDataGetLength(data) >= MemoryLayout<UCKeyboardLayout>.size, let bytes = CFDataGetBytePtr(data) else {
            return nil
        }
        let keyboard = UInt32(LMGetKbdType())
        var table: [UInt16: Character] = [:]
        withExtendedLifetime(data) {
            let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
            for modifiers: KeyModifiers in [[], .shift, .capsLock, [.shift, .capsLock]] {
                let state = (modifiers.contains(.shift) ? UInt32(shiftKey >> 8) : 0) |
                    (modifiers.contains(.capsLock) ? UInt32(alphaLock >> 8) : 0)
                for code in UInt16(0)..<0x80 {
                    var dead: UInt32 = 0
                    var count = 0
                    var units = [UniChar](repeating: 0, count: 4)
                    guard UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), state, keyboard,
                                         OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &count, &units) == noErr,
                          count > 0 else { continue }
                    let text = String(utf16CodeUnits: units, count: count)
                    guard text.count == 1, let character = text.first,
                          !character.unicodeScalars.contains(where: {
                              $0.properties.generalCategory == .control || (0xF700...0xF8FF).contains($0.value)
                          }) else { continue }
                    table[Self.slot(code, modifiers)] = character
                }
            }
        }
        characters = table
    }

    @MainActor
    static func current() -> LayoutTable? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return nil }
        return LayoutTable(source)
    }

    /// Selects the source and returns its table only after the current source has become it.
    @MainActor
    static func select(_ id: String) -> LayoutTable? {
        let filter = [kTISPropertyInputSourceID as String: id] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource],
              let source = list.first, TISSelectInputSource(source) == noErr else { return nil }
        for _ in 0..<40 {
            if let table = current(), table.id == id { return table }
            usleep(5_000)
        }
        return nil
    }
}

/// Posts at the session tap point, where our own KeyTap sees every event before the app.
/// Our events carry explicit flags, so a modifier the user holds cannot turn Backspace into a command.
enum KeystrokeWriter {
    private static let backspace: CGKeyCode = 51
    private static let left: CGKeyCode = 123, right: CGKeyCode = 124

    /// Checked right before an edit is accepted; the edit is then posted in the same call chain.
    static var canPost: Bool {
        CGPreflightPostEventAccess() && !IsSecureEventInputEnabled() && CGEventSource.flagsState(.combinedSessionState)
            .isDisjoint(with: [.maskCommand, .maskControl, .maskAlternate])
    }

    /// Left×skip, Backspace×deleteCount, Unicode fragments, Right×skip. Returns the number of events posted.
    @discardableResult
    static func post(_ edit: KeystrokeEdit, generation: UInt32) -> Int {
        guard let source = CGEventSource(stateID: .privateState) else { return 0 }
        // Everything is made first: a part of an edit must not be posted.
        var events: [CGEvent] = []
        for press in edit.presses {
            for down in [true, false] {
                let code = switch press { case .left: left; case .right: right; case .backspace: backspace; case .text: CGKeyCode(0) }
                guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return 0 }
                switch press {
                case .text(let text):
                    var units = Array(text.utf16)
                    event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
                    event.flags = []
                // Arrows carry the flags macOS gives them; nothing else carries any.
                case .left, .right: event.flags = [.maskSecondaryFn, .maskNumericPad]
                case .backspace: event.flags = []
                }
                events.append(event)
            }
        }
        for event in events {
            event.setIntegerValueField(.eventSourceUserData, value: KeystrokeTag.own(generation).value)
            event.post(tap: .cgSessionEventTap)
        }
        return events.count
    }

    /// A held key rebuilt from its key code.
    /// - character: what it types: by the current layout, or for the owner's sign by the one it was typed in.
    static func replay(_ key: EditBarrier<CGEvent>.Key, id: UInt32, character: Character?) {
        let original = key.event
        guard key.kind != .flagsChanged, let source = CGEventSource(stateID: .privateState),
              let event = CGEvent(keyboardEventSource: source, virtualKey: key.code, keyDown: key.kind == .keyDown)
        else { return release(key, id: id) }
        event.flags = original.flags
        for field in [CGEventField.keyboardEventAutorepeat, .keyboardEventKeyboardType] {
            event.setIntegerValueField(field, value: original.getIntegerValueField(field))
        }
        // An explicit string does not depend on when the app learns about the new layout.
        if let character {
            var units = Array(String(character).utf16)
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
        }
        event.setIntegerValueField(.eventSourceUserData, value: KeystrokeTag.replay(id).value)
        event.post(tap: .cgSessionEventTap)
    }

    /// A held key exactly as typed.
    static func release(_ key: EditBarrier<CGEvent>.Key, id: UInt32) {
        key.event.setIntegerValueField(.eventSourceUserData, value: KeystrokeTag.replay(id).value)
        key.event.post(tap: .cgSessionEventTap)
    }
}
