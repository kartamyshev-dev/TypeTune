/// T2.2, the «deaf tap» detector (upstream-ideas п. 4а). The system counts every key down of the login session
/// (`CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)`), and a working tap at the head
/// of the session sees each of them, so a single key the tap counts proves it hears. A tap left without keys (a stale
/// Input Monitoring record) counts none while the system counter grows.
///
/// Thresholds, chosen not to alarm on a single mismatch or under someone else's Secure Input:
/// - `unheardKeys`: 30 key downs counted by the system and none by the tap, about 4–6 s of typing (5–8 keys a second),
///   a few words. The two counters are not read at once, and a tap re-enabled after a timeout misses a key or two;
///   any key the tap counts drops the evidence at once.
/// - Over at least `windows` = 3 windows with keys (a window: two consecutive samples): one jump alone (a stalled main
///   thread, a wake from sleep) is not enough. Windows without keys neither count nor drop the evidence.
/// - A window with Secure Input at either end drops the evidence: under Secure Input (a password field, Terminal's
///   Secure Keyboard Entry, another app that left it on) taps get no keys while the system still counts them.
///   A change in the tap's restart count drops it too: the tap was disabled (a timeout, or user input such as Secure
///   Input) and re-enabled, keys passed it meanwhile, and the restart shows it is alive.
/// - A system counter that moves by more than `implausible` (it went back, it was reset) drops it; its wrap past
///   `UInt32.max` is an ordinary small step.
/// - A tap counter that goes back is a new tap: the verdict starts over. Once deaf, the verdict stays until the tap
///   counts a key or another tap starts.
public struct TapHearing: Sendable {
    public enum State: Sendable, Equatable { case unknown, hears, deaf }

    public struct Sample: Sendable, Equatable {
        /// `CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)`.
        public var system: UInt32
        /// Key downs the tap received, all of them (a new `KeyTap` counter); nil while no tap runs.
        public var tapKeys: Int?
        /// `KeyTap.Counters.restarts`: the tap re-enabled after `tapDisabledByTimeout` or `ByUserInput`.
        public var tapRestarts: Int
        /// `IsSecureEventInputEnabled()`.
        public var secureInput: Bool

        public init(system: UInt32, tapKeys: Int?, tapRestarts: Int = 0, secureInput: Bool = false) {
            self.system = system
            self.tapKeys = tapKeys
            self.tapRestarts = tapRestarts
            self.secureInput = secureInput
        }
    }

    public static let unheardKeys = 30
    public static let windows = 3
    public static let implausible: UInt32 = 10_000

    public private(set) var state: State = .unknown
    private var last: Sample?
    private var unheard = 0
    private var counted = 0

    public init() {}

    @discardableResult
    public mutating func observe(_ sample: Sample) -> State {
        defer { last = sample }
        guard let keys = sample.tapKeys, let last, let before = last.tapKeys, keys >= before else {
            // No tap, or the first sample of a tap: a baseline.
            drop()
            state = .unknown
            return state
        }
        if keys > before {
            drop()
            state = .hears
            return state
        }
        let system = sample.system &- last.system
        guard !sample.secureInput, !last.secureInput, sample.tapRestarts == last.tapRestarts,
              system <= Self.implausible else {
            drop()
            return state
        }
        guard system > 0 else { return state }
        unheard += Int(system)
        counted += 1
        if unheard >= Self.unheardKeys && counted >= Self.windows { state = .deaf }
        return state
    }

    private mutating func drop() {
        unheard = 0
        counted = 0
    }
}

/// T2.2 «Готовность» (upstream-ideas п. 4в): one card in the window and one line in the menu: the rights, the key
/// tap, the model, and what to turn on. Pure: the caller passes `AXIsProcessTrusted`, `CGPreflightListenEventAccess`,
/// `CGPreflightPostEventAccess`, the tap as `SystemMode.updateKeys` left it with `TapHearing`'s verdict, and the model.
///
/// A stale TCC record (left by an older signature) looks enabled in System Settings but does not work for this build.
/// The app cannot read the switch; it sees only contradictions:
/// - all three rights granted, yet `CGEvent.tapCreate` fails: Input Monitoring is stale (restart first: a right
///   granted while running may need it);
/// - the tap runs, yet hears none of the keys the system counts (`TapHearing`): Input Monitoring is stale;
/// - the tap runs, yet `AXIsProcessTrusted` is false: the Accessibility record is stale (or was just turned off).
/// A right that reads as missing may also be a stale record that looks on, so its hint says what to do then.
/// No hint suggests `tccutil reset`: a full TCC reset is not allowed here.
public struct Readiness: Sendable, Equatable {
    public struct Permissions: Sendable, Equatable {
        /// `AXIsProcessTrusted()`.
        public var accessibility: Bool
        /// `CGPreflightListenEventAccess()`.
        public var inputMonitoring: Bool
        /// `CGPreflightPostEventAccess()`.
        public var postEvents: Bool

        public init(accessibility: Bool, inputMonitoring: Bool, postEvents: Bool) {
            self.accessibility = accessibility
            self.inputMonitoring = inputMonitoring
            self.postEvents = postEvents
        }
    }

    public enum Tap: Sendable, Equatable {
        /// Not wanted now: suggestions or corrections off, a pause, another switcher running.
        case off
        /// Wanted but not running: `CGEvent.tapCreate` returned nil, or `updateKeys` did not try for a missing right.
        case failed
        case running(TapHearing.State)
    }

    public enum Model: Sendable, Equatable {
        case ready, loading, missing
        /// A model file is chosen but not loaded: nothing warmed it up (the tap is off).
        case selected
        /// Its warm-up threw.
        case failed
    }

    public enum Check: Sendable, Equatable, CaseIterable {
        case accessibility, inputMonitoring, postEvents, keyTap, model

        public var title: String {
            switch self {
            case .accessibility: "Универсальный доступ"
            case .inputMonitoring: "Мониторинг ввода"
            case .postEvents: "Отправка нажатий"
            case .keyTap: "Перехватчик клавиш"
            case .model: "Модель"
            }
        }
    }

    public enum State: Sendable, Equatable { case ok, waiting, off, problem }

    /// System Settings panes: `x-apple.systempreferences:com.apple.preference.security?<rawValue>`.
    public enum Pane: String, Sendable, Equatable {
        case accessibility = "Privacy_Accessibility", inputMonitoring = "Privacy_ListenEvent"
    }

    /// The card's button for a problem.
    public enum Action: Sendable, Equatable { case open(Pane), restart }

    public struct Item: Sendable, Equatable {
        public let check: Check
        public let state: State
        /// A few words after the title: «нет доступа».
        public let status: String
        /// What to do, for the owner, in Russian.
        public let hint: String?
        public let action: Action?

        public var title: String { check.title }

        init(_ check: Check, _ state: State, _ status: String, hint: String? = nil, action: Action? = nil) {
            self.check = check
            self.state = state
            self.status = status
            self.hint = hint
            self.action = action
        }
    }

    public let items: [Item]
    /// Records that look granted but do not work for this build.
    public let staleRecords: [Pane]

    public init(permissions: Permissions, tap: Tap, model: Model) {
        let running: Bool
        var hearing = TapHearing.State.unknown
        if case .running(let state) = tap {
            running = true
            hearing = state
        } else {
            running = false
        }
        let staleAccess = running && !permissions.accessibility
        // Without the right to post keys `updateKeys` does not create the tap: that is no stale record.
        let staleInput = hearing == .deaf ||
            tap == .failed && permissions.accessibility && permissions.inputMonitoring && permissions.postEvents
        var items: [Item] = []
        if permissions.accessibility {
            items.append(Item(.accessibility, .ok, "есть"))
        } else if staleAccess {
            items.append(Item(.accessibility, .problem, "запись устарела",
                              hint: "Удалите TypeTune из «Универсального доступа» кнопкой «−» и добавьте заново.",
                              action: .open(.accessibility)))
        } else {
            items.append(Item(.accessibility, .problem, "нет доступа",
                              hint: "Включите TypeTune в «Универсальном доступе». Если уже включён — удалите его " +
                                  "кнопкой «−» и добавьте заново.", action: .open(.accessibility)))
        }
        if permissions.inputMonitoring {
            items.append(Item(.inputMonitoring, .ok, "есть"))
        } else {
            items.append(Item(.inputMonitoring, .problem, "нет доступа",
                              hint: "Включите TypeTune в «Мониторинге ввода» и перезапустите. Если уже включён — " +
                                  "удалите его кнопкой «−» и добавьте заново.", action: .open(.inputMonitoring)))
        }
        if permissions.postEvents {
            items.append(Item(.postEvents, .ok, "есть"))
        } else {
            items.append(Item(.postEvents, .problem, "нет доступа",
                              hint: "Включите TypeTune в «Универсальном доступе» и перезапустите.",
                              action: .open(.accessibility)))
        }
        switch tap {
        case .off:
            items.append(Item(.keyTap, .off, "выключен"))
        case .failed where staleInput:
            items.append(Item(.keyTap, .problem, "не создаётся",
                              hint: "Перезапустите TypeTune. Не поможет — удалите его из «Мониторинга ввода» " +
                                  "кнопкой «−» и добавьте заново.", action: .restart))
        case .failed:
            items.append(Item(.keyTap, .problem, "не создаётся",
                              hint: "Выдайте права выше и перезапустите TypeTune.", action: .restart))
        case .running(.deaf):
            items.append(Item(.keyTap, .problem, "не получает нажатий",
                              hint: "Удалите TypeTune из «Мониторинга ввода» кнопкой «−», добавьте заново и " +
                                  "перезапустите.", action: .open(.inputMonitoring)))
        case .running(.hears):
            items.append(Item(.keyTap, .ok, "получает нажатия"))
        case .running(.unknown):
            items.append(Item(.keyTap, .ok, "включён"))
        }
        switch model {
        case .ready: items.append(Item(.model, .ok, "загружена"))
        case .loading: items.append(Item(.model, .waiting, "загружается"))
        case .selected: items.append(Item(.model, .ok, "выбрана"))
        case .missing:
            items.append(Item(.model, .problem, "не выбрана", hint: "Выберите модель в панели TypeTune."))
        case .failed:
            items.append(Item(.model, .problem, "не загружается", hint: "Выберите другую модель в панели TypeTune."))
        }
        self.items = items
        staleRecords = (staleAccess ? [.accessibility] : []) + (staleInput ? [.inputMonitoring] : [])
    }

    public func item(_ check: Check) -> Item { items.first { $0.check == check }! }

    /// Nothing to fix and nothing to wait for.
    public var ready: Bool { items.allSatisfy { $0.state == .ok || $0.state == .off } }

    /// The first problem, else what is awaited, else «Готово».
    public var menuLine: String {
        guard let item = items.first(where: { $0.state == .problem }) ?? items.first(where: { $0.state == .waiting })
        else { return "Готово" }
        return "\(item.title): \(item.status)"
    }
}

extension Readiness.Tap {
    /// From `SystemMode.updateKeys`: whether the tap is wanted now, whether one runs, and `TapHearing`'s verdict.
    public init(wanted: Bool, running: Bool, hearing: TapHearing.State) {
        self = running ? .running(hearing) : wanted ? .failed : .off
    }
}

extension Readiness.Model {
    /// - selected: a model file is chosen; warming: its warm-up runs; warmed: this model's last warm-up succeeded;
    ///   failed: it threw.
    public init(selected: Bool, warming: Bool, warmed: Bool, failed: Bool) {
        self = !selected ? .missing : warming ? .loading : warmed ? .ready : failed ? .failed : .selected
    }
}
