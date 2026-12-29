import ApplicationServices
import Foundation

func checkHostFields() {
    func permits(_ fixture: [String: CFTypeRef] = [:], failing: String? = nil) -> Bool {
        HostFieldPolicy.permits { key in
            precondition(!["AXValue", "AXSelectedText", "AXStringForRange"].contains(key))
            if key == failing { return (.cannotComplete, nil) }
            if let value = fixture[key] { return (.success, value) }
            return (.attributeUnsupported, nil)
        }
    }
    precondition(permits())
    for id in ["com.apple.Passwords", "com.bitwarden.desktop", "com.mitchellh.ghostty", "com.apple.Terminal",
               "org.keepassxc.keepassxc", "com.apple.keychainaccess", "com.agilebits.onepassword7",
               "com.agilebits.onepassword-osx"] {
        precondition(!HostFieldPolicy.canInspect(id))
    }
    // Review 51: more password managers, by their Homebrew casks.
    for id in ["me.proton.pass.electron", "com.nordsec.nordpass", "in.sinew.Enpass-Desktop", "com.hicknhacksoftware.MacPass", "com.sibersystems.RoboFormMac", "com.SiberSystems.RoboForm",
               "net.antelle.keeweb", "pw.buttercup.desktop"] {
        precondition(!HostFieldPolicy.canInspect(id) && !HostFieldPolicy.permitsKeys(id), id)
    }
    // The windows of macOS that ask for a password (names from their Info.plist, macOS 27.3): closed as a whole, also as the owner of the keys
    // over another app (`FieldPosition.focusOwner`).
    for id in ["com.apple.SecurityAgent", "com.apple.SecurityAgentHelper.arm64", "com.apple.SecurityAgentHelper.x86_64",
               "com.apple.LocalAuthentication.UIAgent", "com.apple.LocalAuthenticationRemoteService", "com.apple.NetAuthAgent",
               "com.apple.UserNotificationCenter", "com.apple.loginwindow"] {
        precondition(!HostFieldPolicy.canInspect(id) && !HostFieldPolicy.permitsKeys(id), id)
    }
    precondition(HostFieldPolicy.permitsKeys("com.apple.Spotlight") && HostFieldPolicy.permitsKeys("com.apple.Terminal"))
    // Decision 54 (review №7): outside a web area a browser or an Electron app opens only a toolbar field (the address bar);
    // other apps: any field. A secret field stays out by its label and role (below).
    for id in ["com.apple.Safari", "com.apple.SafariTechnologyPreview", "org.mozilla.firefox",
               "org.mozilla.firefoxdeveloperedition", "com.brave.Browser.nightly", "com.google.Chrome.beta"] {
        precondition(!HostFieldPolicy.permitsSurface(chromium: false, bundle: id, inWebArea: false, inToolbar: false))
        precondition(HostFieldPolicy.permitsSurface(chromium: false, bundle: id, inWebArea: false, inToolbar: true))
        precondition(HostFieldPolicy.permitsSurface(chromium: false, bundle: id, inWebArea: true, inToolbar: false))
    }
    precondition(HostFieldPolicy.permitsSurface(chromium: false, bundle: "com.apple.TextEdit", inWebArea: false, inToolbar: false))
    precondition(HostFieldPolicy.permitsSurface(chromium: false, bundle: "com.apple.finder", inWebArea: false, inToolbar: true))
    precondition(!HostFieldPolicy.permitsSurface(chromium: true, bundle: "org.test.electron", inWebArea: false, inToolbar: false))
    precondition(HostFieldPolicy.permitsSurface(chromium: true, bundle: "org.test.electron", inWebArea: true, inToolbar: false))
    for attribute in ["AXTextInputMarkedRange", "AXMarkedTextRange"] {
        var active = CFRange(location: 13, length: 3)
        var empty = CFRange(location: 13, length: 0)
        precondition(!permits([attribute: AXValueCreate(.cfRange, &active)!]))
        precondition(permits([attribute: AXValueCreate(.cfRange, &empty)!]))
        precondition(!permits([attribute: "bad range" as CFString]))
        precondition(!permits(failing: attribute))
    }
    // Decision 54 (review Е1): a secret field with no secure role is told by its DOM names and its label.
    for name in ["password", "loginPassword", "user-pwd", "otp_code", "pin", "new_passphrase", "Пароль", "парольное-поле", "verification"] {
        precondition(HostFieldPolicy.secretIdentifier(name), name)
        precondition(!permits(["AXDOMIdentifier": name as CFString]), name)
        precondition(!permits(["AXDOMClassList": ["field", name] as CFArray]), name)
    }
    for name in ["compass", "passenger", "CodeMirror", "cm-content", "pinned", "line", "f1", "xterm-helper-textarea", "code", "lines"] {
        precondition(!HostFieldPolicy.secretIdentifier(name), name)
        precondition(permits(["AXDOMIdentifier": name as CFString]), name)
    }
    for label in ["Пароль", "Введите пароль", "Password", "Код подтверждения", "One-time code"] {
        precondition(HostFieldPolicy.sensitiveLabel(label), label)
    }
    precondition(!HostFieldPolicy.sensitiveLabel("Новое значение") && !HostFieldPolicy.sensitiveLabel("Одна строка"))
    precondition(!permits(["AXProtectedContent": kCFBooleanTrue!]))
    precondition(!permits(failing: "AXProtectedContent"))
    // Decisions 34 and 54: a field with its list open (Google's search box while one types) is corrected as any other. Only our suggestion
    // gives way to the list (`ContinuationAX.fieldHasList`).
    precondition(permits(["AXExpanded": kCFBooleanTrue!]) && permits(["AXExpanded": kCFBooleanFalse!]) && permits(failing: "AXExpanded"))
    precondition(permits(["AXProtectedContent": kCFBooleanFalse!, "AXDescription": "Поиск" as CFString]))
    for key in ["AXTitle", "AXRoleDescription", "AXDescription", "AXPlaceholderValue"] {
        for label in ["Введите пароль", "Код подтверждения", "Пароля", "One-time code", "Secure text field",
                      "API KEY", "Password", "Номер карты", "CVV", "passcode", "Verification Code"] {
            precondition(!permits([key: label as CFString]), "sensitive label: " + label)
        }
    }
    // Key edits without readable text: only in a listed terminal, any non-secret element there.
    for id in ["dev.herdr.app", "com.apple.Terminal", "com.googlecode.iterm2"] {
        // Decision 47: a terminal is not a code host; only its unreadable text is special.
        precondition(HostFieldPolicy.isTerminal(id) && !HostFieldPolicy.isCodeHost(id) && HostFieldPolicy.permitsKeys(id))
    }
    for id in ["com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "dev.zed.Zed-Preview", "com.jetbrains.WebStorm", "com.vscodium", "com.exafunction.windsurf",
               "com.apple.dt.Xcode", "com.google.android.studio", "com.sublimetext.4", "dev.zed.Zed", "com.panic.Nova",
               "com.barebones.bbedit", "org.vim.MacVim", "org.gnu.Emacs", "com.jetbrains.intellij", "com.jetbrains.pycharm.ce"] {
        precondition(HostFieldPolicy.isCodeHost(id) && !HostFieldPolicy.isTerminal(id), id)
    }
    for id in ["com.apple.Passwords", "com.bitwarden.desktop", "com.apple.loginwindow"] {
        precondition(!HostFieldPolicy.permitsKeys(id))
    }
    precondition(!HostFieldPolicy.isCodeHost("com.tdesktop.Telegram") && HostFieldPolicy.permitsKeys("com.tdesktop.Telegram"))
    print("Проверены защита до чтения текста, метки поля, ввод IME и подсказка редактора, поля для правки нажатиями")
}
