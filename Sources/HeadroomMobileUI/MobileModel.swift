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
    public var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// Whether iCloud can bring this device the Macs' records.
public enum ICloudState: Equatable, Sendable {
    case checking
    case available
    case noAccount
    case restricted
    /// This build carries no iCloud entitlement (a simulator or CI build).
    case unsupported
    case unknown
}

/// Choices that belong to this device. They live in the App Group so widgets can read them.
@MainActor
@Observable
public final class MobilePreferences {
    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults = UserDefaults(suiteName: FeedFile.appGroup) ?? .standard) {
        self.defaults = defaults
        func onByDefault(_ key: String) -> Bool { defaults.object(forKey: key) as? Bool ?? true }
        appearance = defaults.string(forKey: "appearance").flatMap(MobileAppearance.init(rawValue:)) ?? .system
        hiddenAccounts = Set(defaults.stringArray(forKey: "hiddenAccounts") ?? [])
        demo = defaults.bool(forKey: "demo")
        notifySessionBack = onByDefault("notify.sessionBack")
        notifyWeekRenews = defaults.bool(forKey: "notify.weekRenews")
        autoTrackSessions = defaults.bool(forKey: "liveActivity.auto")
        notifyRunNeedsInput = onByDefault("notify.runNeedsInput")
        notifyRunFinished = defaults.bool(forKey: "notify.runFinished")
        notifyRunStopped = onByDefault("notify.runStopped")
        trackRuns = onByDefault("liveActivity.runs")
    }

    public var appearance: MobileAppearance { didSet { defaults.set(appearance.rawValue, forKey: "appearance") } }
    /// Accounts hidden from Now (they stay in Settings, to bring back).
    public var hiddenAccounts: Set<String> { didSet { defaults.set(Array(hiddenAccounts).sorted(), forKey: "hiddenAccounts") } }
    /// Sample data instead of iCloud (the empty state's "Explore" button, and App Review).
    public var demo: Bool { didSet { defaults.set(demo, forKey: "demo") } }
    /// "Your 5-hour session is back", at the reset of a session that warned.
    public var notifySessionBack: Bool { didSet { defaults.set(notifySessionBack, forKey: "notify.sessionBack") } }
    /// An hour before the week renews with a fifth or more unused.
    public var notifyWeekRenews: Bool { didSet { defaults.set(notifyWeekRenews, forKey: "notify.weekRenews") } }
    /// Start the session Live Activity when the app opens during a session.
    public var autoTrackSessions: Bool { didSet { defaults.set(autoTrackSessions, forKey: "liveActivity.auto") } }
    /// When a sync brings a run that newly waits for an answer. On by default.
    public var notifyRunNeedsInput: Bool { didSet { defaults.set(notifyRunNeedsInput, forKey: "notify.runNeedsInput") } }
    /// When a sync brings a run that finished. Off by default.
    public var notifyRunFinished: Bool { didSet { defaults.set(notifyRunFinished, forKey: "notify.runFinished") } }
    /// When a sync brings a run whose agent stopped with tasks still open. On by default.
    public var notifyRunStopped: Bool { didSet { defaults.set(notifyRunStopped, forKey: "notify.runStopped") } }
    /// Show the most pressing live run as a Live Activity. On by default.
    public var trackRuns: Bool { didSet { defaults.set(trackRuns, forKey: "liveActivity.runs") } }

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

    /// `live` is the iCloud mirror, or nil in builds that can't sync (only demo data then).
    public init(live: (any SyncReading)?, prefs: MobilePreferences = MobilePreferences()) {
        self.live = live
        self.prefs = prefs
        let demo = prefs.demo || live == nil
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
    }

    /// Switches between sample data and iCloud.
    public func setDemo(_ on: Bool) async {
        prefs.demo = on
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
            case .restricted, .temporarilyUnavailable: .restricted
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
