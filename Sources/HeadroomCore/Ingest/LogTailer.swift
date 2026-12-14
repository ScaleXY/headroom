import Darwin
import Foundation
import HeadroomKit

/// Where the local logs live. Injectable for tests.
public struct LogRoots: Sendable, Hashable {
    public var claude: [URL]
    public var codex: [URL]

    public init(claude: [URL], codex: [URL]) {
        self.claude = claude
        self.codex = codex
    }

    public static func standard(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> LogRoots {
        LogRoots(
            claude: [home.appendingPathComponent(".claude/projects")],
            codex: [home.appendingPathComponent(".codex/sessions"), home.appendingPathComponent(".codex/archived_sessions")]
        )
    }

    var all: [(provider: Provider, root: URL)] { claude.map { (.claude, $0) } + codex.map { (.codex, $0) } }
}

/// Read position in one log file (PLAN §4.2). Keyed by the file's logical path:
/// its path without `.zst`, so a rollout compressed after it was tailed resumes in place.
public struct FileCursor: Codable, Sendable, Hashable {
    public var device: Int64
    public var inode: UInt64
    public var size: Int64
    /// Bytes consumed, in decoded bytes for `.zst` files. Always at a line boundary.
    public var offset: Int64
    public var mtime: Double
    public var compressed: Bool
    public var codex: CodexFileState?
}

/// What a scan did, for logs, the footer progress and the bench.
public struct ScanReport: Sendable {
    public var filesVisited = 0
    public var filesRead = 0
    /// Bytes read from disk plus bytes decoded from `.zst`.
    public var bytesProcessed: Int64 = 0
    public var eventsAdded = 0
    public var seconds: Double = 0
    public var errors: [String] = []
}

/// Result of reading one file, produced off the actor and merged serially.
struct FileResult: Sendable {
    var logical: String
    var cursor: FileCursor
    var items: [LogItem] = []
    var bytes: Int64 = 0
    var error: String?
}

extension stat {
    var mtime: Double { Double(st_mtimespec.tv_sec) + Double(st_mtimespec.tv_nsec) / 1e9 }
}

/// Pure file-reading logic. Nonisolated so the first scan can run files in parallel.
enum LogFileReader {
    static func fileStat(_ path: String) -> stat? {
        var st = stat()
        return fstatat(AT_FDCWD, path, &st, 0) == 0 && (st.st_mode & S_IFMT) == S_IFREG ? st : nil
    }

    static func isLog(_ path: String) -> Bool { path.hasSuffix(".jsonl") || path.hasSuffix(".jsonl.zst") }

    static func logicalPath(_ path: String) -> String { path.hasSuffix(".zst") ? String(path.dropLast(4)) : path }

    /// Every log below `root`, without those in the `skipped` folders.
    static func logs(under root: URL, skipping skipped: Set<String> = []) -> [String] {
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
        var logs: [String] = []
        while let url = files?.nextObject() as? URL {
            if skipped.contains(url.lastPathComponent) { files?.skipDescendants() }
            if isLog(url.path) { logs.append(url.path) }
        }
        return logs
    }

    /// Maps the first `length` bytes of `path` read-only while `body` runs. Nil when it can't be.
    static func withMapped<T>(_ path: String, length: Int, _ body: (UnsafePointer<UInt8>) -> T) -> T? {
        let fd = open(path, O_RDONLY), length = max(length, 1) // An empty file maps too; nothing in it is read.
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard let map = mmap(nil, length, PROT_READ, MAP_PRIVATE, fd, 0), map != MAP_FAILED else { return nil }
        defer { munmap(map, length) }
        return body(UnsafePointer(map.assumingMemoryBound(to: UInt8.self)))
    }

    /// Where the last whole line within `from..<to` ends: a trailing partial line is never consumed.
    static func lastLineEnd(_ base: UnsafePointer<UInt8>, from: Int, to: Int) -> Int {
        var end = to
        while end > from && base[end - 1] != 0x0A { end -= 1 }
        return end
    }

    /// Calls `body` with the offset and length of every line within `from..<to` that isn't empty.
    static func forEachLine(_ base: UnsafePointer<UInt8>, from: Int, to: Int, _ body: (Int, Int) -> Void) {
        var pos = from
        while pos < to {
            let end = base.find(0x0A, from: pos, to: to) ?? to
            if end > pos { body(pos, end - pos) }
            pos = end + 1
        }
    }

    /// Reads whatever is new in `path` since the cursor. Returns nil when there is nothing to do.
    static func read(path: String, provider: Provider, cursor old: FileCursor?) -> FileResult? {
        guard let st = fileStat(path) else { return nil }
        let compressed = path.hasSuffix(".zst")
        func cursor(at offset: Int64, _ codex: CodexFileState?) -> FileCursor {
            FileCursor(device: Int64(st.st_dev), inode: st.st_ino, size: st.st_size, offset: offset, mtime: st.mtime, compressed: compressed, codex: codex)
        }
        let same = old.map { $0.compressed == compressed && $0.device == Int64(st.st_dev) && $0.inode == st.st_ino } ?? false
        // A compressed file is immutable: done once read.
        if same, let old, old.size == st.st_size, compressed || old.offset == old.size { return nil }
        // A file compressed after it was tailed resumes where the plain one left off.
        let tailed = old.flatMap { !$0.compressed && (same || compressed) ? $0 : nil }
        var result = FileResult(logical: logicalPath(path), cursor: old ?? cursor(at: 0, nil))

        /// Parses the first `length` (decoded) bytes, from where they were left.
        func scan(_ base: UnsafePointer<UInt8>, _ length: Int) {
            let resume = tailed.flatMap { $0.offset <= length ? $0 : nil }
            let start = Int(resume?.offset ?? 0)
            let end = compressed ? length : lastLineEnd(base, from: start, to: length)
            var state: CodexFileState?
            if provider == .codex {
                var codex = resume?.codex ?? CodexFileState()
                forEachLine(base, from: start, to: end) { result.items += CodexLogParser.parse(base + $0, $1, state: &codex, fileKey: result.logical) }
                state = codex
            } else {
                scanClaude(base, from: start, to: end, logical: result.logical, into: &result.items)
            }
            result.cursor = cursor(at: Int64(end), state)
            result.bytes += Int64(end - start)
        }

        guard compressed else {
            let read: Void? = withMapped(path, length: Int(st.st_size)) { base in
                // Ask for read-ahead over the new region: cold first scans are I/O bound.
                let length = Int(st.st_size), from = Int(tailed?.offset ?? 0) & ~(Int(getpagesize()) - 1)
                for advice in [MADV_SEQUENTIAL, MADV_WILLNEED] where from < length {
                    madvise(UnsafeMutableRawPointer(mutating: base) + from, length - from, advice)
                }
                scan(base, length)
            }
            if read == nil { result.error = "unreadable: \(path)" }
            return result
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            result.error = "unreadable: \(path)"
            return result
        }
        result.bytes = Int64(data.count)
        do {
            try Zstd.decompress(data).withUnsafeBytes { scan($0.baseAddress!.assumingMemoryBound(to: UInt8.self), $0.count) }
        } catch {
            // Not read again until the file changes; what the plain file gave stays.
            result.cursor = cursor(at: old?.offset ?? 0, old?.codex)
            result.error = "zstd \(error): \(path)"
        }
        return result
    }

    /// Jumps between `"usage":{` occurrences instead of walking every line, so the large
    /// tool-result lines are skipped by memmem.
    private static func scanClaude(_ base: UnsafePointer<UInt8>, from: Int, to: Int, logical: String, into items: inout [LogItem]) {
        var pos = from
        while let at = base.find("\"usage\":{", from: pos, to: to) {
            let start = lastLineEnd(base, from: pos, to: at), end = base.find(0x0A, from: at, to: to) ?? to
            if let event = ClaudeLogParser.parse(base + start, end - start, fallbackKey: "@\(logical):\(start)") { items.append(.add(event)) }
            pos = end + 1
        }
    }
}

/// Persisted ingestion state: cursors, the event ledger and passive Codex limits.
public struct IngestState: Codable, Sendable {
    public var version = 1
    public var cursors: [String: FileCursor] = [:]
    public var models: [String] = []
    public var projects: [String] = []
    public var files: [String] = []
    /// Fixed-size binary ledger records (see `LedgerCodec`).
    public var ledger = Data()
    public var passiveLatest: PassiveCodexLimits?
    public var passiveTrusted: PassiveCodexLimits?
}

/// The ingestion actor (PLAN §4): tails Claude and Codex logs, dedupes, prices and buckets usage.
public actor LogIngestor {
    public let roots: LogRoots
    private var pricer: EventPricer
    private let retention: TimeInterval
    private let parallelism: Int
    private let now: @Sendable () -> Date

    /// What is saved, but for the ledger and its names.
    private var saved = IngestState()
    private var ledger = UsageLedger()
    /// Bumped whenever anything `exportState()` writes changes (cursors, ledger, passive limits),
    /// so a caller can skip rewriting a state file that is already current.
    public private(set) var persistRevision = 0

    public init(
        roots: LogRoots = .standard(),
        pricer: @escaping EventPricer,
        retention: TimeInterval = 35 * 86400,
        parallelism: Int = 4,
        state: IngestState? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.roots = roots
        self.pricer = pricer
        self.retention = retention
        self.parallelism = max(parallelism, 1)
        self.now = now
        if let state, state.version == 1 {
            ledger = UsageLedger(table: LedgerCodec.decodeTable(state.ledger), models: state.models, projects: state.projects, files: state.files)
            saved = IngestState(cursors: state.cursors, passiveLatest: state.passiveLatest, passiveTrusted: state.passiveTrusted)
            persistRevision += 1
        }
    }

    // MARK: Queries

    public func buckets() -> UsageBuckets { ledger.buckets }

    /// Latest passive Codex limits, from sessions on the `openai` provider only.
    public func passiveLimits() -> PassiveCodexLimits? { saved.passiveTrusted }

    public var eventCount: Int { ledger.entries.count }

    public func exportState() -> IngestState {
        IngestState(cursors: saved.cursors, models: ledger.buckets.models.all, projects: ledger.buckets.projects.all, files: ledger.files.all,
                    ledger: LedgerCodec.encode(ledger.entries), passiveLatest: saved.passiveLatest, passiveTrusted: saved.passiveTrusted)
    }

    /// Also moves the ledger into a read-only memory-mapped file (written here, atomically), so the
    /// resident app keeps only recent changes in memory. Safe to call again after each save.
    /// Returns the `persistRevision` the state was taken at and whether the mapping worked.
    @discardableResult
    public func exportState(mappingLedgerTo url: URL) -> (state: IngestState, revision: Int, mapped: Bool) {
        let state = exportState()
        return (state, persistRevision, (try? writeAtomically(state.ledger, to: url)) != nil && ledger.map(url))
    }

    public var ledgerIsMapped: Bool { ledger.entries.isMapped }

    public func reprice(_ pricer: @escaping EventPricer) {
        self.pricer = pricer
        ledger.reprice(pricer)
        persistRevision += 1
    }

    // MARK: Scanning

    private typealias Work = (path: String, provider: Provider, cursor: FileCursor?)

    /// Visits every log under the roots. Files never seen before are read only when modified within
    /// the retention window; known files are tailed from their cursor.
    public func scanAll() async -> ScanReport {
        let start = Date(), cutoff = now().addingTimeInterval(-retention)
        let candidates = roots.all.flatMap { provider, root in LogFileReader.logs(under: root).map { (path: $0, provider: provider) } }
        let present = Set(candidates.map(\.path))
        let work = candidates.compactMap { c -> Work? in
            let logical = LogFileReader.logicalPath(c.path)
            // While both forms exist (mid-compression), the plain file is authoritative.
            if c.path != logical, present.contains(logical) { return nil }
            let cursor = saved.cursors[logical]
            if cursor == nil, (LogFileReader.fileStat(c.path)?.mtime ?? -.infinity) < cutoff.timeIntervalSince1970 { return nil }
            return (c.path, c.provider, cursor)
        }
        var report = await run(work)
        report.filesVisited = candidates.count
        // Forget cursors of logs that no longer exist in either form.
        let logical = Set(present.map(LogFileReader.logicalPath))
        let before = (saved.cursors.count, eventCount)
        saved.cursors = saved.cursors.filter { logical.contains($0.key) }
        ledger.prune(before: cutoff)
        if before != (saved.cursors.count, eventCount) { persistRevision += 1 }
        report.seconds = Date().timeIntervalSince(start)
        return report
    }

    /// Tails specific files (from FSEvents). Unknown paths outside the roots are ignored.
    public func ingest(paths: [String]) async -> ScanReport {
        let start = Date()
        var seen = Set<String>()
        let work = paths.compactMap { path -> Work? in
            guard LogFileReader.isLog(path),
                  let provider = roots.all.first(where: { path.hasPrefix($0.root.path + "/") })?.provider, seen.insert(path).inserted else { return nil }
            let logical = LogFileReader.logicalPath(path)
            if path != logical, FileManager.default.fileExists(atPath: logical) { return nil }
            return (path, provider, saved.cursors[logical])
        }
        var report = await run(work)
        report.filesVisited = work.count
        report.seconds = Date().timeIntervalSince(start)
        return report
    }

    private func run(_ work: [Work]) async -> ScanReport {
        // Files never read before (the expensive ones) start first; order is otherwise by path.
        var queue = work.sorted { ($0.cursor == nil ? 0 : 1, $0.path) < ($1.cursor == nil ? 0 : 1, $1.path) }.makeIterator()
        var results: [FileResult] = []
        results.reserveCapacity(work.count)
        await withTaskGroup(of: FileResult?.self) { group in
            func start() {
                guard let w = queue.next() else { return }
                group.addTask(priority: .utility) { LogFileReader.read(path: w.path, provider: w.provider, cursor: w.cursor) }
            }
            for _ in 0..<parallelism { start() }
            while let result = await group.next() {
                if let result { results.append(result) }
                start()
            }
        }
        var report = ScanReport()
        for r in results.sorted(by: { $0.logical < $1.logical }) { merge(r, into: &report) }
        return report
    }

    private func merge(_ r: FileResult, into report: inout ScanReport) {
        // Any item may touch persisted state (a refused add still interns its file), so count them too.
        if saved.cursors[r.logical] != r.cursor || !r.items.isEmpty { persistRevision += 1 }
        saved.cursors[r.logical] = r.cursor
        report.filesRead += 1
        report.bytesProcessed += r.bytes
        if let e = r.error { report.errors.append(e) }
        for item in r.items {
            switch item {
            case .add(let event):
                if ledger.add(event, file: r.logical, price: pricer(event)) { report.eventsAdded += 1 }
            case .retract(let keys):
                ledger.retract(keys: keys)
            case .limits(let l):
                func newer(than old: PassiveCodexLimits?) -> Bool { old.map { l.timestamp >= $0.timestamp } ?? true }
                if newer(than: saved.passiveLatest) { saved.passiveLatest = l }
                if l.providerIsOpenAI, newer(than: saved.passiveTrusted) { saved.passiveTrusted = l }
            }
        }
    }
}
