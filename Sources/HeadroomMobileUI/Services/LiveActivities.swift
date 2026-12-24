#if canImport(ActivityKit) && os(iOS)
import ActivityKit
import Foundation
import HeadroomKit
import HeadroomSync
import HeadroomWidgetUI

extension Activity where Attributes.ContentState: Sendable {
    /// Every activity still on screen: active, stale or not yet shown. One past its stale date is
    /// still there to be updated or ended; only ended and dismissed ones are past managing.
    fileprivate static var current: [Activity] { activities.filter { $0.activityState != .ended && $0.activityState != .dismissed } }

    // Activities aren't Sendable, so the async calls find them again by ID off the main actor.
    nonisolated fileprivate static func update(_ id: String, _ content: ActivityContent<ContentState>, alert: AlertConfiguration? = nil) async {
        for a in activities where a.id == id { await a.update(content, alertConfiguration: alert) }
    }

    nonisolated fileprivate static func end(_ id: String, _ content: ActivityContent<ContentState>? = nil, _ policy: ActivityUIDismissalPolicy = .immediate) async {
        for a in activities where a.id == id { await a.end(content, dismissalPolicy: policy) }
    }
}

/// How long a finished activity lingers on the Lock Screen.
private let linger: TimeInterval = 15 * 60

/// The 5-hour session Live Activity: started from the app (or a widget's Track button), updated
/// whenever the app rebuilds (in the foreground, or woken by a sync), and ended at the reset.
/// Between updates it stays right on its own: the countdown ticks, and it greys out when stale.
/// Each call returns once the system has the change: a background wake ends right after, and the
/// next call must find what this one left.
@MainActor
public final class LiveActivityController {
    private typealias Session = Activity<SessionActivityAttributes>
    private var alerted: [String: SessionLevel] = [:]
    /// Account → the reset of the session a person stopped tracking: not started again by itself. Kept between
    /// launches: iOS ends the app in the background long before the session is over.
    private var stopped: [String: Date] { didSet { defaults?.set(stopped, forKey: Self.key) } }
    private let defaults = UserDefaults(suiteName: FeedFile.appGroup)
    private static let key = "liveActivity.stopped"

    public init() { stopped = defaults?.dictionary(forKey: Self.key) as? [String: Date] ?? [:] }

    public var tracked: Set<String> { Set(Session.current.map(\.attributes.accountID)) }

    /// Starts tracking an account's running session.
    public func start(_ accountID: String, feed: WidgetFeed) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled, !tracked.contains(accountID), let p = feed.account(accountID),
              let state = SessionActivityState.from(p, generatedAt: feed.generatedAt) else { return }
        _ = try? Session.request(attributes: SessionActivityAttributes(accountID: accountID, provider: p.id, shortLabel: p.name), content: content(state))
        alerted[accountID] = state.level
        stopped[accountID] = nil
    }

    public func stop(_ accountID: String) async {
        for activity in Session.activities where activity.attributes.accountID == accountID {
            stopped[accountID] = activity.content.state.resetsAt
            await Session.end(activity.id)
        }
    }

    /// Brings every running activity up to date, ends the ones whose session is over, and (when
    /// asked, in the foreground) starts one for each account with a session running.
    public func sync(_ feed: WidgetFeed, autoStart: Bool) async {
        for activity in Session.current {
            let id = activity.id, account = activity.attributes.accountID
            guard let p = feed.account(account) else {
                // Its data was removed from iCloud, or sample data is showing: nothing to say about it.
                await Session.end(id)
                continue
            }
            guard let state = SessionActivityState.from(p, generatedAt: feed.generatedAt), state.resetsAt > Date() else {
                await Session.end(id, ActivityContent(state: activity.content.state.over(at: Date()), staleDate: nil), .after(Date() + linger))
                alerted[account] = nil
                continue
            }
            // Ring the bell once per level, only as it escalates. A fresh launch (a sync's wake)
            // remembers nothing: the level the activity already shows has rung.
            let rings = state.level > (alerted[account] ?? activity.content.state.level) && state.level >= .amber
            let alert = rings ? AlertConfiguration(title: "\(activity.attributes.shortLabel): 5-hour session \(state.used.percent) used",
                                                   body: "\(state.forecast(Copy(now: Date())))", sound: .default) : nil
            if rings { alerted[account] = state.level }
            let next = content(state)
            await Session.update(id, next, alert: alert)
        }
        guard autoStart else { return }
        for p in feed.providers where p.isActive != false && p.session?.isIdle == false {
            guard let key = p.account, let resetsAt = p.session?.resetsAt else { continue }
            // Reads of one session can put its reset a little apart.
            if let last = stopped[key], abs(last.timeIntervalSince(resetsAt)) < 600 { continue }
            start(key, feed: feed)
        }
    }

    /// Half an hour without an update, and iOS shows the activity as stale.
    private func content(_ state: SessionActivityState) -> ActivityContent<SessionActivityState> {
        ActivityContent(state: state, staleDate: min(state.resetsAt, state.updatedAt + 30 * 60), relevanceScore: state.level >= .amber ? 100 : 50)
    }
}

/// The agent-run Live Activity: one at a time, for the most pressing live run on any Mac.
///
/// ActivityKit lets an app start an activity only from the foreground (a background start needs
/// push-to-start, which needs a server), so it starts when Headroom is opened with a run live.
/// Once started, every rebuild (in the foreground, or when a sync wakes the app) updates it and
/// ends it when the run finishes or its Mac goes quiet. Between wakes it can't change; the stale
/// date greys it out when no word has come for a while, and the next wake brings it back (or ends
/// it), so a stale activity is managed like a live one rather than left behind.
@MainActor
public final class RunActivityController {
    private typealias Run = Activity<RunActivityAttributes>

    public init() {}

    /// Brings the activity up to date with `runs` (most pressing first). `canStart` while in the
    /// foreground: the only time a new activity may be requested, or one swapped for a more
    /// pressing run.
    public func sync(_ runs: [RunDigest], enabled: Bool, canStart: Bool, now: Date = Date()) async {
        let presenter = RunsPresenter(here: now)
        // The Mac publishes progress at least every 5 minutes and a heartbeat every 10 while a run is
        // live: after 20 without an update, iOS shows the activity as stale.
        let content = { (run: RunDigest) in
            ActivityContent(state: RunActivityState.from(run, presenter: presenter), staleDate: now + 20 * 60, relevanceScore: run.needsInput ? 100 : 60)
        }
        let target = enabled ? runs.first(where: \.isLive) : nil
        var kept = false
        for activity in Run.current {
            let id = activity.id, run = runs.first { $0.id == activity.attributes.runID }
            if let run, run.isLive, enabled {
                // One at a time: a second one goes, and in the foreground a more pressing run takes over.
                if kept || (canStart && target?.id != run.id) {
                    await Run.end(id)
                } else {
                    kept = true
                    let next = content(run)
                    await Run.update(id, next)
                }
            } else {
                // Finished: show how it ended for a while. Gone or its Mac quiet: say so, then go.
                let final = run.map { ActivityContent(state: RunActivityState.from($0, presenter: presenter), staleDate: nil) }
                let policy = run?.state.isTerminal == true ? ActivityUIDismissalPolicy.after(now + linger) : .immediate
                await Run.end(id, final, policy)
            }
        }
        guard canStart, !kept, let target, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        _ = try? Run.request(attributes: RunActivityAttributes(runID: target.id), content: content(target))
    }
}
#endif
