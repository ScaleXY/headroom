import AppKit
import HeadroomKit
import HeadroomSMC

/// A preference kept in UserDefaults under `key`, read afresh each time. What comes back is
/// checked: it can be written from outside the app.
@propertyWrapper @MainActor
struct Setting<Value> {
    private let key: String
    /// Says nothing when it changes: state the app keeps for itself.
    private let quiet: Bool
    private let read: @MainActor (UserDefaults, String) -> Value
    private let write: @MainActor (Value) -> Any?

    init(_ key: String, quiet: Bool = false, read: @escaping @MainActor (UserDefaults, String) -> Value,
         write: @escaping @MainActor (Value) -> Any? = { $0 }) {
        (self.key, self.quiet, self.read, self.write) = (key, quiet, read, write)
    }

    @available(*, unavailable)
    var wrappedValue: Value { get { fatalError() } set { fatalError() } }

    static subscript(_enclosingInstance settings: AppSettings, wrapped _: ReferenceWritableKeyPath<AppSettings, Value>,
                     storage storage: ReferenceWritableKeyPath<AppSettings, Self>) -> Value {
        get { settings[keyPath: storage].read(settings.defaults, settings[keyPath: storage].key) }
        set {
            let setting = settings[keyPath: storage]
            settings.defaults.set(setting.write(newValue), forKey: setting.key)
            if !setting.quiet { settings.onChange?() }
        }
    }
}

extension Setting where Value == Bool {
    init(_ key: String, _ fallback: Bool = false, quiet: Bool = false) {
        self.init(key, quiet: quiet, read: { fallback ? $0.object(forKey: $1) as? Bool ?? true : $0.bool(forKey: $1) })
    }
}

extension Setting where Value: RawRepresentable, Value.RawValue == String {
    init(_ key: String, _ fallback: Value, quiet: Bool = false) {
        self.init(key, quiet: quiet, read: { $0.string(forKey: $1).flatMap { Value(rawValue: $0) } ?? fallback }, write: { $0.rawValue })
    }
}

extension Setting where Value: RawRepresentable, Value.RawValue == Int {
    init(_ key: String, _ fallback: Value, quiet: Bool = false) {
        self.init(key, quiet: quiet, read: { Value(rawValue: $0.integer(forKey: $1)) ?? fallback }, write: { $0.rawValue })
    }
}

/// State the app keeps for itself.
extension Setting where Value == Date? {
    init(_ key: String) { self.init(key, quiet: true, read: { $0.object(forKey: $1) as? Date }, write: { $0 }) }
}

extension Setting where Value == Int {
    /// Held to the choices offered, which run from the lowest to the highest.
    init(_ key: String, _ fallback: Int, within choices: [Int]) {
        self.init(key, quiet: true, read: { min(max($0.object(forKey: $1) as? Int ?? fallback, choices.first!), choices.last!) })
    }
}

/// User preferences (Settings window). Backed by UserDefaults; nothing secret is stored here.
@MainActor
final class AppSettings {
    fileprivate let defaults: UserDefaults
    var onChange: (() -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if defaults === UserDefaults.standard { Self.adoptLegacySettings(into: defaults) }
    }

    /// Betas up to 0.1.0-beta.4 shipped as `com.headroom.app`; carry their settings over once.
    private static func adoptLegacySettings(into defaults: UserDefaults) {
        let legacy = "com.headroom.app"
        guard !defaults.bool(forKey: "adoptedLegacySettings"),
              let id = Bundle.main.bundleIdentifier, id != legacy else { return }
        for (key, value) in defaults.persistentDomain(forName: legacy) ?? [:] where defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key)
        }
        defaults.set(true, forKey: "adoptedLegacySettings")
    }

    private func flag(_ key: String, _ fallback: Bool = true) -> Bool { defaults.object(forKey: key) as? Bool ?? fallback }

    private func store(_ value: Any?, _ key: String) {
        defaults.set(value, forKey: key)
        onChange?()
    }

    var enabledProviders: Set<Provider> {
        get {
            let disabled = defaults.stringArray(forKey: "disabledProviders") ?? []
            return Set(Provider.allCases.filter { !disabled.contains($0.rawValue) })
        }
        set {
            if let p = menuBarMode.provider, !newValue.contains(p) { defaults.set(MenuBarMode.both.rawValue, forKey: "menuBarMode") }
            store(Provider.allCases.filter { !newValue.contains($0) }.map(\.rawValue), "disabledProviders")
        }
    }

    var needsGeminiSeed: Bool { !defaults.bool(forKey: "providers.geminiSeeded") }

    func seedGemini(agyAvailable: Bool) {
        guard needsGeminiSeed else { return }
        defaults.set(true, forKey: "providers.geminiSeeded")
        if !agyAvailable, enabledProviders.contains(.gemini) { enabledProviders.remove(.gemini) }
    }

    @Setting("menuBarMode", .both) var menuBarMode: MenuBarMode

    @Setting("plan.gemini", read: { $0.string(forKey: $1).flatMap(GeminiPlan.init) }, write: { $0?.rawValue }) var geminiPlan: GeminiPlan?

    /// Monthly plan price override in USD (nil = the plan's list price).
    func planPriceOverride(_ p: Provider) -> Double? {
        let key = "planPrice.\(p.rawValue)"
        return defaults.object(forKey: key) == nil ? nil : defaults.double(forKey: key)
    }

    func setPlanPriceOverride(_ value: Double?, for p: Provider) { store(value, "planPrice.\(p.rawValue)") }

    @Setting("statusChecks", true) var statusChecks: Bool
    @Setting("costOnShares", true) var costOnShares: Bool

    /// Hold a downloaded update until Update & Restart is clicked. Off by default: an update installs
    /// and Headroom reopens as soon as it's downloaded.
    @Setting("updates.hold") var holdUpdates: Bool

    /// Offer beta releases too. On by default for anyone already running a beta.
    @Setting("betaUpdates", read: { $0.object(forKey: $1) as? Bool ?? (AppUpdater.currentVersion ?? "").contains("-") })
    var betaUpdates: Bool

    /// Set once the welcome window has been finished (or skipped).
    @Setting("onboardingCompleted", quiet: true) var onboardingCompleted: Bool

    // MARK: 5-hour session

    /// Used share at which the 5-hour session starts warning (amber). 75% by default.
    @Setting("sessionWarnAt", read: { min(max($0.object(forKey: $1) as? Double ?? 0.75, 0.3), 0.95) }) var sessionWarnAt: Double

    static let sessionWarnChoices: [Double] = [0.5, 0.6, 0.75, 0.9]

    @Setting("sessionDetail", .detailed) var sessionDetail: SessionDetail

    var policy: PacingPolicy { .sessionWarning(at: sessionWarnAt) }

    // MARK: Pace card

    /// The five-cell meter and the graph, for the week and the 5-hour session. All on by default.
    func shows(_ part: CardPart) -> Bool { flag("show.\(part.rawValue)") }
    func setShows(_ part: CardPart, _ on: Bool) { store(on, "show.\(part.rawValue)") }

    // MARK: Menu bar extras

    @Setting("meterFocus", .week) var meterFocus: MeterFocus

    /// Show the 5-hour ring and countdown whenever a session is running, not only near the limit.
    @Setting("alwaysShowSessionTimer") var alwaysShowSessionTimer: Bool
    @Setting("showPercentInMenuBar") var showPercentInMenuBar: Bool
    @Setting("appearance", .system) var appearance: AppAppearance

    /// Everything the presenters need from Settings.
    var presentation: PresentationOptions {
        PresentationOptions(meterFocus: meterFocus, alwaysShowSessionTimer: alwaysShowSessionTimer,
                            showPercent: showPercentInMenuBar, parts: Set(CardPart.allCases.filter(shows)))
    }

    // MARK: Notifications

    func notifies(_ kind: NotificationKind) -> Bool { flag("notify.\(kind.rawValue)", kind.defaultOn) }
    func setNotifies(_ kind: NotificationKind, _ on: Bool) { store(on, "notify.\(kind.rawValue)") }

    // MARK: Task tracking

    /// Read agent transcripts and keep `tasks.json`: the observer and the feed writer. On by default.
    @Setting("taskTracking", true) var taskTracking: Bool

    /// How long a running task or run may go without activity before it reads as quiet (and the
    /// "went quiet" alert can fire). 15 minutes by default.
    @Setting("runQuietAfter", read: { defaults, key in
        runQuietChoices.first { $0 == defaults.double(forKey: key) } ?? TaskFold.defaultStaleAfter
    }) var runQuietAfter: TimeInterval

    static let runQuietChoices: [TimeInterval] = [10 * 60, 15 * 60, 30 * 60, 60 * 60]

    // The Runs tab has one list now. The old list style ("runsListStyle") may still be stored by an
    // earlier version: it is never read, so it harmlessly does nothing.

    /// How a run's own page draws it. Briefing by default.
    @Setting("runPageStyle", .briefing) var runPageStyle: RunPageStyle

    /// While a run is live, its progress (and a mark when one needs you) beside the meters. On by default.
    @Setting("showRunsInMenuBar", true) var showRunsInMenuBar: Bool

    // MARK: iPhone & Watch

    /// Sync to the user's private iCloud for Headroom on iPhone, iPad and Apple Watch.
    @Setting("sync.enabled") var syncEnabled: Bool

    /// Sync run titles and the titles of their most pressing rows, not only structure and state.
    /// Off by default: project names, notes and failure reasons never sync either way.
    @Setting("sync.taskNames") var syncTaskNames: Bool

    /// Also sync the wording of a question a run is waiting on, so the phone can say what's being
    /// asked. Off by default; only meaningful with task names on.
    @Setting("sync.questionText") var syncQuestionText: Bool

    /// Show the runs of the user's other Macs in the Runs tab, from what they synced to iCloud.
    /// On by default; only meaningful while sync and task tracking are on.
    @Setting("sync.otherMacsRuns", true) var showOtherMacsRuns: Bool

    /// When this Mac first turned sync on (cleared by "Remove from iCloud").
    @Setting("sync.since") var syncSince: Date?

    /// "Remove from iCloud" was asked for and iCloud hasn't confirmed it yet: carried on at the next launch.
    @Setting("sync.removing", quiet: true) var syncRemoving: Bool

    // MARK: Keep awake (caffeinate)

    /// The assertions Keep Awake holds. Idle sleep only by default, like `caffeinate` itself.
    @Setting("awakeModes", quiet: true, read: {
        let modes = Set(($0.stringArray(forKey: $1) ?? []).compactMap(AwakeMode.init))
        return modes.isEmpty ? [.idle] : modes
    }, write: { AwakeMode.allCases.filter($0.contains).map(\.rawValue) }) var awakeModes: Set<AwakeMode>

    /// The last duration picked, so the menu can mark it.
    @Setting("awakeDuration", quiet: true, read: { ($0.object(forKey: $1) as? Int).flatMap(AwakeDuration.init) ?? .indefinitely },
             write: { $0.rawValue }) var awakeDuration: AwakeDuration

    /// Keep Awake was on when Headroom last ran; it turns back on at launch.
    @Setting("awakeActive", quiet: true) var awakeActive: Bool

    /// When the saved Keep Awake run ends (nil = until turned off).
    @Setting("awakeUntil") var awakeUntil: Date?

    // MARK: Fan control

    /// Fans sit at their lowest speed here and are macOS's below it.
    /// Held to the choices offered: the value goes to the root helper as the fan curve.
    @Setting("fanMinTemp", 45, within: fanMinTempChoices) var fanMinTemp: Int

    /// Fans run flat out from here.
    @Setting("fanMaxTemp", 70, within: fanMaxTempChoices) var fanMaxTemp: Int

    /// What the fan curve follows.
    @Setting("fanSensor", .default, quiet: true) var fanSensor: FanSensor

    /// Defaults suit the averaged sensors, which run about 20 °C below the hottest core.
    static let fanMinTempChoices = Array(stride(from: 35, through: 75, by: 5))
    static let fanMaxTempChoices = Array(stride(from: 50, through: 95, by: 5))

    /// While Fan Control runs, the sensor's temperature and the fan speed sit beside the meters.
    @Setting("showFanInMenuBar", true) var showFanInMenuBar: Bool

    /// Fan control was on when Headroom last ran; it turns back on at launch.
    @Setting("fanActive", quiet: true) var fanActive: Bool

    // MARK: Command-line tools

    func cliPath(_ tool: String) -> String? { defaults.string(forKey: "cliPath.\(tool)").flatMap { $0.isEmpty ? nil : $0 } }
    func setCLIPath(_ path: String?, for tool: String) { store(path, "cliPath.\(tool)") }

    // MARK: Popover view state (remembered between openings)

    @Setting("activityMode", .all, quiet: true) var activityMode: ActivityMode
    @Setting("activityRange", .day, quiet: true) var activityRange: ActivityRange
    @Setting("breakdown", .model, quiet: true) var breakdown: BreakdownKind
    @Setting("lastTab", quiet: true, read: { $0.integer(forKey: $1) }) var lastTab: Int
}

enum AppAppearance: String, CaseIterable, Sendable {
    case system, light, dark

    var title: String { rawValue.capitalized }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

/// What Headroom can notify about: limits, and agent runs (`task.…`).
enum NotificationKind: String, CaseIterable, Sendable {
    case sessionWarning, sessionLimit, sessionReset, weeklyTight, creditsExpiring
    case needsInput = "task.needsInput"
    /// Stored as "stopped" since before turns and sessions were told apart.
    case stopped = "task.stopped"
    case criticalFailed = "task.criticalFailed", stale = "task.stale", finished = "task.finished"

    static let runs: [Self] = [.needsInput, .stopped, .criticalFailed, .stale, .finished]
    static let limits = allCases.filter { !runs.contains($0) }

    var defaultOn: Bool { ![.weeklyTight, .criticalFailed, .stale].contains(self) }

    /// Its switch in Settings.
    var words: (title: String, detail: String) {
        switch self {
        case .sessionWarning: ("5-hour session nearly used", "When the session reaches your warning level.")
        case .sessionLimit: ("5-hour limit reached", "When it's used up, with the time it's back.")
        case .sessionReset: ("5-hour session reset", "The moment a used-up session resets.")
        case .weeklyTight: ("Week getting tight", "When the week turns amber or rose.")
        case .creditsExpiring: ("Reset credits about to lapse", "Two days before a Codex reset credit lapses.")
        case .needsInput: ("A run needs your input", "With the question it's asking.")
        case .stopped: ("An agent finished a long turn", "The agent ended its turn with tasks still open.")
        case .criticalFailed: ("A critical task failed", "A task marked critical didn't make it.")
        case .stale: ("A run went quiet", "No agent activity for a while.")
        case .finished: ("A run finished", "Done, or done with failures.")
        }
    }
}
