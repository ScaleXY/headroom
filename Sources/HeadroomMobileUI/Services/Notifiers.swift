import Foundation
import HeadroomKit
import HeadroomSync
import UserNotifications

extension UNUserNotificationCenter {
    @MainActor fileprivate func add(_ id: String, title: String, body: String, thread: String, _ trigger: UNNotificationTrigger?) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.threadIdentifier = thread
        try? await add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }
}

/// Local notifications at times the Macs already reported, so they arrive on time even when no
/// sync does: a 5-hour session that warned is back, or a week is about to renew with room unused.
@MainActor
public enum ResetNotifier {
    public static func requestPermission() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    /// Replaces the pending notifications with the ones this feed calls for.
    public static func schedule(_ feed: WidgetFeed, sessionBack: Bool, weekRenews: Bool, now: Date = Date()) async {
        let center = UNUserNotificationCenter.current(), prefix = "headroom."
        var wanted: [String: (at: Date, title: String, body: String)] = [:]
        func want(_ id: String, _ resetsAt: Date, early: TimeInterval = 0, _ title: String, _ body: String) {
            let at = resetsAt - early
            if at > now { wanted["\(prefix)\(id).\(Int(resetsAt.timeIntervalSince1970))"] = (at, title, body) }
        }
        for p in feed.providers where p.isActive != false {
            if sessionBack, let s = p.session, let resetsAt = s.resetsAt, s.level >= .amber {
                want("session.\(p.key)", resetsAt, "\(p.name): 5-hour session is back", "A fresh session is ready. The full allowance is available again.")
            }
            if weekRenews, let w = p.week, w.left >= 0.2 {
                let what = w.scope.map { "\($0)'s limit" } ?? "this \(w.monthly == true ? "month" : "week")"
                want("week.\(p.key)", w.resetsAt, early: 3600, "\(w.scope ?? p.name) renews in an hour", "About \(w.left.percent) of \(what) is still unused.")
            }
        }
        // Identifier → body of what's pending.
        var pending: [String: String] = [:]
        for r in await center.pendingNotificationRequests() where r.identifier.hasPrefix(prefix) { pending[r.identifier] = r.content.body }
        let stale = pending.keys.filter { wanted[$0] == nil }
        if !stale.isEmpty { center.removePendingNotificationRequests(withIdentifiers: stale) }
        // The week's reminder quotes what's left, which moves: one whose words changed goes in again
        // (the same identifier replaces it).
        for (id, n) in wanted where pending[id] != n.body {
            let at = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: n.at)
            await center.add(id, title: n.title, body: n.body, thread: "headroom", UNCalendarNotificationTrigger(dateMatching: at, repeats: false))
        }
    }
}

/// Local notifications about agent runs, posted as a sync brings news: a run that newly needs an
/// answer (the question itself when the Mac shares it), one whose agent finished a long turn, or one
/// that finished. Unlike the reset reminders these can't be scheduled ahead, so they arrive as fast
/// as the Mac syncs and the phone is woken. Each episode alerts once (`RunAlertLedger`), however
/// many syncs repeat it. While you're at the Mac a needs-input alert is held, scheduled for two
/// minutes after you last touched it, and withdrawn if you answer there first.
@MainActor
public enum RunNotifier {
    /// Records what `runs` say and posts what's due. Sample data never notifies.
    public static func notify(_ runs: [RunDigest], prefs: MobilePreferences, isDemo: Bool, now: Date = Date()) async {
        guard !isDemo else { return }
        let before = prefs.runAlerts
        var ledger = before
        let decision = ledger.observe(runs, now: now, needsInput: prefs.notifyRunNeedsInput, finished: prefs.notifyRunFinished, stopped: prefs.notifyRunStopped)
        // Most rebuilds change nothing; skip the encode, the App Group write and the change notification.
        if ledger != before { prefs.runAlerts = ledger }
        let center = UNUserNotificationCenter.current(), prefix = "headroom-run.", held = { prefix + "held." + $0 }
        if !decision.withdraw.isEmpty { center.removePendingNotificationRequests(withIdentifiers: decision.withdraw.map(held)) }
        let presenter = RunsPresenter(now: now, calendar: .current, locale: .current)
        for alert in decision.due {
            let run = alert.run
            let copy = switch alert.kind {
            case .needsInput: presenter.needsInputAlert(run)
            case .stopped: presenter.turnEndedAlert(run)
            case .finished: presenter.finishedAlert(run)
            }
            // A held alert keeps one identifier, so a later sync moves it rather than adding another.
            let id = alert.deliverAt == nil ? "\(prefix)\(alert.kind.rawValue).\(run.id).\(Int(now.timeIntervalSince1970))" : held(run.id)
            await center.add(id, title: copy.title, body: copy.body, thread: "headroom.runs", alert.deliverAt.map {
                UNTimeIntervalNotificationTrigger(timeInterval: max(1, $0.timeIntervalSince(now)), repeats: false)
            })
        }
    }
}
