import Decisions
import ServiceManagement
import SwiftUI
import Workbench

/// The panel under the menu bar icon: everything TypeTune shows.
struct Panel: View {
    enum Page { case main, settings, journal, exclusions, access }

    @ObservedObject var session: WorkbenchSession
    @ObservedObject var mode: SystemMode
    /// Written out: the Command Line Tools have no plugin for the `@State` macro.
    private let shown = State(initialValue: Page.main)
    private var page: Page {
        get { shown.wrappedValue }
        nonmutating set { shown.wrappedValue = newValue }
    }

    var body: some View {
        // `WhyLog` is not published: read once a second while the panel is open.
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            PanelBody {
                switch page {
                case .main:
                    MainPage(board: board, open: { page = $0 }, quit: { NSApp.terminate(nil) })
                case .settings:
                    PageTitle(title: "Настройки") { page = .main }
                    SettingsPage(functions: mode.functions(), memory: memory, excluded: mode.excludedApps.count,
                                 ready: !mode.readiness.items.contains { $0.state == .problem }, open: { page = $0 })
                case .journal:
                    PageTitle(title: "Почему не исправлено") { page = .main }
                    JournalPage(entries: mode.why.entries)
                case .exclusions:
                    PageTitle(title: "Где не исправлять") { page = .settings }
                    ExclusionsPage(apps: mode.excludedApps.map { app in (app.name, { mode.restoreApp(app.bundle) }) })
                case .access:
                    PageTitle(title: "Доступ и модель") { page = .settings }
                    AccessPage(readiness: mode.readiness, perform: mode.perform) { ModelSection(session: session) }
                }
            }
        }
        .environment(\.locale, Locale(identifier: "ru"))
    }

    private var board: Board {
        let state = mode.boardState(session)
        var board = Board(state: state, press: { press(state) }, pause: { session.pause($0) }, resume: session.resume)
        board.recent = Array(mode.why.entries.filter(\.done).prefix(3))
        board.power = mode.power.menuLine
        board.app = mode.lastApp.map { app in (app.name, Binding(get: { !mode.lastAppExcluded }, set: { _ in mode.toggleLastApp() })) }
        if let action = state.problem?.action {
            board.fix = (action.title, { mode.perform(action) })
        } else if state.problem?.check == .model {
            board.fix = ("Выбрать модель", { page = .access })
        }
        return board
    }

    private func press(_ state: BoardState) {
        switch state.power {
        case .paused: session.resume()
        // Another switcher runs: a press would only switch TypeTune off for good.
        case .blocked where session.switcher != nil: break
        case .blocked where session.model == nil: page = .access
        default: mode.setWorks(!mode.works)
        }
    }

    /// Decision 62: only while the owner's typing is recorded, or its file is still there.
    private var recording: [SettingSwitch] {
        guard mode.recorder != nil || TypingRecorder.exists else { return [] }
        let note = mode.recorder.map { "идёт до " + $0.until.formatted(.dateTime.day().month().hour().minute().locale(Locale(identifier: "ru_RU"))) } ?? "остановлена, файл на этом Mac"
        return [SettingSwitch(id: "Запись набора", note: note, isOn: Binding(get: { mode.recorder != nil }, set: mode.setRecording), clear: ("Удалить", mode.deleteRecording))]
    }

    private var memory: [SettingSwitch] {
        recording + [
            SettingSwitch(id: "Запускать вместе с Mac", isOn: Binding(get: { LoginItem.isOn }, set: LoginItem.set)),
            SettingSwitch(id: "История набора", note: "зашифрована, для продолжений",
                          isOn: Binding(get: { mode.typingHistory }, set: mode.setTypingHistory), clear: ("Очистить", mode.clearTypingHistory)),
            SettingSwitch(id: "Личный словарь", note: "слова, правку которых вы отменили",
                          isOn: Binding(get: { mode.personalDictionary }, set: mode.setPersonalDictionary), clear: ("Забыть", mode.forgetLearnedWords))
        ]
    }
}

/// The body of the panel around a page.
struct PanelBody<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        VStack(alignment: .leading, spacing: 13) { content }
            .font(.system(size: 13))
            .foregroundStyle(Look.ink)
            .padding(15)
            .frame(width: 332)
            .background(Look.down(Look.body), in: shape)
            .overlay { shape.strokeBorder(Look.down([Look.rim, Look.rim.opacity(0.35)]), lineWidth: 1).allowsHitTesting(false) }
    }
}

extension SystemMode {
    /// The app the owner typed in last is excluded.
    var lastAppExcluded: Bool { lastApp != nil && !canExcludeLast }

    func toggleLastApp() {
        guard let app = lastApp else { return }
        if canExcludeLast { excludeLastApp() } else { restoreApp(app.bundle) }
    }

    func boardState(_ session: WorkbenchSession) -> BoardState {
        BoardState(switchedOn: works, pause: session.pauseLine(), hasModel: session.model != nil, switcher: session.switcher,
                   readiness: readiness, app: lastApp?.name, excluded: lastAppExcluded, secureInput: secureInput)
    }

    fileprivate func functions() -> [SettingSwitch] {
        let resting = !power.allows(.typos)
        return [
            SettingSwitch(id: "Раскладка", isOn: Binding(get: { self.layoutFixes }, set: setLayoutFixes)),
            SettingSwitch(id: "Запятые", isOn: Binding(get: { self.keyCommas }, set: setKeyCommas)),
            SettingSwitch(id: "Тире и двоеточие", isOn: Binding(get: { self.keyMarks }, set: setKeyMarks), resting: !keyCommas),
            SettingSwitch(id: "Опечатки", isOn: Binding(get: { self.typoFixes }, set: setTypoFixes), resting: resting),
            SettingSwitch(id: "Заглавные", isOn: Binding(get: { self.capitals }, set: setCapitals)),
            SettingSwitch(id: "Типографика", isOn: Binding(get: { self.typography }, set: setTypography)),
            SettingSwitch(id: "Продолжение фразы", isOn: Binding(get: { self.inlineContinuations }, set: setInlineContinuations),
                          resting: !power.allows(.continuations)),
            SettingSwitch(id: "Продолжение сразу", note: "На пробу: не ждёт паузы в наборе", isOn: Binding(get: { self.offerFromKey }, set: setOfferFromKey), resting: !inlineContinuations),
            SettingSwitch(id: "Разговор с экрана", note: ScreenTalk.allowed ? "Telegram и Chrome" : "Нужна «Запись экрана»",
                          isOn: Binding(get: { ScreenTalk.isOn }, set: setScreenTalk), resting: !inlineContinuations)
        ]
    }
}

/// «Запускать вместе с Mac».
enum LoginItem {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ value: Bool) {
        do {
            if value { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            FileHandle.standardError.write(Data("TypeTune login item: \(error.localizedDescription)\n".utf8))
        }
        // Switched off in System Settings: only there it can be allowed again.
        if value, SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    /// On from the first start of this build; the owner's own choice is never repeated over.
    static func enableOnce(_ defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: "loginItem.v1") else { return }
        defaults.set(true, forKey: "loginItem.v1")
        set(true)
    }
}
