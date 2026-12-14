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

    func provider(for path: String) -> Provider? {
        if claude.contains(where: { path.hasPrefix($0.path + "/") }) { return .claude }
        if codex.contains(where: { path.hasPrefix($0.path + "/") }) { return .codex }
        return nil
    }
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
    enum Item: Sendable {
        case add(UsageEvent)
        case retract([String])
        case limits(PassiveCodexLimits)
    }

    var logical: String
    var cursor: FileCursor
    var items: [Item] = []
    var bytes: Int64 = 0
    var error: String?
}

/// Pure file-reading logic. Nonisolated so the first scan can run files in parallel.
enum LogFileReader {
    struct Stat {
        var device: Int64
        var inode: UInt64
        var size: Int64
        var mtime: Double
    }

    static func fileStat(_ path: String) -> Stat? {
        var st = Darwin.stat()
        guard fstatat(AT_FDCWD, path, &st, 0) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
        return Stat(device: Int64(st.st_dev), inode: UInt64(st.st_ino), size: Int64(st.st_size), mtime: mtime)
    }

    static func logicalPath(_ path: String) -> String {
        path.hasSuffix(".zst") ? String(path.dropLast(4)) : path
    }

    /// What kept a file from being mapped.
    enum MapFailure: String, Error { case open, mmap }

    /// Maps the first `length` bytes of `path` read-only while `body` runs.
    static func withMapped<T>(_ path: String, length: Int, _ body: (UnsafePointer<UInt8>) -> T) throws(MapFailure) -> T {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { throw .open }
        defer { close(fd) }
        guard let map = mmap(nil, length, PROT_READ, MAP_PRIVATE, fd, 0), map != MAP_FAILED else { throw .mmap }
        defer { munmap(map, length) }
        return body(UnsafePointer(map.assumingMemoryBound(to: UInt8.self)))
    }

    /// Where the last whole line within `from..<to` ends: a trailing partial line is never consumed.
    static func lastLineEnd(_ base: UnsafePointer<UInt8>, from: Int, to: Int) -> Int {
        var end = to
        while end > from && base[end - 1] != 0x0A { end -= 1 }
        return end
    }

    /// Reads whatever is new in `path` since the cursor. Returns nil when there is nothing to do.
    static func read(path: String, provider: Provider, cursor old: FileCursor?) -> FileResult? {
        guard provider != .gemini, let st = fileStat(path) else { return nil }
        let compressed = path.hasSuffix(".zst")
        let logical = logicalPath(path)
        func cursor(at offset: Int64, _ codex: CodexFileState? = nil) -> FileCursor {
            FileCursor(device: st.device, inode: st.inode, size: st.size, offset: offset, mtime: st.mtime, compressed: compressed,
                       codex: provider == .codex ? codex : nil)
        }
        func failed(_ what: String, bytes: Int64 = 0) -> FileResult {
            FileResult(logical: logical, cursor: old ?? cursor(at: 0), bytes: bytes, error: "\(what): \(path)")
        }
        /// Parses the file's (decoded) bytes from where `resume` left off up to `end`.
        func scan(_ base: UnsafePointer<UInt8>, after resume: FileCursor?, to end: Int, bytes: Int64 = 0) -> FileResult {
            let start = Int(resume?.offset ?? 0)
            var state = resume?.codex ?? CodexFileState()
            var items: [FileResult.Item] = []
            switch provider {
            case .claude: scanClaude(base, from: start, to: end, logical: logical, into: &items)
            case .codex: scanCodex(base, from: start, to: end, logical: logical, state: &state, into: &items)
            case .gemini: break
            }
            return FileResult(logical: logical, cursor: cursor(at: Int64(end), state), items: items, bytes: bytes + Int64(end - start))
        }

        if compressed {
            // Immutable: done once its decoded bytes are consumed.
            if let c = old, c.compressed, c.device == st.device, c.inode == st.inode, c.size == st.size { return nil }
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return failed("unreadable") }
            do {
                let decoded = try Zstd.decompress(data)
                // Resume where the plain file left off when it was tailed before compression.
                let resume = old.flatMap { !$0.compressed && $0.offset <= Int64(decoded.count) ? $0 : nil }
                return decoded.withUnsafeBytes {
                    scan($0.baseAddress!.assumingMemoryBound(to: UInt8.self), after: resume, to: $0.count, bytes: Int64(data.count))
                }
            } catch {
                // Not read again until the file changes; what the plain file gave stays.
                var result = failed("zstd \(error)", bytes: Int64(data.count))
                result.cursor = cursor(at: old?.offset ?? 0)
                result.cursor.codex = old?.codex
                return result
            }
        }

        let resume = old.flatMap { !$0.compressed && $0.device == st.device && $0.inode == st.inode && $0.offset <= st.size ? $0 : nil }
        if let resume, resume.size == st.size, resume.offset == st.size { return nil }
        let start = Int(resume?.offset ?? 0), length = Int(st.size)
        guard length > start else {
            return FileResult(logical: logical, cursor: cursor(at: Int64(start), resume?.codex ?? CodexFileState()))
        }
        do {
            return try withMapped(path, length: length) { base in
                // Ask for read-ahead over the new region: cold first scans are I/O bound.
                let pageStart = start & ~(Int(getpagesize()) - 1)
                let region = UnsafeMutableRawPointer(mutating: base) + pageStart
                madvise(region, length - pageStart, MADV_SEQUENTIAL)
                madvise(region, length - pageStart, MADV_WILLNEED)
                return scan(base, after: resume, to: lastLineEnd(base, from: start, to: length))
            }
        } catch {
            return failed("\(error)")
        }
    }

    /// Jumps between `"usage":{` occurrences instead of walking every line, so the large
    /// tool-result lines are skipped by memmem.
    static func scanClaude(_ base: UnsafePointer<UInt8>, from: Int, to: Int, logical: String, into items: inout [FileResult.Item]) {
        var pos = from
        while let at = base.find("\"usage\":{", from: pos, to: to) {
            var start = at
            while start > pos && base[start - 1] != 0x0A { start -= 1 }
            let lineEnd = base.find(0x0A, from: at, to: to) ?? to
            if let event = ClaudeLogParser.parse(base + start, lineEnd - start, fallbackKey: "@\(logical):\(start)") {
                items.append(.add(event))
            }
            pos = lineEnd + 1
        }
    }

    static func scanCodex(_ base: UnsafePointer<UInt8>, from: Int, to: Int, logical: String,
                          state: inout CodexFileState, into items: inout [FileResult.Item]) {
        var pos = from
        while pos < to {
            let lineEnd = base.find(0x0A, from: pos, to: to) ?? to
            if lineEnd > pos {
                switch CodexLogParser.parse(base + pos, lineEnd - pos, state: &state, fileKey: logical) {
                case .none: break
                case .event(let e): items.append(.add(e))
                case .eventRetracting(let e, let keys): items += [.retract(keys), .add(e)]
                case .limits(let l): items.append(.limits(l))
                case .legacy(let e, let l):
                    if let e { items.append(.add(e)) }
                    if let l { items.append(.limits(l)) }
                }
            }
            pos = lineEnd + 1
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

    private var cursors: [String: FileCursor] = [:]
    private var ledger = UsageLedger()
    private var passiveLatest: PassiveCodexLimits?
    private var passiveTrusted: PassiveCodexLimits?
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
            cursors = state.cursors
            ledger = UsageLedger(table: LedgerCodec.decodeTable(state.ledger), models: state.models,
                                 projects: state.projects, files: state.files)
            passiveLatest = state.passiveLatest
            passiveTrusted = state.passiveTrusted
            persistRevision += 1
        }
    }

    // MARK: Queries

    public func buckets() -> UsageBuckets { ledger.buckets }

    /// Latest passive Codex limits. Trusted readings come only from `openai`-provider sessions.
    public func passiveLimits(trustedOnly: Bool = true) -> PassiveCodexLimits? {
        trustedOnly ? passiveTrusted : passiveLatest
    }

    public var eventCount: Int { ledger.entries.count }

    public func exportState() -> IngestState {
        state(ledger: LedgerCodec.encode(ledger.entries))
    }

    /// `exportState()` and `mapLedger(file:)` in one step, encoding the ledger once for both.
    /// Also returns the `persistRevision` the state was taken at and whether the mapping worked.
    public func exportState(mappingLedgerTo url: URL) -> (state: IngestState, revision: Int, mapped: Bool) {
        let data = LedgerCodec.encode(ledger.entries)
        let mapped = mapLedger(data, file: url)
        return (state(ledger: data), persistRevision, mapped)
    }

    private func state(ledger data: Data) -> IngestState {
        IngestState(cursors: cursors, models: ledger.buckets.models, projects: ledger.buckets.projects, files: ledger.files, ledger: data,
                    passiveLatest: passiveLatest, passiveTrusted: passiveTrusted)
    }

    /// Moves the ledger into a read-only memory-mapped file (written here, atomically), so the
    /// resident app keeps only recent changes in memory. Safe to call again after each save.
    @discardableResult
    public func mapLedger(file url: URL) -> Bool {
        mapLedger(LedgerCodec.encode(ledger.entries), file: url)
    }

    /// `data` must be the encoding of the current `ledger.entries`.
    private func mapLedger(_ data: Data, file url: URL) -> Bool {
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).tmp")
        do { try data.write(to: tmp) } catch { return false }
        guard rename(tmp.path, url.path) == 0, let table = ContributionTable(mappedFile: url), table.count == ledger.entries.count else {
            try? FileManager.default.removeItem(at: tmp)
            return false
        }
        ledger.entries = table
        return true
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
        let t0 = Date()
        let cutoff = now().addingTimeInterval(-retention).timeIntervalSince1970
        let candidates = roots.claude.flatMap { Self.enumerate($0, provider: .claude) } + roots.codex.flatMap { Self.enumerate($0, provider: .codex) }
        let present = Set(candidates.map(\.path))
        let work = candidates.compactMap { c -> Work? in
            let logical = LogFileReader.logicalPath(c.path)
            // While both forms exist (mid-compression), the plain file is authoritative.
            if c.path != logical, present.contains(logical) { return nil }
            let cursor = cursors[logical]
            if cursor == nil, (LogFileReader.fileStat(c.path)?.mtime ?? -.infinity) < cutoff { return nil }
            return (c.path, c.provider, cursor)
        }
        var report = await run(work)
        report.filesVisited = candidates.count
        // Forget cursors of logs that no longer exist in either form.
        let logical = Set(present.map(LogFileReader.logicalPath))
        let before = (cursors.count, ledger.entries.count)
        cursors = cursors.filter { logical.contains($0.key) }
        ledger.prune(before: now().addingTimeInterval(-retention))
        if before != (cursors.count, ledger.entries.count) { persistRevision += 1 }
        report.seconds = Date().timeIntervalSince(t0)
        return report
    }

    /// Tails specific files (from FSEvents). Unknown paths outside the roots are ignored.
    public func ingest(paths: [String]) async -> ScanReport {
        let t0 = Date()
        var seen = Set<String>()
        let work = paths.compactMap { path -> Work? in
            guard path.hasSuffix(".jsonl") || path.hasSuffix(".jsonl.zst"), let provider = roots.provider(for: path),
                  seen.insert(path).inserted else { return nil }
            let logical = LogFileReader.logicalPath(path)
            if path != logical, FileManager.default.fileExists(atPath: logical) { return nil }
            return (path, provider, cursors[logical])
        }
        var report = await run(work)
        report.filesVisited = work.count
        report.seconds = Date().timeIntervalSince(t0)
        return report
    }

    private func run(_ work: [Work]) async -> ScanReport {
        // Files never read before (the expensive ones) start first; order is otherwise by path.
        var queue = work.sorted { ($0.cursor == nil ? 0 : 1, $0.path) < ($1.cursor == nil ? 0 : 1, $1.path) }.makeIterator()
        var results: [FileResult] = []
        results.reserveCapacity(work.count)
        await withTaskGroup(of: FileResult?.self) { group in
            var running = 0
            while true {
                while running < parallelism, let w = queue.next() {
                    group.addTask(priority: .utility) { LogFileReader.read(path: w.path, provider: w.provider, cursor: w.cursor) }
                    running += 1
                }
                guard let result = await group.next() else { break }
                running -= 1
                if let result { results.append(result) }
            }
        }
        var report = ScanReport()
        for r in results.sorted(by: { $0.logical < $1.logical }) { merge(r, into: &report) }
        return report
    }

    private func merge(_ r: FileResult, into report: inout ScanReport) {
        // Any item may touch persisted state (a refused add still interns its file), so count them too.
        if cursors[r.logical] != r.cursor || !r.items.isEmpty { persistRevision += 1 }
        cursors[r.logical] = r.cursor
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
                if newer(than: passiveLatest) { passiveLatest = l }
                if l.providerIsOpenAI, newer(than: passiveTrusted) { passiveTrusted = l }
            }
        }
    }

    static func enumerate(_ root: URL, provider: Provider) -> [(path: String, provider: Provider)] {
        guard provider != .gemini, let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
                                                      options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        return e.compactMap { ($0 as? URL)?.path }
            .filter { $0.hasSuffix(".jsonl") || (provider == .codex && $0.hasSuffix(".jsonl.zst")) }
            .map { ($0, provider) }
    }
}
