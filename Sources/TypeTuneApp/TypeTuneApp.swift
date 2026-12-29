import AppKit
import Combine
import Decisions
import Workbench

/// No windows and no Dock icon (`LSUIElement`): the icon in the menu bar and its panel.
@main
enum TypeTuneApp {
    @MainActor static func main() {
        let app = NSApplication.shared, delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    let session = WorkbenchSession()
    lazy var mode = SystemMode(session: session)
    let chromium = ChromiumAccessController()
    private var panel: StatusPanel?
    private var termination: DispatchSourceSignal?
    private var changes: AnyCancellable?
    func applicationDidFinishLaunching(_ notification: Notification) {
        if case .duplicate = SwitcherConflict.current() { NSApp.terminate(nil); return }
        // T9.1: models live in Application Support (the sandbox folder under TYPETUNE_SANDBOX, where the owner's choice is
        // not read). The first start with an empty store copies one model in from `<bundle>/../../.models`, if there is one.
        let environment = ProcessInfo.processInfo.environment
        let sandboxed = environment["TYPETUNE_SANDBOX"] != nil
        let store = ModelStore.location(environment: environment, home: FileManager.default.homeDirectoryForCurrentUser)
            .map(ModelStore.init(root:))
        session.useStore(store, defaults: sandboxed ? nil : .standard)
        if store != nil { session.migrateModels(from: ModelStore.developmentDirectory(bundle: Bundle.main.bundleURL)) }
        mode.start()
        let source = session.model.map { url in
            store.map { url.path.hasPrefix($0.root.path + "/") } == true ? "store" : "other"
        } ?? "none"
        FileHandle.standardError.write(Data("TypeTune model: source=\(source) path=\(session.model?.path ?? "-")\n".utf8))
        chromium.suspended = { [weak self] in
            guard let self else { return false }
            return self.session.isPaused || !self.mode.works
        }
        chromium.start()
        changes = mode.$enabled.combineLatest(mode.$automaticCorrections, session.$isPaused).dropFirst().receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.chromium.refresh() }
        let panel = StatusPanel(session: session, mode: mode)
        self.panel = panel
        if sandboxed {
            panel.open(pinned: true)
        } else {
            LoginItem.enableOnce()
            ScreenTalk.start()
            // The first start, or a right was taken away: the panel says what to do. A moment later the icon has its place.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in
                if mode.boardState(session).problem != nil { panel.open() }
            }
        }
        // SIGTERM (a deploy, a check run) is a quit: what was switched on in other apps is put back (decision 54).
        signal(SIGTERM, SIG_IGN)
        let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        termSource.setEventHandler { NSApp.terminate(nil) }
        termSource.resume()
        termination = termSource
    }
    /// Opened again from Spotlight or Finder: the way in when the menu bar has no room for the icon.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        panel?.open()
        return false
    }
    func applicationWillTerminate(_ notification: Notification) {
        chromium.stop()
        mode.stop()
        session.shutdown()
    }
}
