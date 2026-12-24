import Foundation
import HeadroomKit
import HeadroomSync
import HeadroomWidgetUI
import Observation
import SwiftUI
#if canImport(CloudKit)
import CloudKit
#endif

/// System, light or dark, as on the Mac.
public enum MobileAppearance: String, CaseIterable, Sendable {
    case system, light, dark

    public var title: String { rawValue.capitalized }
    public var scheme: ColorScheme? { [.light: .light, .dark: .dark][self] }
}

/// Whether iCloud can bring this device the Macs' records.
public enum ICloudState: Equatable, Sendable {
    case checking
    case available
    case noAccount
    case restricted
    /// Signed in, but iCloud isn't ready (the account may need attention in Settings).
    case paused
    /// This build carries no iCloud entitlement (a simulator or CI build).
    case unsupported
    case unknown
}

/// What this device does on its own, by the key each switch is stored under.
public enum PhoneSwitch: String, Sendable {
    /// Sample data instead of iCloud (the empty state's "Explore" button, and App Review).
    case demo
    /// "Your 5-hour session is back", at the reset of a session that warned.
    case sessionBack = "notify.sessionBack"
    /// An hour before the week renews with a fifth or more unused.
    case weekRenews = "notify.weekRenews"
    /// Start the session Live Activity when the app opens during a session.
    case trackSessions = "liveActivity.auto"
    /// When a sync brings a run that newly waits for an answer, that finished, or whose agent stopped with tasks still open.
    case runNeedsInput = "notify.runNeedsInput", runFinished = "notify.runFinished", runStopped = "notify.runStopped"
    /// Show the most pressing live run as a Live Activity.
    case trackRuns = "liveActivity.runs"
}

/// Choices that belong to this device. They live in the App Group so widgets can read them.
@MainActor
@Observable
public final class MobilePreferences {
    @ObservationIgnored private let defaults: UserDefaults
    private var switches: [PhoneSwitch: Bool] = [:]

    public init(defaults: UserDefaults = UserDefaults(suiteName: FeedFile.appGroup) ?? .standard) {
        self.defaults = defaults
        appearance = defaults.string(forKey: "appearance").flatMap(MobileAppearance.init(rawValue:)) ?? .system
        hiddenAccounts = Set(defaults.stringArray(forKey: "hiddenAccounts") ?? [])
    }

    public var appearance: MobileAppearance { didSet { defaults.set(appearance.rawValue, forKey: "appearance") } }
    /// Accounts hidden from Now (they stay in Settings, to bring back).
    public var hiddenAccounts: Set<String> { didSet { defaults.set(Array(hiddenAccounts).sorted(), forKey: "hiddenAccounts") } }

    /// Off until turned on, except the ones that are on until turned off.
    public subscript(_ s: PhoneSwitch) -> Bool {
        get {
            let on = [.sessionBack, .runNeedsInput, .runStopped, .trackRuns].contains(s)
            return switches[s] ?? (on ? defaults.object(forKey: s.rawValue) as? Bool ?? true : defaults.bool(forKey: s.rawValue))
        }
        set { switches[s] = newValue; defaults.set(newValue, forKey: s.rawValue) }
    }

    /// A switch for hiding an account, or (`inverted`) for showing it.
    func hides(_ id: String, inverted: Bool = false) -> Binding<Bool> {
        Binding { self.hiddenAccounts.contains(id) != inverted } set: { on in
            if on != inverted { self.hiddenAccounts.insert(id) } else { self.hiddenAccounts.remove(id) }
        }
    }

    /// What run notifications have already gone out (each episode once).
    public var runAlerts: RunAlertLedger {
        get { defaults.data(forKey: "notify.runLedger").flatMap { try? JSONDecoder().decode(RunAlertLedger.self, from: $0) } ?? RunAlertLedger() }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: "notify.runLedger") }
    }
}

/// Everything the iPhone and iPad screens read: the merged accounts, this device's choices, and
/// iCloud's state. The app shell plugs in the live store and the platform services.
@MainActor
@Observable
public final class MobileModel {
    public let reader: SyncReaderModel
    public let prefs: MobilePreferences
    public private(set) var iCloud: ICloudState = .checking
    /// Accounts with a running session Live Activity.
    public var tracking: Set<String> = []

    /// Starts or stops an account's Live Activity (set by the app shell; nil where unsupported).
    @ObservationIgnored public var setTracking: ((String, Bool) -> Void)?
    @ObservationIgnored private let live: (any SyncReading)?
    @ObservationIgnored private var accountObserver: NSObjectProtocol?

    /// `live` is the iCloud mirror, or nil in builds that can't sync (only demo data then).
    public init(live: (any SyncReading)?, prefs: MobilePreferences = MobilePreferences()) {
        self.live = live
        self.prefs = prefs
        let demo = prefs[.demo] || live == nil
        reader = SyncReaderModel(source: Self.source(demo ? nil : live), isDemo: demo)
        if live == nil { iCloud = .unsupported }
    }

    /// The live store, or sample data without one.
    private static func source(_ live: (any SyncReading)?) -> any SyncReading {
        live ?? FixtureSyncStore(DemoRecords.make(DemoRecords.launchScenario))
    }

    public func start() {
        reader.start()
        Task { await refreshICloud() }
        #if canImport(CloudKit)
        accountObserver = NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { _ = Task { await self?.refreshICloud() } }
        }
        #endif
    }

    /// Switches between sample data and iCloud.
    public func setDemo(_ on: Bool) async {
        prefs[.demo] = on
        let demo = on || live == nil
        await reader.use(Self.source(demo ? nil : live), isDemo: demo)
    }

    public func refreshICloud() async {
        guard live != nil else { iCloud = .unsupported; return }
        #if canImport(CloudKit)
        do {
            iCloud = switch try await CKContainer(identifier: SyncContainer.cloudKitIdentifier).accountStatus() {
            case .available: .available
            case .noAccount: .noAccount
            case .restricted: .restricted
            case .temporarilyUnavailable: .paused
            default: .unknown
            }
        } catch {
            iCloud = .unknown
        }
        #endif
    }

    // MARK: What the screens show

    var hiddenOrInactive: [MergedAccount] { reader.accounts.filter { !$0.isActive || prefs.hiddenAccounts.contains($0.id) } }

    /// Accounts in the order the cards appear: blocked first, then the tighter.
    var orderedAccounts: [MergedAccount] {
        func pressure(_ a: MergedAccount) -> Double { reader.feed.account(a.id)?.pressure() ?? -1 }
        return reader.activeAccounts.filter { !prefs.hiddenAccounts.contains($0.id) }.sorted { pressure($0) > pressure($1) }
    }
}
