import BackgroundTasks
import HeadroomKit
import HeadroomMobileUI
import HeadroomSync
import HeadroomWidgetUI
import SwiftUI
import UIKit

/// Headroom for iPhone and iPad. Everything shown comes from `HeadroomMobileUI`; this shell wires
/// the iCloud mirror, background wakes, widgets, the Live Activity, notifications and the Watch.
@main
struct HeadroomMobileApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase
    private let services = AppServices.shared
    private let launchURL = UserDefaults.standard.string(forKey: "HeadroomOpen").flatMap(URL.init(string:))

    var body: some Scene {
        WindowGroup {
            HeadroomRootView(model: services.model, launchURL: launchURL)
        }
        .onChange(of: phase) { _, now in services.phaseChanged(now) }
        .backgroundTask(.appRefresh(AppServices.refreshTask)) { await services.backgroundRefresh() }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // CloudKit's silent pushes wake the app when a Mac writes; mirroring imports on its own.
        application.registerForRemoteNotifications()
        return true
    }

    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        // Let the import land, then rebuild widgets, the Live Activity and notifications. iOS allows 30 seconds.
        await AppServices.shared.wake(within: .seconds(20))
        return .newData
    }
}

/// The app's long-lived services, reached from intents and the app delegate.
@MainActor
final class AppServices {
    static let refreshTask = "com.scalexy.headroom.refresh"
    static let shared = AppServices()

    let model = MobileModel(live: AppGroupMirror.ifSupported())
    private let feedWriter = FeedWriter()
    private let liveActivities = LiveActivityController()
    private let runActivities = RunActivityController()
    private let relay = WatchRelay()
    /// Set from the launch: a silent push or a background refresh launches the app in the
    /// background, where it must not start or swap a Live Activity (or the current one would end).
    /// A foreground launch is `.inactive` until the scene becomes active.
    private var foreground: Bool
    private var askedForNotifications = false
    /// The Live Activity and notification changes under way, one after another: two rebuilds in a
    /// burst must not land in the wrong order, and a background wake waits for the last.
    private var work: Task<Void, Never>?

    private init() {
        foreground = UIApplication.shared.applicationState != .background
        model.setTracking = { [unowned self] id, on in enqueue { await self.setTracking(id, on) } }
        model.reader.onRebuild = { [unowned self] _ in rebuilt() }
        model.start()
    }

    /// After every rebuild: widgets, the Live Activities, notifications and the Watch.
    private func rebuilt() {
        let reader = model.reader, prefs = model.prefs, feed = reader.feed, runs = reader.runs, demo = reader.isDemo
        feedWriter.write(feed, foreground: foreground)
        relay.send(feed, sample: demo)
        enqueue { [self] in
            await liveActivities.sync(feed, autoStart: foreground && prefs[.trackSessions])
            model.tracking = liveActivities.tracked
            // A run's activity can only be started from the foreground; a sync's wake keeps it current.
            await runActivities.sync(runs, enabled: prefs[.trackRuns] && !demo, canStart: foreground)
        }
        // Ask for notifications once there's something real to be notified about, not at first launch.
        let ask = !askedForNotifications && foreground && !demo && !reader.accounts.isEmpty
        if ask { askedForNotifications = true }
        // Sample data schedules nothing: its resets aren't real, and the real reminders stay pending.
        guard !demo else { return }
        let notify: @MainActor () async -> Void = {
            await ResetNotifier.schedule(feed, sessionBack: prefs[.sessionBack], weekRenews: prefs[.weekRenews])
            // Before the first import there are no runs to have seen, and what it brings isn't news.
            if reader.hasMac { await RunNotifier.notify(runs, prefs: prefs) }
        }
        if ask {
            // The answer can take a person a while; nothing else waits for it.
            Task { await ResetNotifier.requestPermission(); enqueue(notify) }
        } else {
            enqueue(notify)
        }
    }

    private func enqueue(_ job: @escaping @MainActor () async -> Void) {
        let before = work
        work = Task { await before?.value; await job() }
    }

    /// A background wake: reads what the import under way brings and sees every change through,
    /// before iOS suspends the app again.
    func wake(within limit: Duration) async {
        await model.reader.reloadAfterImport(within: limit)
        await work?.value
    }

    func phaseChanged(_ phase: ScenePhase) {
        foreground = phase == .active
        if phase == .active {
            Task { await model.reader.reload(); await model.refreshICloud() }
        } else if phase == .background {
            scheduleRefresh()
        }
    }

    /// A fallback wake for time-based changes (resets) when no sync arrives.
    func backgroundRefresh() async {
        scheduleRefresh()
        // An import only happens here when the app had to be started for it.
        await wake(within: .seconds(8))
    }

    private func scheduleRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshTask)
        request.earliestBeginDate = Date().addingTimeInterval(30 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    private func setTracking(_ id: String, _ on: Bool) async {
        if on { liveActivities.start(id, feed: model.reader.feed) } else { await liveActivities.stop(id) }
        model.tracking = liveActivities.tracked
    }

    /// From `TrackSessionIntent`: the given account, or the most urgent with a session running.
    static func toggleTracking(_ id: String?) async {
        // A widget's button or Control Center can be what starts the app: it knows no session yet.
        await shared.model.reader.reload()
        guard let target = id ?? shared.model.reader.feed.focus(for: .session)?.key else { return }
        shared.enqueue { await shared.setTracking(target, !shared.liveActivities.tracked.contains(target)) }
        await shared.work?.value
    }
}
