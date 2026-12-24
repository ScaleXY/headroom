import Foundation

/// The append-only event files under `<home>/tasks/`: `journal/<run>.jsonl` for what agents,
/// hooks and people declare, `observed/<run>.jsonl` for what the app reads from harness
/// transcripts. Directories are 0700, files 0600.
public enum TaskJournal {
    /// Darwin notification posted after appending, so watchers fold again.
    public static let notification = "com.scalexy.headroom.tasks"

    public enum Stream: String, CaseIterable, Sendable {
        case journal, observed
    }

    public static func directory(home: URL) -> URL { home.appendingPathComponent("tasks", isDirectory: true) }

    public static func directory(_ stream: Stream, home: URL) -> URL {
        directory(home: home).appendingPathComponent(stream.rawValue, isDirectory: true)
    }

    public static func url(run: String, stream: Stream, home: URL) -> URL {
        directory(stream, home: home).appendingPathComponent("\(run).jsonl")
    }

    public struct BadRunID: Error { public var run: String }

    /// One JSON object and a newline.
    public static func line(_ e: TaskEvent) throws -> Data {
        var data = try encoder().encode(e)
        data.append(0x0A)
        return data
    }

    /// An observed file is compacted each time it grows past another multiple of this.
    public static let compactEvery = 512 * 1024

    /// Appends each event to its run's file as a single `write` on an `O_APPEND` descriptor, so
    /// concurrent writers never interleave within a line. An observed file that grows past another
    /// `compactEvery` bytes is compacted (`compactObserved`).
    public static func append(_ events: [TaskEvent], stream: Stream, home: URL) throws {
        try makeDirectory(directory(home: home))
        try makeDirectory(directory(stream, home: home))
        func check(_ ok: Bool) throws { if !ok { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) } }
        var grown: Set<String> = []
        for e in events {
            guard TaskRunID.sanitize(e.run) == e.run else { throw BadRunID(run: e.run) }
            let bytes = try line(e)
            let fd = open(url(run: e.run, stream: stream, home: home).path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
            try check(fd >= 0)
            defer { close(fd) }
            let before = Int(status(fd)?.st_size ?? 0)
            try check(bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) } == bytes.count)
            if stream == .observed, (before + bytes.count) / compactEvery > before / compactEvery { grown.insert(e.run) }
        }
        for run in grown.sorted() { compactObserved(run: run, home: home) }
    }

    static func makeDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    static func status(_ fd: Int32) -> stat? {
        var st = stat()
        return fstat(fd, &st) == 0 ? st : nil
    }

    /// Rewrites a run's observed file without the activity lines that change nothing the fold
    /// reports: within a stretch of one attempt's activity (other attempts' activity aside, nothing
    /// else in between), a line whose neighbours are within `TaskFold.workingGap` of each other,
    /// older than `TaskFold.recentLookback` plus an hour before the run's last event. Folding before
    /// and after gives the same runs. Written beside and renamed over, so readers see one or the
    /// other. The observer is the file's only writer. Returns how many lines went.
    @discardableResult
    public static func compactObserved(run: String, home: URL) -> Int {
        let file = url(run: run, stream: .observed, home: home)
        guard let data = try? Data(contentsOf: file) else { return 0 }
        let lines = data.split(separator: 0x0A, omittingEmptySubsequences: false), d = decoder()
        let drop = TaskCompaction.droppableActivity(journal: read(run: run, stream: .journal, home: home),
                                                    observed: lines.map { try? d.decode(TaskEvent.self, from: Data($0)) })
        guard !drop.isEmpty else { return 0 }
        // Each line keeps its own newline: with the last one gone, the next append still starts a line.
        var out = Data(capacity: data.count)
        for (i, line) in lines.enumerated() where !drop.contains(i) { out += i < lines.count - 1 ? line + [0x0A] : line }
        let tmp = file.deletingLastPathComponent().appendingPathComponent(".\(run).jsonl.compact-\(getpid())")
        guard FileManager.default.createFile(atPath: tmp.path, contents: out, attributes: [.posixPermissions: 0o600]),
              rename(tmp.path, file.path) == 0 else {
            try? FileManager.default.removeItem(at: tmp)
            return 0
        }
        return drop.count
    }

    /// Every line that decodes. Blank, torn, malformed and unknown-op lines are skipped one by one.
    public static func decode(_ data: Data) -> [TaskEvent] {
        let d = decoder()
        return data.split(separator: 0x0A).compactMap { try? d.decode(TaskEvent.self, from: Data($0)) }
    }

    /// One run's events: the journal, then the observed file (the fold keeps that order for ties).
    public static func read(run: String, home: URL) -> [TaskEvent] { Stream.allCases.flatMap { read(run: run, stream: $0, home: home) } }

    /// The events in one of a run's files; none when it can't be read.
    public static func read(run: String, stream: Stream, home: URL) -> [TaskEvent] {
        (try? Data(contentsOf: url(run: run, stream: stream, home: home))).map(decode) ?? []
    }

    /// Runs with an event file, optionally only those written to since `modifiedSince`.
    public static func runs(home: URL, modifiedSince: Date? = nil) -> [String] {
        let names = Stream.allCases.flatMap { (try? FileManager.default.contentsOfDirectory(atPath: directory($0, home: home).path)) ?? [] }
        let runs = Set(names.filter { $0.hasSuffix(".jsonl") }.map { String($0.dropLast(6)) }).sorted()
        return modifiedSince.map { since in runs.filter { modified(run: $0, home: home, since: since) } } ?? runs
    }

    /// Whether either of a run's files was written to since `since`.
    public static func modified(run: String, home: URL, since: Date) -> Bool {
        Stream.allCases.contains { s in
            let attributes = try? FileManager.default.attributesOfItem(atPath: url(run: run, stream: s, home: home).path)
            return (attributes?[.modificationDate] as? Date).map { $0 >= since } ?? false
        }
    }

    /// Every event of every run written to since `modifiedSince`.
    public static func readAll(home: URL, modifiedSince: Date? = nil) -> [TaskEvent] {
        runs(home: home, modifiedSince: modifiedSince).flatMap { read(run: $0, home: home) }
    }

    public static func encoder() -> JSONEncoder { SnapshotFile.encoder(dates: ISO8601DateFormatter.headroomEventString) }

    /// Reads milliseconds or whole seconds.
    public static func decoder() -> JSONDecoder { SnapshotFile.decoder(dates: ISO8601DateFormatter.headroomEventDate) }
}

/// Reads runs' event files over and over without decoding a line twice: what `TaskJournal.read`
/// returns, for a reader that asks again on every change (the app folds live runs every few
/// seconds while agents work). The files only grow, one whole line per write, so a file that is
/// the same file and longer is read from where the last read ended; one that was replaced
/// (`compactObserved` renames a new file over it), shrank or was rewritten is read from the start.
public struct TaskJournalReader: Sendable {
    struct File: Sendable {
        /// Device, inode and creation time: a renamed-over file differs even at the same size.
        var identity: [Int]
        /// Size and time of the last write.
        var version: [Int] = []
        /// Bytes decoded into `events`: up to and including the last newline read.
        var consumed = 0
        var events: [TaskEvent] = []
        /// What follows the last newline, if it decodes. Read again next time.
        var tail: [TaskEvent] = []
    }

    private var files: [String: [TaskJournal.Stream: File]] = [:]

    public init() {}

    /// One run's events: the journal, then the observed file, exactly as `TaskJournal.read`.
    public mutating func read(run: String, home: URL) -> [TaskEvent] {
        TaskJournal.Stream.allCases.flatMap { stream in
            let file = Self.read(TaskJournal.url(run: run, stream: stream, home: home).path, after: files[run]?[stream])
            files[run, default: [:]][stream] = file
            return file.map { $0.events + $0.tail } ?? []
        }
    }

    /// Drops what is held for every other run.
    public mutating func keep(only runs: Set<String>) {
        files = files.filter { runs.contains($0.key) }
    }

    /// The file as it is now, from where `known` left off when its lines are still the first ones; nil when it can't be read.
    private static func read(_ path: String, after known: File?) -> File? {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard let st = TaskJournal.status(fd) else { return nil }
        let identity = [Int(st.st_dev), Int(bitPattern: UInt(st.st_ino)), st.st_birthtimespec.tv_sec, st.st_birthtimespec.tv_nsec]
        var version = [Int(st.st_size), st.st_mtimespec.tv_sec, st.st_mtimespec.tv_nsec]
        if let known, known.identity == identity, known.version == version { return known }
        var f = known.flatMap { $0.identity == identity && $0.version[0] < version[0] ? $0 : nil } ?? File(identity: identity)
        let want = version[0] - f.consumed
        guard (try? handle.seek(toOffset: UInt64(f.consumed))) != nil, let chunk = try? handle.read(upToCount: want) ?? Data() else { return nil }
        version[0] = f.consumed + chunk.count
        f.version = version
        let lines = (chunk.lastIndex(of: 0x0A) ?? -1) + 1
        f.events += TaskJournal.decode(chunk.prefix(lines))
        f.tail = TaskJournal.decode(chunk.dropFirst(lines))
        f.consumed += lines
        return f
    }
}

/// `tasks.json`, schema 1: every recent run folded, written atomically by the app for the CLI,
/// widgets and phones. Same conventions as `snapshot.json`: snake_case keys, ISO 8601 dates in
/// whole seconds, and the writer's PID so readers can tell a live file from a stale one.
public struct TasksFeed: Codable, Sendable, Hashable {
    public static let currentSchema = 1

    public var schema: Int
    public var generatedAt: Date
    public var writerPID: Int32
    public var runs: [TaskRun]

    public init(generatedAt: Date, writerPID: Int32, runs: [TaskRun]) {
        self.schema = Self.currentSchema
        self.generatedAt = generatedAt
        self.writerPID = writerPID
        self.runs = runs
    }

    public func run(_ id: String) -> TaskRun? { runs.first { $0.id == id } }

    enum CodingKeys: String, CodingKey { case schema, runs, generatedAt = "generated_at", writerPID = "writer_pid" }
}

public enum TasksFile {
    public static func url(home: URL = SnapshotFile.directory) -> URL { home.appendingPathComponent("tasks.json") }

    public static func encoder(pretty: Bool = false) -> JSONEncoder { SnapshotFile.encoder(pretty: pretty) }
    public static func decoder() -> JSONDecoder { SnapshotFile.decoder() }

    public static func read(from url: URL) -> TasksFeed? { SnapshotFile.read(TasksFeed.self, from: url) }

    /// Whether the process that wrote the file is still running.
    public static func writerIsAlive(_ f: TasksFeed) -> Bool { SnapshotFile.isRunning(f.writerPID) }
}

extension ISO8601DateFormatter {
    /// Event timestamps keep milliseconds so events from two files order correctly.
    nonisolated(unsafe) public static let headroomMillis: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}
