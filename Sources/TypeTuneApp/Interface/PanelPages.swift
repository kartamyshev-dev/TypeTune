import Decisions
import SwiftUI
import Workbench

/// What the main page shows and does: values and actions only, so that it can be drawn without the running app.
struct Board {
    let state: BoardState
    /// The last corrections, newest first.
    var recent: [WhyLog.Entry] = []
    /// The app the owner typed in last, and whether it is corrected there.
    var app: (name: String, fixes: Binding<Bool>)?
    /// What Low Power Mode or the heat pauses.
    var power: String?
    /// The button of a problem.
    var fix: (title: String, action: () -> Void)?
    let press: () -> Void
    let pause: (PausePolicy.Choice) -> Void
    let resume: () -> Void
}

struct MainPage: View {
    let board: Board
    let open: (Panel.Page) -> Void
    let quit: () -> Void

    var body: some View {
        let state = board.state, on = state.power == .on
        HStack(spacing: 15) {
            PowerKey(state: state, press: board.press)
            VStack(alignment: .leading, spacing: 3) {
                Text("TypeTune").font(.system(size: 19, weight: .semibold)).foregroundStyle(Look.title).accessibilityAddTraits(.isHeader)
                Text(on ? state.status : state.label).lineLimit(2)
                Group {
                    if !on {
                        Text(state.status)
                    } else if let power = board.power {
                        Text(power)
                    } else if let last = board.recent.first {
                        Text("Последняя правка в \(last.at, format: .dateTime.hour().minute())")
                    }
                }
                .font(.system(size: 12)).foregroundStyle(Look.soft)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        if let problem = state.problem { trouble(problem) }
        VStack(spacing: 0) {
            if let app = board.app { SwitchRow(item: SettingSwitch(id: "Исправлять в \(app.name)", isOn: app.fixes)) }
            HStack(spacing: 2) {
                Text("Пауза")
                Spacer(minLength: 8)
                if state.power == .paused {
                    Button(PausePolicy.resumeTitle, action: board.resume).buttonStyle(ChipStyle())
                } else {
                    pause("15 мин", .quarterHour)
                    pause("1 час", .hour)
                    pause("До завтра", .tomorrow)
                }
            }
            .padding(.trailing, -6)
            .row(38)
            .divided(board.app != nil)
        }
        .well()
        VStack(spacing: 0) {
            ForEach(board.recent) { entry in
                HStack {
                    Text(entry.text.prefix(1).uppercased() + entry.text.dropFirst()).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(entry.at, format: .dateTime.hour().minute()).monospacedDigit().foregroundStyle(Look.soft)
                }
                .row(32)
                .divided(entry.id != board.recent.first?.id)
                .accessibilityElement(children: .combine)
            }
            LinkRow(title: "Почему не исправлено") { open(.journal) }.divided(!board.recent.isEmpty)
        }
        .well()
        HStack {
            Button("Настройки") { open(.settings) }.buttonStyle(WordsStyle())
            Spacer()
            Button("Завершить", action: quit).buttonStyle(WordsStyle(color: Look.soft)).keyboardShortcut("q")
        }
        .padding(.horizontal, 4)
        .padding(.vertical, -5)
    }

    private func pause(_ title: String, _ choice: PausePolicy.Choice) -> some View {
        Button(title) { board.pause(choice) }.buttonStyle(ChipStyle(flat: true)).accessibilityLabel("Пауза: \(choice.menuTitle)")
    }

    private func trouble(_ item: Readiness.Item) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(item.title): \(item.status)").fontWeight(.semibold)
            if let hint = item.hint { Text(hint).font(.system(size: 12)).foregroundStyle(Look.soft) }
            if let fix = board.fix { Button(fix.title, action: fix.action).buttonStyle(ChipStyle()).padding(.top, 2) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(12)
        .well()
    }
}

/// The key itself: up with its mark lit while TypeTune works, down and dark while it does not. During a pause it ends the pause.
struct PowerKey: View {
    let state: BoardState
    let press: () -> Void

    var body: some View {
        Button(action: press) { Text(state.label) }
            .buttonStyle(Press(lit: state.power == .on))
            .accessibilityRepresentation {
                Toggle("TypeTune", isOn: Binding(get: { state.power == .on }, set: { _ in press() })).accessibilityHint(state.label)
            }
    }

    private struct Press: ButtonStyle {
        let lit: Bool
        func makeBody(configuration: Configuration) -> some View {
            Image(nsImage: NSImage(named: lit && !configuration.isPressed ? "KeyOn" : "KeyOff") ?? NSImage()).resizable().interpolation(.high)
                .frame(width: 104, height: 104)
                .shadow(color: .black.opacity(0.35), radius: 5, y: 4)
                .contentShape(Rectangle())
        }
    }
}

struct SettingSwitch: Identifiable {
    /// Its title and its name for VoiceOver and the driver.
    let id: String
    var note = ""
    let isOn: Binding<Bool>
    /// Low Power Mode or the heat pauses it.
    var resting = false
    /// Forgets what it kept.
    var clear: (title: String, action: () -> Void)?
}

struct SwitchRow: View {
    let item: SettingSwitch

    var body: some View {
        let plain = item.note.isEmpty
        VStack(alignment: .leading, spacing: 0) {
            Toggle(item.id, isOn: item.isOn).toggleStyle(LampSwitch(height: plain ? 36 : 24)).opacity(item.resting ? 0.5 : 1)
                .accessibilityRepresentation { Toggle(item.id, isOn: item.isOn).accessibilityHint(item.resting ? "На паузе" : item.note) }
            if !plain {
                HStack(spacing: 8) {
                    Text(item.note).font(Look.small).foregroundStyle(Look.soft).lineLimit(1)
                    Spacer(minLength: 0)
                    if let clear = item.clear {
                        Button(clear.title, action: clear.action).buttonStyle(.plain).font(Look.small).underline().foregroundStyle(Look.soft)
                    }
                }
            }
        }
        .padding(.vertical, plain ? 0 : 6)
        .row()
    }
}

/// A row that opens a page.
struct LinkRow: View {
    let title: String
    var note = ""
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Text(title)
                Spacer(minLength: 0)
                Text(note).foregroundStyle(Look.soft)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Look.soft).accessibilityHidden(true)
            }
            .row()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(note)
    }
}

/// A page's name and the way back.
struct PageTitle: View {
    let title: String
    let back: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: back) { Image(systemName: "chevron.left").font(.system(size: 14, weight: .semibold)).frame(width: 30, height: 30).contentShape(Rectangle()) }
                .buttonStyle(.plain).accessibilityLabel("Назад")
            Text(title).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
        }
        .padding(.leading, -6)
        .padding(.vertical, -3)
    }
}

struct SettingsPage: View {
    let functions: [SettingSwitch]
    let memory: [SettingSwitch]
    let excluded: Int
    let ready: Bool
    let open: (Panel.Page) -> Void

    var body: some View {
        rows(functions).well()
        VStack(spacing: 0) {
            rows(memory)
            LinkRow(title: "Где не исправлять", note: excluded == 0 ? "нигде" : "\(excluded)") { open(.exclusions) }.divided()
            LinkRow(title: "Доступ и модель", note: ready ? "всё готово" : "нужно внимание") { open(.access) }.divided()
        }
        .well()
        Text("⇧⇧ — вернуть раскладку, ⌥Z — отменить правку").font(Look.small).foregroundStyle(Look.soft).padding(.horizontal, 4)
    }

    private func rows(_ items: [SettingSwitch]) -> some View {
        VStack(spacing: 0) { ForEach(items) { SwitchRow(item: $0).divided($0.id != items.first?.id) } }
    }
}

/// «Почему не исправлено»: the last decisions by app and time, without the text.
struct JournalPage: View {
    let entries: [WhyLog.Entry]

    var body: some View {
        if entries.isEmpty {
            Text("Пока пусто. Наберите что-нибудь в любом приложении, и здесь появится, что исправлено и почему что-то осталось как есть.")
                .fixedSize(horizontal: false, vertical: true).padding(12).well()
        } else {
            ScrollView {
                VStack(spacing: 0) { ForEach(entries) { row($0).divided($0.id != entries.first?.id) } }
            }
            .frame(maxHeight: 440)
            .fixedSize(horizontal: false, vertical: true)
            .well()
        }
        Text("Ваш текст сюда не попадает.").font(Look.small).foregroundStyle(Look.soft).padding(.horizontal, 4)
    }

    private func row(_ entry: WhyLog.Entry) -> some View {
        HStack(spacing: 9) {
            Circle().fill(entry.done ? AnyShapeStyle(Look.down(Look.lampOn)) : AnyShapeStyle(.clear))
                .overlay { if !entry.done { Circle().strokeBorder(Look.soft, lineWidth: 1) } }
                .frame(width: 7, height: 7)
                .accessibilityLabel(entry.done ? "Исправлено" : "Не исправлено")
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.text.prefix(1).uppercased() + entry.text.dropFirst()).fixedSize(horizontal: false, vertical: true)
                Text(entry.times > 1 ? "\(entry.app), \(entry.times) \(WhyLog.timesWord(entry.times))" : entry.app).font(Look.small).foregroundStyle(Look.soft)
            }
            Spacer(minLength: 8)
            Text(entry.at, format: .dateTime.hour().minute()).monospacedDigit().foregroundStyle(Look.soft)
        }
        .padding(.vertical, 6)
        .row(44)
        .accessibilityElement(children: .combine)
    }
}

struct ExclusionsPage: View {
    /// By the bundle id: two apps may have one name (both builds of Telegram).
    let apps: [(bundle: String, name: String, restore: () -> Void)]

    var body: some View {
        VStack(spacing: 0) {
            if apps.isEmpty {
                Text("Таких приложений нет. Чтобы добавить, выключите «Исправлять в …» на главной странице, когда работаете в этом приложении.")
                    .fixedSize(horizontal: false, vertical: true).padding(12)
            }
            ForEach(apps, id: \.bundle) { app in
                HStack {
                    Text(app.name).lineLimit(1)
                    Spacer(minLength: 8)
                    Button("Вернуть", action: app.restore).buttonStyle(ChipStyle()).accessibilityLabel("Вернуть \(app.name)")
                }
                .row(38)
                .divided(app.bundle != apps.first?.bundle)
            }
        }
        .well()
        if !apps.isEmpty {
            Text("Двойной Shift работает и там: это ваша команда.").font(Look.small).foregroundStyle(Look.soft).padding(.horizontal, 4)
        }
    }
}

/// The rights, the key tap and the model. The driver reads the card by its identifier (`TypeTunePipeline readiness <pid>`).
struct AccessPage<Model: View>: View {
    let readiness: Readiness
    let perform: (Readiness.Action) -> Void
    @ViewBuilder let model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(readiness.items, id: \.check) { item in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 9) {
                        Image(systemName: Self.symbol(item.state)).foregroundStyle(item.state == .problem ? Look.warning : Look.soft)
                            .frame(width: 16).accessibilityHidden(true)
                        Text("\(item.title): \(item.status)").fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        if let action = item.action {
                            Button(action == .restart ? "Перезапустить" : "Открыть") { perform(action) }.buttonStyle(ChipStyle()).accessibilityLabel(action.title)
                        }
                    }
                    if let hint = item.hint { Text(hint).font(Look.small).foregroundStyle(Look.soft).fixedSize(horizontal: false, vertical: true) }
                }
                .padding(.vertical, 5)
                .row(34)
                .divided(item.check != readiness.items.first?.check)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("readiness")
        .well()
        model.padding(12).well()
    }

    private static func symbol(_ state: Readiness.State) -> String {
        switch state {
        case .ok: "checkmark"
        case .waiting: "clock"
        case .off: "pause"
        case .problem: "exclamationmark.triangle.fill"
        }
    }
}

extension Readiness.Action {
    var title: String {
        switch self {
        case .open(.accessibility): "Открыть «Универсальный доступ»"
        case .open(.inputMonitoring): "Открыть «Мониторинг ввода»"
        case .restart: "Перезапустить TypeTune"
        }
    }
}
