import AppKit
import HeadroomCore
import HeadroomKit
import HeadroomSync
import Network
import os

/// Diagnostics: counts and timings only (no paths, tokens or account data).
let diag = Logger(subsystem: "com.scalexy.headroom", category: "engine")

/// Persisted between launches (`state.plist`): history and last good readings. The ingestion
/// state (cursors, ledger) lives in `ingest.plist`, which the scan child reads and writes directly.
struct PersistedState: Codable, Sendable {
    var version = 2
    var history = HistoryStore()
    var lastGood: [String: LimitReading] = [:]
    var claudeRefreshLastRun: Date?
    var codexAccountKey: String?
    /// When each provider's account changed, for attributing synced activity. Optional, so state
    /// saved before sync existed still decodes (an added required field would wipe the history).
    var accountTimeline: AccountTimeline?
}

/// Owns every Core component and turns their results into presentation input. Main actor;
/// the Core actors do the work off the main thread.
@MainActor
final class AppModel {
    let settings: AppSettings
    private let notifier: Notifier
    private(set) var history = HistoryStore()
    private(set) var faults: [Provider: FaultMachine] = [:]
    private(set) var buckets = UsageBuckets()
    private(set) var serviceStatus: [Provider: ServiceStatus] = [:]
    private(set) var firstScanDone = false
    private(set) var scanProgress: String?
    var popoverOpen = false { didSet { if popoverOpen { popoverOpened() } } }

    /// Called on the main actor whenever anything visible changed.
    var onChange: (() -> Void)?

    private let store = PlistStore<PersistedState>.standard(named: "state.plist")
    private let ingestStore = PlistStore<IngestState>.standard(named: "ingest.plist")
    private var saver: DebouncedSaver?
    private var ingestor: LogIngestor
    /// `ingestor.persistRevision` last written to disk in full; nil when the files may be stale.
    private var savedIngestRevision: Int?
    /// The latest disk write, so writes land in the order they were asked for.
    private var lastWrite: Task<Bool, Never>?
    private var watcher: LogWatcher?
    private let resolver = CLIResolver()
    private let refresher: ClaudeRefresher
    private let claude: ClaudeUsageClient
    private let codex: CodexAppServerClient
    private let gemini: GeminiUsageClient
    private var geminiPlan: GeminiPlan?
    private var readyToRead = false
    private let statusClient = StatusClient()
    private var scheduler: AdaptiveScheduler
    /// Waits for the scheduler's next deadline.
    private var alarm: Task<Void, Never>?
    private var minuteTimer: Timer?
    private var refreshObserver: RefreshObserver?
    private var inFlight: Set<Provider> = []
    private var codexAccountKey: String?
    private var pricing: PricingEngine
    private var pricingOverrideStamp: Date?
    private var lastSnapshotBody: Data?
    private let widgets = WidgetPublisher()
    /// iPhone & Watch sync (Settings → iPhone & Watch).
    let publisher = CloudPublisher()
    /// Which account each provider was signed in with, and since when.
    private(set) var timeline = AccountTimeline()
    /// Agent runs being tracked, most pressing first (empty while task tracking is off).
    private(set) var taskRuns: [TaskRun] = []
    private var tasks: TaskTracker?
    /// The limits and spend runs are read against, rebuilt with the snapshot.
    private(set) var limitInputs = TaskLimitInputs()
    private var quietAfter: TimeInterval

    init(settings: AppSettings) {
        self.settings = settings
        geminiPlan = settings.geminiPlan
        quietAfter = settings.runQuietAfter
        notifier = Notifier(settings: settings)
        let persisted = store.load() ?? PersistedState()
        history = persisted.history
        codexAccountKey = persisted.codexAccountKey
        timeline = persisted.accountTimeline ?? AccountTimeline()
        pricing = PricingEngine.standard()
        pricingOverrideStamp = Self.overrideStamp()
        // Empty until the first scan; the scan child loads `ingest.plist` itself (see `fullScan`).
        ingestor = LogIngestor(pricer: Self.pricer(pricing), state: nil)
        scheduler = AdaptiveScheduler(enabled: settings.enabledProviders, statusChecksEnabled: settings.statusChecks)
        refresher = ClaudeRefresher(lastRun: persisted.claudeRefreshLastRun) { [resolver] in await resolver.path(for: .claude) }
        claude = ClaudeUsageClient(refresher: refresher)
        codex = CodexAppServerClient { [resolver] in await resolver.path(for: .codex) }
        gemini = GeminiUsageClient { [resolver] in await resolver.path(for: .agy) }
        for p in Provider.allCases { faults[p] = FaultMachine(provider: p, lastGood: persisted.lastGood[p.rawValue]) }
        faults[.gemini]?.updateLastGoodPlan(PlanCatalog.gemini(geminiPlan))
        notifier.openRun = { [weak self] id in
            // The tracker's runs, else the feed on disk (tracking may have been turned off since).
            let run = self?.taskRuns.first { $0.id == id } ?? TasksFile.read(from: TasksFile.url())?.run(id)
            if let run { RunActions.openSession(run) }
        }
    }

    nonisolated static func pricer(_ engine: PricingEngine) -> EventPricer {
        { event in
            let c = engine.price(event)
            return EventPrice(cost: ClassCost(input: c.input, cacheWrite: c.cacheWrite, cacheRead: c.cacheRead, output: c.output), priced: c.priced)
        }
    }

    private static func overrideStamp() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: PriceTable.defaultOverrideURL.path))?[.modificationDate] as? Date
    }

    // MARK: Lifecycle

    func start() {
        saver = DebouncedSaver(delay: .seconds(300)) { [weak self] in await self?.save() }
        startObservers()
        Task { [weak self] in
            var online = true
            for await path in NWPathMonitor() {
                if path.status == .satisfied, !online { self?.pathSatisfied() }
                online = path.status == .satisfied
            }
        }
        refreshObserver = RefreshObserver { [weak self] in
            Task { @MainActor in self?.refreshNow() }
        }
        publisher.onOtherMacsChange = { [weak self] in self?.onChange?() }
        Task {
            await applyCLIOverrides()
            if settings.needsGeminiSeed { settings.seedGemini(agyAvailable: await resolver.path(for: .agy) != nil) }
            scheduler.enabled = settings.enabledProviders
            readyToRead = true
            scheduler.refreshNow()
            tick()
            if settings.syncEnabled { Task { await publisher.start(model: self) } }
            await firstScan()
        }
    }

    /// The runs of the user's other Macs, most pressing first, for the Runs tab only (the menu
    /// bar, alerts, widgets and history stay this Mac's own). Empty unless task tracking, sync and
    /// "Show runs from your other Macs" are all on and sync is running.
    func remoteRuns(now: Date) -> [RunDigest] {
        guard settings.taskTracking, settings.syncEnabled, settings.showOtherMacsRuns, publisher.isRunning else { return [] }
        return publisher.remoteRuns(now: now)
    }

    func applyCLIOverrides() async {
        for tool in [CLITool.claude, .codex, .agy] { await resolver.setOverride(settings.cliPath(tool.rawValue), for: tool) }
    }

    func settingsChanged() {
        if geminiPlan != settings.geminiPlan {
            geminiPlan = settings.geminiPlan
            faults[.gemini]?.updateLastGoodPlan(PlanCatalog.gemini(geminiPlan))
            // The plan is the user's word, not Google's: a correction applies to this week too.
            history.forgetPlanThisWindow(for: .gemini)
        }
        scheduler.enabled = settings.enabledProviders
        scheduler.statusChecksEnabled = settings.statusChecks
        if !settings.statusChecks {
            serviceStatus = [:]
            for p in Provider.allCases { faults[p]?.applyStatus(nil) }
        }
        guard readyToRead else { return }
        Task {
            await applyCLIOverrides()
            // CLI-missing faults retry on settings changes.
            scheduler.refreshNow()
            tick()
        }
        if settings.syncEnabled, !publisher.isRunning, publisher.status == .off {
            Task { await publisher.start(model: self) }
        } else if !settings.syncEnabled, publisher.isRunning {
            publisher.stop()
        }
        if firstScanDone { updateTaskTracking() }
        if settings.runQuietAfter != quietAfter {
            quietAfter = settings.runQuietAfter
            tasks?.refresh()
        }
        changed()
    }

    /// Starts or stops the transcript observer and `tasks.json` writer to match the setting.
    private func updateTaskTracking() {
        if settings.taskTracking, tasks == nil {
            let t = TaskTracker(settings: settings, notifier: notifier) { [weak self] in self?.limitInputs ?? TaskLimitInputs() }
            t.onChange = { [weak self, weak t] in
                guard let self, let t else { return }
                self.taskRuns = t.runs
                self.onChange?()
                self.publisher.update()
            }
            tasks = t
            t.start()
        } else if !settings.taskTracking, let t = tasks {
            t.stop()
            tasks = nil
        }
    }

    private func firstScan() async {
        scanProgress = "Reading local logs…"
        changed()
        await fullScan()
        firstScanDone = true
        scanProgress = nil
        await absorbPassiveCodex()
        changed()
        await saver?.schedule()
        let roots = LogRoots.standard()
        watcher = LogWatcher(roots: roots.claude + roots.codex, latency: 3) { [weak self] paths, rescan in
            Task { @MainActor in await self?.logsChanged(paths: paths, rescan: rescan) }
        }
        _ = watcher?.start()
        updateTaskTracking()
    }

    /// Runs a full scan in a child process when possible (see `ScanChild`), in-process otherwise.
    private func fullScan() async {
        let t0 = Date()
        defer { diag.notice("full scan \(Date().timeIntervalSince(t0), format: .fixed(precision: 2))s") }
        if firstScanDone { await saveIngest() } // hand the child our latest cursors
        let scanned = Bundle.main.bundleURL.pathExtension == "app" ? await ScanChild.scan(stateURL: ingestStore.url) : nil
        if let state = scanned ?? (firstScanDone ? nil : ingestStore.load()) {
            ingestor = LogIngestor(pricer: Self.pricer(pricing), state: state)
            savedIngestRevision = nil
        }
        if scanned == nil {
            _ = await ingestor.scanAll()
            await saveIngest()
        }
        buckets = await ingestor.buckets()
        // File-backed, the ledger's pages don't count toward the resident footprint.
        await ingestor.mapLedger(file: ledgerURL)
        Memory.relieve()
    }

    private var ledgerURL: URL { ingestStore.url.deletingLastPathComponent().appendingPathComponent("ledger.bin") }

    /// Writes `ingest.plist` and `ledger.bin`, unless both already hold this ingestor's state:
    /// they are about 12 MB, and most saves come from limit reads that touch neither.
    private func saveIngest() async {
        let current = ingestor
        if let saved = savedIngestRevision, await current.persistRevision == saved { return }
        let (state, revision, mapped) = await current.exportState(mappingLedgerTo: ledgerURL)
        let written = await write { [ingestStore] in (try? ingestStore.save(state)) != nil }
        Memory.relieve()
        if written, mapped, current === ingestor { savedIngestRevision = revision }
    }

    /// Runs a disk write off the main actor, after any earlier one, so an older state never
    /// lands over a newer one. Awaiting it means the file is on disk.
    private func write(_ body: @escaping @Sendable () -> Bool) async -> Bool {
        let task = Task.detached(priority: .utility) { [lastWrite] in
            _ = await lastWrite?.value
            return body()
        }
        lastWrite = task
        return await task.value
    }

    private func logsChanged(paths: [String], rescan: Bool) async {
        if rescan {
            tasks?.rescan()
            diag.notice("watcher asked for a rescan (\(paths.count) paths)")
            await fullScan()
        } else {
            tasks?.transcriptsChanged(paths)
            let report = await ingestor.ingest(paths: paths)
            diag.notice("ingest files=\(report.filesRead) bytes=\(report.bytesProcessed) events=\(report.eventsAdded) \(report.seconds, format: .fixed(precision: 3))s")
            guard report.eventsAdded > 0 else { return }
            buckets = await ingestor.buckets()
        }
        scheduler.logActivity(at: Date())
        await absorbPassiveCodex()
        // Signed-out faults retry on log activity.
        for p in Provider.allCases where p != .gemini && faults[p]?.retryPolicy?.onLogActivity == true { scheduler.refreshNow([p]) }
        changed()
        await saver?.schedule()
        tick()
    }

    /// Fresh `rate_limits` from an `openai`-provider Codex session update the Codex reading without a spawn.
    private func absorbPassiveCodex() async {
        guard settings.enabledProviders.contains(.codex),
              var reading = await ingestor.passiveLimits()?.reading(accountKey: codexAccountKey) else { return }
        let current = faults[.codex]?.lastGood
        guard reading.fetchedAt > (current?.fetchedAt ?? .distantPast) else { return }
        // Keep the plan, credits and caps from the last full read for the same account.
        if let current, current.accountKey == reading.accountKey {
            reading.accountEmail = current.accountEmail
            reading.resetCredits = current.resetCredits
            reading.resetCreditsAvailable = current.resetCreditsAvailable
            reading.plan = reading.plan ?? current.plan
            reading.windows += current.modelCaps
        }
        accept(reading)
        scheduler.passiveCodexReading(at: reading.fetchedAt)
    }

    func save() async {
        let t0 = Date()
        defer { diag.notice("saved state \(Date().timeIntervalSince(t0), format: .fixed(precision: 2))s") }
        if firstScanDone { await saveIngest() }
        var state = PersistedState(history: history, codexAccountKey: codexAccountKey, accountTimeline: timeline)
        for (p, machine) in faults { state.lastGood[p.rawValue] = machine.lastGood }
        state.claudeRefreshLastRun = await refresher.lastRun
        _ = await write { [store, state] in (try? store.save(state)) != nil }
        Memory.relieve()
    }

    func flushOnQuit() async {
        await tasks?.flush()
        await publisher.quit()
        await save()
    }

    // MARK: Scheduling

    private func tick() {
        guard readyToRead else { return }
        for action in scheduler.due(at: Date()) {
            switch action {
            case .readLimits(let p): read(p)
            case .checkStatus(let p): checkStatus(p)
            }
        }
        armTimer()
    }

    private func armTimer() {
        alarm?.cancel()
        let now = Date()
        guard let next = scheduler.nextDeadline(at: now) else { return }
        let delay = max(next.timeIntervalSince(now), 1), leeway = scheduler.leeway(forDelay: delay)
        alarm = Task { [weak self] in
            if (try? await Task.sleep(for: .seconds(delay), tolerance: .seconds(leeway))) != nil { self?.tick() }
        }
    }

    func refreshNow() {
        guard readyToRead else { return }
        scheduler.refreshNow()
        if settings.statusChecks { for p in settings.enabledProviders { checkStatus(p) } }
        // `headroom --refresh` waits for a new generated_at: write once the fresh reads land
        // (or after 8 s, so the CLI never waits its full 10 s for nothing).
        pendingRefreshWrite = true
        tick()
        if inFlight.isEmpty { finishRefreshWrite() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in self?.finishRefreshWrite() }
    }

    private var pendingRefreshWrite = false

    private func finishRefreshWrite() {
        guard pendingRefreshWrite else { return }
        pendingRefreshWrite = false
        lastSnapshotBody = nil
        writeSnapshot()
    }

    private func popoverOpened() {
        scheduler.popoverOpened(at: Date())
        if Self.overrideStamp() != pricingOverrideStamp {
            pricingOverrideStamp = Self.overrideStamp()
            pricing = PricingEngine.standard()
            Task { [pricing] in
                await ingestor.reprice(Self.pricer(pricing))
                buckets = await ingestor.buckets()
                changed()
            }
        }
        tick()
    }

    private func read(_ p: Provider) {
        guard !inFlight.contains(p), settings.enabledProviders.contains(p) else { return }
        // Codex: a fresh passive reading from the logs skips the spawn.
        if p == .codex, scheduler.codexPassiveIsFresh(at: Date()) {
            return scheduler.recordLimitRead(p, at: Date(), succeeded: true, retryAt: nil)
        }
        inFlight.insert(p)
        Task { [popoverOpen] in
            let t0 = Date()
            var outcome: ProviderReadOutcome
            switch p {
            case .claude: outcome = await claude.read(popoverOpen: popoverOpen)
            case .codex: outcome = await codex.read()
            case .gemini:
                outcome = await gemini.read()
                outcome.reading?.plan = PlanCatalog.gemini(geminiPlan)
            }
            let faultText: String = outcome.fault.map { f in if case .failed(let r) = f { return "error: " + r }; return f.code } ?? "ok"
            diag.notice("read \(p.rawValue, privacy: .public) \(faultText, privacy: .public) \(Date().timeIntervalSince(t0), format: .fixed(precision: 2))s")
            inFlight.remove(p)
            let now = Date()
            faults[p]?.recordOutcome(outcome, at: now)
            if let reading = outcome.reading {
                if outcome.fault != nil {
                    history.record(settleUse(reading), now: now) // text fallback still extends the glide
                } else {
                    if p == .codex { codexAccountKey = reading.accountKey }
                    accept(reading)
                }
            }
            if outcome.fault != nil { checkStatus(p) }
            scheduler.recordLimitRead(p, at: now, succeeded: outcome.fault == nil, retryAt: faults[p]?.nextRetryAt)
            changed()
            if inFlight.isEmpty { finishRefreshWrite() }
            await saver?.schedule()
            armTimer()
        }
    }

    private func accept(_ raw: LimitReading) {
        let reading = settleUse(raw), p = reading.provider
        faults[p]?.recordSuccess(reading)
        history.record(reading, now: reading.fetchedAt)
        updateTrackers(reading)
        let key = reading.accountKey ?? PayloadBuilder.deviceScopedKey(p, deviceID: publisher.deviceID)
        if timeline.record(p, accountKey: key, at: reading.fetchedAt) { timeline.prune(before: Date().addingTimeInterval(-90 * 86400)) }
    }

    /// Which model limits are for a model in use, from the reading, the logs and the last half hour.
    private func settleUse(_ reading: LimitReading) -> LimitReading {
        guard !reading.modelCaps.isEmpty else { return reading }
        let key = HistoryStore.key(reading.provider, account: reading.accountKey)
        let now = Date()
        let recent = buckets.models(reading.provider, from: now.addingTimeInterval(-LimitUse.memory), to: now.addingTimeInterval(Double(UsageBuckets.slotSeconds)))
        var acct = history.accounts[key] ?? AccountHistory()
        let settled = LimitUse.settle(reading, recentModels: recent, memory: &acct.modelUse, now: now)
        history.accounts[key] = acct
        return settled
    }

    private func updateTrackers(_ reading: LimitReading) {
        let key = HistoryStore.key(reading.provider, account: reading.accountKey)
        guard var acct = history.accounts[key] else { return }
        let now = Date()
        func update(_ window: LimitWindow, _ current: PacingTracker?) -> PacingTracker {
            var tracker = current ?? PacingTracker(policy: .standard)
            tracker.update(PacingEngine.analyze(window: window, samples: acct.windows[window.id]?.samples ?? [], now: now), now: now)
            return tracker
        }
        if let headline = reading.headline, headline.resetsAt != nil { acct.tracker = update(headline, acct.tracker) }
        acct.modelTrackers = reading.modelCaps.filter { $0.resetsAt != nil }
            .reduce(into: [:]) { $0[$1.id] = update($1, acct.modelTrackers[$1.id]) }
        history.accounts[key] = acct
    }

    private func checkStatus(_ p: Provider) {
        guard settings.statusChecks, StatusPage.url(for: p) != nil else { return }
        Task {
            let status = await statusClient.fetch(p)
            diag.notice("status \(p.rawValue, privacy: .public) \(status?.level.rawValue ?? -1)")
            scheduler.recordStatusCheck(p, at: Date())
            if let status { serviceStatus[p] = status }
            faults[p]?.applyStatus(status)
            changed()
            armTimer()
        }
    }

    private func pathSatisfied() {
        scheduler.pathSatisfied(retrying: Set(faults.filter { $0.value.retryPolicy?.onPathSatisfied == true }.keys))
        tick()
    }

    private func startObservers() {
        let workspace = NSWorkspace.shared.notificationCenter, system = DistributedNotificationCenter.default()
        workspace.observe(NSWorkspace.willSleepNotification) { [weak self] in
            self?.scheduler.sleep()
            self?.alarm?.cancel()
        }
        workspace.observe(NSWorkspace.didWakeNotification) { [weak self] in
            self?.scheduler.wake(at: Date())
            self?.tick()
        }
        system.observe(Notification.Name("com.apple.screenIsLocked")) { [weak self] in
            self?.scheduler.screenLocked()
            self?.armTimer()
        }
        system.observe(Notification.Name("com.apple.screenIsUnlocked")) { [weak self] in
            self?.scheduler.screenUnlocked(at: Date())
            self?.tick()
        }
    }

    // MARK: Change propagation

    private func changed() {
        onChange?()
        let limits = writeSnapshot()
        notify()
        armMinuteTimer()
        // Runs fold again when a window or a block moved; spend alone waits for the next fold.
        if limits { tasks?.limitsChanged() }
    }

    private func notify() {
        guard firstScanDone else { return }
        notifier.evaluate(paceInputs(), presenter: presenter(now: Date()))
    }

    /// While a countdown is visible (session warning, blocked) or the popover is open, redraw once a minute.
    private func armMinuteTimer() {
        guard popoverOpen || menuBarHasCountdown() else {
            minuteTimer?.invalidate()
            minuteTimer = nil
            return
        }
        minuteTimer = minuteTimer ?? .onMain(every: 60, tolerance: 10) { [weak self] in
            self?.onChange?()
            self?.writeSnapshot()
            self?.notify()
            self?.armMinuteTimer()
        }
    }

    private func menuBarHasCountdown() -> Bool {
        let p = presenter(now: Date())
        return paceInputs().compactMap { p.menuBar($0)?.model }.contains { $0.session != nil || $0.blockedCountdown != nil }
    }

    // MARK: Presentation input

    /// A presenter with the user's 5-hour threshold and display options.
    func presenter(now: Date) -> Presenter {
        Presenter(now: now, policy: settings.policy, options: settings.presentation)
    }

    func paceInput(_ p: Provider, includeSyncedWeekCost: Bool = false) -> PaceInput {
        var input = PaceInput(provider: p, reading: faults[p]?.lastGood)
        input.fault = faults[p]?.fault
        input.planMonthlyOverride = settings.planPriceOverride(p)
        input.runSpend = runSpend(p)
        guard let reading = input.reading else { return input }
        let now = Date(), start = reading.headline?.windowStart
        if let acct = history.account(p, reading.accountKey) {
            input.samples = acct.windows.mapValues(\.samples)
            if let session = acct.session { input.samples[LimitWindow.sessionID()] = session.samples }
            // The session trail's last day, and every session in the week for the Limits lane.
            let since = min(now.addingTimeInterval(-(Presenter.sessionTrailHours + 5) * 3600), start ?? .distantFuture)
            input.pastSessions = acct.finishedSessions(since: since, now: now)
            input.smoothedState = acct.tracker?.shown
            input.smoothedStates = acct.shownStates
            if let early = acct.earlyResetAt, let start, early >= start { input.earlyResetAt = early }
        }
        if p != .gemini, let start {
            let key = publisher.syncKey(p, reading.accountKey)
            let remote = includeSyncedWeekCost ? otherMacs?.micros(p, accountKey: key, from: start, to: now) : nil
            input.weekCostMicros = buckets.totals(p, from: start, to: now).micros + (remote ?? 0)
        }
        return input
    }

    func paceInputs(includeSyncedWeekCost: Bool = false) -> [PaceInput] {
        Provider.allCases.filter(settings.enabledProviders.contains).map { paceInput($0, includeSyncedWeekCost: includeSyncedWeekCost) }
    }

    /// The soonest upcoming 5-hour session reset among the enabled providers.
    func nextSessionReset(now: Date = Date()) -> Date? {
        paceInputs().compactMap { $0.reading?.session?.resetsAt }.filter { $0 > now }.min()
    }

    var majorOutages: [Provider: String] {
        serviceStatus.compactMapValues { $0.level >= .majorOutage ? ($0.description ?? "Major outage") : nil }
    }

    /// Footer line: all good, or the outage.
    var footer: FooterModel {
        if let scan = scanProgress { return FooterModel(text: scan, status: .stale) }
        let outages = serviceStatus.filter { settings.enabledProviders.contains($0.key) && $0.value.isOutage }
        if let (p, s) = outages.min(by: { $0.key < $1.key }) {
            return FooterModel(text: s.description ?? "\(p.displayName) outage", status: .error)
        }
        return FooterModel(text: "All systems normal", status: .fresh)
    }

    private var otherMacs: OtherMacs? {
        settings.syncEnabled && publisher.isRunning ? publisher.otherMacs : nil
    }

    func aggregates() -> [HourAggregate] {
        let local = buckets.allSlots.map { s in
            let cost = s.totals.cost
            return HourAggregate(
                provider: s.key.provider, hour: Date(timeIntervalSince1970: Double(s.key.slot) * Double(UsageBuckets.slotSeconds)),
                model: s.model, project: s.project.isEmpty ? nil : s.project, tokens: s.totals.tokens,
                micros: s.totals.micros, priced: s.totals.unpricedTokens == 0,
                classMicros: ClassMicros(input: cost.input, cacheWrite: cost.cacheWrite, cacheRead: cost.cacheRead, output: cost.output))
        }
        return local + (otherMacs?.aggregates ?? [])
    }

    var pricingEngine: PricingEngine { pricing }

    // MARK: Snapshot

    /// Writes `snapshot.json` when it changed and keeps `limitInputs` in step. Returns whether the
    /// limits runs are read against moved (a 5-hour window or a block).
    @discardableResult
    private func writeSnapshot() -> Bool {
        widgets.update(WidgetFeedBuilder(now: Date()).build(model: self))
        publisher.update()
        let snapshot = SnapshotBuilder(now: Date()).build(model: self)
        let runProviders = snapshot.providers.filter { $0.id != .gemini }
        // The parts of a provider's snapshot a run's outlook depends on.
        let moved = !limitInputs.providers.elementsEqual(runProviders) { $0.id == $1.id && $0.session == $1.session && $0.blocked == $1.blocked }
        limitInputs = TaskLimitInputs(providers: runProviders, spend: providerSpend(runProviders, now: snapshot.generatedAt))
        var body = snapshot
        body.generatedAt = .distantPast
        let encoded = try? SnapshotFile.encoder().encode(body)
        if encoded != lastSnapshotBody {
            lastSnapshotBody = encoded
            try? writeAtomically(SnapshotFile.encoder().encode(snapshot), to: SnapshotFile.url, as: "snapshot", mode: 0o644)
        }
        return moved
    }

    /// What each provider is spending on this Mac: new tokens an hour over the last 45 to 60
    /// minutes (whole quarter-hour slots), and new tokens since its 5-hour window began.
    private func providerSpend(_ providers: [ProviderSnapshot], now: Date) -> [Provider: ProviderSpend] {
        let slot = TimeInterval(UsageBuckets.slotSeconds)
        let start = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / slot).rounded(.down) * slot - 3 * slot)
        let end = now.addingTimeInterval(slot) // through the slot in progress
        let hours = max(now.timeIntervalSince(start), 1800) / 3600
        return Dictionary(uniqueKeysWithValues: providers.map { s in
            let recent = buckets.totals(s.id, from: start, to: end).tokens.fresh
            let window = s.session?.resetsAt.flatMap { reset in
                reset > now ? buckets.totals(s.id, from: reset.addingTimeInterval(-5 * 3600), to: end).tokens.fresh : nil
            }
            return (s.id, ProviderSpend(tokensPerHour: Double(recent) / hours, windowTokens: window))
        })
    }

    /// Each live run's share of what `p` is spending right now, for Pace's "What's spending it".
    func runSpend(_ p: Provider) -> [RunSpend] {
        taskRuns.compactMap { r in
            guard !r.hidden, r.state == .running || r.state == .waiting, let o = r.limitOutlook, o.provider == p,
                  let share = o.share, share > 0 else { return nil }
            return RunSpend(title: RunsPresenter(now: r.updatedAt).label(r), share: share)
        }
    }
}

extension NotificationCenter {
    /// Runs `body` on the main actor each time `name` is posted, until the returned token is removed.
    @discardableResult
    func observe(_ name: Notification.Name, _ body: @escaping @MainActor () -> Void) -> NSObjectProtocol {
        addObserver(forName: name, object: nil, queue: .main) { _ in MainActor.assumeIsolated(body) }
    }
}

extension Timer {
    /// A timer on the main run loop; unless `mode` says otherwise it keeps firing while a menu is open.
    @MainActor
    static func onMain(every interval: TimeInterval, repeats: Bool = true, tolerance: TimeInterval = 0, in mode: RunLoop.Mode = .common,
                       _ body: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: repeats) { _ in MainActor.assumeIsolated(body) }
        timer.tolerance = tolerance
        RunLoop.main.add(timer, forMode: mode)
        return timer
    }
}
