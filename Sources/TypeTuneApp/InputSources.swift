import Carbon

@MainActor
enum InputSources {
    struct Source: Equatable {
        let id: String
        let language: String
    }

    private struct Layout {
        let source: Source
        let input: TISInputSource

        init?(_ input: TISInputSource) {
            guard let property = TISGetInputSourceProperty(input, kTISPropertyInputSourceID) else { return nil }
            let id = Unmanaged<CFString>.fromOpaque(property).takeUnretainedValue() as String
            let language: String
            switch id {
            case "com.apple.keylayout.ABC", "com.apple.keylayout.US": language = "en"
            case "com.apple.keylayout.Russian", "com.apple.keylayout.RussianWin": language = "ru"
            default: return nil
            }
            self.input = input
            self.source = Source(id: id, language: language)
        }

        var selectable: Bool {
            func flag(_ key: CFString) -> Bool {
                guard let value = TISGetInputSourceProperty(input, key) else { return false }
                return CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(value).takeUnretainedValue())
            }
            return flag(kTISPropertyInputSourceIsEnabled) && flag(kTISPropertyInputSourceIsSelectCapable)
        }

        func characters(keyboard: UInt32) -> [Unicode.Scalar]? {
            guard let property = TISGetInputSourceProperty(input, kTISPropertyUnicodeKeyLayoutData) else {
                return nil
            }
            let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
            guard CFDataGetLength(data) >= MemoryLayout<UCKeyboardLayout>.size,
                  let bytes = CFDataGetBytePtr(data) else { return nil }
            return withExtendedLifetime(data) {
                let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
                let iso = KBGetLayoutType(Int16(keyboard)) == kKeyboardISO
                var result: [Unicode.Scalar] = []
                for modifiers in [0, UInt32(shiftKey >> 8)] {
                    // Printable main-keyboard positions only. The extra ISO key
                    // can duplicate a glyph on an ANSI keyboard.
                    for code in kVK_ANSI_A...kVK_ANSI_Grave {
                        if [kVK_Return, kVK_Tab, kVK_Space].contains(code) || (code == kVK_ISO_Section && !iso) {
                            continue
                        }
                        var state: UInt32 = 0
                        var count = 0
                        var unit: UniChar = 0
                        guard UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown), modifiers,
                                             keyboard, OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                             &state, 1, &count, &unit) == noErr,
                              count == 1, let scalar = Unicode.Scalar(unit), unit >= 32 else { return nil }
                        result.append(scalar)
                    }
                }
                return result
            }
        }
    }

    static func current() -> Source? {
        guard let input = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return nil }
        return Layout(input)?.source
    }

    private static func pair(for source: Source, preferredID: String?) -> (from: Layout, to: Layout)? {
        guard let enabled = TISCreateInputSourceList(nil, false)?.takeRetainedValue() as? [TISInputSource]
        else { return nil }
        let layouts = enabled.compactMap(Layout.init).filter(\.selectable)
        guard let from = layouts.first(where: { $0.source == source }),
              let to = layouts.first(where: {
                  $0.source.language != source.language && (preferredID == nil || $0.source.id == preferredID)
              }) else { return nil }
        return (from, to)
    }

    static func target(for source: Source, preferredID: String?) -> Source? {
        pair(for: source, preferredID: preferredID)?.to.source
    }

    static func alternate(for word: String, from source: Source, preferredID: String?) -> String? {
        let keyboard = UInt32(LMGetKbdType())
        guard let pair = pair(for: source, preferredID: preferredID),
              let from = pair.from.characters(keyboard: keyboard),
              let to = pair.to.characters(keyboard: keyboard) else { return nil }
        var mapping: [Unicode.Scalar: Unicode.Scalar] = [:]
        var ambiguous: Set<Unicode.Scalar> = []
        for (original, replacement) in zip(from, to) {
            if let prior = mapping[original], prior != replacement { ambiguous.insert(original) }
            mapping[original] = replacement
        }
        // Compare scalars exactly (K and K are distinct) and preserve compound graphemes.
        var result = ""
        for character in word {
            guard character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first else {
                result.append(character)
                continue
            }
            guard !ambiguous.contains(scalar) else { return nil }
            result.unicodeScalars.append(mapping[scalar] ?? scalar)
        }
        return result
    }

}
