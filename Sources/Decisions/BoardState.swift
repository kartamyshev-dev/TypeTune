/// The big key of TypeTune's window: whether TypeTune works now, in words for the owner, and what stands in the way.
public struct BoardState: Sendable, Equatable {
    public enum Power: Sendable, Equatable { case on, off, paused, blocked }

    public let power: Power
    /// On the key.
    public let label: String
    /// Beside the name of the app.
    public let status: String
    /// What the owner has to fix, from the readiness card.
    public let problem: Readiness.Item?

    /// - pause: the pause's own line («Пауза до 17:45»), nil when not paused.
    /// - switcher: another layout switcher that runs now.
    /// - app: the app the owner typed in last; `excluded`: it is in the exclusions.
    /// - secureInput: macOS hides the keys from every app now (a password field, Secure Keyboard Entry of a terminal).
    public init(switchedOn: Bool, pause: String?, hasModel: Bool, switcher: String?, readiness: Readiness, app: String?, excluded: Bool,
                secureInput: Bool) {
        let untouched = "Текст остаётся как набран"
        if let switcher {
            (power, label, status, problem) = (.blocked, "Ждёт", "Работает \(switcher), TypeTune ждёт", nil)
        } else if !hasModel {
            // Without a model TypeTune cannot be switched on at all.
            (power, label, status, problem) = (.blocked, "Нужна модель", untouched, readiness.item(.model))
        } else if !switchedOn {
            (power, label, status, problem) = (.off, "Выключен", untouched, nil)
        } else if let pause {
            (power, label, status, problem) = (.paused, pause, untouched, nil)
        } else if let item = readiness.items.first(where: { $0.state == .problem }) {
            let name = switch item.check {
            case .accessibility, .inputMonitoring, .postEvents: "Нужен доступ"
            case .keyTap: "Не слышит клавиш"
            case .model: "Модель не загрузилась"
            }
            (power, label, status, problem) = (.blocked, name, untouched, item)
        } else {
            let waiting = readiness.items.contains { $0.state == .waiting }
            let place = app.map { excluded ? "В \($0) не исправляет" : "Работает в \($0)" } ?? "Работает во всех приложениях"
            let now = secureInput ? "Не исправляет: поле пароля или защищённый ввод" : waiting ? "Модель загружается" : place
            (power, label, status, problem) = (.on, "Включён", now, nil)
        }
    }
}
