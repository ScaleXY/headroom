import Foundation
import HeadroomCore
import HeadroomKit

/// What runs are read against: each provider's limits as the snapshot states them, and what each
/// is spending on this Mac right now. Built by the model when its readings change, not per fold.
struct TaskLimitInputs {
    var providers: [ProviderSnapshot] = []
    var spend: [Provider: ProviderSpend] = [:]
}

/// Task tracking in the app: the transcript observer, the `tasks.json` writer and the run
/// notifications. Folds again on `TaskJournal.notification` (the CLI, hooks and run actions), on
/// new observed events, and once a minute while a run is live or an agent's end can only be seen
/// by polling. Idle (no timer, no work) when nothing is live.
@MainActor
final class TaskTracker {
    private(set) var runs: [TaskRun] = []
    /// Called on the main actor when `runs` changed.
    var onChange: (() -> Void)?

    private let observer: TaskObserver
    private let writer: TaskFeedWriter
    private let settings: AppSettings
    private let notifier: Notifier
    /// The providers' limits and spend, for the limit outlook (cached by the model).
    private let limits: @MainActor () -> TaskLimitInputs
    private var alerts = TaskAlerts()
    private var journalObserver: RefreshObserver?
    private var timer: Timer?
    /// Fires when a run next settles by the clock alone (a turn left for 12 hours, a session gone
    /// silent), so it moves to the settled runs and into history without waiting for other news.
    private var settleTimer: Timer?
    private var busy = false
    private var again = false
    private var stopped = false

    init(home: URL = SnapshotFile.directory, roots: LogRoots = .standard(), settings: AppSettings, notifier: Notifier,
         limits: @escaping @MainActor () -> TaskLimitInputs) {
        observer = TaskObserver(roots: roots, home: home)
        writer = TaskFeedWriter(home: home)
        self.settings = settings
        self.notifier = notifier
        self.limits = limits
    }

    /// Catches up on the last day of transcripts, then listens.
    func start() {
        journalObserver = RefreshObserver(name: TaskJournal.notification) { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        let t0 = Date()
        observe { observer in
            let report = await observer.scan(since: Date().addingTimeInterval(-TaskObserver.firstLook))
            diag.notice("tasks scan files=\(report.filesRead) bytes=\(report.bytes) events=\(report.events) \(Date().timeIntervalSince(t0), format: .fixed(precision: 2))s")
            return true
        }
    }

    /// Saves the observer's cursors (on quit).
    func flush() async { await observer.flush() }

    func stop() {
        stopped = true
        Task { await observer.flush() }
        journalObserver = nil
        timer?.invalidate()
        timer = nil
        settleTimer?.invalidate()
        settleTimer = nil
        if !runs.isEmpty { runs = []; onChange?() }
    }

    /// Paths the log watcher reported.
    func transcriptsChanged(_ paths: [String]) {
        observe { await $0.ingest(paths: paths).events > 0 }
    }

    /// FSEvents dropped events: look at everything changed in the last day.
    func rescan() {
        observe {
            _ = await $0.scan(since: Date().addingTimeInterval(-TaskObserver.firstLook))
            return true
        }
    }

    /// Has the observer look, then folds again when `look` says there's something to fold.
    private func observe(_ look: @escaping @Sendable (TaskObserver) async -> Bool) {
        Task { if await look(observer) { refresh() } }
    }

    /// Limits changed: only matters while something is live.
    func limitsChanged() {
        if runs.contains(where: { !$0.state.isTerminal }) { refresh() }
    }

    /// Folds and writes; calls that arrive meanwhile fold once more afterwards.
    func refresh() {
        guard !stopped else { return }
        guard !busy else { again = true; return }
        busy = true
        let inputs = limits()
        let staleAfter = settings.runQuietAfter
        Task {
            let result = await writer.refresh(hidden: await observer.boundChildren, providers: inputs.providers, spend: inputs.spend,
                                              staleAfter: staleAfter, calendar: Display.calendar, locale: Display.locale)
            finish(result.runs, polling: await observer.needsPolling)
        }
    }

    private func finish(_ new: [TaskRun], polling: Bool) {
        busy = false
        guard !stopped else { return }
        RunHistory.shared.record(new)
        if new != runs {
            runs = new
            onChange?()
        }
        for a in alerts.evaluate(new, now: Date(), quietAfter: settings.runQuietAfter, enabled: settings.taskNotifies) { notifier.post(a) }
        // Past an hour of quiet a run is stale and nothing about it moves with the clock.
        let live = new.contains { !$0.state.isTerminal && Date().timeIntervalSince($0.updatedAt) < 3600 }
        if !live, !polling {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            timer = .onMain(every: 60, tolerance: 15) { [weak self] in
                self?.observe { _ = await $0.poll(); return true }
            }
        }
        armSettle(new)
        if again { again = false; refresh() }
    }

    /// The next moment a run settles with nothing else happening: one fold just after it.
    private func armSettle(_ runs: [TaskRun]) {
        let next = runs.filter { !$0.isSettled && !$0.hidden && ($0.yourTurn || $0.state == .running) }
            .map { $0.updatedAt.addingTimeInterval($0.yourTurn ? TaskFold.leftAfterTurn : TaskFold.defaultAbandonAfter).timeIntervalSinceNow }
            .filter { $0 > 0 }.min()
        settleTimer?.invalidate()
        settleTimer = next.map { .onMain(every: $0 + 30, repeats: false, tolerance: 60) { [weak self] in self?.refresh() } }
    }
}
