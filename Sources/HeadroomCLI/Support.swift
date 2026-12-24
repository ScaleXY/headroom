import Foundation
import HeadroomKit
import notify

/// What stops a command: what's wrong, said after the command's name, and its exit code.
struct Failure: Error {
    var message: String
    /// A usage mistake, unless something couldn't be read or written.
    var code = Int32.usage
    /// Help to print on standard output.
    var help: String?

    init(_ message: String, code: Int32 = .usage, help: String? = nil) { self.message = message; self.code = code; self.help = help }

    /// `--help` was asked for, or nothing the command knows was.
    static func help(_ text: String, code: Int32 = .ok) -> Failure { Failure("", code: code, help: text) }
}

/// Standard input, swappable for tests.
public struct CLIInput {
    /// Everything up to end of file.
    public var readAll: () -> Data
    /// One line without its newline; nil at end of file.
    public var readLine: () -> String?
    /// Whether input comes from a pipe or file rather than a terminal.
    public var isPiped: Bool
    /// Whether input (or end of file) is ready within this many milliseconds.
    public var isReady: (Int32) -> Bool = { _ in true }

    public static var standard: CLIInput {
        CLIInput(readAll: { FileHandle.standardInput.readDataToEndOfFile() }, readLine: { Swift.readLine(strippingNewline: true) },
                 isPiped: isatty(STDIN_FILENO) == 0,
                 isReady: { ms in
                     var p = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
                     return poll(&p, 1, ms) > 0
                 })
    }

    /// Fixed input: the whole of `data`, or its lines one at a time.
    public static func data(_ data: Data) -> CLIInput {
        var lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        return CLIInput(readAll: { data }, readLine: { lines.isEmpty ? nil : lines.removeFirst() }, isPiped: true)
    }

    /// Input only if some is already waiting or arrives within a moment: status lines also run
    /// under tmux and prompts, and agents' shells, where standard input may be a pipe nobody writes to.
    func readPiped(timeout: Int32 = 50) -> Data? {
        guard isPiped, isReady(timeout) else { return nil }
        let data = readAll()
        return data.isEmpty ? nil : data
    }

    /// The JSON object piped in, as harnesses hand one to hooks and status lines.
    func readObject(timeout: Int32 = 50) -> [String: Any]? {
        readPiped(timeout: timeout).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
    }
}

/// What every command needs, threaded through instead of read from the process.
struct TaskContext {
    var home: URL
    var environment: [String: String]
    var now: () -> Date
    var output: (String) -> Void
    var style: Style
    var input: CLIInput
    /// The app's snapshot; `home/snapshot.json` when nil.
    var snapshotURL: URL?

    var snapshotFile: URL { snapshotURL ?? home.appendingPathComponent("snapshot.json") }
    var snapshot: Snapshot? { SnapshotFile.read(from: snapshotFile) }

    /// Runs a command. What it throws is printed after its name: on standard error, except for
    /// `wait`, whose answers all come on standard output.
    func command(_ name: String, _ body: () throws(Failure) -> Int32) -> Int32 {
        do { return try body() } catch {
            let text = "headroom \(name): \(error.message)"
            if name == "wait" { output(text) } else if !error.message.isEmpty { FileHandle.standardError.write(Data((text + "\n").utf8)) }
            if let help = error.help { output(help) }
            return error.code
        }
    }

    // MARK: The journal

    func events(_ run: String) -> [TaskEvent] { TaskJournal.read(run: run, home: home) }

    func fold(_ events: [TaskEvent]) -> TaskRun? { TaskFold.fold(events, now: now()).first }

    /// Appends events and wakes `--watch`, `wait --run` and the app.
    func write(_ events: [TaskEvent]) throws(Failure) {
        do { try TaskJournal.append(events, stream: .journal, home: home) } catch {
            throw Failure("could not write the journal: \(error.localizedDescription)", code: .failure)
        }
        notify_post(TaskJournal.notification)
    }

    // MARK: Folded runs

    static let window: TimeInterval = 7 * 86400

    /// Recent runs (`all`, or just the active ones), or only one: from `tasks.json` while the app
    /// that writes it runs, otherwise (and for any run written to since it last folded) a fold of
    /// the event files, compacted as the app compacts them. `live`: that app is running.
    func runs(only: String? = nil, all: Bool = false) -> (runs: [TaskRun], live: Bool) {
        let now = now(), since = now.addingTimeInterval(-Self.window)
        let feed = TasksFile.read(from: TasksFile.url(home: home)).flatMap { TasksFile.writerIsAlive($0) ? $0 : nil }
        if let only {
            // Just that run: never fold every other run to find it.
            if let feed, let known = feed.run(only), !TaskJournal.modified(run: only, home: home, since: feed.generatedAt) { return ([known], true) }
            return (fold(events(only)).map { [TaskCompaction.compact($0, now: now)] } ?? [], feed != nil)
        }
        let changed = TaskJournal.runs(home: home, modifiedSince: feed?.generatedAt ?? since)
        let folded = TaskFold.foldCalibrated(changed.flatMap(events), now: now).map { r in
            var r = TaskCompaction.compact(r, now: now)
            r.warning = feed?.run(r.id)?.warning
            return r
        }
        let runs = (feed?.runs ?? []).filter { !changed.contains($0.id) } + folded
        return (runs.filter { all ? $0.updatedAt >= since : $0.isActive(now: now) }.sortedForDisplay(), feed != nil)
    }

    /// The runs as `headroom tasks --json` and the `get_tasks` tool print them.
    func json(_ runs: [TaskRun]) -> String {
        let feed = TasksFeed(generatedAt: now(), writerPID: 0, runs: runs)
        return (try? TasksFile.encoder(pretty: true).encode(feed)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    // MARK: Which run

    /// What each harness calls its session.
    static let sessions: [(variable: String, harness: String)] = [
        ("CLAUDE_CODE_SESSION_ID", "claude-code"), ("CODEX_THREAD_ID", "codex"), ("T3CODE_THREAD_ID", "t3code"),
    ]

    /// Which run a command or hook means. One order everywhere: `--run`, then `HEADROOM_RUN`, then
    /// the harness session, or the earlier run it adopted (`headroom task adopt`). A `RUN:` prefix
    /// on a task id names the run for that id when no `--run` is given.
    func run(_ flag: String?, payload: String? = nil) -> String? {
        if let flag = flag?.nonEmpty { return TaskRunID.sanitize(flag) }
        if let id = environment["HEADROOM_RUN"].flatMap(TaskRunID.sanitize) { return id }
        guard let session = session(payload: payload) else { return nil }
        let adopted = FileManager.default.contents(atPath: alias(session).path)
        return adopted.flatMap { TaskRunID.sanitize(String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) } ?? session
    }

    /// The harness's own id for this session (from a hook's `payload`, else its variable), before any adoption.
    func session(payload: String? = nil) -> String? {
        ([payload] + Self.sessions.map { environment[$0.variable] }).compactMap { $0.flatMap(TaskRunID.sanitize) }.first
    }

    /// `tasks/aliases/<session>`: the run a session adopted.
    func alias(_ session: String) -> URL {
        TaskJournal.directory(home: home).appendingPathComponent("aliases", isDirectory: true).appendingPathComponent(session)
    }

    /// Which harness a run id came from, for the run's metadata.
    var harness: String? {
        environment["HEADROOM_RUN"]?.nonEmpty == nil ? Self.sessions.first { environment[$0.variable]?.nonEmpty != nil }?.harness : nil
    }

    func requiredRun(_ flag: String?) throws(Failure) -> String {
        guard let run = run(flag) else {
            throw Failure("no run id: pass --run ID, prefix the task id with RUN: (from a [hr:RUN:PATH] tag), or set HEADROOM_RUN")
        }
        return run
    }

    func exists(_ run: String) -> Bool {
        TaskJournal.Stream.allCases.contains { FileManager.default.fileExists(atPath: TaskJournal.url(run: run, stream: $0, home: home).path) }
    }

    func requireReported(_ run: String) throws(Failure) {
        guard exists(run) else { throw Failure("no run \(run): nothing was ever reported to it. Check the id (headroom tasks --all lists runs)") }
    }

    static let badRunID = "use letters, digits, '.', '_' and '-'"
}

/// Where a session runs: the app (its bundle id, `__CFBundleIdentifier`, else `TERM_PROGRAM`) and the folder. As a run's
/// metadata recorded it, also the link to the session's own thread.
struct Place {
    var host: String?
    var cwd: String?
    var link: String?

    init(environment: [String: String], cwd: String?) {
        host = ["__CFBundleIdentifier", "TERM_PROGRAM"].compactMap { environment[$0]?.nonEmpty }.first.map { String($0.prefix(120)) }
        self.cwd = cwd?.nonEmpty
    }

    /// The latest a run's metadata recorded.
    init(recorded events: [TaskEvent]) {
        for e in events {
            guard case .meta(_, _, _, let host, let cwd, _, _, _, let link) = e.op else { continue }
            (self.host, self.cwd, self.link) = (host ?? self.host, cwd ?? self.cwd, link ?? self.link)
        }
    }

    /// The latest in a run's journal. Only its `run.meta` lines say: the rest needn't be decoded to find the last.
    init(run: String, home: URL) {
        let journal = (try? Data(contentsOf: TaskJournal.url(run: run, stream: .journal, home: home))) ?? Data(), meta = Data("run.meta".utf8)
        self.init(recorded: journal.split(separator: 0x0A).filter { $0.range(of: meta) != nil }.flatMap { TaskJournal.decode(Data($0)) })
    }

    /// Whether what is known of this place differs from the last one.
    func moved(from last: Place) -> Bool { host != nil && host != last.host || cwd != nil && cwd != last.cwd }

    /// Only ever a folder's name, even when the caller has its path.
    static func project(_ path: String) -> String { path.contains("/") ? URL(fileURLWithPath: path).lastPathComponent : path }
}

/// Flags, named without their dashes, and positionals. Valued flags take the next argument (so
/// notes may start with `-`) or `--flag=value`, and may be given more than once; the last one
/// counts, except where all do. `--help` and `-h` always work.
struct Args {
    var positional: [String] = []
    var values: [String: [String]] = [:]
    var flags: Set<String> = []

    init(_ args: [String], valued: [String] = [], flags known: [String] = []) throws(Failure) {
        var rest = args[...]
        while let arg = rest.popFirst() {
            guard arg.hasPrefix("--") else {
                if arg == "-h" { flags.insert("help") } else { positional.append(arg) }
                continue
            }
            let parts = arg.dropFirst(2).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            let name = parts[0], inline = parts.count == 2 ? parts[1] : nil
            if valued.contains(name) {
                guard let value = inline ?? rest.popFirst() else { throw Failure("--\(name) needs a value") }
                values[name, default: []].append(value)
            } else {
                guard known.contains(name) || name == "help" else { throw Failure("unknown option --\(name)") }
                guard inline == nil else { throw Failure("--\(name) takes no value") }
                flags.insert(name)
            }
        }
    }

    subscript(_ flag: String) -> String? { values[flag]?.last }
    func has(_ flag: String) -> Bool { flags.contains(flag) }
}

extension [String] {
    /// What follows `flag`, for commands that ignore what they don't know: `--flag VALUE` or `--flag=VALUE`.
    func value(of flag: String) -> String? {
        if let inline = first(where: { $0.hasPrefix(flag + "=") }) { return String(inline.dropFirst(flag.count + 1)) }
        return firstIndex(of: flag).flatMap { $0 + 1 < count ? self[$0 + 1] : nil }
    }

    /// The first few, then that there are more.
    func list(_ limit: Int, more: (Int) -> String = { _ in " …" }) -> String {
        prefix(limit).joined(separator: ", ") + (count > limit ? more(count - limit) : "")
    }
}

extension [String: Any] {
    /// The text at `key` in a JSON object; nil when it has none.
    func text(_ key: String) -> String? { (self[key] as? String)?.nonEmpty }
    func flag(_ key: String) -> Bool { self[key] as? Bool == true }
}

extension String {
    /// Agent-written text, safe to print whatever is stored (journals written before it was
    /// cleaned on the way in, or by hand).
    func shown(_ limit: Int = TaskText.noteLimit) -> String { TaskText.clean(self, limit: limit) ?? "" }
    var nonEmpty: String? { isEmpty ? nil : self }
    func leftPad(_ n: Int) -> String { count >= n ? self : String(repeating: " ", count: n - count) + self }
    func pad(_ n: Int) -> String { count >= n ? self : padding(toLength: n, withPad: " ", startingAt: 0) }
}

extension Double {
    /// `0.425` as `43%`.
    var percent: String { "\(Int((self * 100).rounded()))%" }
    /// `0.425` as `42%`: work never reads as further along than it is.
    var workPercent: String { "\(Int((self * 100).rounded(.down)))%" }
}

extension Date {
    /// How long ago, or how far ahead with the two swapped: "48m".
    func age(_ now: Date) -> String { TimeFormat.compact(now.timeIntervalSince(self)) }
}

/// `object` as JSON on one line (indented when `pretty`), keys sorted and slashes left alone.
func jsonText(_ object: Any, pretty: Bool = false) -> String? {
    let options: JSONSerialization.WritingOptions = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
    return (try? JSONSerialization.data(withJSONObject: object, options: options)).map { String(decoding: $0, as: UTF8.self) }
}

/// Blocks (no CPU) until one of `paths` changes, `notification` is posted, or the timeout passes;
/// with `until`, until that holds, looking again at every change.
func waitForChange(_ paths: [String], notification: String? = nil, timeout: TimeInterval, until: (() -> Bool)? = nil) {
    let kq = kqueue()
    // Out of descriptors: callers loop on this, so wait a moment instead of spinning.
    guard kq >= 0 else { return Thread.sleep(forTimeInterval: min(max(0, timeout), 1)) }
    defer { close(kq) }
    func watch(_ id: UInt, _ filter: Int32, _ changes: Int32 = 0) {
        var event = kevent(ident: id, filter: Int16(filter), flags: UInt16(EV_ADD | EV_CLEAR), fflags: UInt32(changes), data: 0, udata: nil)
        _ = kevent(kq, &event, 1, nil, 0, nil)
    }
    let files = paths.map { open($0, O_EVTONLY) }.filter { $0 >= 0 }
    defer { files.forEach { close($0) } }
    for fd in files { watch(UInt(fd), EVFILT_VNODE, NOTE_WRITE | NOTE_EXTEND | NOTE_RENAME | NOTE_DELETE) }
    // On a port, not a descriptor: the system fills that one from this process, and a notification
    // that comes as it's cancelled ended the command with SIGPIPE.
    var token = NOTIFY_TOKEN_INVALID, posted = mach_port_t()
    if let notification, notify_register_mach_port(notification, &posted, 0, &token) == NOTIFY_STATUS_OK { watch(UInt(posted), EVFILT_MACHPORT) }
    defer { if token != NOTIFY_TOKEN_INVALID { notify_cancel(token) } }
    let deadline = Date().addingTimeInterval(timeout)
    repeat {
        if until?() == true { return }
        let left = max(0, deadline.timeIntervalSinceNow)
        var wait = timespec(tv_sec: Int(left), tv_nsec: Int((left - floor(left)) * 1e9)), event = kevent()
        _ = kevent(kq, nil, 0, &event, 1, &wait)
    } while until != nil && deadline > Date()
}

extension TaskContext {
    /// Until a task file may have changed: a writer's notification, a new file in the event
    /// directories, a write to one of `runs`' files, or a new `tasks.json`.
    func waitForTasks(_ runs: [String], timeout: TimeInterval) {
        let streams = TaskJournal.Stream.allCases.flatMap { s in
            [TaskJournal.directory(s, home: home)] + runs.map { TaskJournal.url(run: $0, stream: s, home: home) }
        }
        waitForChange(([home, TaskJournal.directory(home: home)] + streams).map(\.path), notification: TaskJournal.notification, timeout: timeout)
    }

    /// Until the snapshot is another than the one generated at `after`.
    func waitForSnapshot(after: Date?, timeout: TimeInterval) {
        waitForChange([snapshotFile.deletingLastPathComponent().path], timeout: timeout) { snapshot.map { $0.generatedAt != after } ?? false }
    }
}
