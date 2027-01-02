// Host exclusions and metadata checks adapted from KeyType's FocusedFieldReader
// (21df2cc1, MIT, Copyright (c) 2026 Xi Nai Lai). See ThirdPartyNotices.
// See also Cotabby's HostMarkedTextPolicy and SecureFieldDetector for the
// distinction between host composition, a protected role and a labelled secret.
import ApplicationServices
import Foundation

enum HostFieldPolicy {
    private static let excluded: Set<String> = [
        "com.apple.loginwindow", "com.apple.terminal", "com.googlecode.iterm2",
        "dev.warp.warp-stable", "com.mitchellh.ghostty", "com.mitchellh.ghostty.debug",
        "org.alacritty", "net.kovidgoyal.kitty", "com.github.wez.wezterm",
        // The windows of macOS that ask for a password: Secure Input comes on after their first keys. Names from their Info.plist (macOS 27.3), each with a
        // secure field of its own, or the authentication agent that shows one: an administrator's password, Touch ID, a server, a system dialog.
        "com.apple.securityagent", "com.apple.securityagenthelper.arm64", "com.apple.securityagenthelper.x86_64",
        "com.apple.localauthentication.uiagent", "com.apple.localauthenticationremoteservice", "com.apple.netauthagent",
        "com.apple.usernotificationcenter",
        "com.1password.1password", "com.apple.passwords", "com.bitwarden.desktop",
        // T5.1 review: ids known from the apps' own bundles: KeePassXC, Keychain Access, 1Password 7 and 6.
        "org.keepassxc.keepassxc", "com.apple.keychainaccess", "com.agilebits.onepassword7",
        "com.agilebits.onepassword-osx",
        "com.callpod.keepermac.lite", "com.dashlane.dashlane", "com.dashlane.dashlanephonefinal",
        "com.keepersecurity.passwordmanager", "com.lastpass.lastpass", "com.lastpass.lastpassmacdesktop",
        // Review 51: Proton Pass, NordPass, Enpass, MacPass, RoboForm, KeeWeb, Buttercup, as their Homebrew casks name them (RoboForm by two).
        "me.proton.pass.electron", "com.nordsec.nordpass", "in.sinew.enpass-desktop", "com.hicknhacksoftware.macpass", "com.sibersystems.roboformmac", "com.sibersystems.roboform",
        "net.antelle.keeweb", "pw.buttercup.desktop"
    ]

    static func canInspect(_ bundle: String) -> Bool { !excluded.contains(bundle.lowercased()) }

    // Terminals: commands, paths and passwords are typed there, and the text is often not readable.
    private static let terminals: Set<String> = [
        "com.apple.terminal", "com.googlecode.iterm2", "dev.warp.warp-stable", "com.mitchellh.ghostty",
        "com.mitchellh.ghostty.debug", "org.alacritty", "net.kovidgoyal.kitty", "com.github.wez.wezterm",
        "dev.herdr.app",
        // Review 2027-01-01 №17, as their Homebrew casks name them: Termius, Hyper, Tabby, Rio.
        "com.termius-dmg.mac", "co.zeit.hyper", "org.tabby", "com.raphaelamorim.rio"
    ]
    // Code editors: code is typed there; their text is read through AX or not edited at all.
    // Identifiers from Homebrew casks (Cursor: com.todesktop.230313mzl4w4u92; JetBrains IDEs share a prefix).
    private static let editors: Set<String> = [
        "com.microsoft.vscode", "com.microsoft.vscodeinsiders", "com.todesktop.230313mzl4w4u92", "com.vscodium",
        "com.exafunction.windsurf", "com.apple.dt.xcode", "com.google.android.studio", "com.sublimetext.4",
        "com.sublimetext.3", "dev.zed.zed", "dev.zed.zed-preview", "com.panic.nova", "com.barebones.bbedit",
        "org.vim.macvim", "org.gnu.emacs"
    ]

    static func isTerminal(_ bundle: String) -> Bool { terminals.contains(bundle.lowercased()) }

    /// Code editors only. Terminals follow the same rules as other apps (owner's decision 47); they differ only
    /// in that their text may not be readable, so the typed history stands in for it.
    static func isCodeHost(_ bundle: String) -> Bool {
        let id = bundle.lowercased()
        return editors.contains(id) || id.hasPrefix("com.jetbrains.")
    }

    /// Key edits: everywhere AX may look, and in terminals. Never the login window or a password manager.
    static func permitsKeys(_ bundle: String) -> Bool { canInspect(bundle) || isTerminal(bundle) }

    /// Decision 54, review №7: browsers by bundle id prefix (the Chromium ones are also told by `chromium`).
    private static let browsers = ["com.apple.safari", "org.mozilla.firefox", "com.google.chrome", "com.brave.browser",
                                   "com.microsoft.edgemac", "company.thebrowser.browser", "org.chromium.chromium",
                                   "com.operasoftware.opera", "com.vivaldi.vivaldi", "ru.yandex.desktop.yandex-browser"]

    /// A field outside a web area: open only in a toolbar (the address bar) of a browser or a Chromium/Electron app (no
    /// bubbles, dialogs, panels of its interface); in any other app any field. Safari and Firefox: not checked by a run.
    static func permitsSurface(chromium: Bool, bundle: String, inWebArea: Bool, inToolbar: Bool) -> Bool {
        if inWebArea { return true }
        guard chromium || isBrowser(bundle) else { return true }
        return inToolbar
    }

    static func isBrowser(_ bundle: String) -> Bool { browsers.contains(where: bundle.lowercased().hasPrefix) }

    private static let sensitive = [
        "парол", "одноразовый код", "код подтверждения", "код проверки", "код безопасности",
        "номер карты", "ключ api", "секретный ключ", "пин-код",
        "password", "passcode", "passphrase", "secure text", "api key", "api_key", "secret key",
        "master key", "security code", "verification code", "one-time code", "one time code",
        "card number", "credit card", "cvv", "cvc", "totp", "2fa"
    ]

    /// A label or description that names a secret (`sensitive`), by substring: «Введите пароль».
    static func sensitiveLabel(_ text: String) -> Bool {
        let lower = text.lowercased()
        return sensitive.contains(where: lower.contains)
    }

    private static let secretTokens: Set<String> = [
        "pass", "passwd", "password", "passcode", "passphrase", "pwd", "pword", "otp", "totp", "hotp", "pin", "cvv", "cvc", "2fa", "mfa"
    ]

    /// Decision 54 (review Е1): a DOM id or class names a secret field: `password`, `loginPassword`, `user-pwd`, `otp_code`,
    /// `pin`. By tokens (split at non-letters and at camel-case humps), not by substring: `compass`, `passenger`, `CodeMirror`,
    /// `pinned` are no secrets; a token starting with `парол` is. «code» alone is no mark (code editors): `otp`, `pin`,
    /// `verification`, `cvv` are.
    static func secretIdentifier(_ text: String) -> Bool {
        var tokens: [String] = [], current = ""
        var previous: Character?
        for character in text {
            let boundary = !(character.isLetter || character.isNumber) ||
                (character.isUppercase && previous?.isLowercase == true)
            if boundary, !current.isEmpty { tokens.append(current.lowercased()); current = "" }
            if character.isLetter || character.isNumber { current.append(character) }
            previous = character
        }
        if !current.isEmpty { tokens.append(current.lowercased()) }
        return tokens.contains { secretTokens.contains($0) || $0.hasPrefix("парол") || $0 == "verification" || $0 == "secret" }
    }

    // Do not request AXValue or a range of text until these gates have passed.
    static func permits(read: (String) -> (AXError, CFTypeRef?)) -> Bool {
        // The DOM names of a web field (Chrome gives them): id and classes, read before any text.
        for key in ["AXDOMIdentifier", "AXDOMClassList"] {
            let (status, raw) = read(key)
            guard status == .success, let raw else { continue }
            let names: [String] = (raw as? [String]) ?? (raw as? String).map { [$0] } ?? []
            if names.contains(where: secretIdentifier) { return false }
        }
        // `AXExpanded` is no reason to refuse (decisions 34 and 54): a search box has its list open all the time one types in it.
        for key in ["AXProtectedContent", "AXTextInputMarkedRange", "AXMarkedTextRange"] {
            let (status, raw) = read(key)
            if status == .attributeUnsupported || status == .noValue { continue }
            guard status == .success, let raw else { return false }
            if key == "AXProtectedContent" {
                guard raw as? Bool == false else { return false }
            } else {
                var range = CFRange()
                guard CFGetTypeID(raw) == AXValueGetTypeID(),
                      AXValueGetValue(raw as! AXValue, .cfRange, &range),
                      range.length == 0 else { return false }
            }
        }
        for key in [kAXRoleDescriptionAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute] {
            let (status, raw) = read(key)
            // NSTextView can return AXError.failure for an absent description.
            if status == .attributeUnsupported || status == .noValue ||
                (status == .failure && key == kAXDescriptionAttribute) { continue }
            guard status == .success, let text = (raw as? String)?.lowercased(),
                  !sensitive.contains(where: text.contains) else { return false }
        }
        return true
    }
}
