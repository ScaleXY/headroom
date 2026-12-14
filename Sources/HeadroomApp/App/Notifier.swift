import AppKit
import HeadroomKit
import UserNotifications

/// Local notifications for the moments worth an interruption: the 5-hour session nearing or
/// hitting its limit, the session coming back, the week turning tight, credits about to lapse,
/// and agent runs (`TaskAlerts`). Each event fires once; what has fired is remembered across
/// launches, pacing and runs in separate ledgers so a busy run can't push a pacing alert out.
@MainActor
final class Notifier {
    struct Alert: Equatable, Sendable {
        var kind: NotificationKind
        /// Posted once: what the delivered ledger remembers.
        var id: String
        var title: String
        var body: String
        var sound = false
        /// The notification's own identifier, when not `id`: a later alert with the same one replaces it on screen.
        var request: String?
        /// The run it's about, and whether the app can bring that run's session forward ("Open Session").
        var run: String?
        var openable = false
    }

    private let settings: AppSettings
    private let defaults: UserDefaults
    /// Session levels last seen per provider, to notice a warned session resetting.
    private var lastSession: [Provider: (level: SessionLevel, resetsAt: Date?)] = [:]
    private var responder: NotificationResponder?
    /// Brings a run's session forward (the "Open Session" action); set by the model.
    var openRun: ((String) -> Void)?

    nonisolated static let pacingLedger = "notifiedEvents"
    nonisolated static let runLedger = "notifiedRunEvents"
    nonisolated static let ledgerSize = 200
    /// The category run alerts with a session to open carry, and its action.
    nonisolated static let runCategory = "task.run"
    nonisolated static let openSessionAction = "open-session"

    init(settings: AppSettings, defaults: UserDefaults = .standard) {
        self.settings = settings
        self.defaults = defaults
        guard Self.available else { return }
        let responder = NotificationResponder { [weak self] run in self?.openRun?(run) }
        self.responder = responder
        let center = UNUserNotificationCenter.current()
        center.delegate = responder
        let open = UNNotificationAction(identifier: Self.openSessionAction, title: "Open Session", options: [.foreground])
        center.setNotificationCategories([UNNotificationCategory(identifier: Self.runCategory, actions: [open], intentIdentifiers: [])])
    }

    /// Notifications need a real app bundle (not `swift run`).
    static var available: Bool { Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil }

    /// Asks macOS for permission. Completion gets whether alerts are allowed.
    static func requestAuthorization(_ done: (@MainActor (Bool) -> Void)? = nil) {
        guard available else { done?(false); return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            Task { @MainActor in done?(granted) }
        }
    }

    /// Looks at every provider's current state and posts what's new.
    func evaluate(_ inputs: [PaceInput], presenter: Presenter) {
        guard Self.available, NotificationKind.limits.contains(where: settings.notifies) else { return }
        let now = presenter.now, calendar = presenter.calendar, locale = presenter.locale
        for input in inputs {
            guard let reading = input.reading else { continue }
            let p = input.provider, name = p.displayName

            // 5-hour session.
            let status = SessionStatus(window: reading.session, now: now, policy: presenter.policy)
            if let s = status, let resetsAt = s.resetsAt, resetsAt > now {
                let event = "\(p.rawValue).\(Self.stamp(resetsAt, every: 600))", clock = TimeFormat.clock(resetsAt, calendar: calendar, locale: locale)
                if s.level == .blocked {
                    post(Alert(kind: .sessionLimit, id: "limit.\(event)", title: "\(name): 5-hour limit reached",
                               body: "Back at \(clock), in \(Presenter.hoursMinutes(resetsAt.timeIntervalSince(now))).", sound: true))
                } else if s.level >= .amber {
                    let out = SessionForecast(window: reading.session, samples: input.samples[LimitWindow.sessionID()] ?? [], now: now).runsOutAt
                        .map { " At this rate it runs out around \(TimeFormat.shortClock($0, calendar: calendar, locale: locale))." }
                    post(Alert(kind: .sessionWarning, id: "warn.\(event)", title: "\(name): 5-hour session \(presenter.percent(s.used)) used",
                               body: "\(presenter.percent(s.remaining)) left · resets \(clock)." + (out ?? ""), sound: true))
                }
            }
            // A session that warned or blocked has reset.
            if let last = lastSession[p], last.level >= .amber, let was = last.resetsAt, was <= now {
                post(Alert(kind: .sessionReset, id: "reset.\(p.rawValue).\(Self.stamp(was, every: 600))", title: "\(name): 5-hour session is back",
                           body: "A fresh session is ready. The full allowance is available again."))
            }
            if let status { lastSession[p] = (status.level, status.resetsAt) }

            // The week turning tight, and the limit of the model in use when it leads the card.
            if let stack = input.stack(now: now, policy: presenter.policy) {
                Self.tightAlerts(stack, now: now, calendar: calendar, locale: locale).forEach(post)
            }

            // Reset credits lapsing within two days.
            for exp in reading.resetCredits.compactMap(\.expiresAt) where exp > now && exp.timeIntervalSince(now) < 48 * 3600 {
                post(Alert(kind: .creditsExpiring, id: "credit.\(p.rawValue).\(Int(exp.timeIntervalSince1970))", title: "\(name): a reset credit lapses soon",
                           body: "It expires \(TimeFormat.shortDayTime(exp, now: now, calendar: calendar, locale: locale)). Headroom never redeems one for you."))
            }
        }
    }

    /// What a reading has to say about limits getting tight. A limit on a model you're not using
    /// says nothing, and neither does anything that's already used up.
    nonisolated static func tightAlerts(_ stack: LimitStack, now: Date, calendar: Calendar, locale: Locale) -> [Alert] {
        func alert(_ e: LimitStack.Entry, _ limit: String, _ title: String, _ v: Verdict) -> Alert {
            Alert(kind: .weeklyTight, id: "week.\(stack.provider.rawValue).\(limit)\(stamp(e.analysis.resetsAt, every: 3600)).\(e.state.rawValue)",
                  title: "\(stack.provider.displayName): \(title)", body: v.primary)
        }
        var out: [Alert] = []
        if let week = stack.broad, week.state >= .tight, !week.isOut {
            out.append(alert(week, "", "\(week.state.title.lowercased()) this \(week.window.isMonthly ? "month" : "week")",
                             VerdictWriter.verdict(for: week.analysis, window: week.window, now: now, calendar: calendar, locale: locale, state: week.state)))
        }
        let lead = stack.lead
        // A paused session has its own alert; the verdict would only repeat it.
        if lead.isScoped, lead.window.isActive, lead.state >= .tight, !lead.isOut, !stack.isSessionBlocked {
            out.append(alert(lead, "\(lead.window.id).", "\(lead.window.shortLabel) is \(lead.state.title.lowercased())",
                             VerdictWriter.verdict(for: stack, now: now, calendar: calendar, locale: locale)))
        }
        return out
    }

    /// Posts an alert its setting allows, the first time it's due. A run's are grouped together.
    func post(_ alert: Alert) {
        guard Self.available, settings.notifies(alert.kind),
              Self.firstTime(alert.id, ledger: alert.run == nil ? Self.pacingLedger : Self.runLedger, defaults: defaults) else { return }
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        content.threadIdentifier = alert.run.map { "task.run.\($0)" } ?? alert.kind.rawValue
        if alert.sound { content.sound = .default }
        if let run = alert.run { content.userInfo = ["run": run] }
        if alert.openable { content.categoryIdentifier = Self.runCategory }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: alert.request ?? alert.id, content: content, trigger: nil))
    }

    /// A reset time as an event id. Providers report the same reset a fraction of a second either
    /// side of the hour from one reading to the next, so it goes to the nearest `seconds`, not down.
    nonisolated static func stamp(_ date: Date, every seconds: TimeInterval) -> Int {
        Int((date.timeIntervalSince1970 / seconds).rounded())
    }

    /// Records `id` in `ledger` (the last `ledgerSize`) and says whether it was new.
    static func firstTime(_ id: String, ledger: String, defaults: UserDefaults) -> Bool {
        var sent = defaults.stringArray(forKey: ledger) ?? []
        guard !sent.contains(id) else { return false }
        sent.append(id)
        defaults.set(Array(sent.suffix(ledgerSize)), forKey: ledger)
        return true
    }
}

/// Receives clicks on Headroom's notifications: "Open Session" (or the alert itself) on a run
/// alert brings that run's session forward. Alerts show even while Headroom is in front.
final class NotificationResponder: NSObject, UNUserNotificationCenterDelegate, Sendable {
    private let openRun: @MainActor @Sendable (String) -> Void

    init(openRun: @escaping @MainActor @Sendable (String) -> Void) { self.openRun = openRun }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let action = response.actionIdentifier
        guard action == Notifier.openSessionAction || action == UNNotificationDefaultActionIdentifier,
              response.notification.request.content.categoryIdentifier == Notifier.runCategory,
              let run = response.notification.request.content.userInfo["run"] as? String else { return }
        await openRun(run)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
