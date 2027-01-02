/// Decision 58: the keys are the ground of every edit, in every app. What was typed since the last click, arrow, shortcut or Enter is
/// known from the keys themselves; the field's own text, where the app gives it, only confirms it. So an app that does not answer
/// for its field (Telegram, an Electron app, a program with controls of its own) is edited too. Closed are secret fields, the controls
/// that hold no text, and what the owner excluded.
public enum BlindField {
    /// What the app in front answers for its focused element.
    public enum Focus: Sendable, Equatable {
        /// It has none, or gave no answer.
        case silent
        /// `gives`: its text could be read.
        case element(role: String?, subrole: String?, editable: Bool?, enabled: Bool?, gives: Bool = false)
    }

    /// Keys typed here choose, scroll or press, and are no text.
    private static let controls: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXRadioGroup", "AXPopUpButton", "AXMenuButton", "AXMenu", "AXMenuBar", "AXMenuItem",
        "AXMenuBarItem", "AXSlider", "AXIncrementor", "AXStepper", "AXOutline", "AXTable", "AXList", "AXBrowser", "AXRow", "AXColumn",
        "AXImage", "AXTabGroup", "AXToolbar", "AXScrollBar", "AXLink", "AXDisclosureTriangle", "AXColorWell", "AXStaticText"
    ]
    /// Apps that answer for every text field they have: silence there means there is none.
    private static let silent: Set<String> = ["com.apple.finder", "com.apple.dock"]
    /// Windows into another computer: its password fields are not known here. Names from the apps' own bundles and Homebrew casks.
    private static let remote: Set<String> = [
        "com.apple.screensharing", "com.apple.remotedesktop", "com.apple.screencontinuity", "com.microsoft.rdc.macos", "com.microsoft.rdc.osx.beta",
        "com.parallels.desktop.console", "com.vmware.fusion", "com.utmapp.utm", "org.virtualbox.app.virtualboxvm", "com.teamviewer.teamviewer",
        "com.philandro.anydesk", "com.carriez.rustdesk", "com.p5sys.jump.mac.viewer", "com.realvnc.vncviewer", "com.citrix.receiver.icaviewer.mac",
        "com.nomachine.nxdock", "tv.parsec.www", "com.splashtop.stb.macosx", "com.moonlight-stream.moonlight", "com.lemonmojo.royaltsx.app",
        "com.tigervnc.tigervnc"
    ]

    /// What is typed there is typed on another computer: not corrected, not recorded.
    public static func isRemote(_ bundle: String) -> Bool { remote.contains(bundle.lowercased()) }
    private static func isClosed(_ bundle: String) -> Bool { silent.contains(bundle.lowercased()) || isRemote(bundle) }

    /// - browserInterface: the element is in a browser's or an Electron app's own interface, outside the page and the address bar.
    public static func permits(_ focus: Focus, bundle: String, browserInterface: Bool = false) -> Bool {
        switch focus {
        case .silent: return !isClosed(bundle)
        case .element(let role, let subrole, let editable, let enabled, let gives):
            // Its text is there and was refused for a reason (a sheet, a bubble): not taken by the back door.
            if gives || isClosed(bundle) { return false }
            if role == "AXSecureTextField" || subrole == "AXSecureTextField" { return false }
            if browserInterface || editable == false || enabled == false { return false }
            guard let role else { return true }
            // The page itself, with no field in it focused.
            if role == "AXWebArea" { return editable == true }
            return !controls.contains(role)
        }
    }
}
