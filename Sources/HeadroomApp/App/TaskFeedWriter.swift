import Foundation
import HeadroomCore
import HeadroomKit

/// Folds the task event files of the last week into `tasks.json`, with long observed runs
/// compacted (`TaskCompaction`) for the file and the app alike.
///
/// Runs are cached with their files' sizes and times: a run is read and folded again only when
/// its files changed, or while it's unfinished and recent (the stale overlay and the ETA move with
/// the clock); what was already read of a run's files is kept (`TaskJournalReader`), so a fold of a
/// live run decodes only the lines added since the last one. Calibration is `TaskFold.foldCalibrated`'s, computed across the cache: tokens per
/// effort unit come from done leaves, which don't depend on it, so only unfinished runs fold twice.
actor TaskFeedWriter {
    static let window: TimeInterval = 7 * 86400
    /// Unfinished runs quiet for longer are left as last folded.
    static let liveWindow: TimeInterval = 86400

    private let home: URL
    private let now: @Sendable () -> Date
    private let pid: Int32
    /// False for a one-off scan while the app keeps the file.
    private let writes: Bool
    private var cache: [String: (files: Files, run: TaskRun?)] = [:]
    /// The events of the runs read last time: live ones, read again on every refresh.
    private var reader = TaskJournalReader()
    private var lastBody: Data?
    private var lastRuns: [TaskRun]?
    private var prunedAt = Date.distantPast
    /// Folds done since launch, for tests and diagnostics.
    private(set) var folds = 0

    init(home: URL, pid: Int32 = getpid(), writes: Bool = true, now: @escaping @Sendable () -> Date = { Date() }) {
        self.home = home
        self.pid = pid
        self.writes = writes
        self.now = now
    }

    struct Result: Sendable {
        /// Most pressing first.
        var runs: [TaskRun]
        var wrote: Bool
    }

    /// Folds what changed, hides `hidden` runs (delegates' child sessions), reads each against
    /// the providers' limits and spend, and writes `tasks.json` if anything but its timestamp
    /// changed. `staleAfter` is how long a running task may be silent before it reads as quiet.
    func refresh(hidden: Set<String>, providers: [ProviderSnapshot], spend: [Provider: ProviderSpend] = [:],
                 staleAfter: TimeInterval = TaskFold.defaultStaleAfter, calendar: Calendar = .current, locale: Locale = .current) -> Result {
        let now = now()
        let since = now.addingTimeInterval(-Self.window).timeIntervalSince1970
        let files = listing()
        if now.timeIntervalSince(prunedAt) > 3600 {
            prunedAt = now
            prune(files, before: since)
        }
        cache = cache.filter { files[$0.key].map { $0.newest >= since } ?? false }
        func fold(_ run: String, _ events: [TaskEvent], tokensPerEffortUnit: Double? = nil) {
            cache[run]?.run = TaskFold.fold(events, now: now, staleAfter: staleAfter, tokensPerEffortUnit: tokensPerEffortUnit).first
            folds += 1
        }

        var events: [String: [TaskEvent]] = [:]
        for (run, f) in files where f.newest >= since {
            let c = cache[run]
            let live = c?.run.map { !$0.state.isTerminal && now.timeIntervalSince($0.updatedAt) < Self.liveWindow } ?? true
            guard c?.files != f || live else { continue }
            events[run] = reader.read(run: run, home: home)
            cache[run] = (f, nil)
        }
        reader.keep(only: Set(events.keys))
        for (run, list) in events { fold(run, list) }
        if let tpu = TaskFold.tokensPerEffortUnit(cache.values.compactMap(\.run)) {
            for (run, list) in events where cache[run]?.run?.state.isTerminal == false { fold(run, list, tokensPerEffortUnit: tpu) }
        }
        let runs = cache.values.compactMap(\.run).filter { !hidden.contains($0.id) && $0.updatedAt.timeIntervalSince1970 >= since }
            .map { TaskLimits.adjust(TaskCompaction.compact($0, now: now), providers: providers, spend: spend, now: now, calendar: calendar, locale: locale) }
            .sorted { ($0.updatedAt, $1.id) > ($1.updatedAt, $0.id) }
        return Result(runs: runs.sortedForDisplay(), wrote: writes && write(TasksFeed(generatedAt: now, writerPID: pid, runs: runs)))
    }

    /// Writes atomically, and only when the content apart from `generated_at` differs from what's on disk.
    private func write(_ feed: TasksFeed) -> Bool {
        // Cheaper than encoding a large feed to find it's the same.
        if lastBody != nil, feed.runs == lastRuns { return false }
        func body(_ feed: TasksFeed) -> Data? {
            var feed = feed
            feed.generatedAt = .distantPast
            return try? TasksFile.encoder().encode(feed)
        }
        guard let encoded = body(feed) else { return false }
        let url = TasksFile.url(home: home)
        let changed = encoded != lastBody ?? TasksFile.read(from: url).flatMap(body)
        if changed {
            do { try writeAtomically(TasksFile.encoder().encode(feed), to: url, as: "tasks", mode: 0o600) } catch { return false }
        }
        (lastBody, lastRuns) = (encoded, feed.runs)
        return changed
    }

    /// Size and modification time of a run's journal, then of its observed file.
    struct Files: Equatable {
        var signature: [Double] = [0, 0, 0, 0]
        var newest: Double { max(signature[1], signature[3]) }
    }

    /// Each run's event files.
    private func listing() -> [String: Files] {
        var out: [String: Files] = [:]
        for (i, stream) in TaskJournal.Stream.allCases.enumerated() {
            let dir = TaskJournal.directory(stream, home: home)
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { continue }
            for name in names where name.hasSuffix(".jsonl") {
                var st = stat()
                guard stat(dir.appendingPathComponent(name).path, &st) == 0 else { continue }
                out[String(name.dropLast(6)), default: Files()].signature.replaceSubrange(i * 2...i * 2 + 1, with: [
                    Double(st.st_size), Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9,
                ])
            }
        }
        return out
    }

    /// Deletes the event files of runs nobody has touched for a week.
    private func prune(_ files: [String: Files], before cutoff: Double) {
        for (run, f) in files where f.newest < cutoff {
            for s in TaskJournal.Stream.allCases { try? FileManager.default.removeItem(at: TaskJournal.url(run: run, stream: s, home: home)) }
        }
    }
}
